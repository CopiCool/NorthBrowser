import SwiftUI
import AppKit

// MARK: - URLTextField

/// Native NSTextField wrapper used inside the Mock Pro address bar. Gives us
/// exact placeholder styling, no bezel or focus ring, select-all on focus,
/// and reliable keyboard handling for suggestions.
struct URLTextField: NSViewRepresentable {
    /// Identity of the tab that owns this field. Switching tabs must refresh
    /// the text even when the two tabs happen to share an address revision.
    let tabID: UUID
    let text: String
    let revision: Int
    let focusRequest: Int
    let blurRequest: Int
    let selectAllOnFocus: Bool
    let placeholder: String
    let palette: Palette
    let onTextChange: (String) -> Void
    let onFocusChange: (Bool) -> Void
    let onSubmit: () -> Void
    let onCancel: () -> Void
    let onMoveUp: () -> Bool
    let onMoveDown: () -> Bool

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: URLTextField
        var lastTabID: UUID?
        var lastRevision: Int = -1
        var lastFocusRequest: Int
        var lastBlurRequest: Int
        var lastStyleKey: String = ""

        init(parent: URLTextField) {
            self.parent = parent
            self.lastFocusRequest = parent.focusRequest
            self.lastBlurRequest = parent.blurRequest
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.onFocusChange(true)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            // AppKit can post a transient end-editing notification while the
            // field editor is still the window's first responder. Only report
            // a real blur once editing has actually ended.
            if let field = obj.object as? NSTextField,
               let window = field.window,
               let editor = field.currentEditor(),
               window.firstResponder === editor {
                return
            }
            parent.onFocusChange(false)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.onTextChange(field.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.moveUp(_:)):
                return parent.onMoveUp()
            case #selector(NSResponder.moveDown(_:)):
                return parent.onMoveDown()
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
        context.coordinator.lastStyleKey = "\(palette.isDark)|\(placeholder)"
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
        applyStyle(to: field)
        field.stringValue = text
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self

        let styleKey = "\(palette.isDark)|\(placeholder)"
        if coordinator.lastStyleKey != styleKey {
            coordinator.lastStyleKey = styleKey
            applyStyle(to: field)
        }

        let tabChanged = coordinator.lastTabID != tabID
        coordinator.lastTabID = tabID
        if tabChanged {
            // Focus/blur counters belong to the previous tab. Re-baseline them
            // so switching tabs never replays stale requests, while a fresh
            // request from the new tab (for example new-tab auto focus) fires.
            coordinator.lastFocusRequest = focusRequest
            coordinator.lastBlurRequest = blurRequest
            if let window = field.window,
               let editor = field.currentEditor() as? NSTextView,
               window.firstResponder === editor {
                window.makeFirstResponder(nil)
            }
        }
        if tabChanged || coordinator.lastRevision != revision {
            coordinator.lastRevision = revision
            if field.stringValue != text {
                field.stringValue = text
            }
            if let editor = field.currentEditor() as? NSTextView {
                let length = (text as NSString).length
                editor.selectedRange = NSRange(location: length, length: 0)
            }
        }

        if coordinator.lastFocusRequest != focusRequest {
            coordinator.lastFocusRequest = focusRequest
            let shouldSelectAll = selectAllOnFocus
            DispatchQueue.main.async { [weak field, weak coordinator] in
                guard let field, let window = field.window else { return }
                if let editor = field.currentEditor() as? NSTextView, window.firstResponder === editor {
                    // Already editing: never clobber text the user has started
                    // typing, and only select all for an explicit request.
                    if shouldSelectAll {
                        editor.selectedRange = NSRange(location: 0, length: (field.stringValue as NSString).length)
                    }
                } else {
                    window.makeFirstResponder(field)
                    if shouldSelectAll {
                        field.selectText(nil)
                    } else if let editor = field.currentEditor() as? NSTextView {
                        let length = (field.stringValue as NSString).length
                        editor.selectedRange = NSRange(location: length, length: 0)
                    }
                }
                coordinator?.parent.onFocusChange(true)
            }
        }

        if coordinator.lastBlurRequest != blurRequest {
            coordinator.lastBlurRequest = blurRequest
            DispatchQueue.main.async { [weak field, weak coordinator] in
                guard let field, let window = field.window else { return }
                if let editor = field.currentEditor(), window.firstResponder === editor {
                    window.makeFirstResponder(nil)
                }
                let stillEditing: Bool
                if let editor = field.currentEditor() {
                    stillEditing = window.firstResponder === editor
                } else {
                    stillEditing = false
                }
                if !stillEditing {
                    coordinator?.parent.onFocusChange(false)
                }
            }
        }
    }

    func applyStyle(to field: NSTextField) {
        let font = NSFont.systemFont(ofSize: 14, weight: .regular)
        field.font = font
        field.textColor = NSColor(palette.fieldText)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .font: font,
                .foregroundColor: NSColor(palette.placeholder),
                .paragraphStyle: paragraph
            ]
        )
    }
}
