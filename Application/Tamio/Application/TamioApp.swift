//
//  TamioApp.swift
//  Tamio (macOS)
//
//  Pure AppKit application entry point, main menu bar, and lifecycle delegate.
//

import AppKit
import Combine
import MachineStatusView
import TamioDesign
import TamioModule
import TamioTerminal

@main
@MainActor
enum TamioMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}

/// The main window: its size, and how it is brought back.
enum MainWindow {
    static let id = "main"

    /// The smallest the window may be: Home's cards beside the inspector,
    /// Settings' three columns, and the whole sidebar with Settings clear of
    /// the bottom edge.
    static let minimumSize = CGSize(width: 960, height: 640)

    /// Between the sidebar panel and the window's edges.
    static let sidebarInset: CGFloat = 8
    /// From the window's leading edge to where the content starts while the
    /// sidebar is open.
    static let sidebarSpan: CGFloat = RX.sidebarWidth + sidebarInset * 2
    /// Top inset below the unified titlebar/toolbar.
    static let toolbarHeight: CGFloat = 52

    /// Brings the main window forward, reopening it if it was closed.
    @MainActor static func show() {
        MainWindowController.shared.showMainWindow()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set once at launch on the main thread; read there ever after.
    @MainActor private(set) static var shared: AppDelegate!
    private var cancellables = Set<AnyCancellable>()

    override init() {
        super.init()
        debugPrint("\(self) \(#function)")
        assert(AppDelegate.shared == nil, "duplicated init of AppDelegate")
        AppDelegate.shared = self
    }

    func applicationWillFinishLaunching(_: Notification) {
        #if DEBUG
            NSLog(CommandLine.arguments.joined(separator: "\n"))
        #endif
        // Before the store: it reads the master key as it loads.
        Mac.installLegacyKeyStore()
        _ = TamioStore.shared
        CloudSync.shared.preferences = SyncedSettings.all
        CloudSync.shared.start()
        // Every server card shows live status without opening a monitor.
        LiveStatusCenter.shared.start()
        PortForwardBackend.shared.reportProblem = { Dialogs.presentError(with: $0) }
        // Agents reach the servers through the MCP server (Settings › MCP).
        AgentBridge.shared.start()
        // Release builds look for new versions (Sparkle) once a day.
        UpdateCenter.shared.start()
        // Shared file-transfer core lives in TamioModule; register the
        // platform UI handler it delegates to.
        FileTransferInterface.uiHandler = MacFileTransferUIHandler()
        installMainMenu()
        NSLog("static main completed")
    }

    func applicationDidFinishLaunching(_: Notification) {
        AppearancePreference.applyStored()
        Mac.mayTerminate = { AppDelegate.shared.mayTerminate() }
        Mac.openApp = { MainWindow.show() }
        observeWindows()
        AppStatusItem.shared.start()
        MenubarTool.shared.restore()
        MainWindow.show()
        #if DEBUG
            if ProcessInfo.processInfo.environment["TAMIO_PREVIEW_TERMINAL"] != nil,
               let command = SSHCommandReader(command: "ssh demo@203.0.113.10")
            {
                AppRouter.shared.openTerminal(command: command)
                AppRouter.shared.route = .terminal(TerminalManager.shared.sessionContexts.last!.id)
            }
            if let categories = ProcessInfo.processInfo.environment["TAMIO_PREVIEW_SETTINGS"]?.split(separator: ",").map(String.init) {
                for (index, category) in categories.enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1 + Double(index) * 2) {
                        if category == "@terminal", let session = TerminalManager.shared.sessionContexts.last {
                            AppRouter.shared.route = .terminal(session.id)
                        } else {
                            AppRouter.shared.openSettings(category)
                        }
                    }
                }
            }
            if let pair = ProcessInfo.processInfo.environment["TAMIO_PREVIEW_EDIT"]?.split(separator: "=", maxSplits: 1).map(String.init), pair.count == 2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                    let old = ConfigBenchmark.value(pair[0])
                    ConfigBenchmark.edit(pair[0], pair[1])
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { ConfigBenchmark.edit(pair[0], old) }
                }
            }
            if ProcessInfo.processInfo.environment["TAMIO_PREVIEW_MENUBAR"] != nil {
                MenubarTool.shared.showPreview()
            }
            Bench.runIfRequested()
        #endif
    }

    func applicationSupportsSecureRestorableState(_: NSApplication) -> Bool { true }

    /// Closing the window leaves Tamio running in the background so MCP
    /// clients, port forwards and open terminals stay connected, and reopening
    /// the window is immediate. Only Quit terminates the process.
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { false }

    /// Open Tamio from the menu bar, or a click on the Dock icon, brings the
    /// window back when it was closed or minimized.
    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows || MainWindowController.shared.window?.isMiniaturized == true || Mac.mainWindow?.isMiniaturized == true {
            MainWindow.show()
        }
        return false
    }

    func applicationShouldTerminate(_: NSApplication) -> NSApplication.TerminateReply {
        if let mayTerminate = Mac.mayTerminate, !mayTerminate() { return .terminateCancel }
        return .terminateNow
    }

    func applicationWillTerminate(_: Notification) {
        AgentSocket.shared.stop()
    }

    /// Set once the user agreed to quit, so the quit that follows goes through.
    @MainActor private var quitConfirmed = false

    @MainActor func mayTerminate() -> Bool {
        if quitConfirmed { return true }
        guard !TerminalManager.shared.sessionContexts.isEmpty else { return true }
        if TamioStore.shared.disableConformation {
            TerminalManager.shared.closeAll()
            return true
        }
        Dialogs.requiresConfirmation(
            message: String(localized: "Quit Tamio?"),
            informative: String(localized: "Open terminal sessions will be closed."),
            confirmTitle: String(localized: "Quit"),
            destructive: true
        ) { confirmed in
            guard confirmed else { return }
            MainActor.assumeIsolated {
                self.quitConfirmed = true
                TerminalManager.shared.closeAll()
                Mac.terminate()
            }
        }
        return false
    }

    // MARK: - Main Menu Bar (Pure AppKit)

    private func installMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "Tamio")
        appMenu.addItem(RXMenuItem(title: String(localized: "About Tamio")) { Mac.showAbout() })
        if UpdateCenter.shared.isSupported {
            appMenu.addItem(RXMenuItem(title: String(localized: "Check for Updates…")) { UpdateCenter.shared.checkNow() })
        }
        appMenu.addItem(.separator())
        appMenu.addItem(RXMenuItem(title: String(localized: "Settings…"), keyEquivalent: ",", modifiers: .command) {
            MainWindow.show()
            AppRouter.shared.openSettings()
        })
        appMenu.addItem(.separator())
        let servicesMenu = NSMenu(title: String(localized: "Services"))
        let servicesItem = NSMenuItem(title: String(localized: "Services"), action: nil, keyEquivalent: "")
        servicesItem.submenu = servicesMenu
        appMenu.addItem(servicesItem)
        NSApp.servicesMenu = servicesMenu
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "Hide Tamio"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: String(localized: "Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: String(localized: "Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: String(localized: "Quit Tamio"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // File menu
        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: String(localized: "File"))
        fileMenu.addItem(RXMenuItem(title: String(localized: "New Server…"), keyEquivalent: "n", modifiers: [.command, .shift]) {
            MainWindow.show()
            AppRouter.shared.presentNewServer = true
        })
        fileMenu.addItem(RXMenuItem(title: String(localized: "Open Terminals…"), keyEquivalent: "t", modifiers: [.command, .shift]) {
            MainWindow.show()
            AppRouter.shared.openTerminals()
        })
        fileMenu.addItem(RXMenuItem(title: String(localized: "New Local Terminal"), keyEquivalent: "t", modifiers: .command) {
            MainWindow.show()
            AppRouter.shared.openLocalTerminal()
        })
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: String(localized: "Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        mainMenu.addItem(fileItem)

        // Edit menu
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: String(localized: "Edit"))
        editMenu.addItem(withTitle: String(localized: "Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: String(localized: "Redo"), action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        editMenu.addItem(RXMenuItem(title: String(localized: "Find…"), keyEquivalent: "f", modifiers: .command) {
            MainWindowController.shared.focusSearchField()
        })
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // View menu
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: String(localized: "View"))
        viewMenu.addItem(RXMenuItem(title: String(localized: "Toggle Sidebar"), keyEquivalent: "s", modifiers: [.control, .command]) {
            MainWindow.show()
            AppRouter.shared.toggleSidebar()
        })
        viewMenu.addItem(.separator())
        viewMenu.addItem(RXMenuItem(title: String(localized: "Home"), keyEquivalent: "1", modifiers: .command) {
            MainWindow.show(); AppRouter.shared.route = .home
        })
        viewMenu.addItem(RXMenuItem(title: String(localized: "Servers"), keyEquivalent: "2", modifiers: .command) {
            MainWindow.show(); AppRouter.shared.route = .servers
        })
        viewMenu.addItem(RXMenuItem(title: String(localized: "Identities"), keyEquivalent: "3", modifiers: .command) {
            MainWindow.show(); AppRouter.shared.route = .identities
        })
        viewMenu.addItem(RXMenuItem(title: String(localized: "Snippets"), keyEquivalent: "4", modifiers: .command) {
            MainWindow.show(); AppRouter.shared.route = .snippets
        })
        viewMenu.addItem(RXMenuItem(title: String(localized: "Port Forward"), keyEquivalent: "5", modifiers: .command) {
            MainWindow.show(); AppRouter.shared.route = .portForward
        })
        viewMenu.addItem(.separator())
        let fullScreen = viewMenu.addItem(withTitle: String(localized: "Toggle Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        // Window menu
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: String(localized: "Window"))
        windowMenu.addItem(withTitle: String(localized: "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: String(localized: "Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(RXMenuItem(title: String(localized: "Main Window"), keyEquivalent: "0", modifiers: .command) {
            MainWindow.show()
        })
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: String(localized: "Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    // MARK: - Window lifecycle and background residency

    private func observeWindows() {
        let center = NotificationCenter.default
        center.publisher(for: NSWindow.didBecomeKeyNotification)
            .sink { [weak self] notification in
                guard let window = notification.object as? NSWindow, Mac.isOrdinaryWindow(window) else { return }
                self?.windowDidAppear()
            }
            .store(in: &cancellables)

        center.publisher(for: NSWindow.didDeminiaturizeNotification)
            .sink { [weak self] notification in
                guard let window = notification.object as? NSWindow, Mac.isOrdinaryWindow(window) else { return }
                self?.windowDidAppear()
            }
            .store(in: &cancellables)

        center.publisher(for: NSWindow.willCloseNotification)
            .sink { [weak self] notification in
                guard let self, let window = notification.object as? NSWindow, Mac.isOrdinaryWindow(window) else { return }
                if !Mac.hasVisibleWindow(excluding: window) {
                    self.enterBackgroundResidency(closing: window)
                }
                DispatchQueue.main.async { [weak self] in
                    self?.updateWindowStatus()
                }
            }
            .store(in: &cancellables)

        TransferQueue.shared.$jobs
            .sink { [weak self] _ in
                guard let self, !Mac.hasVisibleWindow, TransferQueue.shared.active.isEmpty else { return }
                FileTransferManager.shared.closeAll()
            }
            .store(in: &cancellables)
    }

    func windowDidAppear() {
        LiveStatusCenter.shared.setWindowVisible(true)
        updateWindowStatus()
    }

    private var hasMenubarPresence: Bool {
        AppStatusItem.shared.isInstalled || MenubarTool.shared.hasCat
    }

    private func enterBackgroundResidency(closing: NSWindow?) {
        for context in TerminalManager.shared.sessionContexts {
            context.termInterface.setActive(false)
        }
        LiveStatusCenter.shared.setWindowVisible(false)
        MonitorCenter.shared.closeAll()
        if TransferQueue.shared.active.isEmpty {
            FileTransferManager.shared.closeAll()
        }
        Mac.setAccessory(!Mac.hasVisibleWindow(excluding: closing) && hasMenubarPresence)
    }

    func updateWindowStatus() {
        let visible = Mac.hasVisibleWindow
        LiveStatusCenter.shared.setWindowVisible(visible)
        Mac.setAccessory(!visible && hasMenubarPresence)
    }
}
