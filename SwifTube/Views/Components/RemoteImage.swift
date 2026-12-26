import AppKit
import Observation
import SwiftUI

/// Small in-memory image cache tailored for fast-scrolling thumbnail grids.
/// Storage is non-observable so arriving images never invalidate every view;
/// each `RemoteImage` keeps its own local state and only the failure epoch is
/// observed (bumped when DeArrow failures are cleared).
@MainActor
@Observable
final class ImageLoader {
    static let shared = ImageLoader()

    /// Incremented by `clearDeArrowFailures()` so visible views retry failed
    /// DeArrow thumbnails.
    private(set) var failureEpoch = 0

    @ObservationIgnored private let cache = NSCache<NSString, NSImage>()
    @ObservationIgnored private var failed: Set<String> = []
    @ObservationIgnored private var failedOrder: [String] = []
    @ObservationIgnored private var inFlight: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let session: URLSession

    private static let maxFailedURLs = 256

    private init() {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache.shared
        configuration.requestCachePolicy = .returnCacheDataElseLoad
        configuration.httpAdditionalHeaders = ["User-Agent": InnerTubeClient.browserUA]
        session = URLSession(configuration: configuration)
        configureCache()
    }

    /// Testing hook so failures (for example an empty DeArrow 204 reply) can be
    /// exercised without hitting the network.
    init(session: URLSession) {
        self.session = session
        configureCache()
    }

    private func configureCache() {
        cache.totalCostLimit = 96 * 1024 * 1024
        cache.countLimit = 512
    }

    func image(for url: String) -> NSImage? {
        cache.object(forKey: url as NSString)
    }

    /// True when the URL failed for this session (missing, empty or invalid
    /// response), so callers can fall back to an alternative image.
    func hasFailed(_ url: String) -> Bool {
        failed.contains(url)
    }

    /// Forgets failed DeArrow thumbnail URLs so "Clear cache" can retry frames
    /// that failed earlier (for example after rate limiting).
    func clearDeArrowFailures() {
        if failed.contains(where: { $0.contains("dearrow-thumb.ajay.app") }) {
            failed = failed.filter { !$0.contains("dearrow-thumb.ajay.app") }
            failedOrder.removeAll { $0.contains("dearrow-thumb.ajay.app") }
        }
        failureEpoch &+= 1
    }

    private func markFailed(_ urlString: String) {
        guard failed.insert(urlString).inserted else { return }
        failedOrder.append(urlString)
        while failedOrder.count > Self.maxFailedURLs {
            let oldest = failedOrder.removeFirst()
            failed.remove(oldest)
        }
    }

    /// Fallback downscale when the thumbnail generator cannot produce an image:
    /// draw the full image into a bounded context instead of caching the
    /// original-resolution bitmap.
    private nonisolated static func downscaledImage(from image: CGImage?, maxPixelSize: CGFloat) -> CGImage? {
        guard let image else { return nil }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let maxDimension = max(width, height)
        let limit = max(1, Int(maxPixelSize.rounded(.down)))
        let scale = maxDimension > limit ? CGFloat(limit) / CGFloat(maxDimension) : 1
        let targetWidth = max(1, Int((CGFloat(width) * scale).rounded()))
        let targetHeight = max(1, Int((CGFloat(height) * scale).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: targetWidth, height: targetHeight,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
        return context.makeImage()
    }

    /// Downsampled decode so cached thumbnails never hold full-resolution
    /// bitmaps. Runs off the main actor and returns the bitmap cost in bytes.
    nonisolated static func decodeImage(_ data: Data, maxPixelSize: CGFloat = 640) -> (image: NSImage, cost: Int)? {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        var cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        if cgImage == nil {
            cgImage = downscaledImage(from: CGImageSourceCreateImageAtIndex(source, 0, nil), maxPixelSize: maxPixelSize)
        }
        guard let cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
        let cost = min(width, 16_384) * min(height, 16_384) * 4
        return (image, cost)
    }

    /// Loads `urlString` into the memory cache. Marks the URL failed whenever
    /// the server replies without a decodable image (including DeArrow's
    /// `204 No Content` when its thumbnail queue is full) so views can switch
    /// to their fallback instead of staying on a placeholder forever.
    @discardableResult
    func load(_ urlString: String) -> Task<Void, Never>? {
        guard !urlString.isEmpty, let url = URL(string: urlString) else { return nil }
        guard cache.object(forKey: urlString as NSString) == nil, !failed.contains(urlString) else { return nil }
        if let existing = inFlight[urlString] { return existing }
        let session = self.session
        let task = Task { [weak self] in
            guard let self else { return }
            await self.fetch(urlString: urlString, url: url, session: session)
            self.inFlight[urlString] = nil
        }
        inFlight[urlString] = task
        return task
    }

    /// Awaits the image for `urlString`, reusing an in-flight request and
    /// returning nil when the URL is permanently unavailable.
    func loadAndWait(_ urlString: String) async -> NSImage? {
        if let cached = image(for: urlString) { return cached }
        if hasFailed(urlString) { return nil }
        guard let task = load(urlString) else { return image(for: urlString) }
        await task.value
        return image(for: urlString)
    }

    private func fetch(urlString: String, url: URL, session: URLSession) async {
        do {
            let (data, response) = try await session.data(from: url)
            guard !Task.isCancelled else { return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard (200..<300).contains(status), !data.isEmpty else {
                markFailed(urlString)
                return
            }
            let decoded = await Task.detached(priority: .utility) {
                Self.decodeImage(data)
            }.value
            guard !Task.isCancelled else { return }
            guard let decoded else {
                markFailed(urlString)
                return
            }
            cache.setObject(decoded.image, forKey: urlString as NSString, cost: decoded.cost)
        } catch {
            // Transient network errors stay unmarked so the next appearance
            // can retry once connectivity returns.
        }
    }
}

struct RemoteImage: View {
    let url: String?
    /// Shown instead of `url` when the primary image fails to load (for
    /// example a DeArrow frame the thumbnail service has no image for).
    var fallbackURL: String?
    var contentMode: ContentMode = .fill
    @Environment(\.theme) private var theme
    private let loader = ImageLoader.shared
    @State private var image: NSImage?
    @State private var loadedURL: String?
    @State private var failedURL: String?
    @State private var failedEpoch: Int?

    init(url: String?, fallbackURL: String? = nil, contentMode: ContentMode = .fill) {
        self.url = url
        self.fallbackURL = fallbackURL
        self.contentMode = contentMode
    }

    /// The URL to display: the primary while it loads or after it succeeds,
    /// the fallback once the primary has failed permanently.
    private var activeURL: String? {
        if let url, !url.isEmpty {
            if failedURL == url, failedEpoch == loader.failureEpoch {
                if let fallbackURL, !fallbackURL.isEmpty, fallbackURL != url { return fallbackURL }
                return nil
            }
            return url
        }
        if let fallbackURL, !fallbackURL.isEmpty { return fallbackURL }
        return nil
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                theme.elevated
                if let target = activeURL, let shown = loader.image(for: target) ?? (loadedURL == target ? image : nil) {
                    Image(nsImage: shown)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .transition(.opacity.animation(.easeOut(duration: 0.18)))
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: max(12, min(geo.size.width, geo.size.height) * 0.22), weight: .light))
                        .foregroundStyle(theme.textTertiary.opacity(0.35))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        // Reloads when the URL, the active fallback or the failure epoch changes.
        .task(id: "\(activeURL ?? "")|\(loader.failureEpoch)") {
            guard let target = activeURL else { return }
            if loader.image(for: target) != nil { return }
            let result = await loader.loadAndWait(target)
            guard !Task.isCancelled, activeURL == target else { return }
            if let result {
                image = result
                loadedURL = target
            } else if let url, target == url, loader.hasFailed(target) {
                failedURL = url
                failedEpoch = loader.failureEpoch
            }
        }
    }
}

struct AvatarView: View {
    let url: String?
    var size: CGFloat = 32
    @Environment(\.theme) private var theme

    var body: some View {
        RemoteImage(url: url)
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(theme.hairline, lineWidth: 1))
            .background(theme.elevated, in: Circle())
    }
}

/// Fixed-size avatar without a `GeometryReader`. `Menu` labels on macOS
/// rasterize their label content, and a greedy `GeometryReader` inside one can
/// mis-size (for example drawing the account avatar at the image's full
/// resolution), so the account controls use this variant instead.
struct CompactAvatarView: View {
    let url: String?
    var size: CGFloat = 26
    var fallbackSymbol: String = "person.fill"
    @Environment(\.theme) private var theme
    private let loader = ImageLoader.shared
    @State private var image: NSImage?
    @State private var loadedURL: String?

    var body: some View {
        ZStack {
            Circle().fill(theme.elevated)
            if let url, let shown = loader.image(for: url) ?? (loadedURL == url ? image : nil) {
                Image(nsImage: shown)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(theme.hairline, lineWidth: 1))
        .task(id: url) {
            guard let url else { return }
            let result = await loader.loadAndWait(url)
            guard !Task.isCancelled else { return }
            if let result {
                image = result
                loadedURL = url
            }
        }
    }
}
