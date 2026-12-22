import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

struct AccentOption: Identifiable, Hashable {
    var name: String
    var hex: UInt32
    var id: UInt32 { hex }

    static let all: [AccentOption] = [
        .init(name: "Stream Red", hex: 0xFF1744),
        .init(name: "Pink", hex: 0xFF3B8D),
        .init(name: "Purple", hex: 0xA855F7),
        .init(name: "Blue", hex: 0x3B82F6),
        .init(name: "Teal", hex: 0x14B8A6),
        .init(name: "Green", hex: 0x22C55E),
        .init(name: "Amber", hex: 0xF59E0B),
    ]
}

/// Resolved palette for the current appearance and accent color.
struct Theme {
    var colorScheme: ColorScheme
    var accent: Color
    var accentHex: UInt32

    var isDark: Bool { colorScheme == .dark }

    // Dark palette is AMOLED-friendly: surfaces sit on true black so OLED
    // pixels switch off, with hairline borders keeping cards legible.
    var background: Color { isDark ? .black : Color(hex: 0xFFFFFF) }
    var sidebar: Color { isDark ? .black : Color(hex: 0xFFFFFF) }
    var topBar: Color { isDark ? .black : Color(hex: 0xFFFFFF) }
    var card: Color { isDark ? .black : Color(hex: 0xFFFFFF) }
    var elevated: Color { isDark ? Color(hex: 0x1C1C21) : Color(hex: 0xEFEFF2) }
    var field: Color { isDark ? .black : Color(hex: 0xFFFFFF) }
    var selected: Color { isDark ? Color(hex: 0x1C1C21) : Color(hex: 0xECECF0) }
    var border: Color { isDark ? Color(hex: 0x26262B) : Color(hex: 0xE2E2E7) }
    var hairline: Color { isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.07) }
    var textPrimary: Color { isDark ? Color(hex: 0xF5F5F7) : Color(hex: 0x18181B) }
    var textSecondary: Color { isDark ? Color(hex: 0xA1A1AA) : Color(hex: 0x52525B) }
    var textTertiary: Color { isDark ? Color(hex: 0x71717A) : Color(hex: 0x71717A) }
    var chip: Color { isDark ? Color(hex: 0x151519) : Color(hex: 0xECECF0) }
    var chipSelected: Color { isDark ? Color(hex: 0xF5F5F7) : Color(hex: 0x18181B) }
    var chipSelectedText: Color { isDark ? .black : Color.white }
    var hover: Color { isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.045) }
    var danger: Color { Color(hex: 0xFF453A) }
    var success: Color { Color(hex: 0x30D158) }
    var warning: Color { Color(hex: 0xFFD60A) }
    var shadow: Color { Color.black.opacity(isDark ? 0.45 : 0.12) }
    var logoGradient: LinearGradient {
        LinearGradient(colors: [Color(hex: 0xFF5A7A), accent, Color(hex: 0x9B3DFF)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

private struct ThemeKey: EnvironmentKey {
    static let defaultValue = Theme(colorScheme: .dark, accent: Color(hex: 0xFF1744), accentHex: 0xFF1744)
}

extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
}

extension View {
    /// Standard rounded card surface used across the app.
    func cardSurface(_ theme: Theme, radius: CGFloat = 14) -> some View {
        self
            .background(theme.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(theme.hairline, lineWidth: 1))
    }
}

/// A plain button style with a subtle hover highlight and no default chrome.
struct HoverButtonStyle: ButtonStyle {
    var theme: Theme
    var radius: CGFloat = 10
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 8

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, theme: theme, radius: radius,
                  horizontalPadding: horizontalPadding, verticalPadding: verticalPadding)
    }

    private struct HoverBody: View {
        let configuration: Configuration
        let theme: Theme
        let radius: CGFloat
        let horizontalPadding: CGFloat
        let verticalPadding: CGFloat
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(configuration.isPressed ? theme.hover.opacity(1.6) : (hovering ? theme.hover : Color.clear))
                )
                .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .onHover { hovering = $0 }
        }
    }
}

/// A filled accent button used for primary calls to action.
struct AccentButtonStyle: ButtonStyle {
    var theme: Theme
    var radius: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(theme.accent.opacity(configuration.isPressed ? 0.8 : 1))
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}
