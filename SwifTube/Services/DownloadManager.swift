import AppKit
import Foundation
import Observation

enum ActiveDownloadStatus: Equatable {
    case queued
    case running
    case finished
    case failed(String)
    case cancelled
}

struct ActiveDownload: Identifiable, Equatable {
    let id: UUID
    var videoID: String
    var title: String
    var channelName: String
    var quality: String
    var status: ActiveDownloadStatus = .queued
    var progress: Double = 0
    var detail: String = "Waiting…"
    var filePath: String?
}

/// Finds the yt-dlp executable used for downloads and signed-in stream fallback.
enum YtDlpLocator {
    static func locate(custom: String) -> String? {
        var candidates: [String] = []
        let custom = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { candidates.append(custom) }
        if let bundled = Bundle.main.path(forResource: "yt-dlp", ofType: nil) { candidates.append(bundled) }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SwifTube/bin/yt-dlp").path
        if let support { candidates.append(support) }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/yt-dlp", "/usr/local/bin/yt-dlp", "/opt/local/bin/yt-dlp",
            "/run/current-system/sw/bin/yt-dlp", NSString(string: "~/.local/bin/yt-dlp").expandingTildeInPath,
            "/usr/bin/yt-dlp",
        ])
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// Downloads videos with yt-dlp, mirroring the original desktop app's download
/// manager. yt-dlp is optional and can be located automatically or installed
/// with Homebrew from Settings.
@MainActor
@Observable
final class DownloadManager {
    let settings: AppSettings
    let library: LibraryStore

    var active: [ActiveDownload] = []
    var toolRevision = 0
    var isInstallingYtDlp = false
    var installLog = ""

    @ObservationIgnored private var processes: [UUID: Process] = [:]
    @ObservationIgnored private var pipes: [UUID: Pipe] = [:]
    @ObservationIgnored private var buffers: [UUID: String] = [:]
    @ObservationIgnored private var finalPaths: [UUID: String] = [:]
    @ObservationIgnored nonisolated(unsafe) private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored private var cachedYtDlp: (revision: Int, custom: String, path: String?)?
    @ObservationIgnored private var cachedFfmpeg: (revision: Int, custom: String, path: String?)?
    @ObservationIgnored private var cachedBrew: (revision: Int, path: String?)?

    private static let maxInstallLogLength = 16_384

    init(settings: AppSettings, library: LibraryStore) {
        self.settings = settings
        self.library = library
        // Stop child yt-dlp processes cleanly when the user quits the app.
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
        }
    }

    deinit {
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
    }

    // MARK: - Tool discovery

    var ytDlpPath: String? {
        let revision = toolRevision
        let custom = settings.data.ytDlpPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cached = cachedYtDlp, cached.revision == revision, cached.custom == custom {
            return cached.path
        }
        let found = YtDlpLocator.locate(custom: custom)
        cachedYtDlp = (revision, custom, found)
        return found
    }

    var brewPath: String? {
        let revision = toolRevision
        if let cached = cachedBrew, cached.revision == revision {
            return cached.path
        }
        let found = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
        cachedBrew = (revision, found)
        return found
    }

    /// ffmpeg lets yt-dlp merge separate high-resolution video and audio streams.
    var ffmpegPath: String? {
        let revision = toolRevision
        let custom = settings.data.ytDlpPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cached = cachedFfmpeg, cached.revision == revision, cached.custom == custom {
            return cached.path
        }
        var candidates = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/local/bin/ffmpeg"]
        if let ytDlpPath {
            candidates.insert(URL(fileURLWithPath: ytDlpPath).deletingLastPathComponent().appendingPathComponent("ffmpeg").path, at: 0)
        }
        let found = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
        cachedFfmpeg = (revision, custom, found)
        return found
    }

    func refreshTools() {
        toolRevision += 1
        cachedYtDlp = nil
        cachedFfmpeg = nil
        cachedBrew = nil
    }

    private func appendInstallLog(_ text: String) {
        installLog += text
        if installLog.count > Self.maxInstallLogLength {
            installLog = String(installLog.suffix(Self.maxInstallLogLength))
        }
    }

    /// Installs yt-dlp through Homebrew. Only runs when the user explicitly clicks the button.
    func installYtDlp() async {
        guard !isInstallingYtDlp, let brew = brewPath else { return }
        isInstallingYtDlp = true
        installLog = "Running brew install yt-dlp…\n"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: brew)
        process.arguments = ["install", "yt-dlp"]
        var environment = ProcessInfo.processInfo.environment
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        environment["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in self?.appendInstallLog(text) }
        }
        defer { pipe.fileHandleForReading.readabilityHandler = nil }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in continuation.resume() }
            do {
                try process.run()
            } catch {
                appendInstallLog("\nCould not launch Homebrew: \(error.localizedDescription)\n")
                continuation.resume()
            }
        }
        let status = process.terminationStatus
        appendInstallLog(status == 0 ? "\nyt-dlp installed.\n" : "\nHomebrew exited with status \(status).\n")
        isInstallingYtDlp = false
        refreshTools()
    }

    // MARK: - Enqueueing

    func enqueue(video: VideoItem, quality: DownloadQuality) {
        guard let executable = ytDlpPath else { return }
        let directory = settings.data.downloadDirectory
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let id = UUID()
        let item = ActiveDownload(id: id, videoID: video.id, title: video.title, channelName: video.channelName, quality: quality.rawValue)
        active.insert(item, at: 0)
        launch(id: id, executable: executable, video: video, quality: quality, directory: directory)
    }

    private func launch(id: UUID, executable: String, video: VideoItem, quality: DownloadQuality, directory: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        let outputTemplate = "\(directory)/%(title).150B [%(id)s].%(ext)s"
        let ffmpeg = ffmpegPath
        let usesMerge = quality != .audio && ffmpeg != nil
        var arguments = [
            "--newline", "--no-playlist", "--no-warnings", "--no-color", "--progress", "--no-simulate",
            "--print", "after_move:SWIFTFILE:%(filepath)s",
        ]
        if usesMerge {
            // Separate adaptive streams, merged to MP4 by ffmpeg.
            arguments += ["-f", quality.ffmpegSelector, "--merge-output-format", "mp4"]
            if let ffmpeg { arguments += ["--ffmpeg-location", ffmpeg] }
        } else if quality == .audio {
            arguments += ["-f", quality.muxedSelector]
        } else {
            // Without ffmpeg, the Android client still serves a single muxed file with sound.
            arguments += ["--extractor-args", "youtube:player_client=android", "-f", quality.muxedSelector]
        }
        arguments += [
            "-o", outputTemplate,
            "https://www.youtube.com/watch?v=\(video.id)",
        ]
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PYTHONIOENCODING"] = "utf-8"
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        buffers[id] = ""
        processes[id] = process
        pipes[id] = pipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                self?.consume(text, for: id)
            }
        }

        process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            Task { @MainActor [weak self] in
                self?.handleTermination(id: id, status: status, video: video, quality: quality)
            }
        }

        do {
            try process.run()
            update(id) { item in
                item.status = .running
                item.detail = "Starting…"
            }
        } catch {
            update(id) { item in
                item.status = .failed("Could not start yt-dlp: \(error.localizedDescription)")
                item.detail = item.status.message
            }
            pipe.fileHandleForReading.readabilityHandler = nil
            buffers[id] = nil
            finalPaths[id] = nil
            pipes[id] = nil
            processes[id] = nil
        }
    }

    private func shouldIgnoreOutput(for id: UUID) -> Bool {
        guard let item = active.first(where: { $0.id == id }) else { return true }
        switch item.status {
        case .cancelled, .finished, .failed: return true
        case .queued, .running: return false
        }
    }

    private func consume(_ text: String, for id: UUID) {
        guard !shouldIgnoreOutput(for: id) else { return }
        var buffer = buffers[id] ?? ""
        buffer += text
        let lines = buffer.components(separatedBy: CharacterSet.newlines)
        buffers[id] = lines.last ?? ""
        for line in lines.dropLast() { handleLine(line, for: id) }
    }

    private func handleLine(_ rawLine: String, for id: UUID) {
        guard !shouldIgnoreOutput(for: id) else { return }
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        if let range = line.range(of: "SWIFTFILE:") {
            let path = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !path.isEmpty { finalPaths[id] = path }
            return
        }
        if let percentText = Regex.firstMatch(#"(\d{1,3}(?:\.\d+)?)%"#, in: line), let percent = Double(percentText) {
            let progress = min(1, max(0, percent / 100))
            let speed = Regex.firstMatch(#"at\s+(\S+)"#, in: line)
            update(id) { item in
                item.status = .running
                item.progress = progress
                item.detail = speed.map { "\(Int(percent))% · \($0)" } ?? "\(Int(percent))%"
            }
            return
        }
        if line.contains("has already been downloaded") {
            let path = line.replacingOccurrences(of: "[download] ", with: "").replacingOccurrences(of: " has already been downloaded", with: "")
            if FileManager.default.fileExists(atPath: path) { finalPaths[id] = path }
            update(id) { item in
                item.progress = 1
                item.detail = "Already downloaded"
            }
        } else if line.hasPrefix("[download] Destination:") {
            finalPaths[id] = line.replacingOccurrences(of: "[download] Destination:", with: "").trimmingCharacters(in: .whitespaces)
        }
    }

    private func handleTermination(id: UUID, status: Int32, video: VideoItem, quality: DownloadQuality) {
        if let pipe = pipes[id] {
            pipe.fileHandleForReading.readabilityHandler = nil
            pipes[id] = nil
        }
        // Flush a trailing line without newline.
        if let remainder = buffers[id], !remainder.isEmpty { handleLine(remainder, for: id) }
        processes[id] = nil
        buffers[id] = nil
        defer { finalPaths[id] = nil }
        guard let index = active.firstIndex(where: { $0.id == id }) else { return }
        if case .cancelled = active[index].status { return }
        let finalPath = finalPaths[id] ?? active[index].filePath
        if status == 0, let finalPath, FileManager.default.fileExists(atPath: finalPath) {
            let size = (try? FileManager.default.attributesOfItem(atPath: finalPath)[.size] as? Int64) ?? nil
            active[index].status = .finished
            active[index].progress = 1
            active[index].filePath = finalPath
            active[index].detail = URL(fileURLWithPath: finalPath).lastPathComponent
            let record = DownloadRecord(
                id: id.uuidString, videoID: video.id, title: video.title, channelName: video.channelName,
                quality: quality.rawValue, filePath: finalPath, fileSize: size, createdAt: LibraryStore.now()
            )
            library.addDownloadRecord(record)
            // The persistent Completed list takes over from the live row.
            active.removeAll { $0.id == id }
        } else {
            active[index].status = .failed(status == 0 ? "yt-dlp finished but the output file was not found." : "yt-dlp exited with status \(status).")
            active[index].detail = active[index].status.message
        }
    }

    private func update(_ id: UUID, _ mutate: (inout ActiveDownload) -> Void) {
        guard let index = active.firstIndex(where: { $0.id == id }) else { return }
        mutate(&active[index])
    }

    // MARK: - Managing tasks

    func cancel(_ id: UUID) {
        guard let index = active.firstIndex(where: { $0.id == id }) else { return }
        if active[index].status == .queued || active[index].status == .running {
            processes[id]?.terminate()
            processes[id] = nil
            active[index].status = .cancelled
            active[index].detail = "Cancelled"
        }
    }

    func removeActive(_ id: UUID) {
        guard let index = active.firstIndex(where: { $0.id == id }) else { return }
        if active[index].status == .running || active[index].status == .queued {
            if active[index].status == .queued { cancel(id) } else { return }
        }
        active.removeAll { $0.id == id }
    }

    func clearFinished() {
        active.removeAll { item in
            switch item.status {
            case .finished, .failed, .cancelled: return true
            default: return false
            }
        }
    }

    func revealInFinder(_ record: DownloadRecord) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.filePath)])
    }

    func open(_ record: DownloadRecord) {
        NSWorkspace.shared.open(URL(fileURLWithPath: record.filePath))
    }

    func delete(_ record: DownloadRecord) {
        if FileManager.default.fileExists(atPath: record.filePath) {
            try? FileManager.default.trashItem(at: URL(fileURLWithPath: record.filePath), resultingItemURL: nil)
        }
        library.removeDownloadRecord(record.id)
    }

    func revealActive(_ item: ActiveDownload) {
        guard let path = item.filePath, !path.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func shutdown() {
        for (_, process) in processes where process.isRunning { process.terminate() }
        processes.removeAll()
        for (_, pipe) in pipes {
            pipe.fileHandleForReading.readabilityHandler = nil
        }
        pipes.removeAll()
        buffers.removeAll()
        finalPaths.removeAll()
    }
}

private extension ActiveDownloadStatus {
    var message: String {
        switch self {
        case .queued: return "Waiting…"
        case .running: return "Downloading…"
        case .finished: return "Done"
        case .failed(let reason): return reason
        case .cancelled: return "Cancelled"
        }
    }
}

