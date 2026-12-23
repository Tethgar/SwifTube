import AppKit
import Foundation
import SafariServices
import os

/// Native handler for the Safari Web Extension. The background script sends
/// YouTube URLs here; they are converted to the app's `swiftube://open` link
/// and handed to Launch Services, which brings SwifTube to the front.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    private let logger = Logger(subsystem: "com.tethgar.swiftube.extension", category: "native")

    func beginRequest(with context: NSExtensionContext) {
        let request = context.inputItems.first as? NSExtensionItem
        let message = request?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        let rawURL = message?["url"] as? String

        var opened = false
        if let rawURL,
           let target = URL(string: rawURL),
           Self.isYouTubeURL(target),
           let deepLink = Self.swiftubeDeepLink(for: target) {
            opened = NSWorkspace.shared.open(deepLink)
            logger.info("Opening YouTube link in SwifTube: \(deepLink.absoluteString, privacy: .public)")
        }

        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: ["ok": opened]]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }

    /// Only YouTube destinations are forwarded to the containing app.
    static func isYouTubeURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased() else { return false }
        return host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
    }

    static func swiftubeDeepLink(for target: URL) -> URL? {
        var components = URLComponents()
        components.scheme = "swiftube"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "url", value: target.absoluteString)]
        return components.url
    }
}
