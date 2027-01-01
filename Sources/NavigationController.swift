import Foundation
import WebKit

// MARK: - Navigation snapshot

struct NavigationState: Equatable {
    var canGoBack = false
    var canGoForward = false
    var isLoading = false
    var progress: Double = 0
    var url: URL?
    var title: String?
}

// MARK: - NavigationController

/// Wraps WebKit's own back/forward list, loading state and progress with KVO,
/// so every tab uses the engine's real history instead of a parallel stack.
final class NavigationController {
    private weak var webView: WKWebView?
    private var observations: [NSKeyValueObservation] = []
    private var lastState: NavigationState?
    private var publishScheduled = false
    var onChange: ((NavigationState) -> Void)?

    func attach(to webView: WKWebView) {
        detach()
        self.webView = webView
        observations = [
            observe(\.canGoBack, on: webView),
            observe(\.canGoForward, on: webView),
            observe(\.isLoading, on: webView),
            observe(\.estimatedProgress, on: webView),
            observe(\.url, on: webView),
            observe(\.title, on: webView)
        ]
        publish()
    }

    func detach() {
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        webView = nil
        lastState = nil
        publishScheduled = false
    }

    func publish() {
        guard let webView else { return }
        let state = NavigationState(
            canGoBack: webView.canGoBack,
            canGoForward: webView.canGoForward,
            isLoading: webView.isLoading,
            progress: webView.estimatedProgress,
            url: webView.url,
            title: webView.title
        )
        guard state != lastState else { return }
        lastState = state
        onChange?(state)
    }

    /// Coalesces bursts of KVO notifications (progress, title and URL often
    /// change in the same run-loop turn) into one snapshot publish.
    private func schedulePublish() {
        guard !publishScheduled else { return }
        publishScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.publishScheduled = false
            self.publish()
        }
    }

    private func observe<T>(_ keyPath: KeyPath<WKWebView, T>, on webView: WKWebView) -> NSKeyValueObservation {
        webView.observe(keyPath, options: [.new]) { [weak self] _, _ in
            if Thread.isMainThread {
                self?.schedulePublish()
            } else {
                DispatchQueue.main.async { [weak self] in self?.schedulePublish() }
            }
        }
    }
}
