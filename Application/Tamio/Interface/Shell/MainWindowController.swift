//
//  MainWindowController.swift
//  Tamio (macOS)
//
//  Pure AppKit main window: native NSToolbar, fixed frosted sidebar panel,
//  hardware-animated sliding content column (no SwiftUI .mask offscreen pass),
//  and persistent session NSViewControllers that freeze while hidden.
//

import AppKit
import Combine
import MachineStatusView
import QuartzCore
import TamioDesign
import TamioModule

/// Contract implemented by every native AppKit page hosted in `MainWindowController`.
@MainActor
protocol TamioPageController: AnyObject {
    /// Leading toolbar view (e.g. Home group switcher).
    var toolbarLeadingView: NSView? { get }
    /// Center toolbar view (e.g. ServerToolSwitcher: Terminal · Files · Monitor).
    var toolbarCenterView: NSView? { get }
    /// Trailing plain toolbar buttons (before primary action & search).
    var toolbarTrailingItems: [NSToolbarItem] { get }
    /// Primary accent capsule ("+ New") in toolbar.
    var toolbarPrimaryAction: TamioPrimaryAction? { get }
    /// Search field in toolbar.
    var toolbarSearchConfig: TamioSearchConfig? { get }

    func pageDidBecomeActive()
    func pageDidBecomeInactive()
    func pageWillAnimateSidebar(opening: Bool)
    func pageDidFinishSidebarAnimation()
}

extension TamioPageController {
    var toolbarLeadingView: NSView? { nil }
    var toolbarCenterView: NSView? { nil }
    var toolbarTrailingItems: [NSToolbarItem] { [] }
    var toolbarPrimaryAction: TamioPrimaryAction? { nil }
    var toolbarSearchConfig: TamioSearchConfig? { nil }
    func pageDidBecomeActive() {}
    func pageDidBecomeInactive() {}
    func pageWillAnimateSidebar(opening _: Bool) {}
    func pageDidFinishSidebarAnimation() {}
}

struct TamioPrimaryAction {
    let title: String
    let systemImage: String
    let tooltip: String
    let action: () -> Void

    init(_ title: String, systemImage: String, tooltip: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.tooltip = tooltip ?? title
        self.action = action
    }
}

struct TamioSearchConfig {
    let placeholder: String
    let initialText: String
    let onChange: (String) -> Void
}

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    static let shared = MainWindowController()

    private let rootView = NSView()
    private let windowBackdrop = RXAppKitBackdropView()
    private let sidebarController = SidebarViewController()
    private let detailContainer = NSView()
    private let pageHost = NSView()

    private var sidebarLeadingConstraint: NSLayoutConstraint!
    private var detailLeadingConstraint: NSLayoutConstraint!
    private(set) var isAnimatingSidebar = false
    var currentSidebarWidth: CGFloat {
        detailContainer.layer?.presentation()?.frame.minX ?? detailContainer.frame.minX
    }
    private var hudView: RXProgressHUDView?
    private var serverEditorScrim: NSView?
    private var serverEditorController: NSViewController?

    // Mounted page controllers (cached & frozen when inactive for instant <5ms switching)
    private var placeControllers: [Route: NSViewController] = [:]
    private var settingsController: NSViewController?
    private var terminalControllers: [UUID: NSViewController] = [:]
    private var transferControllers: [UUID: NSViewController] = [:]
    private var monitorControllers: [UUID: NSViewController] = [:]
    private var currentActiveController: NSViewController?

    // Native NSToolbar state
    private let toolbarIdentifier = NSToolbar.Identifier("TamioMainToolbar")
    private var toolbarItemIdentifiers: [NSToolbarItem.Identifier] = []
    private var dynamicToolbarItems: [NSToolbarItem.Identifier: NSToolbarItem] = [:]
    private var activeSearchField: RXAppKitSearchField?
    private weak var activeLeadingHost: ToolbarLeadingAlignedHost?
    private weak var activeCenterHost: ToolbarCenterAlignedHost?

    private var cancellables = Set<AnyCancellable>()
    private var didCheckAgreement = false

    private enum ToolbarID {
        static let sidebarToggle = NSToolbarItem.Identifier("tamio.sidebarToggle")
        static let leadingCustom = NSToolbarItem.Identifier("tamio.leading")
        static let centerCustom = NSToolbarItem.Identifier("tamio.center")
        static let primaryAction = NSToolbarItem.Identifier("tamio.primary")
        static let searchField = NSToolbarItem.Identifier("tamio.search")
    }

    private init() {
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: style,
            backing: .buffered,
            defer: false
        )
        window.title = "Tamio"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.minSize = MainWindow.minimumSize
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("TamioMainWindow")
        if window.frame.size.width < MainWindow.minimumSize.width || window.frame.size.height < MainWindow.minimumSize.height {
            window.setContentSize(NSSize(width: 1280, height: 800))
        }
        window.center()

        super.init(window: window)
        window.delegate = self

        setupHierarchy()
        setupToolbar()
        bindState()
        applyRoute(AppRouter.shared.route, animated: false)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func showMainWindow() {
        guard let window else { return }
        // Switch back to .regular before showing the window so macOS restores
        // the Dock icon and brings the window cleanly to the front.
        let wasAccessory = NSApp.activationPolicy() != .regular
        if wasAccessory { Mac.setAccessory(false) }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        } else if !window.isVisible {
            showWindow(nil)
        }
        Mac.activate(window: window, wasAccessory: wasAccessory)
        AppDelegate.shared?.windowDidAppear()
        (currentActiveController as? TamioPageController)?.pageDidBecomeActive()
        checkAgreementIfNeeded()
    }

    func focusSearchField() {
        activeSearchField?.focus()
    }

    // MARK: - View Hierarchy

    private func setupHierarchy() {
        guard let window else { return }
        rootView.frame = window.contentLayoutRect
        rootView.autoresizingMask = [.width, .height]
        rootView.wantsLayer = true
        rootView.layer?.masksToBounds = true
        window.contentView = rootView

        windowBackdrop.frame = rootView.bounds
        windowBackdrop.autoresizingMask = [.width, .height]
        rootView.addSubview(windowBackdrop)

        // Sidebar panel slides cleanly off the leading edge in 1:1 lockstep with
        // detailContainer — zero overlap, zero double-glass seam flicker.
        let sidebarView = sidebarController.view
        sidebarView.translatesAutoresizingMaskIntoConstraints = false
        sidebarView.wantsLayer = true
        rootView.addSubview(sidebarView)

        let open = AppRouter.shared.sidebarOpen
        sidebarLeadingConstraint = sidebarView.leadingAnchor.constraint(
            equalTo: rootView.leadingAnchor,
            constant: open ? 0 : -MainWindow.sidebarSpan
        )

        NSLayoutConstraint.activate([
            sidebarView.topAnchor.constraint(equalTo: rootView.topAnchor),
            sidebarLeadingConstraint,
            sidebarView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
            sidebarView.widthAnchor.constraint(equalToConstant: MainWindow.sidebarSpan),
        ])

        // Sliding detail column beside the sidebar (transparent over single windowBackdrop)
        detailContainer.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.wantsLayer = true
        rootView.addSubview(detailContainer)

        pageHost.translatesAutoresizingMaskIntoConstraints = false
        detailContainer.addSubview(pageHost)

        detailLeadingConstraint = detailContainer.leadingAnchor.constraint(
            equalTo: rootView.leadingAnchor,
            constant: open ? MainWindow.sidebarSpan : 0
        )

        NSLayoutConstraint.activate([
            detailContainer.topAnchor.constraint(equalTo: rootView.topAnchor),
            detailLeadingConstraint,
            detailContainer.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            detailContainer.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),

            pageHost.topAnchor.constraint(equalTo: detailContainer.topAnchor),
            pageHost.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor),
            pageHost.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor),
            pageHost.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor),
        ])

        sidebarView.isHidden = !open
    }

    // MARK: - Native NSToolbar

    private func setupToolbar() {
        let toolbar = NSToolbar(identifier: toolbarIdentifier)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        window?.toolbar = toolbar
    }

    func rebuildToolbar(for controller: NSViewController?) {
        guard let toolbar = window?.toolbar else { return }
        dynamicToolbarItems.removeAll()
        activeSearchField = nil
        activeLeadingHost = nil
        activeCenterHost = nil

        var ids: [NSToolbarItem.Identifier] = [ToolbarID.sidebarToggle]

        if let page = controller as? TamioPageController {
            if let leading = page.toolbarLeadingView {
                let host = ToolbarLeadingAlignedHost(content: leading, margin: RX.Space.s4, sidebarOpen: AppRouter.shared.sidebarOpen)
                activeLeadingHost = host
                let item = makeViewItem(id: ToolbarID.leadingCustom, view: host)
                dynamicToolbarItems[ToolbarID.leadingCustom] = item
                ids.append(ToolbarID.leadingCustom)
            }

            ids.append(.flexibleSpace)

            if let center = page.toolbarCenterView {
                let host = ToolbarCenterAlignedHost(content: center, sidebarOpen: AppRouter.shared.sidebarOpen)
                activeCenterHost = host
                let item = makeViewItem(id: ToolbarID.centerCustom, view: host)
                dynamicToolbarItems[ToolbarID.centerCustom] = item
                ids.append(ToolbarID.centerCustom)
                ids.append(.flexibleSpace)
            }

            for item in page.toolbarTrailingItems {
                dynamicToolbarItems[item.itemIdentifier] = item
                ids.append(item.itemIdentifier)
            }

            let search = page.toolbarSearchConfig
            if let primary = page.toolbarPrimaryAction {
                let button = RXToolbarPrimaryButton(
                    title: primary.systemImage == "plus" ? String(localized: "New") : primary.title,
                    systemImage: primary.systemImage,
                    tooltip: primary.tooltip,
                    action: primary.action
                )
                let view = search == nil ? button : primaryButtonBesideSearch(button)
                let item = makeViewItem(id: ToolbarID.primaryAction, view: view)
                dynamicToolbarItems[ToolbarID.primaryAction] = item
                ids.append(ToolbarID.primaryAction)
            }

            if let search {
                let field = RXAppKitSearchField(placeholder: search.placeholder, width: 200, onChange: search.onChange)
                field.text = search.initialText
                activeSearchField = field
                let item = makeViewItem(id: ToolbarID.searchField, view: field)
                dynamicToolbarItems[ToolbarID.searchField] = item
                ids.append(ToolbarID.searchField)
            }
        }

        toolbarItemIdentifiers = ids

        // Keep the sidebar toggle permanently at index 0 so AppKit never tears down/flashes it
        if toolbar.items.isEmpty {
            toolbar.insertItem(withItemIdentifier: ToolbarID.sidebarToggle, at: 0)
        }
        while toolbar.items.count > 1 {
            toolbar.removeItem(at: toolbar.items.count - 1)
        }
        for idx in 1 ..< ids.count {
            toolbar.insertItem(withItemIdentifier: ids[idx], at: idx)
        }
    }

    // Borderless toolbar items can touch. Keep the gap outside the button's hit area
    // and let the two items overflow independently in narrow windows.
    private func primaryButtonBesideSearch(_ button: RXToolbarPrimaryButton) -> NSView {
        let host = NSStackView(views: [button])
        let rtl = host.userInterfaceLayoutDirection == .rightToLeft
        host.edgeInsets = NSEdgeInsets(top: 0, left: rtl ? RX.Space.s2 : 0, bottom: 0, right: rtl ? 0 : RX.Space.s2)
        button.heightAnchor.constraint(equalToConstant: RX.controlHeight).isActive = true
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        host.setFrameSize(host.fittingSize)
        return host
    }

    /// Creates a flat borderless icon toolbar item with no macOS Liquid Glass capsule.
    static func makePlainToolbarItem(
        id: String,
        systemImage: String,
        label: String,
        tooltip: String? = nil,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) -> NSToolbarItem {
        let btn = RXButton(title: label, systemImage: systemImage, kind: .plain, size: .regular, iconOnly: true, action: action)
        btn.iconPointSize = 16
        btn.isEnabled = enabled
        btn.toolTip = tooltip ?? label
        let item = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier(id))
        if #available(macOS 26.0, *) {
            item.isBordered = false
        }
        item.label = label
        item.toolTip = tooltip ?? label
        item.view = btn
        return item
    }

    private func makeViewItem(id: NSToolbarItem.Identifier, view: NSView) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        if #available(macOS 26.0, *) {
            item.isBordered = false
        }
        item.view = view
        return item
    }

    func toolbarDefaultItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarItemIdentifiers.isEmpty ? [ToolbarID.sidebarToggle] : toolbarItemIdentifiers
    }

    func toolbarAllowedItemIdentifiers(_: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarItemIdentifiers + [ToolbarID.sidebarToggle, .flexibleSpace, .space]
    }

    func toolbar(
        _: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar _: Bool
    ) -> NSToolbarItem? {
        if itemIdentifier == ToolbarID.sidebarToggle {
            return Self.makePlainToolbarItem(
                id: itemIdentifier.rawValue,
                systemImage: "sidebar.leading",
                label: String(localized: "Toggle Sidebar"),
                tooltip: String(localized: "Show or hide the sidebar (⌃⌘S)")
            ) {
                AppRouter.shared.toggleSidebar()
            }
        }
        return dynamicToolbarItems[itemIdentifier]
    }

    @objc private func toggleSidebarClicked() {
        AppRouter.shared.toggleSidebar()
    }

    // MARK: - Bindings

    private func bindState() {
        let router = AppRouter.shared

        router.$route
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] route in
                self?.applyRoute(route, animated: true)
            }
            .store(in: &cancellables)

        router.$sidebarOpen
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] open in
                self?.animateSidebar(open: open)
            }
            .store(in: &cancellables)

        router.$serverEditor
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] target in
                self?.presentServerEditor(target)
            }
            .store(in: &cancellables)

        TamioStore.shared.$globalProgressInPresent
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] busy in
                self?.updateProgressHUD(busy)
            }
            .store(in: &cancellables)

        // Clean up closed sessions
        TerminalManager.shared.$sessionContexts
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                let alive = Set(list.map(\.id))
                self?.prune(&self!.terminalControllers, keeping: alive)
            }
            .store(in: &cancellables)

        FileTransferManager.shared.$transfers
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                let alive = Set(list.map(\.id))
                self?.prune(&self!.transferControllers, keeping: alive)
            }
            .store(in: &cancellables)

        MonitorCenter.shared.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                let alive = Set(list.map(\.id))
                self?.prune(&self!.monitorControllers, keeping: alive)
            }
            .store(in: &cancellables)
    }

    private func prune(_ dict: inout [UUID: NSViewController], keeping alive: Set<UUID>) {
        for key in Array(dict.keys) where !alive.contains(key) {
            if let vc = dict.removeValue(forKey: key) {
                (vc as? TamioPageController)?.pageDidBecomeInactive()
                vc.view.removeFromSuperview()
                if currentActiveController === vc { currentActiveController = nil }
            }
        }
    }

    // MARK: - Sidebar Animation (CoreAnimation / Constraint, Zero SwiftUI Diff)

    private func animateSidebar(open: Bool) {
        let sidebarTarget: CGFloat = open ? 0 : -MainWindow.sidebarSpan
        let detailTarget: CGFloat = open ? MainWindow.sidebarSpan : 0
        if open { sidebarController.view.isHidden = false }

        let duration: TimeInterval = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.24
        if duration == 0 {
            sidebarLeadingConstraint.constant = sidebarTarget
            detailLeadingConstraint.constant = detailTarget
            activeLeadingHost?.setSidebarOpen(open, animated: false)
            activeCenterHost?.setSidebarOpen(open, animated: false)
            if !open { sidebarController.view.isHidden = true }
            return
        }

        isAnimatingSidebar = true
        (currentActiveController as? TamioPageController)?.pageWillAnimateSidebar(opening: open)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
            self.sidebarLeadingConstraint.animator().constant = sidebarTarget
            self.detailLeadingConstraint.animator().constant = detailTarget
            self.activeLeadingHost?.setSidebarOpen(open, animated: true)
            self.activeCenterHost?.setSidebarOpen(open, animated: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isAnimatingSidebar = false
                if !AppRouter.shared.sidebarOpen {
                    self.sidebarController.view.isHidden = true
                }
                (self.currentActiveController as? TamioPageController)?.pageDidFinishSidebarAnimation()
            }
        }
    }

    // MARK: - Route Switching

    private func applyRoute(_ route: Route, animated: Bool) {
        let nextController = resolveController(for: route)
        guard nextController !== currentActiveController else {
            rebuildToolbar(for: nextController)
            return
        }

        let previous = currentActiveController
        (previous as? TamioPageController)?.pageDidBecomeInactive()

        // Hide or remove previous view
        if let previous {
            if isPersistent(previous) {
                // Freeze frame while hidden so window resize / sidebar slide never lays out hidden pages.
                previous.view.autoresizingMask = []
                previous.view.isHidden = true
            } else {
                previous.view.removeFromSuperview()
            }
        }

        currentActiveController = nextController

        if let next = nextController {
            let v = next.view
            if v.superview !== pageHost {
                v.translatesAutoresizingMaskIntoConstraints = true
                pageHost.addSubview(v)
            }
            v.frame = pageHost.bounds
            v.autoresizingMask = [.width, .height]
            v.alphaValue = 1
            v.isHidden = false

            (next as? TamioPageController)?.pageDidBecomeActive()
        }

        rebuildToolbar(for: nextController)
    }

    private func isPersistent(_ vc: NSViewController) -> Bool {
        if placeControllers.values.contains(where: { $0 === vc }) { return true }
        if vc === settingsController { return true }
        if terminalControllers.values.contains(where: { $0 === vc }) { return true }
        if transferControllers.values.contains(where: { $0 === vc }) { return true }
        if monitorControllers.values.contains(where: { $0 === vc }) { return true }
        return false
    }

    private func resolveController(for route: Route) -> NSViewController? {
        switch route {
        case .home, .servers, .identities, .snippets, .portForward:
            if let existing = placeControllers[route] { return existing }
            let vc = PageFactory.makePlaceController(for: route)
            placeControllers[route] = vc
            return vc

        case .settings:
            if let settingsController { return settingsController }
            let vc = PageFactory.makeSettingsController()
            settingsController = vc
            return vc

        case let .terminal(id):
            if let existing = terminalControllers[id] { return existing }
            guard let ctx = TerminalManager.shared.sessionContexts.first(where: { $0.id == id }) else { return nil }
            let vc = PageFactory.makeTerminalController(context: ctx)
            terminalControllers[id] = vc
            return vc

        case let .transfer(id):
            if let existing = transferControllers[id] { return existing }
            guard let ctx = FileTransferManager.shared.transfers.first(where: { $0.id == id }) else { return nil }
            let vc = PageFactory.makeFileTransferController(context: ctx)
            transferControllers[id] = vc
            return vc

        case let .monitor(id):
            if let existing = monitorControllers[id] { return existing }
            guard let session = MonitorCenter.shared.session(withID: id) else { return nil }
            let vc = PageFactory.makeMonitorController(session: session)
            monitorControllers[id] = vc
            return vc
        }
    }

    // MARK: - Overlays (Progress HUD, Server Editor, Agreement)

    private func updateProgressHUD(_ visible: Bool) {
        if visible {
            if hudView == nil {
                let hud = RXProgressHUDView(frame: rootView.bounds)
                hud.autoresizingMask = [.width, .height]
                hud.alphaValue = 0
                rootView.addSubview(hud)
                hudView = hud
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.2
                    hud.animator().alphaValue = 1
                }
            }
        } else if let hud = hudView {
            hudView = nil
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                hud.animator().alphaValue = 0
            } completionHandler: {
                MainActor.assumeIsolated { hud.removeFromSuperview() }
            }
        }
    }

    private func presentServerEditor(_ target: ServerEditorTarget?) {
        // Tear down existing overlay first
        serverEditorScrim?.removeFromSuperview()
        serverEditorScrim = nil
        serverEditorController = nil

        guard let target else { return }
        let scrim = ScrimBackdropView(frame: rootView.bounds)
        scrim.autoresizingMask = [.width, .height]
        scrim.onTap = {
            NotificationCenter.default.post(name: .serverEditorWantsClose, object: nil)
        }
        let editorVC = PageFactory.makeServerEditorController(target: target)
        let editorView = editorVC.view
        editorView.translatesAutoresizingMaskIntoConstraints = false
        scrim.addSubview(editorView)
        NSLayoutConstraint.activate([
            editorView.centerXAnchor.constraint(equalTo: scrim.centerXAnchor),
            editorView.centerYAnchor.constraint(equalTo: scrim.centerYAnchor),
            editorView.widthAnchor.constraint(lessThanOrEqualTo: scrim.widthAnchor, constant: -RX.Space.s6 * 2),
            editorView.heightAnchor.constraint(lessThanOrEqualTo: scrim.heightAnchor, constant: -RX.Space.s6 * 2),
        ])
        scrim.alphaValue = 0
        rootView.addSubview(scrim)
        serverEditorScrim = scrim
        serverEditorController = editorVC

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            scrim.animator().alphaValue = 1
        }
    }

    private func checkAgreementIfNeeded() {
        guard !didCheckAgreement else { return }
        didCheckAgreement = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if !TamioStore.shared.licenseAgreed {
                PageFactory.presentAgreementSheet()
            }
        }
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_: Notification) {
        AppDelegate.shared?.windowDidAppear()
    }
}

private final class ScrimBackdropView: NSView {
    var onTap: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    override func mouseDown(with event: NSEvent) {
        let loc = convert(event.locationInWindow, from: nil)
        // Only dismiss if clicking directly on the scrim outside the dialog card
        if subviews.allSatisfy({ !$0.frame.contains(loc) }) {
            onTap?()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.rxScrim.cgColor
        }
    }
}

/// Aligns a leading toolbar control (e.g. Home group tabs, Snippets groups) with
/// the content column's left edge when the sidebar is open, and slides it back
/// beside the sidebar toggle button when collapsed — keeping one constant width
/// so NSToolbar never relayouts during the slide.
@MainActor
private final class ToolbarLeadingAlignedHost: NSView {
    private static var cachedOriginX: CGFloat = 132

    private let content: NSView
    private let margin: CGFloat
    private var sidebarOpen: Bool
    private var originX: CGFloat
    private var contentLeadingConstraint: NSLayoutConstraint!
    private var contentWidthConstraint: NSLayoutConstraint!
    private var contentHeightConstraint: NSLayoutConstraint!

    init(content: NSView, margin: CGFloat, sidebarOpen: Bool) {
        self.content = content
        self.margin = margin
        self.sidebarOpen = sidebarOpen
        self.originX = Self.cachedOriginX
        super.init(frame: .zero)
        content.removeFromSuperview()
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)

        let cs = content.intrinsicContentSize
        let cw = cs.width > 0 ? cs.width : max(28, content.frame.width)
        let ch = cs.height > 0 ? cs.height : RX.controlHeight

        contentLeadingConstraint = content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: sidebarOpen ? room : 0)
        contentWidthConstraint = content.widthAnchor.constraint(equalToConstant: cw)
        contentHeightConstraint = content.heightAnchor.constraint(equalToConstant: ch)

        NSLayoutConstraint.activate([
            contentLeadingConstraint,
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            contentWidthConstraint,
            contentHeightConstraint,
        ])
        frame = NSRect(origin: .zero, size: intrinsicContentSize)
        layoutSubtreeIfNeeded()
        content.needsLayout = true
        content.layoutSubtreeIfNeeded()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    private var room: CGFloat {
        max(0, (MainWindow.sidebarSpan + margin) - originX)
    }

    override var intrinsicContentSize: NSSize {
        let cs = content.intrinsicContentSize
        let cw = cs.width > 0 ? cs.width : content.frame.width
        let ch = cs.height > 0 ? cs.height : RX.controlHeight
        return NSSize(width: cw + room, height: ch)
    }

    func setSidebarOpen(_ open: Bool, animated: Bool) {
        sidebarOpen = open
        let target: CGFloat = open ? room : 0
        if animated {
            contentLeadingConstraint.animator().constant = target
        } else {
            contentLeadingConstraint.constant = target
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        measureOrigin()
    }

    override func layout() {
        super.layout()
        measureOrigin()
        let cs = content.intrinsicContentSize
        if cs.width > 0, abs(cs.width - contentWidthConstraint.constant) > 0.5 {
            contentWidthConstraint.constant = cs.width
            invalidateIntrinsicContentSize()
        }
    }

    private func measureOrigin() {
        guard window != nil else { return }
        let x = convert(bounds.origin, to: nil).x.rounded()
        guard x > 0, abs(x - originX) >= 1 else { return }
        originX = x
        Self.cachedOriginX = x
        invalidateIntrinsicContentSize()
        contentLeadingConstraint.constant = sidebarOpen ? room : 0
    }
}

/// Keeps a centered toolbar control (Terminal · Files · Monitor) centered over
/// the content column rather than the whole window while the sidebar is open.
@MainActor
private final class ToolbarCenterAlignedHost: NSView {
    private let content: NSView
    private var sidebarOpen: Bool
    private var contentLeadingConstraint: NSLayoutConstraint!

    init(content: NSView, sidebarOpen: Bool) {
        self.content = content
        self.sidebarOpen = sidebarOpen
        super.init(frame: .zero)
        content.removeFromSuperview()
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)

        let cs = content.intrinsicContentSize
        let cw = cs.width > 0 ? cs.width : max(28, content.frame.width)
        let ch = cs.height > 0 ? cs.height : RX.controlHeight
        let targetX: CGFloat = sidebarOpen ? MainWindow.sidebarSpan : MainWindow.sidebarSpan / 2

        contentLeadingConstraint = content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: targetX)
        NSLayoutConstraint.activate([
            contentLeadingConstraint,
            content.centerYAnchor.constraint(equalTo: centerYAnchor),
            content.widthAnchor.constraint(equalToConstant: cw),
            content.heightAnchor.constraint(equalToConstant: ch),
        ])
        frame = NSRect(origin: .zero, size: intrinsicContentSize)
        layoutSubtreeIfNeeded()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let cs = content.intrinsicContentSize
        let cw = cs.width > 0 ? cs.width : content.frame.width
        let ch = cs.height > 0 ? cs.height : RX.controlHeight
        return NSSize(width: cw + MainWindow.sidebarSpan, height: ch)
    }

    func setSidebarOpen(_ open: Bool, animated: Bool) {
        sidebarOpen = open
        let targetX: CGFloat = open ? MainWindow.sidebarSpan : MainWindow.sidebarSpan / 2
        if animated {
            contentLeadingConstraint.animator().constant = targetX
        } else {
            contentLeadingConstraint.constant = targetX
        }
    }
}
