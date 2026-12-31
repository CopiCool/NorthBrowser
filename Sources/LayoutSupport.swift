import SwiftUI
import AppKit

// MARK: - Window drag area

/// Transparent-ish AppKit background that lets empty chrome regions drag the
/// window while staying behind SwiftUI controls (so tabs, buttons and fields
/// always receive their clicks first). Replaces the old full-width overlay
/// that sat above the SwiftUI hierarchy.
struct WindowDragArea: NSViewRepresentable {
    var color: NSColor = .clear

    final class DragView: NSView {
        var fillColor: NSColor

        init(color: NSColor) {
            self.fillColor = color
            super.init(frame: .zero)
            wantsLayer = true
            layer?.backgroundColor = color.cgColor
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override var wantsUpdateLayer: Bool { true }

        override func updateLayer() {
            layer?.backgroundColor = fillColor.cgColor
        }

        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }

    func makeNSView(context: Context) -> DragView {
        DragView(color: color)
    }

    func updateNSView(_ nsView: DragView, context: Context) {
        if nsView.fillColor != color {
            nsView.fillColor = color
            nsView.layer?.backgroundColor = color.cgColor
        }
    }
}

// MARK: - Middle-click close

/// Invisible view that lets a middle mouse button click (button 2) close the
/// surrounding tab. It never hit-tests normal clicks, so left-click selection,
/// close buttons and hover behaviour are untouched. Only the frame of the view
/// under the pointer reacts, so one tab's catcher cannot close another tab.
struct MiddleClickCatcher: NSViewRepresentable {
    let onMiddleClick: () -> Void

    final class Coordinator {
        var onMiddleClick: () -> Void
        init(_ action: @escaping () -> Void) { onMiddleClick = action }
    }

    final class MiddleClickView: NSView {
        var onMiddleClick: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown]) { [weak self] event in
                guard let self,
                      event.buttonNumber == 2,
                      let window = self.window,
                      event.window === window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(point) else { return event }
                let action = self.onMiddleClick
                DispatchQueue.main.async { action?() }
                return nil
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onMiddleClick) }

    func makeNSView(context: Context) -> MiddleClickView {
        let view = MiddleClickView()
        view.onMiddleClick = { context.coordinator.onMiddleClick() }
        return view
    }

    func updateNSView(_ nsView: MiddleClickView, context: Context) {
        context.coordinator.onMiddleClick = onMiddleClick
        nsView.onMiddleClick = { context.coordinator.onMiddleClick() }
    }

    static func dismantleNSView(_ nsView: MiddleClickView, coordinator: Coordinator) {
        nsView.removeMonitor()
    }
}

// MARK: - Tab transitions

private struct TabSlideModifier: ViewModifier {
    let offset: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .opacity(opacity)
            .offset(x: offset)
    }
}

extension AnyTransition {
    /// Chrome-style horizontal tab transition: enters from the left with a
    /// smooth ease and fades/slides out on close. Transforms and opacity only.
    static var tabInsert: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: TabSlideModifier(offset: -Metrics.tabMaxWidth * 0.85, opacity: 0),
                identity: TabSlideModifier(offset: 0, opacity: 1)
            ),
            removal: .modifier(
                active: TabSlideModifier(offset: -Metrics.tabMaxWidth * 0.45, opacity: 0),
                identity: TabSlideModifier(offset: 0, opacity: 1)
            )
        )
    }

    /// Vertical sidebar rows slide in softly from the leading edge.
    static var verticalTabInsert: AnyTransition {
        .asymmetric(
            insertion: .modifier(
                active: TabSlideModifier(offset: -22, opacity: 0),
                identity: TabSlideModifier(offset: 0, opacity: 1)
            ),
            removal: .modifier(
                active: TabSlideModifier(offset: -16, opacity: 0),
                identity: TabSlideModifier(offset: 0, opacity: 1)
            )
        )
    }
}

// MARK: - Lightweight new-tab placeholder

/// Pure SwiftUI empty state shown while a tab has no WKWebView yet. Creating a
/// new tab shows this immediately without allocating a rendering environment.
struct NewTabPlaceholderView: View {
    let palette: Palette

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "globe")
                .font(.system(size: 38, weight: .ultraLight))
                .foregroundStyle(palette.textTertiary.opacity(0.7))
            Text("New Tab")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(palette.textSecondary)
            Text("Search or enter a website in the address bar")
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(palette.textTertiary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.contentBackground)
    }
}

// MARK: - Floating full-screen URL bar

struct FloatingURLBarView: View {
    @ObservedObject var controller: BrowserController
    let palette: Palette
    let width: CGFloat

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.icon)

            FloatingURLField(
                text: controller.floatingURLText,
                focusRequest: controller.floatingFocusRequest,
                palette: palette,
                onTextChange: { controller.floatingURLText = $0 },
                onSubmit: { controller.submitFloatingURLBar() },
                onCancel: { controller.dismissFloatingURLBar() }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 12)
        .frame(width: width, height: 38)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.dropdownBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(palette.dropdownBorder, lineWidth: 1)
        )
        .shadow(color: palette.dropdownShadow, radius: 18, x: 0, y: 8)
    }
}

/// Compact borderless NSTextField for the floating URL bar. Focuses itself on
/// appearance, submits on Return and cancels on Escape.
struct FloatingURLField: NSViewRepresentable {
    let text: String
    let focusRequest: Int
    let palette: Palette
    let onTextChange: (String) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FloatingURLField
        var lastFocusRequest: Int = -1
        var lastStyleKey = ""

        init(parent: FloatingURLField) {
            self.parent = parent
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.onTextChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onCancel()
                return true
            default:
                return false
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(frame: .zero)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.focusRingType = .none
        field.isEditable = true
        field.isSelectable = true
        field.isEnabled = true
        field.isContinuous = true
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.lineBreakMode = .byTruncatingTail
        field.cell?.sendsActionOnEndEditing = false
        field.delegate = context.coordinator
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.font = NSFont.systemFont(ofSize: 14, weight: .regular)
        field.textColor = NSColor(palette.fieldText)
        field.placeholderAttributedString = NSAttributedString(
            string: "Search or enter website",
            attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .regular),
                .foregroundColor: NSColor(palette.placeholder)
            ]
        )
        field.stringValue = text
        context.coordinator.lastStyleKey = "\(palette.isDark)|\(text)"
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        if field.stringValue != text, field.currentEditor() == nil {
            field.stringValue = text
        } else if field.stringValue != text {
            // Programmatic reset (e.g. ⌘T pressed while the bar is visible).
            field.stringValue = text
        }

        if coordinator.lastFocusRequest != focusRequest {
            coordinator.lastFocusRequest = focusRequest
            func focus(_ field: NSTextField, retries: Int) {
                guard let window = field.window else {
                    // The overlay may not be in a window until the next layout
                    // pass; retry briefly instead of leaving the field unfocused.
                    guard retries > 0 else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak field] in
                        guard let field else { return }
                        focus(field, retries: retries - 1)
                    }
                    return
                }
                window.makeFirstResponder(field)
                if let editor = field.currentEditor() as? NSTextView {
                    editor.selectedRange = NSRange(location: 0, length: (field.stringValue as NSString).length)
                } else {
                    field.selectText(nil)
                }
            }
            DispatchQueue.main.async { [weak field] in
                guard let field else { return }
                focus(field, retries: 4)
            }
        }
    }
}

// MARK: - Toast notification

struct ToastView: View {
    let message: String
    let palette: Palette

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "memorychip")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.accent)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.dropdownBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.dropdownBorder, lineWidth: 1)
        )
        .shadow(color: palette.dropdownShadow, radius: 14, x: 0, y: 6)
    }
}

// MARK: - Favicons

/// Minimal favicon loader for the vertical tab sidebar. Uses an ephemeral,
/// memory-only URL session and an in-memory cache; failures fall back to a
/// system symbol in `FaviconView`. Private tabs never make favicon requests.
@MainActor
final class FaviconService {
    static let shared = FaviconService()

    private final class ImageBox: @unchecked Sendable {
        let image: NSImage
        init(_ image: NSImage) { self.image = image }
    }

    private let cache = NSCache<NSString, ImageBox>()
    private var inFlight: [String: Task<ImageBox?, Never>] = [:]
    private let session: URLSession

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        session = URLSession(configuration: config)
        cache.countLimit = 200
    }

    func cachedImage(for host: String) -> NSImage? {
        guard !host.isEmpty else { return nil }
        return cache.object(forKey: host.lowercased() as NSString)?.image
    }

    func image(forHost rawHost: String) async -> NSImage? {
        let host = rawHost.lowercased()
        guard !host.isEmpty else { return nil }
        if let cached = cache.object(forKey: host as NSString) { return cached.image }
        if let existing = inFlight[host] { return await existing.value?.image }

        let session = self.session
        let task = Task<ImageBox?, Never> {
            guard let url = URL(string: "https://\(host)/favicon.ico") else { return nil }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
            request.setValue("North/1.1", forHTTPHeaderField: "User-Agent")
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      !data.isEmpty, data.count < 512 * 1024,
                      let image = NSImage(data: data),
                      image.isValid,
                      image.size.width >= 8, image.size.width <= 512,
                      image.size.height >= 8, image.size.height <= 512 else { return nil }
                return ImageBox(image)
            } catch {
                return nil
            }
        }
        inFlight[host] = task
        let box = await task.value
        inFlight[host] = nil
        if let box {
            cache.setObject(box, forKey: host as NSString)
        }
        return box?.image
    }
}

struct FaviconView: View {
    @ObservedObject var tab: BrowserTab
    var size: CGFloat = Metrics.faviconSize
    let palette: Palette
    var tint: Color? = nil

    @State private var image: NSImage?

    private var hostKey: String {
        guard !tab.isPrivate, let host = tab.currentURL?.host, !host.isEmpty else { return "" }
        return host.lowercased()
    }

    private var fallbackSymbol: String {
        if tab.isSleeping { return "moon.zzz.fill" }
        if tab.isPrivate { return "eye.slash.fill" }
        if tab.isPlayingAudio { return "speaker.wave.2.fill" }
        return "globe"
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: max(9, size - 4), weight: .medium))
                    .foregroundStyle(tint ?? palette.icon)
            }
        }
        .frame(width: size, height: size)
        .task(id: hostKey) {
            guard !hostKey.isEmpty else {
                image = nil
                return
            }
            if let cached = FaviconService.shared.cachedImage(for: hostKey) {
                image = cached
                return
            }
            image = nil
            let loaded = await FaviconService.shared.image(forHost: hostKey)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}
