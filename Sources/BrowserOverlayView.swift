import SwiftUI

// MARK: - BrowserOverlayView

/// Themed, in-page overlay for invalid addresses, blocked sites, TLS and
/// network failures, and crashed WebKit processes. Overlays sit above the
/// content area so navigation history and the active tab stay intact.
struct BrowserOverlayView: View {
    let overlay: BrowserOverlay
    @ObservedObject var tab: BrowserTab
    let palette: Palette

    private struct Info {
        let symbol: String
        let title: String
        let message: String
        let detail: String?
        let tint: Color
        let primaryTitle: String
        let primaryAction: () -> Void
        let secondaryTitle: String?
        let secondaryAction: (() -> Void)?
    }

    private func info() -> Info {
        let prior = tab.overlayHasPriorPage
        let fallbackTitle = prior ? "Back to page" : "Go to blank page"
        let fallback: () -> Void = { prior ? tab.backToSafety() : tab.returnToBlank() }

        switch overlay {
        case .invalidAddress(let text):
            return Info(
                symbol: "exclamationmark.triangle.fill",
                title: "This address can’t be opened",
                message: "“\(text)” isn’t a valid web address. Check it for typos, or edit it in the address bar above.",
                detail: nil,
                tint: palette.warning,
                primaryTitle: "Edit address",
                primaryAction: { tab.focusAddressBar() },
                secondaryTitle: fallbackTitle,
                secondaryAction: fallback
            )

        case .unsupportedScheme(let scheme, _):
            let isDownload = scheme == "download"
            return Info(
                symbol: isDownload ? "arrow.down.circle.fill" : "link.badge.plus",
                title: isDownload ? "Downloads aren’t supported" : "Unsupported address",
                message: isDownload
                    ? "This link points to a file download. North only opens web pages."
                    : "This link uses “\(scheme)”, which North can’t open. Web addresses start with http:// or https://.",
                detail: nil,
                tint: palette.warning,
                primaryTitle: "Edit address",
                primaryAction: { tab.focusAddressBar() },
                secondaryTitle: fallbackTitle,
                secondaryAction: fallback
            )

        case .blockedMalicious(let host, let url):
            return Info(
                symbol: "xmark.shield.fill",
                title: "Site blocked for your safety",
                message: "\(host) is on the malicious and phishing filter, so North stopped it before the page could load.",
                detail: url,
                tint: palette.danger,
                primaryTitle: prior ? "Back to safety" : "Go to blank page",
                primaryAction: { tab.backToSafety() },
                secondaryTitle: prior ? "Go to blank page" : nil,
                secondaryAction: prior ? { tab.returnToBlank() } : nil
            )

        case .tlsFailure(_, let host, let detail):
            let detailText = host.isEmpty ? detail : "\(host)\n\(detail)"
            return Info(
                symbol: "lock.slash.fill",
                title: "Secure connection failed",
                message: "A private, trusted connection to this site couldn’t be established. North never bypasses certificate errors.",
                detail: detailText,
                tint: palette.danger,
                primaryTitle: "Try again",
                primaryAction: { tab.retryFailedNavigation() },
                secondaryTitle: fallbackTitle,
                secondaryAction: fallback
            )

        case .loadFailure(_, let title, let message, let detail):
            return Info(
                symbol: "exclamationmark.triangle.fill",
                title: title,
                message: message,
                detail: detail.isEmpty ? nil : detail,
                tint: palette.warning,
                primaryTitle: "Try again",
                primaryAction: { tab.retryFailedNavigation() },
                secondaryTitle: fallbackTitle,
                secondaryAction: fallback
            )

        case .crashed:
            return Info(
                symbol: "exclamationmark.octagon.fill",
                title: "This page crashed",
                message: "The WebKit content process stopped unexpectedly, even after an automatic reload. Your other tabs are unaffected.",
                detail: nil,
                tint: palette.danger,
                primaryTitle: "Reload page",
                primaryAction: { tab.retryFailedNavigation() },
                secondaryTitle: "Go to blank page",
                secondaryAction: { tab.returnToBlank() }
            )
        }
    }

    var body: some View {
        let info = info()
        ZStack {
            palette.contentBackground

            VStack(spacing: 0) {
                ZStack {
                    Circle()
                        .fill(info.tint.opacity(palette.isDark ? 0.16 : 0.11))
                    Image(systemName: info.symbol)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(info.tint)
                }
                .frame(width: 58, height: 58)
                .padding(.bottom, 18)

                Text(info.title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .multilineTextAlignment(.center)

                Text(info.message)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .frame(maxWidth: 390)

                if let detail = info.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(palette.textTertiary)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .frame(maxWidth: 400)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.controlBackground)
                        )
                        .padding(.top, 14)
                }

                HStack(spacing: 10) {
                    OverlayButton(
                        title: info.primaryTitle,
                        style: .primary,
                        palette: palette,
                        action: info.primaryAction
                    )
                    if let secondaryTitle = info.secondaryTitle, let secondaryAction = info.secondaryAction {
                        OverlayButton(
                            title: secondaryTitle,
                            style: .secondary,
                            palette: palette,
                            action: secondaryAction
                        )
                    }
                }
                .padding(.top, 22)
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 34)
            .frame(maxWidth: 500)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(palette.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(palette.isDark ? 0.28 : 0.10), radius: 26, x: 0, y: 12)
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Overlay button

private struct OverlayButton: View {
    enum Style { case primary, secondary }

    let title: String
    let style: Style
    let palette: Palette
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(foreground)
                .padding(.horizontal, 18)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(background)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(style == .secondary ? palette.cardBorder : Color.clear, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }

    private var foreground: Color {
        switch style {
        case .primary: return palette.isDark ? Color(hex: "0B1220") : Color.white
        case .secondary: return palette.textPrimary
        }
    }

    private var background: Color {
        switch style {
        case .primary:
            return hovering ? palette.accent.opacity(0.88) : palette.accent
        case .secondary:
            return hovering ? palette.controlBackgroundHover : palette.controlBackground
        }
    }
}
