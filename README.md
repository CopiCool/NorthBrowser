# North (native macOS)

A minimal, native macOS browser built with Swift + SwiftUI + WKWebView + AppKit.

## Build

```bash
./build.sh
```

The script locates the local macOS SDK, compiles every Swift source in
`Sources/` with `swiftc -sdk … -target arm64-apple-macosx15.0`, links
SwiftUI/AppKit/WebKit, and assembles `build/North.app`.

If you add or remove a file under `Sources/`, refresh the Xcode project with:

```bash
python3 tools/gen_pbxproj.py .
```

## Runtime layout

* `Sources/App.swift` — `@main` bootstrap that installs an `AppDelegate`.
* `Sources/AppDelegate.swift` — app lifecycle, main window, native traffic
  lights (hidden with the chrome in website full-screen), menus and shortcuts,
  Escape handling for the menu and the full-screen URL bar.
* `Sources/BrowserView.swift` — root browser view, Default layout, tab strip
  and chips, nav bar, URL bar, suggestions dropdown, shared tab workspace.
* `Sources/BrowserLayoutViews.swift` — Compact layout (single-row tabs +
  navigation + URL bar) and Vertical layout (collapsible icon/title sidebar).
* `Sources/LayoutSupport.swift` — window drag area, tab slide transitions,
  lightweight new-tab placeholder, floating full-screen URL bar, toast,
  favicon loader and sidebar favicon view.
* `Sources/BrowserController.swift` — tab collection, selection, closing,
  inactive-tab sleeping, floating URL bar flow, Optimize Memory, memory
  pressure reaction, layout/chrome coordination.
* `Sources/BrowserTab.swift` — per-tab `WKWebView` lifecycle (created lazily
  on first navigation), address bar state, media-playback observer, overlays,
  navigation/UI delegates, crash recovery.
* `Sources/ChromeMode.swift` — website full-screen (chrome hidden) state.
* `Sources/URLTextField.swift` — borderless `NSTextField` wrapper with focus
  and keyboard handling.
* `Sources/WKWebViewHost.swift` — `NSViewRepresentable` that swaps the hosted
  tab's `WKWebView` when the active tab or layout changes without reloading.
* `Sources/ContentBlocker.swift` — real `WKContentRuleList` blocking
  (ads, tracking, tracking scripts, threats).
* `Sources/MemoryManager.swift` — footprint, storage, memory pressure.
* `Sources/SettingsStore.swift`, `Sources/SettingsWindow.swift`,
  `Sources/SettingsControls.swift` — persisted settings and the Settings
  window (Appearance, Layout, Memory, Ad blocking, DNS & security, Privacy).
* `Sources/ThemeManager.swift`, `Sources/Design.swift` — dark/light/system
  palettes, Mock Pro metrics and motion curves.

## Features

* **Website full-screen (⌘F)** — hides the tab strip/sidebar and navigation
  bar by collapsing their frames (the views stay mounted), so the page fills
  the window without a `WKWebView` reload or scroll reset. Traffic lights hide
  with the chrome.
* **Floating URL bar (⌘T / ⌘L in website full-screen)** — a compact,
  auto-focused overlay at the top centre of the window over the current page.
  It does not resize the webpage or reveal the toolbar. Enter navigates by
  creating a new tab lazily; Escape or an empty submit dismisses it.
* **Three persisted layouts** — Settings → Layout switches between Default,
  Compact (tabs, navigation buttons and URL field in one row) and Vertical
  tabs (Arc-style sidebar with favicon, title, audio/sleep state, new-tab and
  collapse controls). Changing layouts keeps tabs and pages alive.
* **Chrome-style tab motion** — new tabs slide/fade in from the leading edge
  with ease-out curves, existing tabs reflow smoothly, and closing fades and
  slides out. Only transforms/opacity are animated.
* **Lazy tabs and audio-aware sleeping** — new empty tabs render a lightweight
  SwiftUI placeholder and do not allocate a `WKWebView`, configuration or data
  store until the first navigation. Background tabs are suspended after the
  configured delay (or on memory pressure), preserving URL, title and session
  data. Tabs with overlays, loading pages or playing media are skipped; a
  small injected observer aggregates `video`/`audio` playback per frame.
* **Optimize Memory** — available in the Mock Pro menu, File menu and
  Settings → Memory. Suspends eligible inactive tabs immediately, releases
  idle WebKit views, clears only in-memory caches, keeps the active tab fully
  operational, and reports what happened via a toast and the Memory pane.
* **Memory monitoring** — Settings → Memory shows total browser footprint,
  WebKit content/helper processes, active and suspended tab counts. WKWebView
  does not expose per-tab process memory. Snapshots refresh only when an
  action runs, memory pressure occurs, or the Memory pane is open.
* **Native scrolling** — web content uses WebKit's own `NSScrollView`/async
  scrolling with untouched trackpad gestures and momentum. No JavaScript wheel
  interception or smooth-scroll overrides are installed. The web view is
  layer-backed and uses autoresizing springs/struts so full-screen and layout
  changes avoid Auto Layout passes during animation; inactive background tabs
  use WebKit's `.suspend` scheduling policy.
* URL bar supports URLs and DuckDuckGo searches, debounced suggestions,
  keyboard navigation, Enter/Escape, loading progress, HTTPS/redirect
  handling, and invalid-address overlays.
* Settings via `⌘ ,` with custom controls; ad blocking, DNS diagnostics,
  cache/cookie/storage clearing, and memory/pressure monitoring.
* Dark/light/System theme support with smooth cross-fades.
* WebKit process termination is observed and crashed pages reload
  automatically.

## Release

See [RELEASE.md](RELEASE.md) for version and DMG location.

## Notes

* The local SDK is used because Xcode is not installed in this environment.
* Media detection is best-effort for HTML `<audio>`/`<video>` elements;
  WebKit exposes no public per-tab audio or memory API, so Web Audio,
  shadow-DOM media and hardware-muted playback cannot be detected.
* Downloads are not implemented by the app (unsupported navigations show an
  overlay), so there are no download tabs for sleep to protect.
