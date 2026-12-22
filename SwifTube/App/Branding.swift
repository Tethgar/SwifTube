import AppKit
import SwiftUI

/// Programmatic artwork that approximates YouTube's official play-button mark.
///
/// SwifTube draws this itself instead of bundling Google's assets, so the
/// optional "YouTube" branding stays self-contained and works offline. It is a
/// look-alike for personal use only — SwifTube is not affiliated with YouTube
/// or Google.
enum YouTubeBrandArt {
    /// YouTube's brand red (#FF0000).
    static let brandRed = NSColor(srgbRed: 1.0, green: 0.0, blue: 0.0, alpha: 1.0)

    /// The classic mark: a red squircle with a white play triangle. Used for
    /// the sidebar and About-page logo.
    static func playButton(size: CGFloat) -> NSImage {
        let s = size
        return NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
            clipToSquircle(s)
            brandRed.setFill()
            NSRect(x: 0, y: 0, width: s, height: s).fill()
            drawWhiteTriangle(in: NSRect(x: 0, y: 0, width: s, height: s),
                              width: s * 0.40, height: s * 0.46,
                              centerX: s * 0.52, cornerRadius: s * 0.05)
            return true
        }
    }

    /// The official dock-icon look: a standard macOS icon tile with an
    /// off-white background, the pink-red YouTube play button with its soft
    /// shadow and vertical gradient, and a white triangle. Used for the
    /// optional dock icon.
    static func appIcon(size: CGFloat) -> NSImage {
        let s = size
        let scale = s / 1024.0
        return NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }

            // Icon template coordinates are top-down on a 1024-point canvas.
            func topRect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
                CGRect(x: x * scale, y: (1024 - y - height) * scale,
                       width: width * scale, height: height * scale)
            }

            let background = NSColor(srgbRed: 248 / 255, green: 248 / 255, blue: 249 / 255, alpha: 1)
            let backgroundRect = topRect(100, 100, 824, 824)
            let backgroundPath = continuousRoundedPath(in: backgroundRect, radius: 211 * scale)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 28 * scale,
                              color: NSColor.black.withAlphaComponent(0.27).cgColor)
            background.setFill()
            backgroundPath.fill()
            context.restoreGState()

            let redRect = topRect(244, 327, 536, 369)
            let redPath = continuousRoundedPath(in: redRect, radius: 101 * scale)
            let topColor = NSColor(srgbRed: 246 / 255, green: 4 / 255, blue: 50 / 255, alpha: 1)
            let bottomColor = NSColor(srgbRed: 250 / 255, green: 29 / 255, blue: 73 / 255, alpha: 1)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -26 * scale), blur: 42 * scale,
                              color: NSColor(srgbRed: 0.85, green: 0.46, blue: 0.51, alpha: 0.36).cgColor)
            topColor.setFill()
            redPath.fill()
            context.restoreGState()

            context.saveGState()
            redPath.addClip()
            NSGradient(starting: topColor, ending: bottomColor)?.draw(
                from: CGPoint(x: 0, y: redRect.maxY),
                to: CGPoint(x: 0, y: redRect.minY),
                options: []
            )
            context.restoreGState()

            drawRoundedTriangle(
                in: NSRect(x: 0, y: 0, width: s, height: s),
                width: 132 * scale,
                height: 158 * scale,
                centerX: 528 * scale,
                cornerRadius: 1.5 * scale,
                color: background
            )
            return true
        }
    }

    /// Clips drawing to the rounded-square shape macOS uses for app icons.
    private static func clipToSquircle(_ s: CGFloat) {
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: s, height: s),
                     xRadius: s * 0.2237, yRadius: s * 0.2237).addClip()
    }

    /// Triangle with continuous rounded corners, as used by the macOS squircle
    /// icon grid and the app's play marks.
    private static func continuousRoundedPath(in rect: CGRect, radius: CGFloat) -> NSBezierPath {
        let path = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        return NSBezierPath(cgPath: path.cgPath)
    }

    /// Draws a white play triangle with softly rounded corners (the fill +
    /// round-join stroke trick), like the official logo.
    private static func drawWhiteTriangle(in canvas: NSRect, width: CGFloat, height: CGFloat, centerX: CGFloat, cornerRadius: CGFloat) {
        drawRoundedTriangle(in: canvas, width: width, height: height, centerX: centerX,
                            cornerRadius: cornerRadius, color: .white)
    }

    private static func drawRoundedTriangle(in canvas: NSRect, width: CGFloat, height: CGFloat,
                                            centerX: CGFloat, cornerRadius: CGFloat, color: NSColor) {
        let centerY = canvas.midY
        let triangle = NSBezierPath()
        triangle.move(to: NSPoint(x: centerX - width / 2, y: centerY - height / 2))
        triangle.line(to: NSPoint(x: centerX - width / 2, y: centerY + height / 2))
        triangle.line(to: NSPoint(x: centerX + width / 2, y: centerY))
        triangle.close()
        triangle.lineJoinStyle = .round
        triangle.lineWidth = cornerRadius * 2
        color.setFill()
        triangle.fill()
        color.setStroke()
        triangle.stroke()
    }
}

/// Applies the user's branding and dock-icon choices at runtime.
@MainActor
enum Branding {
    /// The bundle's own icon, captured before the first override so the
    /// default choice can always be restored.
    @ObservationIgnored private static var bundleIcon: NSImage?

    static func apply(_ data: AppSettingsData) {
        applyDockIcon(data.appIcon)
    }

    /// Window/menu display name for the current branding choice.
    static func displayName(for data: AppSettingsData) -> String {
        data.brandingMode == .youtube ? "YouTube" : "SwifTube"
    }

    private static func applyDockIcon(_ choice: AppIconChoice) {
        guard let app = NSApp else { return }
        if bundleIcon == nil {
            bundleIcon = app.applicationIconImage ?? NSImage(named: NSImage.applicationIconName)
        }
        switch choice {
        case .swiftube:
            if let bundleIcon { app.applicationIconImage = bundleIcon }
        case .youtube:
            app.applicationIconImage = YouTubeBrandArt.appIcon(size: 1024)
        }
    }
}
