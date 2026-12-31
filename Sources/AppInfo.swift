import AppKit
import Foundation

// MARK: - App information

/// Single source of truth for the user-facing identity shown in Settings and
/// the standard About panel. Keep `version` in sync with build.sh.
enum AppInfo {
    static let name = "North"
    static let version = "v1.1"
    static let build = "1.1"
    static let studio = "NorLands Studios"
    static let engineCredit = "Powered by Mock"
    static let copyright = "© 2026 NorLands Studios"
    static let license = "Free to use · Open source"

    @MainActor
    static func presentAboutPanel() {
        let credits = NSMutableAttributedString(
            string: "Built by \(studio)\n\(engineCredit)\n\n\(license)\n\(copyright)",
            attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor.secondaryLabelColor
            ]
        )
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineSpacing = 2
        credits.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: credits.length))
        credits.addAttributes([
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ], range: (credits.string as NSString).range(of: "Built by \(studio)"))

        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: name,
            .applicationVersion: version,
            .version: build,
            .credits: credits
        ])
    }
}
