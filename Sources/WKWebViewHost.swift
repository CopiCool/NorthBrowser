import SwiftUI
import AppKit

// MARK: - WKWebViewHost

/// A lightweight AppKit container that hosts the active tab's WKWebView.
/// The tab owns the web view; this representable only attaches or detaches
/// it as tabs become active or inactive.
struct WKWebViewHost: NSViewRepresentable {
    let tab: BrowserTab

    final class Coordinator {
        weak var tab: BrowserTab?
        init(tab: BrowserTab) { self.tab = tab }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(tab: tab)
    }

    func makeNSView(context: Context) -> NSView {
        let container = NSView(frame: .zero)
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        tab.hostDidAttach(container)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // When the hosted tab changes (tab switching), detach the previous
        // tab's WKWebView from this container before attaching the new one.
        if let old = context.coordinator.tab, old !== tab {
            old.hostDidDetach(nsView)
        }
        context.coordinator.tab = tab
        tab.hostDidAttach(nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.tab?.hostDidDetach(nsView)
    }
}
