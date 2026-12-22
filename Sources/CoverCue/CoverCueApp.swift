import AppKit
import Combine
import SwiftUI

@main
struct CoverCueApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            if let controller = appDelegate.controller { SilverSettingsView(controller: controller) }
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("设置…") { appDelegate.showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem!
    private var window: NSWindow!
    fileprivate var controller: MusicController!
    private var minimizedLyricTouchBar: MinimizedLyricTouchBar!
    private var settingsWindow: NSWindow?
    private var initialWindow: AnyCancellable?
    private var fullscreenObservers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        controller = MusicController()
        minimizedLyricTouchBar = MinimizedLyricTouchBar(controller: controller)
        makeStatusItem()
        makeMainWindow()
        fullscreenObservers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didEnterFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.controller.setCoverFullscreen(true) }
        })
        fullscreenObservers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didExitFullScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.controller.setCoverFullscreen(false) }
        })
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Leave system permission prompts visible until the library has loaded.
        initialWindow = controller.$albums.first { !$0.isEmpty }
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                guard let self, !self.window.styleMask.contains(.fullScreen),
                      !self.window.isMiniaturized, self.window.isVisible else { return }
                self.window.toggleFullScreen(nil)
            }
        DispatchQueue.main.async { [weak self] in
            self?.installSettingsMenuItem()
            self?.controller.loadLibrary()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        installSettingsMenuItem()
        controller?.recheckLibraryAccessOnActivation()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if window.isMiniaturized { window.deminiaturize(nil) }
        if !hasVisibleWindows {
            window.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdown()
        fullscreenObservers.forEach(NotificationCenter.default.removeObserver)
    }

    func windowDidMiniaturize(_ notification: Notification) {
        controller.setWindowMinimized(true)
        minimizedLyricTouchBar.refresh()
        NSApp.touchBar = minimizedLyricTouchBar.bar
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        controller.setWindowMinimized(false)
        (window as? CoverCueWindow)?.restoreTouchBarCovers()
        NSApp.touchBar = nil
    }

    private func makeStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "opticaldisc", accessibilityDescription: "Silver")
            button.image?.isTemplate = true
            button.toolTip = "Silver — Apple Music 专辑封面墙"
        }

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(NSMenuItem(title: "隐藏窗口", action: #selector(toggleWindow), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "窗口保持置顶", action: #selector(toggleAlwaysOnTop), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "重新读取资料库", action: #selector(reloadLibrary), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "退出 Silver", action: #selector(quit), keyEquivalent: "q"))
        for item in menu.items where item.action != nil {
            item.target = self
        }
        statusItem.menu = menu
    }

    private func makeMainWindow() {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let frame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1040, height: 760)
        window = CoverCueWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        window.title = "Silver \(version)"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentMinSize = NSSize(width: 720, height: 440)
        window.collectionBehavior = [.fullScreenPrimary]
        window.delegate = self
        (window as? CoverCueWindow)?.configureTouchBar(for: controller)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSHostingView(rootView: LibraryWindowView(controller: controller))
        window.setFrame(frame, display: false)
    }

    func window(_ window: NSWindow, willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions) -> NSApplication.PresentationOptions {
        proposedOptions.subtracting([.hideMenuBar, .hideDock]).union([.autoHideMenuBar, .autoHideDock])
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.items[0].title = window.isVisible ? "隐藏窗口" : "显示窗口"
        menu.items[1].state = window.level == .floating ? .on : .off
    }

    @objc private func toggleWindow() {
        if window.isVisible {
            window.orderOut(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @objc private func toggleAlwaysOnTop() {
        window.level = window.level == .floating ? .normal : .floating
    }

    @objc private func reloadLibrary() {
        controller.loadLibrary()
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 505),
                                 styleMask: [.titled, .closable], backing: .buffered, defer: false)
            panel.title = "Silver 设置"
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.fullScreenAuxiliary]
            panel.contentView = NSHostingView(rootView: SilverSettingsView(controller: controller))
            panel.center()
            settingsWindow = panel
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func installSettingsMenuItem() {
        let mainMenu = NSApp.mainMenu ?? NSMenu()
        if NSApp.mainMenu == nil { NSApp.mainMenu = mainMenu }
        let appMenu: NSMenu
        if let existing = mainMenu.items.first?.submenu {
            appMenu = existing
        } else {
            let menu = NSMenu(title: "Silver")
            let parent = NSMenuItem(title: "Silver", action: nil, keyEquivalent: "")
            parent.submenu = menu
            mainMenu.insertItem(parent, at: 0)
            appMenu = menu
        }
        if let item = appMenu.items.first(where: {
            $0.keyEquivalent == "," || $0.title.contains("设置") ||
                $0.title.localizedCaseInsensitiveContains("settings")
        }) {
            item.title = "设置…"
            item.action = #selector(showSettings)
            item.target = self
            item.keyEquivalent = ","
            item.keyEquivalentModifierMask = [.command]
        } else {
            let item = NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: ",")
            item.target = self
            item.keyEquivalentModifierMask = [.command]
            appMenu.insertItem(item, at: min(1, appMenu.items.count))
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
