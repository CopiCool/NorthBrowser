import SwiftUI
import AppKit

// MARK: - Main menu overlay

struct MainMenuOverlay: View {
    @ObservedObject var controller: BrowserController
    let palette: Palette
    let containerSize: CGSize
    var topOffset: CGFloat = Metrics.menuTop

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.001)
                .frame(width: containerSize.width, height: containerSize.height)
                .contentShape(Rectangle())
                .onTapGesture { controller.closeMenu() }

            MainMenuView(controller: controller, palette: palette)
                .frame(width: Metrics.menuWidth)
                .offset(
                    x: containerSize.width - Metrics.menuWidth - Metrics.menuRight,
                    y: topOffset
                )
                .transition(.opacity.combined(with: .offset(y: -5)))
        }
        .frame(width: containerSize.width, height: containerSize.height, alignment: .topLeading)
    }
}

// MARK: - Menu panel

struct MainMenuView: View {
    @ObservedObject var controller: BrowserController
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var blocker = ContentBlocker.shared
    let palette: Palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            MenuActionRow(
                symbol: "plus",
                title: "New Tab",
                shortcut: "⌘T",
                palette: palette,
                action: {
                    controller.closeMenu()
                    controller.newTabFromShortcut()
                }
            )

            MenuActionRow(
                symbol: "eye.slash",
                title: "New Private Tab",
                shortcut: "⇧⌘N",
                palette: palette,
                action: {
                    controller.closeMenu()
                    controller.openNewPrivateTab()
                }
            )

            MenuActionRow(
                symbol: "memorychip",
                title: "Optimize Memory",
                shortcut: nil,
                palette: palette,
                action: {
                    controller.closeMenu()
                    Task { await controller.optimizeMemory() }
                }
            )

            menuDivider

            HStack(spacing: 10) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(settings.adBlockingEnabled ? palette.accent : palette.textSecondary)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ad blocking")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(palette.textPrimary)
                    Text(adBlockingStatus)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(palette.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                ProToggle(
                    isOn: settings.adBlockingEnabled,
                    palette: palette,
                    isEnabled: true,
                    onChange: { settings.adBlockingEnabled = $0 }
                )
            }
            .padding(.horizontal, 14)
            .frame(height: 42)

            menuDivider

            MenuActionRow(
                symbol: "gearshape",
                title: "Settings…",
                shortcut: "⌘,",
                palette: palette,
                action: {
                    controller.closeMenu()
                    SettingsWindowController.shared.open(section: .appearance)
                }
            )

            MenuActionRow(
                symbol: "hand.raised",
                title: "Privacy & data…",
                shortcut: nil,
                palette: palette,
                action: {
                    controller.closeMenu()
                    SettingsWindowController.shared.open(section: .privacy)
                }
            )

            menuDivider

            MenuActionRow(
                symbol: "info.circle",
                title: "About North",
                shortcut: nil,
                palette: palette,
                action: {
                    controller.closeMenu()
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.orderFrontStandardAboutPanel(nil)
                }
            )

            MenuActionRow(
                symbol: "power",
                title: "Quit North",
                shortcut: "⌘Q",
                palette: palette,
                action: {
                    controller.closeMenu()
                    NSApp.terminate(nil)
                }
            )
        }
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.dropdownBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.dropdownBorder, lineWidth: 1)
        )
        .shadow(color: palette.dropdownShadow, radius: 22, x: 0, y: 10)
    }

    private var menuDivider: some View {
        Rectangle()
            .fill(palette.dropdownSeparator)
            .frame(height: 1)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
    }

    private var adBlockingStatus: String {
        if blocker.isUpdating { return "Preparing rules…" }
        return settings.adBlockingEnabled ? "On · \(blocker.counts.total) rules" : "Off"
    }
}

// MARK: - Menu row

private struct MenuActionRow: View {
    let symbol: String
    let title: String
    let shortcut: String?
    let palette: Palette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 18)

                Text(title)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .layoutPriority(1)

                Spacer(minLength: 8)

                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.shortcutText)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 32)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
    }
}
