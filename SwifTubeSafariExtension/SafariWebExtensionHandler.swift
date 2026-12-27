import AppKit
import Foundation
import SafariServices
import os

/// Native handler for the Safari Web Extension. The background script sends
/// YouTube URLs here; they are converted to the app's `swiftube://open` link
/// and opened in the SwifTube app that contains this extension. Targeting the
/// containing app directly avoids Launch Services selecting an older copy of
/// SwifTube that also claims the `swiftube://` scheme.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    private let logger = Logger(subsystem: "com.tethgar.swiftube.extension", category: "native")

    func beginRequest(with context: NSExtensionContext) {
        let request = context.inputItems.first as? NSExtensionItem
        let message = request?.userInfo?[SFExtensionMessageKey] as? [String: Any]
        let rawURL = message?["url"] as? String

        guard let rawURL,
              let target = URL(string: rawURL),
              Self.isYouTubeURL(target),
              let deepLink = Self.swiftubeDeepLink(for: target),
              let hostApp = Self.hostApplicationURL() else {
            Self.complete(context, opened: false)
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        // If another copy of SwifTube (for example an older build) is already
        // running, target that running copy directly so Launch Services delivers
        // the link to it. The single-instance guard never terminates other
        // copies (Apple Events automation is unavailable in sandboxed builds),
        // so forcing a new instance here would defer and exit before receiving
        // the URL. If Launch Services does launch this copy instead, its
        // deferred launch forwards the URL via distributed notification.
        let hostBundleID = Bundle(url: hostApp)?.bundleIdentifier ?? "com.tethgar.swiftube"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: hostBundleID)
            .filter { !$0.isTerminated }
        let differentRunningCopy = running.first { Self.isDifferentApp($0, from: hostApp) }
        let targetApp = differentRunningCopy?.bundleURL ?? hostApp

        logger.info("Opening YouTube link in SwifTube: \(deepLink.absoluteString, privacy: .private)")
        let logger = self.logger
        let contextBox = ExtensionContextBox(context: context)
        let completion: (NSRunningApplication?, Error?) -> Void = { _, error in
            if let error {
                logger.error("Failed to open SwifTube: \(error.localizedDescription, privacy: .public)")
            }
            let opened = error == nil
            DispatchQueue.main.async {
                Self.complete(contextBox.context, opened: opened)
            }
        }
        NSWorkspace.shared.open([deepLink], withApplicationAt: targetApp, configuration: configuration, completionHandler: completion)
    }

    nonisolated private static func complete(_ context: NSExtensionContext, opened: Bool) {
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: ["ok": opened]]
        context.completeRequest(returningItems: [response], completionHandler: nil)
    }

    /// Walks up from the embedded `.appex` to the enclosing `.app` bundle.
    static func hostApplicationURL(extensionBundleURL: URL = Bundle.main.bundleURL) -> URL? {
        var url = extensionBundleURL.resolvingSymlinksInPath().standardizedFileURL
        for _ in 0..<4 {
            if url.pathExtension.lowercased() == "app" { return url }
            url.deleteLastPathComponent()
        }
        return nil
    }

    private static func isDifferentApp(_ running: NSRunningApplication, from appURL: URL) -> Bool {
        guard let runningURL = running.bundleURL?.resolvingSymlinksInPath().standardizedFileURL else {
            return false
        }
        return runningURL.path != appURL.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Only YouTube destinations are forwarded to the containing app.
    static func isYouTubeURL(_ url: URL) -> Bool {
        guard url.absoluteString.count <= 4096,
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.user == nil, url.password == nil,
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

/// Box for the extension context, used once on the main thread after the
/// workspace-open completion fires.
fileprivate struct ExtensionContextBox: @unchecked Sendable {
    let context: NSExtensionContext
}
