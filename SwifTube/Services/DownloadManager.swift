import AppKit
import Darwin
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
    @ObservationIgnored private var buffers: [UUID: Data] = [:]
    @ObservationIgnored private var finalPaths: [UUID: String] = [:]
    @ObservationIgnored private var taskDirectories: [UUID: String] = [:]
    @ObservationIgnored private var folderAccess: [UUID: DownloadFolderAccess] = [:]
    @ObservationIgnored private var pendingQueue: [(id: UUID, executable: String, video: VideoItem, quality: DownloadQuality, directory: String)] = []
    @ObservationIgnored private var lastProgressUpdate: [UUID: TimeInterval] = [:]
    @ObservationIgnored private var killTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored nonisolated(unsafe) private var terminationObserver: NSObjectProtocol?
    @ObservationIgnored private let pipeQueue = DispatchQueue(label: "com.swiftube.downloads.pipes", qos: .utility)
    @ObservationIgnored private var cachedYtDlp: (revision: Int, custom: String, path: String?)?
    @ObservationIgnored private var cachedFfmpeg: (revision: Int, custom: String, path: String?)?
    @ObservationIgnored private var cachedBrew: (revision: Int, path: String?)?

    private static let maxInstallLogLength = 16_384
    private static let maxConcurrentDownloads = 2
    private static let maxLineBufferBytes = 64 * 1024
    private static let progressUpdateInterval: TimeInterval = 0.1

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
        let readHandle = pipe.fileHandleForReading
        let queue = pipeQueue
        readHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor [weak self] in self?.appendInstallLog(text) }
        }
        defer { readHandle.readabilityHandler = nil }
        let exitStatus: Int32? = await withCheckedContinuation { continuation in
            process.terminationHandler = { finished in
                queue.async {
                    readHandle.readabilityHandler = nil
                    let tail = (try? readHandle.readToEnd()) ?? Data()
                    try? readHandle.close()
                    if !tail.isEmpty {
                        let text = String(decoding: tail, as: UTF8.self)
                        Task { @MainActor [weak self] in self?.appendInstallLog(text) }
                    }
                    continuation.resume(returning: finished.terminationStatus)
                }
            }
            do {
                try process.run()
            } catch {
                readHandle.readabilityHandler = nil
                try? readHandle.close()
                Task { @MainActor [weak self] in
                    self?.appendInstallLog("\nCould not launch Homebrew: \(error.localizedDescription)\n")
                }
                continuation.resume(returning: nil)
            }
        }
        if let status = exitStatus {
            appendInstallLog(status == 0 ? "\nyt-dlp installed.\n" : "\nHomebrew exited with status \(status).\n")
        }
        isInstallingYtDlp = false
        refreshTools()
    }

    // MARK: - Enqueueing

    func enqueue(video: VideoItem, quality: DownloadQuality) {
        guard let executable = ytDlpPath else { return }
        guard JSONHelpers.isVideoID(video.id) else {
            let id = UUID()
            let item = ActiveDownload(id: id, videoID: video.id, title: video.title, channelName: video.channelName, quality: quality.rawValue, status: .failed("Invalid video ID."), detail: "Invalid video ID.")
            active.insert(item, at: 0)
            return
        }
        // Avoid spawning duplicate concurrent downloads targeting the same output file.
        if active.contains(where: {
            $0.videoID == video.id && $0.quality == quality.rawValue && ($0.status == .queued || $0.status == .running)
        }) {
            return
        }
        let folder = settings.resolvedDownloadFolder()
        let access = folder.beginAccess()
        let directory = folder.url.path
        do {
            try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        } catch {
            let id = UUID()
            let message = "Could not create download folder: \(error.localizedDescription)"
            let item = ActiveDownload(id: id, videoID: video.id, title: video.title, channelName: video.channelName, quality: quality.rawValue, status: .failed(message), detail: message)
            active.insert(item, at: 0)
            return
        }
        let id = UUID()
        let item = ActiveDownload(id: id, videoID: video.id, title: video.title, channelName: video.channelName, quality: quality.rawValue)
        active.insert(item, at: 0)
        folderAccess[id] = access
        pendingQueue.append((id, executable, video, quality, directory))
        drainQueue()
    }

    private func drainQueue() {
        while processes.count < Self.maxConcurrentDownloads, !pendingQueue.isEmpty {
            let next = pendingQueue.removeFirst()
            guard !shouldIgnoreOutput(for: next.id) else { continue }
            launch(id: next.id, executable: next.executable, video: next.video, quality: next.quality, directory: next.directory)
        }
    }

    private func launch(id: UUID, executable: String, video: VideoItem, quality: DownloadQuality, directory: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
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
            "-P", directory,
            "-o", "%(title).150B [%(id)s].%(ext)s",
            "--",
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
        buffers[id] = Data()
        processes[id] = process
        pipes[id] = pipe
        taskDirectories[id] = directory

        let readHandle = pipe.fileHandleForReading
        let queue = pipeQueue
        let chunkBox = PipeChunkQueue()

        readHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            chunkBox.enqueue(data)
            queue.async { [weak self] in
                let drained = chunkBox.drain()
                guard !drained.isEmpty else { return }
                Task { @MainActor [weak self] in
                    self?.consume(drained, for: id)
                }
            }
        }

        process.terminationHandler = { [weak self] proc in
            let status = proc.terminationStatus
            queue.async { [weak self] in
                readHandle.readabilityHandler = nil
                var finalData = chunkBox.drain()
                if let tail = try? readHandle.readToEnd(), !tail.isEmpty {
                    finalData.append(tail)
                }
                try? readHandle.close()
                Task { @MainActor [weak self] in
                    if !finalData.isEmpty { self?.consume(finalData, for: id) }
                    self?.handleTermination(id: id, status: status, video: video, quality: quality)
                }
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
            cleanupTaskState(id)
            drainQueue()
        }
    }

    private func cleanupTaskState(_ id: UUID, releaseFolderAccess: Bool = true) {
        killTasks.removeValue(forKey: id)?.cancel()
        if let pipe = pipes.removeValue(forKey: id) {
            pipe.fileHandleForReading.readabilityHandler = nil
            try? pipe.fileHandleForReading.close()
        }
        buffers[id] = nil
        finalPaths[id] = nil
        taskDirectories[id] = nil
        lastProgressUpdate[id] = nil
        processes[id] = nil
        if releaseFolderAccess {
            folderAccess.removeValue(forKey: id)
        }
    }

    private func shouldIgnoreOutput(for id: UUID) -> Bool {
        guard let item = active.first(where: { $0.id == id }) else { return true }
        switch item.status {
        case .cancelled, .finished, .failed: return true
        case .queued, .running: return false
        }
    }

    private func consume(_ data: Data, for id: UUID) {
        guard !shouldIgnoreOutput(for: id) else { return }
        var buffer = buffers[id] ?? Data()
        buffer.append(data)
        while let newlineIndex = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let lineData = buffer[..<newlineIndex]
            buffer.removeSubrange(...newlineIndex)
            if !lineData.isEmpty {
                let line = String(decoding: lineData, as: UTF8.self)
                handleLine(line, for: id)
            }
        }
        if buffer.count > Self.maxLineBufferBytes {
            buffer.removeFirst(buffer.count - Self.maxLineBufferBytes)
        }
        buffers[id] = buffer
    }

    private func handleLine(_ rawLine: String, for id: UUID) {
        guard !shouldIgnoreOutput(for: id) else { return }
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return }
        if line.hasPrefix("SWIFTFILE:") {
            let path = String(line.dropFirst("SWIFTFILE:".count)).trimmingCharacters(in: .whitespaces)
            if !path.isEmpty { finalPaths[id] = path }
            return
        }
        if line.hasPrefix("[download] Destination:") {
            let path = String(line.dropFirst("[download] Destination:".count)).trimmingCharacters(in: .whitespaces)
            if !path.isEmpty { finalPaths[id] = path }
            return
        }
        if line.hasPrefix("[download] "), line.hasSuffix(" has already been downloaded") {
            let trimmed = line.dropFirst("[download] ".count)
            let path = String(trimmed.dropLast(" has already been downloaded".count)).trimmingCharacters(in: .whitespaces)
            if !path.isEmpty, FileManager.default.fileExists(atPath: path) { finalPaths[id] = path }
            update(id) { item in
                item.progress = 1
                item.detail = "Already downloaded"
            }
            return
        }
        if let percentText = Regex.firstMatch(#"^\[download\]\s+(\d{1,3}(?:\.\d+)?)%"#, in: line),
           let percent = Double(percentText) {
            let progress = min(1, max(0, percent / 100))
            let now = ProcessInfo.processInfo.systemUptime
            let lastTime = lastProgressUpdate[id] ?? 0
            let previousProgress = active.first(where: { $0.id == id })?.progress ?? 0
            guard progress >= 1 || progress - previousProgress >= 0.01 || now - lastTime >= Self.progressUpdateInterval else {
                return
            }
            lastProgressUpdate[id] = now
            let speed = Regex.firstMatch(#"at\s+(\S+)"#, in: line)
            update(id) { item in
                item.status = .running
                item.progress = progress
                item.detail = speed.map { "\(Int(percent))% · \($0)" } ?? "\(Int(percent))%"
            }
        }
    }

    private func handleTermination(id: UUID, status: Int32, video: VideoItem, quality: DownloadQuality) {
        defer { folderAccess.removeValue(forKey: id) }
        killTasks.removeValue(forKey: id)?.cancel()
        if let pipe = pipes.removeValue(forKey: id) {
            pipe.fileHandleForReading.readabilityHandler = nil
            try? pipe.fileHandleForReading.close()
        }
        // Flush a trailing line without newline.
        if let remainder = buffers.removeValue(forKey: id), !remainder.isEmpty {
            let line = String(decoding: remainder, as: UTF8.self)
            handleLine(line, for: id)
        }
        let directory = taskDirectories.removeValue(forKey: id)
        let candidatePath = finalPaths.removeValue(forKey: id)
        lastProgressUpdate[id] = nil
        processes[id] = nil
        defer { drainQueue() }

        guard let index = active.firstIndex(where: { $0.id == id }) else { return }
        if case .cancelled = active[index].status { return }
        let rawPath = candidatePath ?? active[index].filePath
        let validatedPath: String?
        if let rawPath, let directory, Self.isPath(rawPath, containedIn: directory) {
            validatedPath = rawPath
        } else {
            validatedPath = nil
        }
        if status == 0, let finalPath = validatedPath, FileManager.default.fileExists(atPath: finalPath) {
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
            let reason: String
            if status == 0 {
                reason = rawPath != nil && validatedPath == nil
                    ? "yt-dlp returned a path outside the download folder."
                    : "yt-dlp finished but the output file was not found."
            } else {
                reason = "yt-dlp exited with status \(status)."
            }
            active[index].status = .failed(reason)
            active[index].detail = reason
        }
    }

    private static func isPath(_ candidate: String, containedIn directory: String) -> Bool {
        let root = URL(fileURLWithPath: directory).resolvingSymlinksInPath().standardizedFileURL.path
        let target = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return target.hasPrefix(prefix)
    }

    private func update(_ id: UUID, _ mutate: (inout ActiveDownload) -> Void) {
        guard let index = active.firstIndex(where: { $0.id == id }) else { return }
        mutate(&active[index])
    }

    // MARK: - Managing tasks

    func cancel(_ id: UUID) {
        guard let index = active.firstIndex(where: { $0.id == id }) else { return }
        pendingQueue.removeAll { $0.id == id }
        if active[index].status == .queued || active[index].status == .running {
            let process = processes[id]
            active[index].status = .cancelled
            active[index].detail = "Cancelled"
            // If the child is still running, keep the folder's security scope
            // until its termination handler fires.
            cleanupTaskState(id, releaseFolderAccess: !(process?.isRunning ?? false))
            if let process, process.isRunning {
                let pid = process.processIdentifier
                process.terminate()
                killTasks[id] = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    if process.isRunning, pid > 0 { kill(pid, SIGKILL) }
                    await MainActor.run { self?.killTasks[id] = nil }
                }
            }
            drainQueue()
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

    /// Runs `body` with the configured download folder's security scope held.
    private func withResolvedDownloadFolder<T>(_ body: (URL) throws -> T) rethrows -> T {
        let folder = settings.resolvedDownloadFolder()
        let access = folder.beginAccess()
        return try withExtendedLifetime(access) {
            try body(folder.url)
        }
    }

    func openDownloadFolder() {
        withResolvedDownloadFolder { url in
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        }
    }

    func revealInFinder(_ record: DownloadRecord) {
        withResolvedDownloadFolder { _ in
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.filePath)])
        }
    }

    func open(_ record: DownloadRecord) {
        withResolvedDownloadFolder { _ in
            let url = URL(fileURLWithPath: record.filePath).resolvingSymlinksInPath().standardizedFileURL
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if values?.isDirectory == true || values?.isPackage == true { return }
            NSWorkspace.shared.open(url)
        }
    }

    @discardableResult
    func delete(_ record: DownloadRecord) -> Bool {
        withResolvedDownloadFolder { _ in
            let url = URL(fileURLWithPath: record.filePath).resolvingSymlinksInPath().standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                } catch {
                    return false
                }
            }
            library.removeDownloadRecord(record.id)
            return true
        }
    }

    func revealActive(_ item: ActiveDownload) {
        guard let path = item.filePath, !path.isEmpty else { return }
        withResolvedDownloadFolder { _ in
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
    }

    func shutdown() {
        pendingQueue.removeAll()
        for (_, task) in killTasks { task.cancel() }
        killTasks.removeAll()
        for (_, process) in processes where process.isRunning { process.terminate() }
        processes.removeAll()
        for (_, pipe) in pipes {
            pipe.fileHandleForReading.readabilityHandler = nil
            try? pipe.fileHandleForReading.close()
        }
        pipes.removeAll()
        buffers.removeAll()
        finalPaths.removeAll()
        taskDirectories.removeAll()
        folderAccess.removeAll()
        lastProgressUpdate.removeAll()
    }
}

private final class PipeChunkQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func enqueue(_ data: Data) {
        lock.lock()
        buffer.append(data)
        lock.unlock()
    }

    func drain() -> Data {
        lock.lock()
        let out = buffer
        buffer.removeAll(keepingCapacity: true)
        lock.unlock()
        return out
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

