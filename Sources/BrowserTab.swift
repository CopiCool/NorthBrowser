import Foundation
import AppKit
import WebKit
import Combine

// MARK: - Smooth scrolling web view

/// WKWebView subclass that distinguishes classic mouse-wheel events from
/// trackpad / Magic Mouse gestures at the AppKit level. Non-precise wheel
/// events are tagged for the injected DOM helper so only mouse scrolling is
/// animated; precise events go straight to WebKit's native momentum engine.
final class SmoothScrollWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        if !event.hasPreciseScrollingDeltas {
            evaluateJavaScript(
                "window.__obMouseTick=(window.__obMouseTick||0)+1;window.__obMouseTickAt=performance.now();",
                completionHandler: nil
            )
        }
        super.scrollWheel(with: event)
    }
}

// MARK: - Overlay model

enum BrowserOverlay: Equatable, Hashable {
    case invalidAddress(String)
    case unsupportedScheme(scheme: String, input: String)
    case blockedMalicious(host: String, url: String)
    case tlsFailure(url: String, host: String, detail: String)
    case loadFailure(url: String, title: String, message: String, detail: String)
    case crashed(url: String)

    var isRetryable: Bool {
        switch self {
        case .tlsFailure, .loadFailure, .crashed: return true
        default: return false
        }
    }
}

// MARK: - BrowserTab

/// One browsing tab: a WebKit-backed page, its address field state, overlay,
/// and tab title. Each tab owns its own WKWebView. Private tabs use a fresh
/// non-persistent WKWebsiteDataStore.
@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    let isPrivate: Bool

    // Tab strip
    @Published var title: String = "New Tab"

    // Address / suggestions
    @Published var urlText: String = ""
    @Published private(set) var suggestions: [SuggestionItem] = []
    @Published private(set) var showSuggestions = false
    @Published private(set) var selectedSuggestion: Int?
    @Published private(set) var isAddressFocused = false
    @Published private(set) var addressRevision = 0
    @Published private(set) var focusRequest = 0
    @Published private(set) var blurRequest = 0

    /// True only between an explicit focus request and the URL field consuming
    /// it. Kept out of `@Published` so consuming it during a SwiftUI view update
    /// never triggers a state-mutation warning or a second render pass.
    private(set) var wantsAddressFocus = false
    /// Whether the pending focus request should select the existing address
    /// text. Automatic new-tab focus keeps this false so it can never overwrite
    /// characters the user already started typing.
    private(set) var wantsSelectAllOnFocus = true

    // Page / navigation
    @Published private(set) var isLoading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var currentURL: URL?
    @Published private(set) var hasCommittedPage = false
    @Published private(set) var overlay: BrowserOverlay?
    @Published private(set) var webView: WKWebView?
    @Published private(set) var isSleeping = false
    /// True while page media (audio or video) is actively playing. Updated by
    /// a tiny document-end media observer so inactive-tab sleep never freezes a
    /// tab that is playing sound.
    @Published private(set) var isPlayingAudio = false

    /// True while an overlay can be dismissed back to a real committed page.
    var overlayHasPriorPage: Bool { overlay != nil && overlayReturnsToPage && hasCommittedPage }

    var isBlank: Bool { webView == nil && overlay == nil && !isSleeping }

    /// True when the tab has no rendering environment at all yet: a brand new
    /// empty tab or a tab returned to blank. The workspace shows a lightweight
    /// SwiftUI placeholder for this state and never instantiates a WKWebView.
    var showsNewTabPlaceholder: Bool { webView == nil && overlay == nil && !isSleeping }

    /// A tab can be put to sleep once it has a committed, settled page that
    /// isn't showing an overlay and isn't playing media. Sleep releases the
    /// WKWebView (and its page memory) while keeping the tab's title, address
    /// and position in the tab strip.
    var canSleep: Bool {
        !isSleeping && overlay == nil && hasCommittedPage && currentURL != nil
            && !isLoading && webView != nil && !isPlayingAudio
    }

    /// When this tab stopped being the active tab. Managed by BrowserController.
    var inactiveSince: Date?
    /// Called after this tab enters or leaves the sleeping state.
    var onSleepStateChange: (() -> Void)?
    /// Called when media playback starts or stops in this tab.
    var onAudioStateChange: ((Bool) -> Void)?

    // MARK: Private state

    weak var hostView: NSView?
    private let navigation = NavigationController()
    /// Created lazily on the first navigation so an empty tab never allocates
    /// a WebKit data store or rendering environment.
    private var cachedDataStore: WKWebsiteDataStore?
    private var dataStore: WKWebsiteDataStore {
        if let cachedDataStore { return cachedDataStore }
        // Reuse one data store per private tab so cookies and logins survive a
        // sleep/wake cycle while remaining non-persistent for the tab's lifetime.
        let store = isPrivate ? WKWebsiteDataStore.nonPersistent() : WKWebsiteDataStore.default()
        cachedDataStore = store
        return store
    }
    private let mediaHandler = MediaActivityHandler()
    private static let mediaHandlerName = "obMedia"
    /// Identifiers of frames that currently report playing media. Each injected
    /// frame script generates a document-local id so SPA URL changes never
    /// strand an "audio playing" flag, and multiple frames aggregate correctly.
    private var playingMediaFrames: Set<String> = []
    private var suggestionTask: Task<Void, Never>?
    private var hideSuggestionsTask: Task<Void, Never>?
    private var isUserEditingAddress = false
    private var pendingURL: URL?
    private var failedURL: URL?
    private var overlayReturnsToPage = false
    private var crashRecoveryAttempts = 0
    private var pendingProtectionReload = false
    private var latestNavState = NavigationState()
    private var sleepRestoreURL: URL?

    // MARK: Init

    init(isPrivate: Bool) {
        self.isPrivate = isPrivate
        super.init()
        mediaHandler.tab = self
        navigation.onChange = { [weak self] state in
            self?.navigationStateDidChange(state)
        }
    }

    // MARK: Hosting

    func hostDidAttach(_ host: NSView) {
        hostView = host
        if isSleeping {
            // Never mutate published state synchronously inside a SwiftUI view
            // update; wake on the next run-loop turn instead.
            DispatchQueue.main.async { [weak self] in self?.wakeFromSleep() }
            return
        }
        attachWebViewIfNeeded()
        if pendingProtectionReload, hasCommittedPage, overlay == nil {
            pendingProtectionReload = false
            if !isLoading { webView?.reload() }
        }
    }

    func hostDidDetach(_ host: NSView) {
        guard hostView === host else { return }
        if webView?.superview === host {
            webView?.removeFromSuperview()
        }
        hostView = nil
    }

    private func attachWebViewIfNeeded() {
        guard let host = hostView, let webView else { return }
        guard webView.superview !== host else { return }
        webView.removeFromSuperview()
        webView.frame = host.bounds
        webView.autoresizingMask = [.width, .height]
        host.addSubview(webView)
    }

    private func ensureWebView() -> WKWebView {
        if let webView { return webView }

        // Lazy initialization: a WKWebView, its configuration, content-rule
        // controller and data store are only created once this tab actually
        // navigates. Empty tabs therefore cost no WebKit renderer memory.
        let config = WKWebViewConfiguration()
        config.websiteDataStore = dataStore
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Let WebKit's own scheduler suspend the web process of detached
        // background tabs while keeping the page alive (no reload when the
        // user switches back before the sleep delay).
        config.preferences.inactiveSchedulingPolicy = .suspend
        Self.applyMemoryPreferences(to: config.preferences)
        let controller = WKUserContentController()
        config.userContentController = controller
        Self.installUserScripts(on: controller)
        controller.add(mediaHandler, name: Self.mediaHandlerName)
        ContentBlocker.shared.attach(to: controller)

        let wv = SmoothScrollWebView(frame: hostView?.bounds ?? .zero, configuration: config)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsMagnification = true
        // WKWebView renders through WebKit's GPU process by default. Keep the
        // host layer-backed and sized with springs/struts (no Auto Layout pass
        // per frame) so resizing and native async wheel scrolling stay on the
        // compositor fast path.
        wv.wantsLayer = true
        wv.translatesAutoresizingMaskIntoConstraints = true
        wv.autoresizingMask = [.width, .height]
        wv.underPageBackgroundColor = NSColor(ThemeManager.shared.palette.contentBackground)
        if #available(macOS 13.3, *) {
            wv.isInspectable = false
        }

        webView = wv
        navigation.attach(to: wv)
        attachWebViewIfNeeded()
        return wv
    }

    private static func mediaActivityScript() -> WKUserScript {
        let source = """
        (function() {
          if (window.__northMedia) { return; }
          window.__northMedia = true;
          var frameId = Math.random().toString(36).slice(2) + '-' + Date.now();
          var last = null;
          function post(playing) {
            try { window.webkit.messageHandlers.obMedia.postMessage({ frame: frameId, playing: playing }); } catch (e) {}
          }
          function report() {
            var media = document.querySelectorAll('video, audio');
            var playing = false;
            for (var i = 0; i < media.length; i++) {
              var m = media[i];
              if (!m.paused && !m.ended) { playing = true; break; }
            }
            if (playing !== last) {
              last = playing;
              post(playing);
            }
          }
          ['play', 'playing', 'pause', 'ended', 'emptied', 'abort'].forEach(function(t) {
            document.addEventListener(t, report, true);
          });
          window.addEventListener('pagehide', function() { post(false); }, true);
          report();
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }

    /// Smooths classic notched mouse-wheel scrolling (deltaMode 1) with an
    /// ease-out animation driven by requestAnimationFrame. Trackpad / Magic
    /// Mouse events arrive as precise pixel deltas (deltaMode 0) or pinch zoom
    /// (ctrlKey) and are ignored here so WebKit keeps native momentum and
    /// gesture handling. Events already handled by the page are also ignored,
    /// and the animation scrolls whichever container is under the pointer (then
    /// chains up to ancestors and the document), so it works on ordinary pages
    /// and in-page scroll regions alike.
    private static func smoothWheelScript() -> WKUserScript {
        let source = """
        (function() {
          if (window.__northSmoothWheel) { return; }
          window.__northSmoothWheel = true;

          var LINE_PX = 40;
          var TAU = 62;
          var remainingX = 0;
          var remainingY = 0;
          var rafId = 0;
          var lastTime = 0;
          var chain = [];
          var rootScroller = null;
          var seenMouseTick = 0;
          var frac = new WeakMap();

          function isScrollable(el, axis) {
            if (!el || !el.isConnected) { return false; }
            if (axis === 'y' && el.scrollHeight <= el.clientHeight + 0.5) { return false; }
            if (axis === 'x' && el.scrollWidth <= el.clientWidth + 0.5) { return false; }
            if (el === rootScroller) { return true; }
            var s = null;
            try { s = window.getComputedStyle(el); } catch (err) { return false; }
            if (!s) { return false; }
            var o = axis === 'y' ? s.overflowY : s.overflowX;
            return o === 'auto' || o === 'scroll' || o === 'overlay';
          }

          function axisAvailable(el, axis, dir) {
            if (!isScrollable(el, axis)) { return false; }
            if (axis === 'y') {
              var max = el.scrollHeight - el.clientHeight;
              if (dir > 0) { return el.scrollTop < max - 0.5; }
              if (dir < 0) { return el.scrollTop > 0.5; }
            } else {
              var maxX = el.scrollWidth - el.clientWidth;
              if (dir > 0) { return el.scrollLeft < maxX - 0.5; }
              if (dir < 0) { return el.scrollLeft > 0.5; }
            }
            return false;
          }

          function buildChain(target) {
            var list = [];
            var el = (target && target.nodeType === 1) ? target : (target && target.parentElement) || null;
            while (el && el !== document.documentElement && el !== document.body) {
              list.push(el);
              // Walk out through shadow roots as well as normal parents so
              // scrollers inside web components are found.
              el = el.parentElement || (el.parentNode && el.parentNode.host) || null;
            }
            rootScroller = document.scrollingElement || document.documentElement;
            if (document.body && document.body !== rootScroller) { list.push(document.body); }
            if (rootScroller) { list.push(rootScroller); }
            return list;
          }

          function jump(el, left, top) {
            var opts = { behavior: 'instant' };
            if (left !== null && left !== undefined) { opts.left = left; }
            if (top !== null && top !== undefined) { opts.top = top; }
            try {
              el.scrollTo(opts);
            } catch (err) {
              if (left !== null && left !== undefined) { el.scrollLeft = left; }
              if (top !== null && top !== undefined) { el.scrollTop = top; }
            }
          }

          function getPos(el) {
            var p = frac.get(el);
            if (!p) {
              p = { x: el.scrollLeft, y: el.scrollTop };
              frac.set(el, p);
            }
            return p;
          }

          function consume(dx, dy) {
            var remX = dx;
            var remY = dy;
            for (var i = 0; i < chain.length; i++) {
              var el = chain[i];
              if (!el || !el.isConnected) { continue; }
              var pos = getPos(el);
              // WebKit reports scroll offsets as whole pixels, so track the
              // fractional target ourselves and resync if the user scrolled
              // the element another way mid-animation.
              if (Math.abs(pos.x - el.scrollLeft) > 1.5) { pos.x = el.scrollLeft; }
              if (Math.abs(pos.y - el.scrollTop) > 1.5) { pos.y = el.scrollTop; }

              var wantLeft = null;
              var wantTop = null;
              if (remY !== 0 && axisAvailable(el, 'y', remY > 0 ? 1 : -1)) {
                var maxY = Math.max(0, el.scrollHeight - el.clientHeight);
                var targetY = Math.max(0, Math.min(maxY, pos.y + remY));
                var stepY = targetY - pos.y;
                if (stepY !== 0) {
                  pos.y = targetY;
                  wantTop = targetY;
                  remY -= stepY;
                }
              }
              if (remX !== 0 && axisAvailable(el, 'x', remX > 0 ? 1 : -1)) {
                var maxX = Math.max(0, el.scrollWidth - el.clientWidth);
                var targetX = Math.max(0, Math.min(maxX, pos.x + remX));
                var stepX = targetX - pos.x;
                if (stepX !== 0) {
                  pos.x = targetX;
                  wantLeft = targetX;
                  remX -= stepX;
                }
              }
              if (wantLeft !== null || wantTop !== null) {
                jump(el, wantLeft, wantTop);
              }
              if (remX === 0 && remY === 0) { break; }
            }
            return { x: dx - remX, y: dy - remY };
          }

          function tick(now) {
            rafId = 0;
            if (lastTime === 0) { lastTime = now; }
            var dt = Math.max(1, Math.min(50, now - lastTime));
            lastTime = now;
            var factor = 1 - Math.exp(-dt / TAU);
            var stepX = Math.abs(remainingX) < 0.15 ? remainingX : remainingX * factor;
            var stepY = Math.abs(remainingY) < 0.15 ? remainingY : remainingY * factor;
            if (stepX !== 0 || stepY !== 0) {
              var applied = consume(stepX, stepY);
              remainingX -= applied.x;
              remainingY -= applied.y;
              if (applied.x === 0) { remainingX = 0; }
              if (applied.y === 0) { remainingY = 0; }
            }
            if (Math.abs(remainingX) < 0.05 && Math.abs(remainingY) < 0.05) {
              remainingX = 0;
              remainingY = 0;
              lastTime = 0;
              return;
            }
            rafId = window.requestAnimationFrame(tick);
          }

          window.addEventListener('wheel', function(e) {
            if (e.defaultPrevented || e.ctrlKey) { return; }
            // Classic mouse wheels are tagged synchronously by the native
            // web view before the event reaches the page. Trackpad / Magic
            // Mouse events are never tagged and stay on WebKit's native path.
            var mouseTick = window.__obMouseTick || 0;
            var isMouse = e.deltaMode === 1;
            if (mouseTick > seenMouseTick) {
              var tagAge = performance.now() - (window.__obMouseTickAt || 0);
              if (tagAge >= 0 && tagAge < 150) { isMouse = true; }
              seenMouseTick = mouseTick;
            }
            if (!isMouse) { return; }
            if (!e.deltaX && !e.deltaY) { return; }

            // composedPath()[0] is the real element under the pointer even
            // inside a shadow tree, where e.target is retargeted to the host.
            var origin = (e.composedPath && e.composedPath()[0]) || e.target;
            var nextChain = buildChain(origin);
            var unit = e.deltaMode === 1 ? LINE_PX : (e.deltaMode === 2 ? window.innerHeight : 1);
            var dx = e.deltaX * unit;
            var dy = e.deltaY * unit;
            if (!dx && !dy) { return; }

            var canMove = false;
            for (var i = 0; i < nextChain.length && !canMove; i++) {
              if (dy !== 0 && axisAvailable(nextChain[i], 'y', dy > 0 ? 1 : -1)) { canMove = true; }
              if (dx !== 0 && axisAvailable(nextChain[i], 'x', dx > 0 ? 1 : -1)) { canMove = true; }
            }
            if (!canMove) { return; }

            e.preventDefault();
            chain = nextChain;
            remainingX += dx;
            remainingY += dy;
            if (rafId === 0) {
              lastTime = 0;
              frac = new WeakMap();
              rafId = window.requestAnimationFrame(tick);
            }
          }, { passive: false });
        })();
        """
        return WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }

    func mediaActivityDidChange(_ playing: Bool, frame: String) {
        if playing {
            playingMediaFrames.insert(frame)
        } else {
            playingMediaFrames.remove(frame)
        }
        let nowPlaying = !playingMediaFrames.isEmpty
        guard isPlayingAudio != nowPlaying else { return }
        isPlayingAudio = nowPlaying
        onAudioStateChange?(nowPlaying)
    }

    private func clearPlayingMedia(notify: Bool) {
        playingMediaFrames.removeAll()
        guard isPlayingAudio else { return }
        isPlayingAudio = false
        if notify { onAudioStateChange?(false) }
    }

    // MARK: Public actions

    func focusAddressBar(selectAll: Bool = true) {
        wantsSelectAllOnFocus = selectAll
        wantsAddressFocus = true
        focusRequest += 1
    }

    /// Called by the URL field as soon as it has actually taken first responder.
    func consumeAddressFocus() {
        wantsAddressFocus = false
    }

    func blurAddressBar() {
        wantsAddressFocus = false
        isUserEditingAddress = false
        if isAddressFocused { isAddressFocused = false }
        if showSuggestions { scheduleHideAfterBlur() }
        blurRequest += 1
    }

    /// Clears transient editing state when this tab stops being the active tab.
    func prepareForDeactivation() {
        suggestionTask?.cancel()
        hideSuggestionsTask?.cancel()
        showSuggestions = false
        selectedSuggestion = nil
        wantsAddressFocus = false
        isUserEditingAddress = false
        if isAddressFocused { isAddressFocused = false }
        blurRequest += 1
    }

    private func requestAddressBlur() {
        wantsAddressFocus = false
        isUserEditingAddress = false
        if isAddressFocused { isAddressFocused = false }
        blurRequest += 1
    }

    func addressFocusDidChange(_ focused: Bool) {
        if focused {
            wantsAddressFocus = false
            hideSuggestionsTask?.cancel()
            if !isAddressFocused { isAddressFocused = true }
        } else {
            isUserEditingAddress = false
            if isAddressFocused { isAddressFocused = false }
            scheduleHideAfterBlur()
        }
    }

    func addressTextDidChange(_ text: String) {
        hideSuggestionsTask?.cancel()
        isUserEditingAddress = true
        urlText = text
        selectedSuggestion = nil
        scheduleSuggestions(for: text)
    }

    func navigate(to raw: String) {
        dismissSuggestions(clear: true)
        switch URLClassifier.classify(raw, httpsFirst: SettingsStore.shared.httpsFirst) {
        case .blank:
            break
        case .url(let url):
            if SecurityManager.shared.isMalicious(host: url.host ?? "") {
                showMaliciousOverlay(url: url, isTyped: true)
            } else {
                startLoad(url: url)
            }
        case .search(let query):
            performSearch(query)
        case .invalid(let text):
            showInvalidOverlay(for: text)
        }
    }

    func acceptAddressEntry() {
        if let index = selectedSuggestion, suggestions.indices.contains(index) {
            selectSuggestion(index)
            return
        }
        // If the typed text isn't a complete URL yet but matches a known
        // visited URL's host, open that URL on Enter.
        if let index = firstOpenURLSuggestionMatchingPrefix() {
            selectSuggestion(index)
            return
        }
        navigate(to: urlText)
    }

    private func firstOpenURLSuggestionMatchingPrefix() -> Int? {
        let lower = urlText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        return suggestions.firstIndex { item in
            if case .openURL(let urlString) = item.kind {
                guard let url = URL(string: urlString), let host = url.host else { return false }
                return host.lowercased().hasPrefix(lower)
            }
            return false
        }
    }

    func moveSuggestionSelection(up: Bool) -> Bool {
        guard showSuggestions, !suggestions.isEmpty else { return false }
        let count = suggestions.count
        if let current = selectedSuggestion {
            selectedSuggestion = up ? (current - 1 + count) % count : (current + 1) % count
        } else {
            selectedSuggestion = up ? count - 1 : 0
        }
        return true
    }

    func selectSuggestion(_ index: Int) {
        guard suggestions.indices.contains(index) else { return }
        let item = suggestions[index]
        dismissSuggestions(clear: true)
        switch item.kind {
        case .search(let query):
            performSearch(query)
        case .openURL(let urlString):
            if let url = URL(string: urlString) {
                if SecurityManager.shared.isMalicious(host: url.host ?? "") {
                    showMaliciousOverlay(url: url, isTyped: true)
                } else {
                    startLoad(url: url)
                }
            }
        }
    }

    func cancelAddressEditing() {
        if showSuggestions {
            dismissSuggestions(clear: false)
            return
        }
        if overlay != nil, overlayReturnsToPage, hasCommittedPage {
            dismissOverlayToCurrentPage()
        } else if let currentURL {
            setAddressText(URLClassifier.displayString(for: currentURL))
        } else if !hasCommittedPage {
            setAddressText("")
        }
    }

    func dismissSuggestions(clear: Bool = false) {
        suggestionTask?.cancel()
        hideSuggestionsTask?.cancel()
        showSuggestions = false
        selectedSuggestion = nil
        if clear { suggestions = [] }
    }

    func goBack() {
        dismissSuggestions(clear: true)
        blurRequest += 1
        if overlay != nil {
            if overlayReturnsToPage, hasCommittedPage {
                dismissOverlayToCurrentPage()
            }
            return
        }
        guard let webView, webView.canGoBack else { return }
        webView.goBack()
    }

    func goForward() {
        dismissSuggestions(clear: true)
        guard overlay == nil, let webView, webView.canGoForward else { return }
        webView.goForward()
    }

    func reloadOrStop() {
        if isLoading {
            webView?.stopLoading()
            isLoading = false
            progress = 0
            refreshNavigationAvailability()
            return
        }
        reload()
    }

    func reload() {
        if overlay != nil {
            retryFailedNavigation()
            return
        }
        guard let webView, hasCommittedPage else { return }
        webView.reload()
    }

    func retryFailedNavigation() {
        if let overlay {
            switch overlay {
            case .invalidAddress, .unsupportedScheme:
                focusAddressBar()
                return
            case .blockedMalicious:
                backToSafety()
                return
            default:
                break
            }
        }
        guard let url = failedURL else { return }
        startLoad(url: url)
    }

    func backToSafety() {
        guard overlay != nil else { return }
        if overlayReturnsToPage, hasCommittedPage {
            dismissOverlayToCurrentPage()
        } else {
            returnToBlank()
        }
    }

    /// Tears down this tab's page and returns it to a blank start page.
    func returnToBlank() {
        discardWebView()
        resetTransientState()
        title = "New Tab"
    }

    func prepareForClose() {
        suggestionTask?.cancel()
        hideSuggestionsTask?.cancel()
        onSleepStateChange = nil
        onAudioStateChange = nil
        discardWebView()
        cachedDataStore = nil
    }

    /// Gives keyboard focus back to the hosted web content (used after the
    /// floating full-screen URL bar is dismissed).
    func focusWebContent() {
        guard let wv = webView, let window = wv.window ?? hostView?.window else { return }
        window.makeFirstResponder(wv)
    }

    /// Releases this tab's WKWebView while remembering where the page was.
    /// Called only for inactive tabs; returns false when the tab cannot sleep.
    @discardableResult
    func sleepIfPossible() -> Bool {
        guard canSleep, let url = currentURL else { return false }
        enterSleep(restoring: url)
        return true
    }

    /// Extra pass used by the manual "Optimize Memory" action for inactive tabs
    /// that own an idle WKWebView but are not covered by `canSleep` (for
    /// example a failed load with no committed page). Never touches the active
    /// tab, audio, loading pages or overlays.
    @discardableResult
    func releaseIdleResourcesForMemory() -> Bool {
        guard !isSleeping, !isLoading, !isPlayingAudio else { return false }
        if canSleep, let url = currentURL {
            enterSleep(restoring: url)
            return true
        }
        guard webView != nil, overlay == nil else { return false }
        if let url = currentURL ?? webView?.url, url.absoluteString != "about:blank" {
            enterSleep(restoring: url)
            return true
        }
        // Blank tab that somehow still owns a web view: release it completely.
        returnToBlank()
        return true
    }

    private func enterSleep(restoring url: URL) {
        sleepRestoreURL = url

        suggestionTask?.cancel()
        hideSuggestionsTask?.cancel()
        suggestions = []
        showSuggestions = false
        selectedSuggestion = nil
        wantsAddressFocus = false
        isUserEditingAddress = false
        if isAddressFocused { isAddressFocused = false }

        // Mark sleeping before tearing down the web view so the audio
        // observer's synchronous "false" callback cannot reschedule sleep.
        isSleeping = true
        discardWebView()
        isLoading = false
        progress = 0
        canGoBack = false
        canGoForward = false
        latestNavState = NavigationState()
        pendingProtectionReload = false
        setAddressText(URLClassifier.displayString(for: url))
        onSleepStateChange?()
    }

    /// Recreates the WKWebView for a sleeping tab and reloads its page.
    func wakeFromSleep() {
        guard isSleeping else { return }
        isSleeping = false
        let url = sleepRestoreURL ?? currentURL
        sleepRestoreURL = nil
        if let url {
            hasCommittedPage = true
            startLoad(url: url)
        }
        onSleepStateChange?()
    }

    /// Keeps the page's backdrop in sync when the theme changes.
    func themeDidChange(_ palette: Palette) {
        webView?.underPageBackgroundColor = NSColor(palette.contentBackground)
    }

    func reloadForProtectionChange() {
        guard hasCommittedPage, overlay == nil else { return }
        if hostView?.window != nil, !isSleeping {
            webView?.reload()
        } else {
            pendingProtectionReload = true
        }
    }

    func updateMixedContentSetting() {
        guard let controller = webView?.configuration.userContentController else { return }
        controller.removeAllUserScripts()
        // removeAllUserScripts also dropped the media observer, smooth wheel
        // helper and memory-saving script; put them all back.
        Self.installUserScripts(on: controller)
        reloadForProtectionChange()
    }

    /// Installs every user script this tab needs. Kept in one place so a
    /// settings change that rebuilds the controller can never silently drop
    /// the media observer, smooth wheel helper or Memory Saver diet.
    private static func installUserScripts(on controller: WKUserContentController) {
        if SettingsStore.shared.blockMixedContent {
            controller.addUserScript(SecurityManager.mixedContentScript())
        }
        controller.addUserScript(mediaActivityScript())
        controller.addUserScript(smoothWheelScript())
        if SettingsStore.shared.memorySaverEnabled {
            controller.addUserScript(WKUserScript(
                source: LiteVideo.dietScriptSource(),
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            ))
        }
    }

    /// WebKit's (non-public) memory preferences, each skipped when the running
    /// WebKit no longer exposes it:
    /// - no back/forward page cache, so navigating away doesn't keep entire
    ///   previous pages (and their processes) alive in RAM;
    /// - smaller audio/video buffers while media plays;
    /// - slower timers and process suppression for hidden pages.
    private static func applyMemoryPreferences(to preferences: WKPreferences) {
        let settings: [(String, Bool)] = [
            ("usesPageCache", false),
            ("lowPowerVideoAudioBufferSizeEnabled", true),
            ("hiddenPageDOMTimerThrottlingEnabled", true),
            ("pageVisibilityBasedProcessSuppressionEnabled", true)
        ]
        for (key, value) in settings {
            let setter = "set" + key.prefix(1).uppercased() + key.dropFirst() + ":"
            if preferences.responds(to: NSSelectorFromString("_" + setter)) {
                preferences.setValue(value, forKey: key)
            }
        }
    }

    /// Keeps the tab's user agent in sync with the Memory Saver routing:
    /// the mobile YouTube host gets the Mobile Safari UA, everything else the
    /// standard WebKit UA.
    private func syncUserAgent(for url: URL) {
        guard let webView else { return }
        let saver = SettingsStore.shared.memorySaverEnabled
        if LiteVideo.usesMobileUserAgent(for: url, memorySaverEnabled: saver) {
            if webView.customUserAgent != LiteVideo.mobileUserAgent {
                webView.customUserAgent = LiteVideo.mobileUserAgent
            }
        } else if webView.customUserAgent == LiteVideo.mobileUserAgent {
            webView.customUserAgent = nil
        }
    }

    /// Re-applies Memory Saver routing to a live YouTube tab when the setting
    /// is toggled: switches between the lightweight mobile page and the full
    /// desktop page while preserving the video's playback position.
    func applyMemorySaverChange() {
        guard let wv = webView, let current = wv.url ?? currentURL,
              LiteVideo.isYouTubeURL(current) else { return }
        let saver = SettingsStore.shared.memorySaverEnabled
        let targetBase: URL
        if saver {
            targetBase = LiteVideo.liteURL(for: current) ?? current
        } else {
            targetBase = LiteVideo.desktopURL(for: current) ?? current
        }
        let desiredMobile = LiteVideo.usesMobileUserAgent(for: targetBase, memorySaverEnabled: saver)
        let currentMobile = wv.customUserAgent == LiteVideo.mobileUserAgent
        if targetBase == current && desiredMobile == currentMobile { return }

        if LiteVideo.videoID(in: current) != nil {
            let script = "(function(){var v=document.querySelector('video');return v&&isFinite(v.currentTime)&&v.currentTime>1?Math.floor(v.currentTime):null;})()"
            wv.evaluateJavaScript(script) { [weak self] result, _ in
                let seconds = (result as? NSNumber)?.intValue
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let target = seconds.map { LiteVideo.withTimestamp($0, appliedTo: targetBase) } ?? targetBase
                    self.recreateWebView(loading: target)
                }
            }
        } else {
            recreateWebView(loading: targetBase)
        }
    }

    /// Replaces this tab's WKWebView and loads `url`, keeping the SwiftUI host
    /// container attached so the new page renders immediately.
    private func recreateWebView(loading url: URL) {
        let host = hostView
        discardWebView()
        hostView = host
        startLoad(url: url)
    }

    func applyHTTPSFirstToSuggestions() {
        guard isAddressFocused, !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        scheduleSuggestions(for: urlText)
    }

    // MARK: Core loading

    private func performSearch(_ query: String) {
        let urlString = SettingsStore.shared.searchEngine.searchURL(for: query)
        guard let url = URL(string: urlString) else { return }
        startLoad(url: url)
    }

    private func startLoad(url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            showInvalidOverlay(for: url.absoluteString)
            return
        }
        if SecurityManager.shared.isMalicious(host: url.host ?? "") {
            showMaliciousOverlay(url: url, isTyped: true)
            return
        }

        // Memory Saver: heavy desktop YouTube links are loaded through the
        // lightweight mobile web app instead.
        let routed = LiteVideo.routedURL(for: url, memorySaverEnabled: SettingsStore.shared.memorySaverEnabled)

        dismissSuggestions(clear: true)
        let wv = ensureWebView()
        syncUserAgent(for: routed)
        overlay = nil
        overlayReturnsToPage = false
        failedURL = nil
        pendingURL = routed
        pendingProtectionReload = false
        crashRecoveryAttempts = 0
        isUserEditingAddress = false

        setAddressText(URLClassifier.displayString(for: routed))
        if !hasCommittedPage {
            title = displayHost(for: routed)
        }
        blurRequest += 1

        isLoading = true
        progress = 0.06
        wv.load(URLRequest(url: routed, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 60))
    }

    private func setAddressText(_ text: String) {
        guard urlText != text else { return }
        urlText = text
        addressRevision += 1
    }

    private func showInvalidOverlay(for text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let scheme = unsupportedScheme(in: trimmed) {
            presentOverlay(.unsupportedScheme(scheme: scheme, input: trimmed))
        } else {
            presentOverlay(.invalidAddress(trimmed))
        }
    }

    private func presentOverlay(_ newOverlay: BrowserOverlay) {
        overlayReturnsToPage = hasCommittedPage && currentURL != nil
        failedURL = nil
        overlay = newOverlay
        isLoading = false
        progress = 0
        pendingURL = nil
        blurRequest += 1
        refreshNavigationAvailability()
    }

    private func showMaliciousOverlay(url: URL, isTyped: Bool) {
        let host = url.host ?? url.absoluteString
        overlayReturnsToPage = hasCommittedPage && currentURL != nil
        failedURL = nil
        if isTyped {
            setAddressText(URLClassifier.displayString(for: url))
        }
        overlay = .blockedMalicious(host: host, url: url.absoluteString)
        isLoading = false
        progress = 0
        pendingURL = nil
        blurRequest += 1
        refreshNavigationAvailability()
    }

    private func showUnsupportedOverlay(scheme: String, input: String) {
        presentOverlay(.unsupportedScheme(scheme: scheme, input: input))
    }

    private func unsupportedScheme(in text: String) -> String? {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let scheme = text[..<colon].lowercased()
        guard !scheme.isEmpty, scheme.count <= 20,
              scheme.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }),
              scheme.first?.isLetter == true else { return nil }
        if scheme == "http" || scheme == "https" { return nil }
        return scheme
    }

    private func dismissOverlayToCurrentPage() {
        overlay = nil
        overlayReturnsToPage = false
        failedURL = nil
        pendingURL = nil
        if let currentURL {
            setAddressText(URLClassifier.displayString(for: currentURL))
        }
        refreshNavigationAvailability()
    }

    private func resetTransientState() {
        suggestionTask?.cancel()
        hideSuggestionsTask?.cancel()
        suggestions = []
        showSuggestions = false
        selectedSuggestion = nil
        overlay = nil
        overlayReturnsToPage = false
        hasCommittedPage = false
        currentURL = nil
        pendingURL = nil
        failedURL = nil
        isLoading = false
        progress = 0
        canGoBack = false
        canGoForward = false
        crashRecoveryAttempts = 0
        pendingProtectionReload = false
        isSleeping = false
        sleepRestoreURL = nil
        latestNavState = NavigationState()
        title = "New Tab"
        isUserEditingAddress = false
        setAddressText("")
        blurRequest += 1
        onSleepStateChange?()
    }

    private func discardWebView() {
        navigation.detach()
        if let wv = webView {
            wv.configuration.userContentController.removeScriptMessageHandler(forName: Self.mediaHandlerName)
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
            wv.stopLoading()
            wv.removeFromSuperview()
            // Ask WebKit to terminate this tab's WebContent process now
            // instead of keeping it warm in the process cache, which can pin
            // hundreds of megabytes after a tab sleeps, closes or navigates.
            let closeSelector = NSSelectorFromString("_close")
            if wv.responds(to: closeSelector) {
                wv.perform(closeSelector)
            }
        }
        webView = nil
        hostView = nil
        clearPlayingMedia(notify: true)
    }

    // MARK: Suggestions

    private func scheduleSuggestions(for text: String) {
        suggestionTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            suggestions = []
            showSuggestions = false
            selectedSuggestion = nil
            return
        }
        let httpsFirst = SettingsStore.shared.httpsFirst
        let engine = SettingsStore.shared.searchEngine
        let includeRemote = SettingsStore.shared.searchSuggestionsEnabled
        suggestionTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let items = await SuggestionService.shared.suggestions(
                for: trimmed,
                engine: engine,
                httpsFirst: httpsFirst,
                includeRemote: includeRemote
            )
            guard !Task.isCancelled, let self else { return }
            guard self.isAddressFocused,
                  self.urlText.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else { return }
            self.suggestions = items
            self.showSuggestions = !items.isEmpty
            self.selectedSuggestion = nil
        }
    }

    private func scheduleHideAfterBlur() {
        hideSuggestionsTask?.cancel()
        guard showSuggestions else { return }
        hideSuggestionsTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 170_000_000)
            guard !Task.isCancelled, let self else { return }
            self.showSuggestions = false
            self.selectedSuggestion = nil
        }
    }

    // MARK: Navigation state

    private func navigationStateDidChange(_ state: NavigationState) {
        latestNavState = state
        isLoading = state.isLoading
        progress = state.isLoading ? max(0.04, min(1, state.progress)) : 0

        if overlay == nil, hasCommittedPage {
            if !state.isLoading, let url = state.url, url.absoluteString != "about:blank" {
                if currentURL != url {
                    currentURL = url
                    if !isUserEditingAddress {
                        setAddressText(URLClassifier.displayString(for: url))
                    }
                }
            }
            if let rawTitle = state.title?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTitle.isEmpty {
                if title != rawTitle { title = rawTitle }
            }
        }
        refreshNavigationAvailability()
    }

    private func refreshNavigationAvailability() {
        if overlay != nil {
            canGoBack = overlayReturnsToPage && hasCommittedPage
            canGoForward = false
        } else {
            canGoBack = webView?.canGoBack ?? latestNavState.canGoBack
            canGoForward = webView?.canGoForward ?? latestNavState.canGoForward
        }
    }

    private func displayHost(for url: URL) -> String {
        var host = url.host ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
        let scheme = url.scheme?.lowercased() ?? ""

        if isMainFrame {
            if navigationAction.shouldPerformDownload {
                decisionHandler(.cancel)
                showUnsupportedOverlay(scheme: "download", input: url.absoluteString)
                return
            }
            guard scheme == "http" || scheme == "https" else {
                decisionHandler(.cancel)
                if scheme == "about" { return }
                showUnsupportedOverlay(scheme: scheme.isEmpty ? "unknown" : scheme, input: url.absoluteString)
                return
            }
            if SecurityManager.shared.isMalicious(host: url.host ?? "") {
                decisionHandler(.cancel)
                showMaliciousOverlay(url: url, isTyped: false)
                return
            }
            if navigationAction.targetFrame == nil {
                decisionHandler(.cancel)
                DispatchQueue.main.async { [weak self] in
                    self?.startLoad(url: url)
                }
                return
            }
            // Redirect desktop YouTube navigations (links, redirects, history)
            // into the lightweight mobile page before a heavy WebContent loads.
            if SettingsStore.shared.memorySaverEnabled, let lite = LiteVideo.liteURL(for: url) {
                decisionHandler(.cancel)
                DispatchQueue.main.async { [weak self] in
                    self?.startLoad(url: lite)
                }
                return
            }
            syncUserAgent(for: url)
            prepareForMainFrameNavigation(to: url)
            decisionHandler(.allow)
        } else {
            if scheme == "http" || scheme == "https",
               SecurityManager.shared.isMalicious(host: url.host ?? "") {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }

    private func prepareForMainFrameNavigation(to url: URL) {
        overlay = nil
        overlayReturnsToPage = false
        failedURL = nil
        pendingURL = url
        if !isUserEditingAddress {
            setAddressText(URLClassifier.displayString(for: url))
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        // A new main-frame document replaces every frame's media observer.
        clearPlayingMedia(notify: true)
        isLoading = true
        if progress < 0.06 { progress = 0.06 }
        refreshNavigationAvailability()
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        if let url = webView.url, url.absoluteString != "about:blank" {
            syncUserAgent(for: url)
            pendingURL = url
            if !isUserEditingAddress {
                setAddressText(URLClassifier.displayString(for: url))
            }
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hasCommittedPage = true
        if let url = webView.url, url.absoluteString != "about:blank" {
            syncUserAgent(for: url)
            currentURL = url
            pendingURL = nil
            if !isUserEditingAddress {
                setAddressText(URLClassifier.displayString(for: url))
            }
            if title == "New Tab" || title.isEmpty {
                title = displayHost(for: url)
            }
            SuggestionService.shared.record(urlString: url.absoluteString)
        }
        overlay = nil
        overlayReturnsToPage = false
        refreshNavigationAvailability()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        hasCommittedPage = true
        isLoading = false
        progress = 0
        crashRecoveryAttempts = 0
        if let url = webView.url, url.absoluteString != "about:blank" {
            syncUserAgent(for: url)
            currentURL = url
            if !isUserEditingAddress {
                setAddressText(URLClassifier.displayString(for: url))
            }
            let pageTitle = webView.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            title = pageTitle.isEmpty ? displayHost(for: url) : pageTitle
            SuggestionService.shared.record(urlString: url.absoluteString)
        }
        overlay = nil
        overlayReturnsToPage = false
        refreshNavigationAvailability()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if SecurityManager.isIgnorableNavigationError(nsError) { return }
        handleFailure(nsError)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if SecurityManager.isIgnorableNavigationError(nsError) { return }
        handleFailure(nsError)
    }

    private func handleFailure(_ error: NSError) {
        let priorPageAvailable = hasCommittedPage && webView?.url != nil
        let attempted = pendingURL ?? webView?.url ?? failedURL
        failedURL = attempted ?? failedURL
        overlayReturnsToPage = priorPageAvailable
        isLoading = false
        progress = 0
        pendingURL = nil

        let urlString = attempted?.absoluteString ?? ""
        let host = attempted?.host ?? ""
        if attempted != nil, !isUserEditingAddress {
            setAddressText(URLClassifier.displayString(for: attempted!))
        }

        if SecurityManager.isCertificateError(error) {
            if SettingsStore.shared.detailedTLSWarnings {
                overlay = .tlsFailure(url: urlString, host: host, detail: error.localizedDescription)
            } else {
                overlay = .loadFailure(
                    url: urlString,
                    title: "This page couldn’t be opened",
                    message: "A secure connection to this site couldn’t be established. Check the address and try again.",
                    detail: ""
                )
            }
        } else {
            let friendly = SecurityManager.friendlyFailure(for: error)
            overlay = .loadFailure(
                url: urlString,
                title: friendly.title,
                message: friendly.message,
                detail: "\(error.localizedDescription) (\(error.domain) \(error.code))"
            )
        }
        refreshNavigationAvailability()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if crashRecoveryAttempts < 1, hasCommittedPage, overlay == nil {
            crashRecoveryAttempts += 1
            MemoryManager.shared.recordProcessTermination()
            isLoading = true
            progress = 0.08
            webView.reload()
            return
        }
        let url = currentURL?.absoluteString ?? webView.url?.absoluteString ?? ""
        failedURL = currentURL ?? webView.url
        overlayReturnsToPage = false
        overlay = .crashed(url: url)
        isLoading = false
        progress = 0
        refreshNavigationAvailability()
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // Never bypass certificate validation. System handling covers server
        // trust and standard HTTP authentication challenges.
        completionHandler(.performDefaultHandling, nil)
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https", !SecurityManager.shared.isMalicious(host: url.host ?? "") {
            DispatchQueue.main.async { [weak self] in self?.startLoad(url: url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = "This page says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "This page says"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        completionHandler(alert.runModal() == .alertFirstButtonReturn)
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = "This page asks"
        alert.informativeText = prompt
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        let response = alert.runModal()
        completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil)
    }
}

// MARK: - Media activity bridge

/// Weak script-message bridge for the tiny media observer script. Keeping the
/// proxy weak avoids the retain cycle WKUserContentController would otherwise
/// create between a tab and its own web view configuration.
private final class MediaActivityHandler: NSObject, WKScriptMessageHandler {
    weak var tab: BrowserTab?

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        var playing = false
        var frame = "main"
        if let body = message.body as? [String: Any] {
            if let value = body["playing"] as? Bool {
                playing = value
            } else if let number = body["playing"] as? NSNumber {
                playing = number.boolValue
            }
            if let id = body["frame"] as? String, !id.isEmpty {
                frame = id
            }
        } else if let value = message.body as? Bool {
            playing = value
        } else if let number = message.body as? NSNumber {
            playing = number.boolValue
        }
        DispatchQueue.main.async { [weak self] in
            self?.tab?.mediaActivityDidChange(playing, frame: frame)
        }
    }
}
