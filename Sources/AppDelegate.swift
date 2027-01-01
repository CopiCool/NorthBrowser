import AppKit
import SwiftUI
import Combine

// MARK: - Browser window

/// Main window subclass that lets the delegate keep the native traffic lights
/// aligned inside the 37pt Mock Pro tab strip on every resize and focus change.
final class BrowserWindow: NSWindow {
    var onChromeLayout: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        super.setFrame(frameRect, display: flag)
        onChromeLayout?()
    }

    override func becomeKey() {
        super.becomeKey()
        onChromeLayout?()
    }

    override func resignKey() {
        super.resignKey()
        onChromeLayout?()
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        super.makeKeyAndOrderFront(sender)
        onChromeLayout?()
        DispatchQueue.main.async { [weak self] in self?.onChromeLayout?() }
    }
}

// MARK: - AppDelegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var mainWindow: BrowserWindow?
    private var layoutObservers: [NSObjectProtocol] = []
    private var themeCancellable: AnyCancellable?
    private var chromeCancellable: AnyCancellable?
    private var framelessCancellables = Set<AnyCancellable>()
    private var escapeMonitor: Any?
    private var mouseMonitor: Any?
    private var terminationInProgress = false

    // MARK: Lifecycle

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMainMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ThemeManager.shared.applyToApplication()
        MemoryManager.shared.start()
        ContentBlocker.shared.prepareAtLaunch()
        buildMainWindow()
        observeTheme()
        observeChromeMode()
        observeFramelessMode()

        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)

        // Frameless edge reveal: track pointer movement while the app is
        // active and toggle the chrome when it touches the left/top edge.
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { event in
            MainActor.assumeIsolated {
                guard FramelessMode.shared.isActive,
                      let window = self.mainWindow, window.isKeyWindow else { return }
                FramelessMode.shared.pointerMoved(to: event.locationInWindow, windowSize: window.frame.size)
            }
            return event
        }

        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 53 else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                let controller = BrowserController.shared
                if controller.isMenuOpen {
                    controller.closeMenu()
                    return true
                }
                if controller.isFloatingURLBarVisible {
                    controller.dismissFloatingURLBar()
                    return true
                }
                return false
            }
            return handled ? nil : event
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard SettingsStore.shared.clearDataOnQuit, !terminationInProgress else {
            return .terminateNow
        }
        terminationInProgress = true
        Task {
            await PrivacyManager.shared.clearPersistentDataForQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        for observer in layoutObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        layoutObservers.removeAll()
        BrowserController.shared.closeMenu()
    }

    // MARK: Main window

    private func buildMainWindow() {
        let controller = BrowserController.shared
        let palette = ThemeManager.shared.palette

        let root = BrowserView(controller: controller)
        let hosting = NSHostingController(rootView: root)

        let window = BrowserWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "North"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = false
        window.backgroundColor = palette.nsTabBarBackground
        window.minSize = NSSize(width: 720, height: 480)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.acceptsMouseMovedEvents = true
        hosting.view.wantsLayer = true
        window.contentViewController = hosting
        window.contentView?.wantsLayer = true
        window.delegate = self

        window.onChromeLayout = { [weak window] in
            guard let window else { return }
            Self.positionTrafficLights(in: window)
        }

        let autosaveName = "MinimalBrowserMainWindowMockPro"
        window.setFrameAutosaveName(autosaveName)
        if !window.setFrameUsingName(autosaveName) {
            window.setContentSize(NSSize(width: 1120, height: 720))
            window.center()
        }

        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didResizeNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didChangeScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.willEnterFullScreenNotification,
            NSWindow.willExitFullScreenNotification
        ]
        for name in names {
            let observer = center.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    guard let window else { return }
                    if name == NSWindow.willEnterFullScreenNotification || name == NSWindow.didEnterFullScreenNotification {
                        FullScreenState.shared.update(true)
                    } else if name == NSWindow.willExitFullScreenNotification || name == NSWindow.didExitFullScreenNotification {
                        FullScreenState.shared.update(false)
                    }
                    Self.positionTrafficLights(in: window)
                }
            }
            layoutObservers.append(observer)
        }

        mainWindow = window
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            Self.positionTrafficLights(in: window)
        }
    }

    private func observeTheme() {
        themeCancellable = ThemeManager.shared.$isDark
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let window = self?.mainWindow else { return }
                let palette = ThemeManager.shared.palette
                window.backgroundColor = palette.nsTabBarBackground
                Self.positionTrafficLights(in: window)
            }
    }

    private func observeChromeMode() {
        chromeCancellable = ChromeMode.shared.$chromeHidden
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let window = self?.mainWindow else { return }
                Self.positionTrafficLights(in: window)
            }
    }

    private func observeFramelessMode() {
        let store = SettingsStore.shared
        store.$framelessMode
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.framelessSettingChanged()
            }
            .store(in: &framelessCancellables)

        store.$browserLayout
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.framelessSettingChanged()
            }
            .store(in: &framelessCancellables)
    }

    private func framelessSettingChanged() {
        if FramelessMode.shared.isActive {
            FramelessMode.shared.revealTemporarily(seconds: 1.6)
        } else {
            FramelessMode.shared.reset()
        }
        if let window = mainWindow {
            Self.positionTrafficLights(in: window)
        }
    }

    @objc private func showAbout(_ sender: Any?) {
        AppInfo.presentAboutPanel()
    }

    /// Places the real AppKit close/minimize/zoom buttons on the tab-strip
    /// centerline at the Mock Pro positions (12pt dots at x = 12, 32, 52).
    /// The system buttons themselves are preserved, so hover glyphs, key-state
    /// dimming, accessibility and full-screen behavior keep working natively.
    static func positionTrafficLights(in window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let centersX = Metrics.trafficLightXs.map { $0 + Metrics.trafficLightDiameter / 2 }
        let centerFromTop = Metrics.tabBarHeight / 2
        let windowHeight = window.frame.height
        let hiddenByChromeMode = ChromeMode.shared.chromeHidden

        for (index, type) in buttons.enumerated() {
            guard let button = window.standardWindowButton(type),
                  let superview = button.superview else { continue }
            let size = button.frame.width > 0 ? button.frame.size : NSSize(width: 14, height: 14)
            let targetInWindow = NSPoint(x: centersX[index], y: windowHeight - centerFromTop)
            let targetInSuperview = superview.convert(targetInWindow, from: nil)
            let desired = NSRect(
                x: round(targetInSuperview.x - size.width / 2),
                y: round(targetInSuperview.y - size.height / 2),
                width: size.width,
                height: size.height
            )
            if button.frame.origin != desired.origin || button.frame.size != desired.size {
                button.translatesAutoresizingMaskIntoConstraints = true
                button.frame = desired
            }
            // Website full-screen hides the native traffic lights with the rest
            // of the chrome; they come back when normal chrome is restored.
            // Leave AppKit's own key-state dimming/enabling untouched.
            if button.isHidden != hiddenByChromeMode {
                button.isHidden = hiddenByChromeMode
            }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === mainWindow else { return }
        SettingsWindowController.shared.close()
        mainWindow = nil
        DispatchQueue.main.async {
            NSApp.terminate(nil)
        }
    }

    // MARK: Menu actions

    @objc private func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.open(section: .appearance)
    }

    @objc private func newTab(_ sender: Any?) {
        BrowserController.shared.newTabFromShortcut()
    }

    @objc private func optimizeMemory(_ sender: Any?) {
        Task { await BrowserController.shared.optimizeMemory() }
    }

    @objc private func newPrivateTab(_ sender: Any?) {
        BrowserController.shared.openNewPrivateTab()
    }

    @objc private func selectTabNumber(_ sender: Any?) {
        guard let item = sender as? NSMenuItem else { return }
        let index = item.tag > 0 ? item.tag - 1 : 0
        BrowserController.shared.selectTab(at: index)
    }

    @objc private func closeTab(_ sender: Any?) {
        BrowserController.shared.closeActiveTab()
    }

    @objc private func closeInactiveTabs(_ sender: Any?) {
        BrowserController.shared.closeInactiveTabs()
    }

    @objc private func goBack(_ sender: Any?) {
        BrowserController.shared.activeTab?.goBack()
    }

    @objc private func goForward(_ sender: Any?) {
        BrowserController.shared.activeTab?.goForward()
    }

    @objc private func reloadPage(_ sender: Any?) {
        BrowserController.shared.activeTab?.reloadOrStop()
    }

    @objc private func focusAddress(_ sender: Any?) {
        if ChromeMode.shared.chromeHidden {
            // There is no visible toolbar in website full-screen; reuse the
            // floating URL bar so ⌘L behaves consistently with ⌘T there.
            BrowserController.shared.presentFloatingURLBar()
        } else {
            if FramelessMode.shared.isActive {
                FramelessMode.shared.revealTemporarily(seconds: 2.6)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    BrowserController.shared.activeTab?.focusAddressBar()
                }
            } else {
                BrowserController.shared.activeTab?.focusAddressBar()
            }
        }
    }

    @objc private func toggleChromeMode(_ sender: Any?) {
        ChromeMode.shared.toggle()
    }

    @objc private func returnToBlank(_ sender: Any?) {
        BrowserController.shared.activeTab?.returnToBlank()
        BrowserController.shared.activeTab?.blurAddressBar()
    }

    @objc private func showPrivacySettings(_ sender: Any?) {
        SettingsWindowController.shared.open(section: .privacy)
    }

    // MARK: Menu validation

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let controller = BrowserController.shared
        let tab = controller.activeTab
        switch menuItem.action {
        case #selector(goBack(_:)):
            return tab?.canGoBack ?? false
        case #selector(goForward(_:)):
            return tab?.canGoForward ?? false
        case #selector(reloadPage(_:)):
            guard let tab else { return false }
            return tab.isLoading || tab.hasCommittedPage || tab.overlay != nil
        case #selector(focusAddress(_:)):
            return tab != nil
        case #selector(returnToBlank(_:)):
            return tab.map { !$0.isBlank } ?? false
        case #selector(selectTabNumber(_:)):
            let index = menuItem.tag - 1
            return index >= 0 && index < controller.tabs.count
        case #selector(closeTab(_:)):
            return tab != nil
        case #selector(closeInactiveTabs(_:)):
            return BrowserController.shared.inactiveTabCount > 0
        default:
            return true
        }
    }

    // MARK: Main menu

    private func menuItem(_ title: String, action: Selector?, key: String = "",
                          modifiers: NSEvent.ModifierFlags = [.command],
                          target: AnyObject? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty {
            item.keyEquivalentModifierMask = modifiers
        }
        item.target = target
        return item
    }

    private func buildMainMenu() -> NSMenu {
        let main = NSMenu(title: "Main Menu")

        // Application
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "North")
        appMenu.addItem(menuItem("About North", action: #selector(showAbout(_:)), target: self))
        appMenu.addItem(.separator())
        appMenu.addItem(menuItem("Settings…", action: #selector(showSettings(_:)), key: ",", target: self))
        appMenu.addItem(.separator())
        let servicesItem = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
        let servicesMenu = NSMenu(title: "Services")
        servicesItem.submenu = servicesMenu
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(servicesItem)
        appMenu.addItem(.separator())
        appMenu.addItem(menuItem("Hide North", action: #selector(NSApplication.hide(_:)), key: "h", target: NSApp))
        appMenu.addItem(menuItem("Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), key: "h", modifiers: [.command, .option], target: NSApp))
        appMenu.addItem(menuItem("Show All", action: #selector(NSApplication.unhideAllApplications(_:)), target: NSApp))
        appMenu.addItem(.separator())
        appMenu.addItem(menuItem("Quit North", action: #selector(NSApplication.terminate(_:)), key: "q", target: NSApp))
        appItem.submenu = appMenu
        main.addItem(appItem)

        // File
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(menuItem("New Tab", action: #selector(newTab(_:)), key: "t", target: self))
        fileMenu.addItem(menuItem("New Private Tab", action: #selector(newPrivateTab(_:)), key: "n", modifiers: [.command, .shift], target: self))
        fileMenu.addItem(.separator())
        fileMenu.addItem(menuItem("Close Tab", action: #selector(closeTab(_:)), key: "w", target: self))
        fileMenu.addItem(menuItem("Close Inactive Tabs", action: #selector(closeInactiveTabs(_:)), target: self))
        fileMenu.addItem(menuItem("Optimize Memory", action: #selector(optimizeMemory(_:)), target: self))
        fileMenu.addItem(menuItem("Close Window", action: #selector(NSWindow.performClose(_:)), key: "w", modifiers: [.command, .shift]))
        fileMenu.addItem(.separator())
        fileMenu.addItem(menuItem("Return to Blank Page", action: #selector(returnToBlank(_:)), key: "k", modifiers: [.command, .shift], target: self))
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        // Edit
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(menuItem("Undo", action: NSSelectorFromString("undo:"), key: "z"))
        editMenu.addItem(menuItem("Redo", action: NSSelectorFromString("redo:"), key: "z", modifiers: [.command, .shift]))
        editMenu.addItem(.separator())
        editMenu.addItem(menuItem("Cut", action: #selector(NSText.cut(_:)), key: "x"))
        editMenu.addItem(menuItem("Copy", action: #selector(NSText.copy(_:)), key: "c"))
        editMenu.addItem(menuItem("Paste", action: #selector(NSText.paste(_:)), key: "v"))
        editMenu.addItem(menuItem("Paste and Match Style", action: #selector(NSTextView.pasteAsPlainText(_:)), key: "v", modifiers: [.command, .shift, .option]))
        editMenu.addItem(menuItem("Delete", action: #selector(NSText.delete(_:))))
        editMenu.addItem(menuItem("Select All", action: #selector(NSText.selectAll(_:)), key: "a"))
        editMenu.addItem(.separator())
        editMenu.addItem(menuItem("Find…", action: #selector(NSTextView.performFindPanelAction(_:))))
        editItem.submenu = editMenu
        main.addItem(editItem)

        // View
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(menuItem("Back", action: #selector(goBack(_:)), key: "[", target: self))
        viewMenu.addItem(menuItem("Forward", action: #selector(goForward(_:)), key: "]", target: self))
        viewMenu.addItem(menuItem("Reload or Stop", action: #selector(reloadPage(_:)), key: "r", target: self))
        viewMenu.addItem(.separator())
        viewMenu.addItem(menuItem("Focus Address Bar", action: #selector(focusAddress(_:)), key: "l", target: self))
        viewMenu.addItem(menuItem("Toggle Website Full-Screen", action: #selector(toggleChromeMode(_:)), key: "f", target: self))
        viewMenu.addItem(.separator())
        viewMenu.addItem(menuItem("Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), key: "f", modifiers: [.command, .control]))
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        // History
        let historyItem = NSMenuItem()
        let historyMenu = NSMenu(title: "History")
        historyMenu.addItem(menuItem("Privacy & Data…", action: #selector(showPrivacySettings(_:)), target: self))
        historyItem.submenu = historyMenu
        main.addItem(historyItem)

        // Window
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        for index in 1...9 {
            let tabItem = menuItem("Tab \(index)", action: #selector(selectTabNumber(_:)), key: "\(index)", target: self)
            tabItem.tag = index
            windowMenu.addItem(tabItem)
        }
        windowMenu.addItem(.separator())
        windowMenu.addItem(menuItem("Minimize", action: #selector(NSWindow.performMiniaturize(_:)), key: "m"))
        windowMenu.addItem(menuItem("Zoom", action: #selector(NSWindow.performZoom(_:))))
        windowMenu.addItem(.separator())
        windowMenu.addItem(menuItem("Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), target: NSApp))
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        return main
    }
}
