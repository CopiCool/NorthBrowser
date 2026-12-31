import SwiftUI
import AppKit

// MARK: - Hex color helper

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        let r, g, b: Double
        if s.count == 6 {
            r = Double((value & 0xFF0000) >> 16) / 255.0
            g = Double((value & 0x00FF00) >> 8) / 255.0
            b = Double(value & 0x0000FF) / 255.0
        } else {
            r = 0; g = 0; b = 0
        }
        self.init(.sRGB, red: r, green: g, blue: b, opacity: 1)
    }
}

// MARK: - Palette

/// Colors for the Mock Pro chrome and the Settings window. The dark palette
/// follows the supplied Mock Pro reference; the light palette is its quiet
/// daylight counterpart.
struct Palette {
    let isDark: Bool

    // Browser chrome
    let tabBarBackground: Color
    let tabBarBorder: Color
    let navBarBackground: Color
    let navBarBorder: Color
    let contentBackground: Color
    let activeTabBackground: Color
    let activeTabText: Color
    let inactiveTabBackground: Color
    let inactiveTabText: Color
    let privateTabBackground: Color
    let privateActiveTabBackground: Color
    let icon: Color
    let iconHover: Color
    let iconHoverBackground: Color
    let fieldBackground: Color
    let fieldText: Color
    let placeholder: Color
    let fieldFocusRing: Color
    let progress: Color

    // Menus / suggestions
    let dropdownBackground: Color
    let dropdownBorder: Color
    let dropdownHover: Color
    let dropdownSeparator: Color
    let dropdownShadow: Color
    let shortcutText: Color

    // Settings
    let sidebarBackground: Color
    let settingsBackground: Color
    let cardBackground: Color
    let cardBorder: Color
    let rowSeparator: Color
    let textPrimary: Color
    let textSecondary: Color
    let textTertiary: Color
    let accent: Color
    let accentSoft: Color
    let controlBackground: Color
    let controlBackgroundHover: Color
    let toggleTrackOff: Color
    let success: Color
    let danger: Color
    let warning: Color
    let dangerSoft: Color
    let warningSoft: Color

    var nsTabBarBackground: NSColor { NSColor(tabBarBackground) }
    var nsNavBarBackground: NSColor { NSColor(navBarBackground) }
    var nsSidebarBackground: NSColor { NSColor(sidebarBackground) }
    var nsContentBackground: NSColor { NSColor(contentBackground) }
    var nsSettingsBackground: NSColor { NSColor(settingsBackground) }

    // Vertical tabs sidebar — one extra quiet layer between the chrome and the
    // page so the sidebar reads as a deliberate surface instead of a flat strip.
    var verticalSidebarBackground: Color {
        isDark ? Color(hex: "17181C") : Color(hex: "ECEFF3")
    }
    var nsVerticalSidebarBackground: NSColor { NSColor(verticalSidebarBackground) }
    var verticalActiveRowBackground: Color {
        isDark ? Color(hex: "2C2F36") : Color(hex: "FFFFFF")
    }
    var verticalActiveRowBorder: Color {
        isDark ? Color.white.opacity(0.08) : Color(hex: "D5DAE3")
    }
    var verticalNewTabBackground: Color {
        isDark ? Color(hex: "24262C") : Color(hex: "FFFFFF")
    }
    var verticalNewTabHover: Color {
        isDark ? Color(hex: "2D3038") : Color(hex: "F8F9FB")
    }
}

extension Palette {
    static let dark = Palette(
        isDark: true,
        // Layered "light shades of black": the tab strip is darkest, the
        // navigation bar is one step lighter, the address field one step
        // lighter again and the active tab clearly stands out from inactive
        // tabs so the current tab and URL bar are always easy to find.
        tabBarBackground: Color(hex: "1B1C20"),
        tabBarBorder: Color(hex: "303238"),
        navBarBackground: Color(hex: "1B1C20"),
        navBarBorder: Color(hex: "303238"),
        contentBackground: Color(hex: "131417"),
        activeTabBackground: Color(hex: "35383F"),
        activeTabText: Color(hex: "FFFFFF"),
        inactiveTabBackground: Color(hex: "222429"),
        inactiveTabText: Color(hex: "C9CDD4"),
        privateTabBackground: Color(hex: "282331"),
        privateActiveTabBackground: Color(hex: "3C334B"),
        icon: Color(hex: "A3A9B3"),
        iconHover: Color(hex: "FFFFFF"),
        iconHoverBackground: Color.white.opacity(0.10),
        fieldBackground: Color(hex: "31343B"),
        fieldText: Color(hex: "F3F4F6"),
        placeholder: Color(hex: "A7ACB5"),
        fieldFocusRing: Color(hex: "93A7C8").opacity(0.65),
        progress: Color(hex: "60A5FA"),
        dropdownBackground: Color(hex: "2A2C32"),
        dropdownBorder: Color(hex: "3F424A"),
        dropdownHover: Color(hex: "363940"),
        dropdownSeparator: Color(hex: "3F424A"),
        dropdownShadow: Color.black.opacity(0.48),
        shortcutText: Color(hex: "9AA0AA"),
        sidebarBackground: Color(hex: "1B1C20"),
        settingsBackground: Color(hex: "151619"),
        cardBackground: Color(hex: "202227"),
        cardBorder: Color(hex: "32353C"),
        rowSeparator: Color(hex: "2D3036"),
        textPrimary: Color(hex: "F3F4F6"),
        textSecondary: Color(hex: "B9BBBE"),
        textTertiary: Color(hex: "858C96"),
        accent: Color(hex: "60A5FA"),
        accentSoft: Color(hex: "60A5FA").opacity(0.18),
        controlBackground: Color(hex: "2A2D33"),
        controlBackgroundHover: Color(hex: "34373E"),
        toggleTrackOff: Color(hex: "43464E"),
        success: Color(hex: "34D399"),
        danger: Color(hex: "F87171"),
        warning: Color(hex: "FBBF24"),
        dangerSoft: Color(hex: "F87171").opacity(0.13),
        warningSoft: Color(hex: "FBBF24").opacity(0.13)
    )

    static let light = Palette(
        isDark: false,
        tabBarBackground: Color(hex: "E3E6EC"),
        tabBarBorder: Color(hex: "CBD0D9"),
        navBarBackground: Color(hex: "E3E6EC"),
        navBarBorder: Color(hex: "CBD0D9"),
        contentBackground: Color(hex: "F3F4F6"),
        activeTabBackground: Color(hex: "FFFFFF"),
        activeTabText: Color(hex: "111827"),
        inactiveTabBackground: Color(hex: "D2D7E0"),
        inactiveTabText: Color(hex: "374151"),
        privateTabBackground: Color(hex: "C8CED9"),
        privateActiveTabBackground: Color(hex: "E9E5F2"),
        icon: Color(hex: "6B7280"),
        iconHover: Color(hex: "111827"),
        iconHoverBackground: Color.black.opacity(0.05),
        fieldBackground: Color(hex: "FFFFFF"),
        fieldText: Color(hex: "1F2937"),
        placeholder: Color(hex: "7B8491"),
        fieldFocusRing: Color(hex: "3B82F6").opacity(0.45),
        progress: Color(hex: "2563EB"),
        dropdownBackground: Color(hex: "FFFFFF"),
        dropdownBorder: Color(hex: "D3D7DE"),
        dropdownHover: Color(hex: "F3F4F6"),
        dropdownSeparator: Color(hex: "E5E7EB"),
        dropdownShadow: Color.black.opacity(0.16),
        shortcutText: Color(hex: "9CA3AF"),
        sidebarBackground: Color(hex: "F3F4F6"),
        settingsBackground: Color(hex: "FFFFFF"),
        cardBackground: Color(hex: "F9FAFB"),
        cardBorder: Color(hex: "E5E7EB"),
        rowSeparator: Color(hex: "ECEEF2"),
        textPrimary: Color(hex: "111827"),
        textSecondary: Color(hex: "6B7280"),
        textTertiary: Color(hex: "9CA3AF"),
        accent: Color(hex: "2563EB"),
        accentSoft: Color(hex: "2563EB").opacity(0.09),
        controlBackground: Color(hex: "FFFFFF"),
        controlBackgroundHover: Color(hex: "F3F4F6"),
        toggleTrackOff: Color(hex: "D1D5DB"),
        success: Color(hex: "059669"),
        danger: Color(hex: "DC2626"),
        warning: Color(hex: "B45309"),
        dangerSoft: Color(hex: "DC2626").opacity(0.08),
        warningSoft: Color(hex: "D97706").opacity(0.10)
    )
}

// MARK: - Mock Pro metrics

enum Metrics {
    static let tabBarHeight: CGFloat = 37
    /// Same height and colour as the tab strip so both chrome rows read as
    /// one consistent surface.
    static let navBarHeight: CGFloat = 37
    static let tabHeight: CGFloat = 28
    static let tabTop: CGFloat = 4
    static let tabMinWidth: CGFloat = 80
    static let tabMaxWidth: CGFloat = 200
    static let tabBarLeading: CGFloat = 72
    static let navHorizontalPadding: CGFloat = 12
    static let navButtonSize: CGFloat = 24
    static let fieldHeight: CGFloat = 28
    static let fieldCornerRadius: CGFloat = 6
    static let fieldHorizontalPadding: CGFloat = 12
    static let fieldLeadingGap: CGFloat = 2
    static let profileSize: CGFloat = 24
    static let menuButtonWidth: CGFloat = 22
    static let dropdownGap: CGFloat = 6
    static let dropdownCornerRadius: CGFloat = 8
    static let menuWidth: CGFloat = 244
    static let menuTop: CGFloat = 78
    static let menuRight: CGFloat = 10

    // Layout variants
    static let compactBarHeight: CGFloat = 37
    static let compactTabHeight: CGFloat = 26
    static let compactTabMinWidth: CGFloat = 62
    static let compactTabMaxWidth: CGFloat = 150
    static let compactMenuTop: CGFloat = 46
    static let verticalMenuTop: CGFloat = 54
    static let sidebarExpandedWidth: CGFloat = 236
    static let sidebarCollapsedWidth: CGFloat = 68
    static let sidebarRowHeight: CGFloat = 34
    static let faviconSize: CGFloat = 16

    static let trafficLightDiameter: CGFloat = 12
    static let trafficLightTop: CGFloat = 12
    static let trafficLightXs: [CGFloat] = [12, 32, 52]

    static var contentTop: CGFloat { tabBarHeight + navBarHeight }

    /// Equal-width tabs: every tab gets the same share of the strip, clamped
    /// between the min and max width. Long titles are truncated instead of
    /// widening their tab.
    static func uniformTabWidth(availableWidth: CGFloat,
                                count: Int,
                                min minWidth: CGFloat,
                                max maxWidth: CGFloat,
                                spacing: CGFloat = 4,
                                trailingPadding: CGFloat = 0) -> CGFloat {
        let n = max(1, count)
        let gaps = spacing * CGFloat(n - 1) + trailingPadding
        let share = (availableWidth - gaps) / CGFloat(n)
        return min(maxWidth, max(minWidth, floor(share)))
    }
}

enum Motion {
    static let theme = Animation.easeInOut(duration: 0.22)
    static let quick = Animation.easeOut(duration: 0.14)
    static let tab = Animation.spring(response: 0.28, dampingFraction: 0.86)
    /// Chrome-free browser full-screen transition. A short ease keeps the
    /// webpage resize predictable with no bounce or overshoot.
    static let fullscreen = Animation.easeInOut(duration: 0.24)
    /// Chrome-style tab insertion/removal: smooth ease-out, no spring bounce.
    static let tabInsert = Animation.timingCurve(0.2, 0.82, 0.2, 1, duration: 0.26)
    /// Sidebar expand/collapse and vertical tab selection — snappy and quick.
    static let sidebar = Animation.timingCurve(0.2, 0.9, 0.2, 1, duration: 0.15)
    /// Floating full-screen URL bar.
    static let floatingBar = Animation.spring(response: 0.26, dampingFraction: 0.88)
    static let toast = Animation.easeOut(duration: 0.2)
    static let menu = Animation.spring(response: 0.22, dampingFraction: 0.9)
}

// MARK: - Shared profile avatar palette

extension LinearGradient {
    static let profileAvatar = LinearGradient(
        colors: [Color(hex: "4F8EF7"), Color(hex: "7C5CFC")],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}
