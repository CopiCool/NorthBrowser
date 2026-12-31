import SwiftUI
import AppKit

// MARK: - Custom toggle

struct ProToggle: View {
    let isOn: Bool
    let palette: Palette
    var isEnabled: Bool = true
    let onChange: (Bool) -> Void

    var body: some View {
        Button(action: {
            guard isEnabled else { return }
            onChange(!isOn)
        }) {
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(isOn ? palette.accent : palette.toggleTrackOff)
                    .frame(width: 36, height: 20)
                Circle()
                    .fill(Color.white)
                    .frame(width: 16, height: 16)
                    .shadow(color: Color.black.opacity(0.22), radius: 1.5, x: 0, y: 1)
                    .offset(x: isOn ? 18 : 2)
            }
            .frame(width: 36, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : 0.42)
        .animation(Motion.quick, value: isOn)
        .accessibilityLabel(isOn ? "On" : "Off")
    }
}

// MARK: - Cards and rows

struct SettingsCard<Content: View>: View {
    let palette: Palette
    let content: Content

    init(palette: Palette, @ViewBuilder content: () -> Content) {
        self.palette = palette
        self.content = content()
    }

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 1)
        )
    }
}

struct SettingsRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    let palette: Palette
    var showsDivider: Bool = true
    let trailing: () -> Trailing

    init(title: String, subtitle: String? = nil, palette: Palette, showsDivider: Bool = true,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.palette = palette
        self.showsDivider = showsDivider
        self.trailing = trailing
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(palette.textSecondary)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                trailing()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)

            if showsDivider {
                Rectangle()
                    .fill(palette.rowSeparator)
                    .frame(height: 1)
                    .padding(.leading, 14)
            }
        }
    }
}

struct SettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    let isOn: Bool
    let palette: Palette
    var isEnabled: Bool = true
    var showsDivider: Bool = true
    let onChange: (Bool) -> Void

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle, palette: palette, showsDivider: showsDivider) {
            ProToggle(isOn: isOn, palette: palette, isEnabled: isEnabled, onChange: onChange)
        }
    }
}

// MARK: - Buttons

struct SettingsActionButton: View {
    enum Kind { case secondary, primary, danger }

    let title: String
    var symbol: String? = nil
    var kind: Kind = .secondary
    let palette: Palette
    var isEnabled: Bool = true
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : 0.45)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return palette.isDark ? Color(hex: "0B1220") : Color.white
        case .secondary: return palette.textPrimary
        case .danger: return palette.danger
        }
    }

    private var background: Color {
        switch kind {
        case .primary:
            return hovering ? palette.accent.opacity(0.88) : palette.accent
        case .secondary:
            return hovering ? palette.controlBackgroundHover : palette.controlBackground
        case .danger:
            return hovering ? palette.danger.opacity(0.22) : palette.dangerSoft
        }
    }

    private var borderColor: Color {
        switch kind {
        case .primary: return Color.clear
        case .secondary: return palette.cardBorder
        case .danger: return palette.danger.opacity(0.25)
        }
    }
}

// MARK: - Status pill & info note

struct SettingsPill: View {
    let text: String
    let tint: Color
    let palette: Palette

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(
            Capsule(style: .continuous)
                .fill(tint.opacity(palette.isDark ? 0.14 : 0.10))
        )
    }
}

struct SettingsNote: View {
    let text: String
    var symbol: String = "info.circle"
    var tint: Color? = nil
    let palette: Palette

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tint ?? palette.textTertiary)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11.5, weight: .regular))
                .foregroundStyle(palette.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.controlBackground.opacity(palette.isDark ? 0.6 : 0.7))
        )
    }
}

// MARK: - Custom select (no stock menus or popovers)

struct SettingsSelectOption {
    let title: String
    let subtitle: String?
}

@MainActor
final class DropdownCoordinator: ObservableObject {
    @Published var menu: DropdownMenuModel?
    private var keyMonitor: Any?

    func open(_ menu: DropdownMenuModel) {
        self.menu = menu
        installMonitorIfNeeded()
    }

    func close() {
        guard menu != nil else { return }
        menu = nil
        removeMonitor()
    }

    private func installMonitorIfNeeded() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.menu != nil else { return event }
            if event.keyCode == 53 {
                self.close()
                return nil
            }
            return event
        }
    }

    private func removeMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    deinit {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
    }
}

struct DropdownMenuOption: Identifiable {
    let id: Int
    let title: String
    let subtitle: String?
}

struct DropdownMenuModel: Identifiable {
    let id: String
    let options: [DropdownMenuOption]
    let selectedIndex: Int
    let onSelect: (Int) -> Void

    var estimatedHeight: CGFloat {
        let rows = options.reduce(CGFloat(0)) { $0 + ($1.subtitle == nil ? 34 : 46) }
        return rows + 10
    }
}

struct DropdownAnchorKey: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct SettingsSelect: View {
    let id: String
    let options: [SettingsSelectOption]
    let selectedIndex: Int
    let palette: Palette
    var isEnabled: Bool = true
    let onSelect: (Int) -> Void

    @EnvironmentObject private var dropdown: DropdownCoordinator
    @State private var hovering = false

    private var selectedTitle: String {
        guard options.indices.contains(selectedIndex) else { return options.first?.title ?? "" }
        return options[selectedIndex].title
    }

    private var isOpen: Bool { dropdown.menu?.id == id }

    var body: some View {
        Button(action: toggleMenu) {
            HStack(spacing: 8) {
                Text(selectedTitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(palette.textTertiary)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .frame(minWidth: 150)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hovering || isOpen ? palette.controlBackgroundHover : palette.controlBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isOpen ? palette.accent.opacity(0.55) : palette.cardBorder, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1.0 : 0.42)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: isOpen)
        .anchorPreference(key: DropdownAnchorKey.self, value: .bounds) { [id: $0] }
    }

    private func toggleMenu() {
        guard isEnabled else { return }
        if isOpen {
            dropdown.close()
            return
        }
        let menuOptions = options.enumerated().map { index, option in
            DropdownMenuOption(id: index, title: option.title, subtitle: option.subtitle)
        }
        let model = DropdownMenuModel(id: id, options: menuOptions, selectedIndex: selectedIndex) { index in
            dropdown.close()
            onSelect(index)
        }
        dropdown.open(model)
    }
}

struct DropdownMenuPanel: View {
    let menu: DropdownMenuModel
    let width: CGFloat
    let palette: Palette

    var body: some View {
        VStack(spacing: 1) {
            ForEach(menu.options) { option in
                DropdownOptionRow(
                    option: option,
                    isSelected: option.id == menu.selectedIndex,
                    palette: palette,
                    action: {
                        if option.id != menu.selectedIndex {
                            menu.onSelect(option.id)
                        } else {
                            menu.onSelect(option.id)
                        }
                    }
                )
            }
        }
        .padding(5)
        .frame(width: width)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.dropdownBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(palette.dropdownBorder, lineWidth: 1)
        )
        .shadow(color: palette.dropdownShadow, radius: 18, x: 0, y: 8)
    }
}

private struct DropdownOptionRow: View {
    let option: DropdownMenuOption
    let isSelected: Bool
    let palette: Palette
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(option.title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    if let subtitle = option.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(palette.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 6)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(palette.accent)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, option.subtitle == nil ? 8 : 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(hovering || isSelected ? palette.dropdownHover : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Styled text field

struct SettingsTextField: View {
    @Binding var text: String
    var placeholder: String = ""
    let palette: Palette
    var onSubmit: (() -> Void)? = nil

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5, weight: .regular))
            .foregroundStyle(palette.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(palette.controlBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 1)
            )
            .onSubmit { onSubmit?() }
    }
}
