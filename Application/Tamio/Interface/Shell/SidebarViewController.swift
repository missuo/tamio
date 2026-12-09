//
//  SidebarViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit sidebar: Home · Manage · Sessions (servers with open sessions,
//  and nested terminal rows when a server has several) with Settings pinned to
//  the bottom-left corner. Zero SwiftUI view hierarchy or layout diffing.
//

import AppKit
import Combine
import MachineStatusView
import TamioDesign
import TamioModule

struct SidebarMetrics: Equatable {
    var rowHeight: CGFloat
    var fontSize: CGFloat
    var iconSize: CGFloat
    var iconCenter: CGFloat
    var titleLeading: CGFloat
    var nameLeading: CGFloat { iconCenter - iconSize / 2 }

    static let inset: CGFloat = 10

    static let small = SidebarMetrics(rowHeight: 25, fontSize: 10, iconSize: 15, iconCenter: 18.5, titleLeading: 36)
    static let medium = SidebarMetrics(rowHeight: 32, fontSize: 13, iconSize: 17, iconCenter: 19.25, titleLeading: 36.5)
    static let large = SidebarMetrics(rowHeight: 40, fontSize: 15, iconSize: 19.5, iconCenter: 20.25, titleLeading: 38.5)

    static var current: SidebarMetrics {
        switch UserDefaults.standard.integer(forKey: "NSTableViewDefaultSizeMode") {
        case 1: return .small
        case 3: return .large
        default: return .medium
        }
    }
}

@MainActor
final class SidebarViewController: NSViewController {
    private let card = RXCardView(cornerRadius: RX.Radius.card, glassy: true)
    private let scrollView = NSScrollView()
    private let contentStack = NSStackView()
    private let footerStack = NSStackView()

    // Static top rows (kept in place and updated in-place for badges/selection)
    private var placeRows: [Route: SidebarItemRowView] = [:]
    private let serversBadge = SidebarItemRowView.BadgeRef()
    private let identitiesBadge = SidebarItemRowView.BadgeRef()
    private let snippetsBadge = SidebarItemRowView.BadgeRef()
    private let portForwardBadge = SidebarItemRowView.BadgeRef()

    // Dynamic session section
    private let sessionsHeader = SidebarSectionHeaderView(String(localized: "Sessions"))
    private let sessionsStack = NSStackView()
    private var ownerRows: [SessionOwner: SidebarItemRowView] = [:]
    private var terminalRows: [UUID: SidebarItemRowView] = [:]
    private var terminalTitleCancellables: [UUID: AnyCancellable] = [:]

    // Footer notices + Settings
    private let keyNotice = SidebarKeyNoticeView()
    private let updateNotice = SidebarUpdateNoticeView()
    private var settingsRow: SidebarItemRowView!

    private var cancellables = Set<AnyCancellable>()
    private var metrics = SidebarMetrics.current

    override func loadView() {
        let root = RXFlippedView()
        self.view = root

        card.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: root.topAnchor, constant: MainWindow.sidebarInset),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: MainWindow.sidebarInset),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -MainWindow.sidebarInset),
            card.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -MainWindow.sidebarInset),
        ])

        buildScrollContent()
        buildFooter()

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        footerStack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(scrollView)
        card.addSubview(footerStack)

        // Leave top clearance for the window traffic lights & sidebar toggle button.
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: card.topAnchor, constant: 46),
            scrollView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footerStack.topAnchor, constant: -RX.Space.s2),

            footerStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: SidebarMetrics.inset),
            footerStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -SidebarMetrics.inset),
            footerStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -RX.Space.s2),
        ])

        bindState()
        refreshBadges()
        rebuildSessions()
        refreshSelection()
    }

    private func buildScrollContent() {
        let clip = RXFlippedClipView()
        clip.drawsBackground = false
        scrollView.contentView = clip
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder

        let doc = RXFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false

        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 0
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        let homeRow = makePlaceRow(.home, title: String(localized: "Home"), icon: "house")
        let manageHeader = SidebarSectionHeaderView(String(localized: "Manage"))
        let serversRow = makePlaceRow(.servers, title: String(localized: "Servers"), icon: "server.rack", badgeRef: serversBadge)
        let identitiesRow = makePlaceRow(.identities, title: String(localized: "Identities"), icon: "key", badgeRef: identitiesBadge)
        let snippetsRow = makePlaceRow(.snippets, title: String(localized: "Snippets"), icon: "chevron.left.forwardslash.chevron.right", badgeRef: snippetsBadge)
        let portForwardRow = makePlaceRow(.portForward, title: String(localized: "Port Forward"), icon: "arrow.left.arrow.right", badgeRef: portForwardBadge)

        sessionsStack.orientation = .vertical
        sessionsStack.alignment = .leading
        sessionsStack.spacing = 0

        for item: NSView in [homeRow, manageHeader, serversRow, identitiesRow, snippetsRow, portForwardRow, sessionsHeader, sessionsStack] {
            contentStack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
        }

        doc.addSubview(contentStack)
        scrollView.documentView = doc

        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),

            contentStack.topAnchor.constraint(equalTo: doc.topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: SidebarMetrics.inset),
            contentStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -SidebarMetrics.inset),
            contentStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s2),
        ])
    }

    private func buildFooter() {
        footerStack.orientation = .vertical
        footerStack.alignment = .leading
        footerStack.spacing = RX.Space.s2

        keyNotice.isHidden = TamioStore.savesChanges
        updateNotice.isHidden = (UpdateCenter.shared.available == nil)
        updateNotice.onClick = { UpdateCenter.shared.checkNow() }

        settingsRow = makePlaceRow(.settings, title: String(localized: "Settings"), icon: "gearshape")
        settingsRow.toolTip = String(localized: "Settings (⌘,)")

        for item: NSView in [keyNotice, updateNotice, settingsRow] {
            footerStack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: footerStack.widthAnchor).isActive = true
        }
    }

    private func makePlaceRow(
        _ route: Route,
        title: String,
        icon: String,
        badgeRef: SidebarItemRowView.BadgeRef? = nil
    ) -> SidebarItemRowView {
        let row = SidebarItemRowView(metrics: metrics)
        row.configurePlace(title: title, systemImage: icon, badgeRef: badgeRef)
        row.onClick = {
            AppRouter.shared.route = route
        }
        placeRows[route] = row
        return row
    }

    private func bindState() {
        let router = AppRouter.shared
        let store = TamioStore.shared

        router.$route
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshSelection() }
            .store(in: &cancellables)

        store.objectWillChange
            .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                self?.refreshBadges()
                self?.refreshOwnerTitles()
            }
            .store(in: &cancellables)

        Publishers.Merge3(
            TerminalManager.shared.$sessionContexts.map { _ in () },
            FileTransferManager.shared.$transfers.map { _ in () },
            MonitorCenter.shared.$sessions.map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.rebuildSessions()
            self?.refreshSelection()
        }
        .store(in: &cancellables)

        UpdateCenter.shared.$available
            .receive(on: DispatchQueue.main)
            .sink { [weak self] version in
                guard let self else { return }
                if let version {
                    self.updateNotice.setVersion(version)
                    self.updateNotice.isHidden = false
                } else {
                    self.updateNotice.isHidden = true
                }
            }
            .store(in: &cancellables)
    }

    private func refreshBadges() {
        let store = TamioStore.shared
        serversBadge.setCount(store.machineGroup.count)
        identitiesBadge.setCount(store.identityGroup.shared.count)
        snippetsBadge.setCount(store.snippetGroup.count)
        portForwardBadge.setCount(store.portForwardGroup.count)
    }

    private func refreshOwnerTitles() {
        let store = TamioStore.shared
        let redacted = store.machineRedacted == .all
        for (owner, row) in ownerRows {
            row.updateOwner(title: ownerDisplayTitle(owner), tools: openTools(for: owner), redacted: redacted)
        }
    }

    private func rebuildSessions() {
        let router = AppRouter.shared
        let owners = router.openOwners
        let hasSessions = !owners.isEmpty
        sessionsHeader.isHidden = !hasSessions
        sessionsStack.isHidden = !hasSessions

        for sub in sessionsStack.arrangedSubviews {
            sessionsStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        ownerRows.removeAll()
        terminalRows.removeAll()
        terminalTitleCancellables.removeAll()

        let redacted = TamioStore.shared.machineRedacted == .all
        for owner in owners {
            let tools = openTools(for: owner)
            let title = ownerDisplayTitle(owner)
            let row = SidebarItemRowView(metrics: metrics)
            row.configureOwner(title: title, tools: caseIsServer(owner) ? tools : [], redacted: redacted)
            row.toolTip = String(localized: "\(title) · \(tools.map(\.title).joined(separator: ", ")) open")
            row.onClick = { AppRouter.shared.show(owner) }
            row.menuProvider = { [weak self] in self?.buildOwnerMenu(owner, title: title) }
            sessionsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: sessionsStack.widthAnchor).isActive = true
            ownerRows[owner] = row

            let terms = router.terminals(of: owner)
            if terms.count > 1 {
                for ctx in terms {
                    let tRow = SidebarItemRowView(metrics: metrics)
                    tRow.configureTerminal(title: ctx.sidebarTitle, closed: ctx.closed)
                    tRow.toolTip = ctx.navigationSubtitle.isEmpty ? ctx.sidebarTitle : ctx.navigationSubtitle
                    tRow.onClick = { AppRouter.shared.route = .terminal(ctx.id) }
                    tRow.menuProvider = { [weak self] in self?.buildTerminalMenu(ctx) }
                    sessionsStack.addArrangedSubview(tRow)
                    tRow.widthAnchor.constraint(equalTo: sessionsStack.widthAnchor).isActive = true
                    terminalRows[ctx.id] = tRow

                    terminalTitleCancellables[ctx.id] = ctx.objectWillChange
                        .throttle(for: .milliseconds(100), scheduler: DispatchQueue.main, latest: true)
                        .sink { [weak tRow, weak ctx] _ in
                            guard let tRow, let ctx else { return }
                            tRow.configureTerminal(title: ctx.sidebarTitle, closed: ctx.closed)
                            tRow.toolTip = ctx.navigationSubtitle.isEmpty ? ctx.sidebarTitle : ctx.navigationSubtitle
                        }
                }
            }
        }
    }

    private func refreshSelection() {
        let router = AppRouter.shared
        let route = router.route
        var selectedPlace: Route?
        var selectedOwner: SessionOwner?
        var selectedTerminal: UUID?

        if case let .terminal(id) = route, let owner = router.owner(of: route), router.terminals(of: owner).count > 1 {
            selectedTerminal = id
        } else if route.isSession {
            selectedOwner = router.owner(of: route)
        } else {
            selectedPlace = route
        }

        for (r, row) in placeRows { row.isSelectedRow = (r == selectedPlace) }
        for (o, row) in ownerRows { row.isSelectedRow = (o == selectedOwner) }
        for (id, row) in terminalRows { row.isSelectedRow = (id == selectedTerminal) }
    }

    private func caseIsServer(_ owner: SessionOwner) -> Bool {
        if case .server = owner { return true }
        return false
    }

    private func ownerDisplayTitle(_ owner: SessionOwner) -> String {
        switch owner {
        case let .server(id):
            let machine = TamioStore.shared.machineGroup[id]
            return [machine.countryFlag, machine.name].compactMap { $0 }.joined(separator: " ")
        case let .command(id):
            return TerminalManager.shared.sessionContexts.first { $0.id == id }?.displayName ?? String(localized: "Terminal")
        }
    }

    private func openTools(for owner: SessionOwner) -> [ServerTool] {
        let routes = AppRouter.shared.routes(of: owner)
        return ServerTool.allCases.filter { tool in
            routes.contains { route in
                switch (tool, route) {
                case (.terminal, .terminal), (.files, .transfer), (.monitor, .monitor): return true
                default: return false
                }
            }
        }
    }

    // MARK: - Context Menus

    private func buildOwnerMenu(_ owner: SessionOwner, title: String) -> NSMenu {
        let menu = NSMenu()
        let router = AppRouter.shared
        let routes = router.routes(of: owner)

        if let terminal = router.terminals(of: owner).first {
            menu.addItem(RXMenuItem(title: String(localized: "Duplicate Terminal")) { terminal.duplicate() })
            menu.addItem(.separator())
        }

        for route in routes {
            switch route {
            case let .terminal(id):
                if let ctx = TerminalManager.shared.sessionContexts.first(where: { $0.id == id }) {
                    if ctx.closed {
                        menu.addItem(RXMenuItem(title: String(localized: "Reconnect \(ctx.sidebarTitle)")) { ctx.reconnect() })
                    }
                    menu.addItem(RXMenuItem(title: String(localized: "Close \(ctx.sidebarTitle)")) { TerminalSessionActions.close(ctx) })
                }
            case let .transfer(id):
                if let ctx = FileTransferManager.shared.transfers.first(where: { $0.id == id }) {
                    menu.addItem(RXMenuItem(title: String(localized: "Close Files")) { FileTransferSessionActions.close(ctx) })
                }
            case let .monitor(id):
                menu.addItem(RXMenuItem(title: String(localized: "Close Monitor")) { MonitorCenter.shared.end(id) })
            default:
                break
            }
        }

        if routes.count > 1 {
            menu.addItem(.separator())
            menu.addItem(RXMenuItem(title: String(localized: "Close All")) {
                Dialogs.requiresConfirmation(
                    message: String(localized: "Close everything open on \(title)?"),
                    confirmTitle: String(localized: "Close All"),
                    destructive: true
                ) { confirmed in
                    if confirmed { AppRouter.shared.closeAll(owner) }
                }
            })
        }
        return menu
    }

    private func buildTerminalMenu(_ context: TerminalManager.Context) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(RXMenuItem(title: String(localized: "Duplicate Terminal")) { context.duplicate() })
        if context.closed {
            menu.addItem(RXMenuItem(title: String(localized: "Reconnect")) { context.reconnect() })
        }
        menu.addItem(.separator())
        menu.addItem(RXMenuItem(title: String(localized: "Close Terminal")) { TerminalSessionActions.close(context) })
        return menu
    }
}

// MARK: - Sidebar Subviews

private final class SidebarSectionHeaderView: NSView {
    private let label: NSTextField

    init(_ title: String) {
        self.label = NSTextField.rxLabel(title, font: .systemFont(ofSize: 11, weight: .semibold), color: NSColor.labelColor.withAlphaComponent(0.26))
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 32),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }
}

private final class SidebarItemRowView: NSControl {
    final class BadgeRef {
        weak var row: SidebarItemRowView?
        func setCount(_ count: Int) { row?.setBadge(count) }
    }

    enum Mode { case place, owner, terminal }

    var onClick: (() -> Void)?
    var menuProvider: (() -> NSMenu?)?
    var isSelectedRow: Bool = false {
        didSet { if oldValue != isSelectedRow { updateStyle() } }
    }

    private let metrics: SidebarMetrics
    private var mode: Mode = .place
    private let iconView = NSImageView()
    private let dotView = NSView()
    private let titleLabel = NSTextField.rxLabel("")
    private let redactableTitle = RXRedactableLabel("")
    private let badgeLabel = NSTextField.rxLabel("", font: .systemFont(ofSize: 11), color: NSColor.labelColor.withAlphaComponent(0.4))
    private let toolsStack = NSStackView()
    private var badgeCount = 0
    private var terminalClosed = false

    init(metrics: SidebarMetrics) {
        self.metrics = metrics
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: metrics.rowHeight).isActive = true

        iconView.imageScaling = .scaleProportionallyDown
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3
        toolsStack.orientation = .horizontal
        toolsStack.spacing = 3

        addSubview(iconView)
        addSubview(dotView)
        addSubview(titleLabel)
        addSubview(redactableTitle)
        addSubview(badgeLabel)
        addSubview(toolsStack)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    func configurePlace(title: String, systemImage: String, badgeRef: BadgeRef?) {
        mode = .place
        iconView.isHidden = false
        iconView.image = RXIcon.nsImage(systemImage, pointSize: metrics.iconSize * 0.92, weight: .regular)
        dotView.isHidden = true
        titleLabel.isHidden = false
        titleLabel.stringValue = title
        redactableTitle.isHidden = true
        toolsStack.isHidden = true
        badgeRef?.row = self
        setAccessibilityLabel(title)
        updateStyle()
        needsLayout = true
    }

    func configureOwner(title: String, tools: [ServerTool], redacted: Bool) {
        mode = .owner
        iconView.isHidden = true
        dotView.isHidden = true
        titleLabel.isHidden = true
        redactableTitle.isHidden = false
        badgeLabel.isHidden = true
        toolsStack.isHidden = tools.isEmpty
        updateOwner(title: title, tools: tools, redacted: redacted)
        updateStyle()
    }

    func updateOwner(title: String, tools: [ServerTool], redacted: Bool) {
        redactableTitle.stringValue = title
        redactableTitle.isRedacted = redacted
        setAccessibilityLabel(title)
        for sub in toolsStack.arrangedSubviews {
            toolsStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        for tool in tools {
            let iv = NSImageView()
            iv.image = RXIcon.nsImage(tool.systemImage, pointSize: 11, weight: .regular)
            iv.contentTintColor = .secondaryLabelColor
            iv.imageScaling = .scaleProportionallyDown
            iv.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                iv.widthAnchor.constraint(equalToConstant: 12),
                iv.heightAnchor.constraint(equalToConstant: 12),
            ])
            toolsStack.addArrangedSubview(iv)
        }
        toolsStack.isHidden = tools.isEmpty
        needsLayout = true
    }

    func configureTerminal(title: String, closed: Bool) {
        mode = .terminal
        terminalClosed = closed
        iconView.isHidden = true
        dotView.isHidden = false
        titleLabel.isHidden = false
        titleLabel.stringValue = title
        redactableTitle.isHidden = true
        badgeLabel.isHidden = true
        toolsStack.isHidden = true
        setAccessibilityLabel(title)
        updateStyle()
        needsLayout = true
    }

    func setBadge(_ count: Int) {
        badgeCount = count
        badgeLabel.stringValue = count > 0 ? "\(count)" : ""
        badgeLabel.isHidden = count <= 0
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        switch mode {
        case .place:
            let iconS = metrics.iconSize * 0.92
            iconView.frame = NSRect(x: metrics.iconCenter - iconS / 2, y: (h - iconS) / 2, width: iconS, height: iconS)
            let badgeW = badgeLabel.isHidden ? 0 : ceil(badgeLabel.intrinsicContentSize.width) + 14
            if !badgeLabel.isHidden {
                let bs = badgeLabel.intrinsicContentSize
                let bw = ceil(bs.width) + 4
                badgeLabel.frame = NSRect(x: bounds.width - 10 - bw, y: (h - bs.height) / 2, width: bw, height: ceil(bs.height))
            }
            let ts = titleLabel.intrinsicContentSize
            let titleW = max(10, bounds.width - metrics.titleLeading - badgeW - 4)
            titleLabel.frame = NSRect(x: metrics.titleLeading, y: (h - ts.height) / 2, width: titleW, height: ceil(ts.height))

        case .owner:
            let toolsW: CGFloat = toolsStack.isHidden ? 0 : ceil(toolsStack.fittingSize.width) + 14
            if !toolsStack.isHidden {
                let ts = toolsStack.fittingSize
                toolsStack.frame = NSRect(x: bounds.width - 10 - ceil(ts.width), y: (h - ts.height) / 2, width: ceil(ts.width), height: ceil(ts.height))
            }
            let lh = ceil(redactableTitle.intrinsicContentSize.height)
            let titleW = max(10, bounds.width - metrics.nameLeading - toolsW - 4)
            redactableTitle.frame = NSRect(x: metrics.nameLeading, y: (h - lh) / 2, width: titleW, height: lh)

        case .terminal:
            let x = metrics.nameLeading + RX.Space.s3
            dotView.frame = NSRect(x: x, y: (h - 6) / 2, width: 6, height: 6)
            let ts = titleLabel.intrinsicContentSize
            let titleX = x + 12
            titleLabel.frame = NSRect(x: titleX, y: (h - ts.height) / 2, width: max(10, bounds.width - titleX - 8), height: ceil(ts.height))
        }
    }

    override func mouseDown(with _: NSEvent) {
        onClick?()
    }

    override func menu(for _: NSEvent) -> NSMenu? {
        menuProvider?()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle()
    }

    private func updateStyle() {
        let weight: NSFont.Weight = isSelectedRow ? .semibold : .regular
        let fontSize = (mode == .terminal) ? (metrics.fontSize - 1) : metrics.fontSize
        titleLabel.font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        redactableTitle.label.font = NSFont.systemFont(ofSize: fontSize, weight: weight)
        badgeLabel.font = NSFont.systemFont(ofSize: 11, weight: weight)

        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isSelectedRow
                ? NSColor.labelColor.withAlphaComponent(0.155).cgColor
                : NSColor.clear.cgColor
            iconView.contentTintColor = NSColor.labelColor.withAlphaComponent(isSelectedRow ? 1 : 0.8)
            titleLabel.textColor = .labelColor
            redactableTitle.label.textColor = .labelColor
            badgeLabel.textColor = NSColor.labelColor.withAlphaComponent(isSelectedRow ? 0.5 : 0.4)
            dotView.layer?.backgroundColor = (terminalClosed ? NSColor.rxInkTertiary : NSColor.rxSuccess).cgColor
        }
    }
}

private final class SidebarKeyNoticeView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false

        let icon = NSImageView()
        icon.image = RXIcon.nsImage("lock.fill", pointSize: 15, weight: .regular)
        icon.contentTintColor = .rxDanger
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField.rxLabel(String(localized: "Servers can't be shown"), font: .rxBodyStrong, color: .rxInk, wraps: true)
        let body = NSTextField.rxLabel(
            String(localized: "Tamio couldn't read its key from your keychain. Quit Tamio, open it again, and click Allow when asked."),
            font: .rxHelp,
            color: .rxInkSecondary,
            wraps: true
        )
        let textStack = NSStackView(views: [title, body])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2

        let row = NSStackView(views: [icon, textStack])
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = RX.Space.s2
        row.translatesAutoresizingMaskIntoConstraints = false

        addSubview(row)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            row.topAnchor.constraint(equalTo: topAnchor, constant: RX.Space.s2),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -RX.Space.s2),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s3),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s3),
        ])
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.rxDanger.withAlphaComponent(0.12).cgColor
        }
    }
}

private final class SidebarUpdateNoticeView: NSControl {
    var onClick: (() -> Void)?
    private let subtitle = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = String(localized: "Show what is new and update")

        let icon = NSImageView()
        icon.image = RXIcon.nsImage("arrow.down.circle.fill", pointSize: 15, weight: .regular)
        icon.contentTintColor = .rxAccent
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField.rxLabel(String(localized: "New version available"), font: .rxBodyStrong, color: .rxInk)
        let textStack = NSStackView(views: [title, subtitle])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        let row = NSStackView(views: [icon, textStack])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = RX.Space.s2
        row.translatesAutoresizingMaskIntoConstraints = false

        addSubview(row)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 16),
            row.topAnchor.constraint(equalTo: topAnchor, constant: RX.Space.s2),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -RX.Space.s2),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: RX.Space.s3),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s3),
        ])
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    func setVersion(_ version: String) {
        subtitle.stringValue = String(localized: "Tamio \(version)")
    }

    override func mouseDown(with _: NSEvent) { onClick?() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.rxAccentFill.cgColor
        }
    }
}

/// Closure-backed `NSMenuItem` for crisp AppKit context & bar menus.
@MainActor
final class RXMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(
        title: String,
        systemImage: String? = nil,
        keyEquivalent: String = "",
        modifiers: NSEvent.ModifierFlags = [],
        destructive: Bool = false,
        handler: @escaping () -> Void
    ) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: keyEquivalent)
        self.keyEquivalentModifierMask = modifiers
        self.target = self
        if let systemImage {
            self.image = RXIcon.toolbarImage(systemImage)
        }
        if destructive {
            let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.rxDanger]
            self.attributedTitle = NSAttributedString(string: title, attributes: attrs)
        }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) { fatalError() }

    @objc private func invoke() {
        handler()
    }
}
