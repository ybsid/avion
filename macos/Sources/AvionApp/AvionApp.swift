import AppKit
import Carbon.HIToolbox
import SwiftUI

private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let hotkey = HotkeyManager()
    private let backend = BackendLauncher()
    private var panel: NSPanel?
    private var setupWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var liquidGlassItem: NSMenuItem?
    private var lastEscTime: Date = .distantPast
    private var globalKeyMonitor: Any?
    private var localKeyMonitor: Any?
    private var appActivateObserver: Any?
    static var lastExternalApp: NSRunningApplication?
    static weak var sharedPanel: NSPanel?
    static var orbAlignedToTrailingEdge: Bool = false

    static func yieldFocusToLastApp() {
        if let app = lastExternalApp, !app.isTerminated {
            if #available(macOS 14.0, *) {
                NSApp.yieldActivation(to: app)
            }
            app.activate(options: [])
        }
        NSApp.keyWindow?.resignKey()
    }

    private func needsInitialSetup() -> Bool {
        if UserDefaults.standard.bool(forKey: "avion.setupComplete") {
            return false
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let appSupportVenv = "\(home)/Library/Application Support/Avion/backend-venv/bin/uvicorn"
        let devVenv = "\(home)/avion/backend/.venv/bin/uvicorn"
        if FileManager.default.isExecutableFile(atPath: appSupportVenv)
            || FileManager.default.isExecutableFile(atPath: devVenv) {
            UserDefaults.standard.set(true, forKey: "avion.setupComplete")
            return false
        }
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let front = NSWorkspace.shared.frontmostApplication,
           front.bundleIdentifier != Bundle.main.bundleIdentifier {
            Self.lastExternalApp = front
        }
        appActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            Task { @MainActor in
                Self.lastExternalApp = app
            }
        }
        setupMenuBar()
        setupDoubleEscapeStop()

        hotkey.registerOptionSpace { [weak self] in
            self?.togglePanel()
        }
        hotkey.registerPushToTalk(
            onPress: { [weak self] in
                if let p = self?.panel, !p.isVisible {
                    p.orderFrontRegardless()
                }
                NotificationCenter.default.post(name: NSNotification.Name("AvionPushToTalkDown"), object: nil)
            },
            onRelease: {
                NotificationCenter.default.post(name: NSNotification.Name("AvionPushToTalkUp"), object: nil)
            }
        )

        if needsInitialSetup() {
            openSetupWizard()
        } else {
            setupPanel()
            Task {
                await backend.ensureRunning()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        backend.stop()
        if let m = globalKeyMonitor { NSEvent.removeMonitor(m) }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m) }
    }

    private func setupPanel() {
        let hosting = NSHostingController(rootView: ContentView())
        let p = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 64),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = false
        p.setFrameAutosaveName("AvionFloatingPanel")
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        p.contentViewController = hosting

        if p.frame.origin == .zero, let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.midX - 290, y: f.maxY - 220))
        }
        p.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel = p
        Self.sharedPanel = p
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: "Avion")
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Show / Hide Avion  (⌥ Space)", action: #selector(togglePanelAction), keyEquivalent: ""))
        menu.addItem(.separator())

        let settingsMenu = NSMenu(title: "Settings")
        if UserDefaults.standard.object(forKey: "avion.liquidGlass") == nil {
            UserDefaults.standard.set(true, forKey: "avion.liquidGlass")
        }
        let glassItem = NSMenuItem(title: "Liquid Glass", action: #selector(toggleLiquidGlassAction), keyEquivalent: "")
        glassItem.state = UserDefaults.standard.bool(forKey: "avion.liquidGlass") ? .on : .off
        settingsMenu.addItem(glassItem)
        liquidGlassItem = glassItem
        settingsMenu.addItem(.separator())
        settingsMenu.addItem(NSMenuItem(title: "Restart Backend", action: #selector(restartBackendAction), keyEquivalent: ""))
        settingsMenu.addItem(NSMenuItem(title: "Run Setup Wizard…", action: #selector(openSetupWizardAction), keyEquivalent: ""))
        settingsMenu.addItem(NSMenuItem(title: "Screen Recording Permissions…", action: #selector(openScreenPerms), keyEquivalent: ""))
        settingsMenu.addItem(NSMenuItem(title: "Accessibility Permissions…", action: #selector(openAxPerms), keyEquivalent: ""))
        settingsMenu.addItem(NSMenuItem(title: "Open Avion Folder", action: #selector(openAvionFolder), keyEquivalent: ""))
        let settingsItem = NSMenuItem(title: "Settings", action: nil, keyEquivalent: "")
        settingsItem.submenu = settingsMenu
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Avion", action: #selector(quitAction), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    private func setupDoubleEscapeStop() {
        let handler: (NSEvent) -> Void = { [weak self] event in
            guard event.keyCode == UInt16(kVK_Escape) else { return }
            let now = Date()
            if now.timeIntervalSince(self?.lastEscTime ?? .distantPast) < 0.45 {
                self?.lastEscTime = .distantPast
                Task { @MainActor in
                    await self?.emergencyStop()
                }
            } else {
                self?.lastEscTime = now
            }
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: handler)
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { ev in
            handler(ev)
            return ev
        }
    }

    private func emergencyStop() async {
        guard let url = URL(string: "http://127.0.0.1:8765/tasks/clear-active") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        AvionAuth.attach(to: &req)
        _ = try? await URLSession.shared.data(for: req)
    }

    @objc private func togglePanelAction() { togglePanel() }
    @objc private func toggleLiquidGlassAction() {
        let next = !UserDefaults.standard.bool(forKey: "avion.liquidGlass")
        UserDefaults.standard.set(next, forKey: "avion.liquidGlass")
        liquidGlassItem?.state = next ? .on : .off
    }
    @objc private func restartBackendAction() { Task { await backend.restart(); NotificationCenter.default.post(name: NSNotification.Name("AvionRefreshHealth"), object: nil) } }
    @objc private func openSetupWizardAction() { openSetupWizard() }

    private func openSetupWizard() {
        if let win = setupWindow {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = SetupView { [weak self] in
            guard let self else { return }
            self.setupWindow?.close()
            self.setupWindow = nil
            if self.panel == nil {
                self.setupPanel()
            } else {
                self.panel?.makeKeyAndOrderFront(nil)
            }
            Task {
                await self.backend.ensureRunning()
            }
        }
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 480),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Avion Setup"
        win.center()
        win.isReleasedWhenClosed = false
        win.contentViewController = hosting
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        setupWindow = win
    }
    @objc private func openScreenPerms() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
    @objc private func openAxPerms() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func openAvionFolder() {
        NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("avion"))
    }
    @objc private func quitAction() { NSApp.terminate(nil) }

    private func togglePanel() {
        guard let panel else { return }
        if !panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(name: NSNotification.Name("AvionExpandCommandBar"), object: nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            NotificationCenter.default.post(name: NSNotification.Name("AvionToggleCommandBar"), object: nil)
        }
    }
}

@main
struct AvionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    var body: some Scene {
        WindowGroup {
            EmptyView()
        }
        .defaultSize(width: 0, height: 0)
        .windowStyle(.hiddenTitleBar)
    }
}
