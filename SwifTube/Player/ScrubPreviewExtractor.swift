import CoreGraphics
import Foundation
import ImageIO

/// Produces scrub-bar preview stills from YouTube's storyboard sprite sheets:
/// static JPEG grids fetched on demand and cropped into tiles, with no second
/// player, HLS session, decoder, or network stream competing with playback.
///
/// Cropped frames are cached in a 24-frame LRU keyed by storyboard frame
/// index and decoded sheets in an 8-sheet LRU, so revisiting a position or
/// hovering the same item again answers from memory.
@MainActor
final class ScrubPreviewExtractor {
    private struct SheetKey: Hashable {
        let level: Int
        let sheet: Int
    }

    private let level: StoryboardLevel
    private var sheets: [SheetKey: CGImage] = [:]
    private var sheetOrder: [SheetKey] = []
    private let sheetLimit = 8
    private var frames: [Int: CGImage] = [:]
    private var frameOrder: [Int] = []
    private let frameLimit = 24
    private var isShutDown = false

    init(level: StoryboardLevel) {
        self.level = level
    }

    func image(at seconds: Double, maxWidth: Int = 320) async -> CGImage? {
        guard !isShutDown else { return nil }
        let frameIndex = level.frameIndex(at: seconds)
        if let cached = frames[frameIndex] {
            touchFrame(frameIndex)
            return cached
        }

        let sheetIndex = level.sheetIndex(forFrame: frameIndex)
        guard let url = level.sheetURL(sheetIndex: sheetIndex) else { return nil }
        let key = SheetKey(level: level.level, sheet: sheetIndex)
        guard let sheet = await sheetImage(for: key, url: url) else { return nil }
        guard !isShutDown, !Task.isCancelled else { return nil }

        let tileIndex = level.tileIndex(forFrame: frameIndex)
        let column = tileIndex % level.columns
        let row = tileIndex / level.columns
        let rect = CGRect(x: column * level.tileWidth, y: row * level.tileHeight,
                          width: level.tileWidth, height: level.tileHeight)
        let bounds = CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height)
        let cropRect = rect.intersection(bounds)
        guard !cropRect.isNull, cropRect.width > 0, cropRect.height > 0,
              let cropped = sheet.cropping(to: cropRect) else { return nil }
        let output = Self.downscaledIfNeeded(cropped, maxWidth: maxWidth)
        frames[frameIndex] = output
        touchFrame(frameIndex)
        return output
    }

    /// Storyboard tiles are static images with no decoder or playback pipeline
    /// to release. Cached sheets and frames stay for the next hover.
    func release() {}

    func shutdown() {
        isShutDown = true
        sheets.removeAll()
        sheetOrder.removeAll()
        frames.removeAll()
        frameOrder.removeAll()
    }

    private func sheetImage(for key: SheetKey, url: URL) async -> CGImage? {
        if let cached = sheets[key] {
            touchSheet(key)
            return cached
        }
        guard let fetched = await Self.fetchSheet(url: url) else { return nil }
        guard !isShutDown else { return nil }
        sheets[key] = fetched
        touchSheet(key)
        return fetched
    }

    private nonisolated static func fetchSheet(url: URL) async -> CGImage? {
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 20)
        request.setValue(InnerTubeClient.browserUA, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled, !data.isEmpty,
                  let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode) else { return nil }
            return decodeSheet(data)
        } catch {
            return nil
        }
    }

    private nonisolated static func decodeSheet(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    private nonisolated static func downscaledIfNeeded(_ image: CGImage, maxWidth: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard maxWidth > 0, longest > maxWidth else { return image }
        let scale = CGFloat(maxWidth) / CGFloat(longest)
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return image
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private func touchFrame(_ frameIndex: Int) {
        if let index = frameOrder.firstIndex(of: frameIndex) {
            frameOrder.remove(at: index)
        }
        frameOrder.insert(frameIndex, at: 0)
        while frames.count > frameLimit, let evicted = frameOrder.popLast() {
            frames[evicted] = nil
        }
    }

    private func touchSheet(_ key: SheetKey) {
        if let index = sheetOrder.firstIndex(of: key) {
            sheetOrder.remove(at: index)
        }
        sheetOrder.insert(key, at: 0)
        while sheets.count > sheetLimit, let evicted = sheetOrder.popLast() {
            sheets[evicted] = nil
        }
    }
}
