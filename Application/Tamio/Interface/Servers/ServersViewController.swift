//
//  ServersViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit Servers page: native NSTableView with responsive columns,
//  single tracking-area row hover, in-place live metric updates per visible
//  row, Redaction banner/menu, Import SSH Config, Open Terminals, and ⌘⌫ delete.
//

import AppKit
import Combine
import MachineStatusView
import TamioDesign
import TamioModule

@MainActor
final class ServersViewController: NSViewController, TamioPageController, NSTableViewDataSource, NSTableViewDelegate {
    private let containerStack = NSStackView()
    private let titleLabel = NSTextField.rxLabel(String(localized: "Servers"), font: .rxPageTitle, color: .rxInk)
    private let redactionBanner = RedactionBannerNSView()
    private let tableCard = RXCardView(cornerRadius: RX.Radius.card, glassy: true)
    private let scrollView = NSScrollView()
    private let tableView = HoverTrackingTableView()
    private var emptyCard: RXCardView?

    private var searchText = ""
    private var machines: [RDMachine] = []
    private var cancellables = Set<AnyCancellable>()
    nonisolated(unsafe) private var liveTimer: Timer?
    nonisolated(unsafe) private var keyMonitor: Any?

    private enum ColID {
        static let name = NSUserInterfaceItemIdentifier("name")
        static let address = NSUserInterfaceItemIdentifier("address")
        static let identity = NSUserInterfaceItemIdentifier("identity")
        static let cpu = NSUserInterfaceItemIdentifier("cpu")
        static let mem = NSUserInterfaceItemIdentifier("mem")
        static let disk = NSUserInterfaceItemIdentifier("disk")
        static let net = NSUserInterfaceItemIdentifier("net")
        static let lastUsed = NSUserInterfaceItemIdentifier("lastUsed")
        static let actions = NSUserInterfaceItemIdentifier("actions")
    }

    // MARK: - TamioPageController

    var toolbarTrailingItems: [NSToolbarItem] {
        let importItem = MainWindowController.makePlainToolbarItem(
            id: "servers.import",
            systemImage: "square.and.arrow.down",
            label: String(localized: "Import…"),
            tooltip: String(localized: "Import from SSH Config")
        ) { [weak self] in
            self?.openSSHImport()
        }

        let isRedacted = TamioStore.shared.machineRedacted != .none
        let redactBtn = RXButton(
            title: String(localized: "Hide Details"),
            systemImage: isRedacted ? "eye.slash" : "eye",
            kind: .plain,
            size: .regular,
            iconOnly: true
        )
        redactBtn.iconPointSize = 16
        redactBtn.toolTip = String(localized: "Hide server details for screen sharing")
        redactBtn.onAction = { [weak self, weak redactBtn] in
            guard let self, let btn = redactBtn else { return }
            self.buildRedactionMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: btn.bounds.height + 4), in: btn)
        }
        let redactItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("servers.redact"))
        if #available(macOS 26.0, *) { redactItem.isBordered = false }
        redactItem.label = String(localized: "Hide Details")
        redactItem.view = redactBtn

        let openTermsItem = MainWindowController.makePlainToolbarItem(
            id: "servers.openTerminals",
            systemImage: "rectangle.stack.badge.plus",
            label: String(localized: "Open Terminals…"),
            tooltip: String(localized: "Pick several servers and open a terminal on each"),
            enabled: !TamioStore.shared.machineGroup.machines.isEmpty
        ) { [weak self] in
            self?.openMultipleTerminals()
        }

        return [importItem, redactItem, openTermsItem]
    }

    var toolbarPrimaryAction: TamioPrimaryAction? {
        TamioPrimaryAction(String(localized: "New Server"), systemImage: "plus") {
            AppRouter.shared.presentNewServer = true
        }
    }

    var toolbarSearchConfig: TamioSearchConfig? {
        TamioSearchConfig(placeholder: String(localized: "Search servers"), initialText: searchText) { [weak self] text in
            self?.searchText = text
            self?.reloadData()
        }
    }

    func pageDidBecomeActive() {
        startLiveRefreshTimer()
        installKeyMonitor()
    }

    func pageDidBecomeInactive() {
        liveTimer?.invalidate()
        liveTimer = nil
        removeKeyMonitor()
    }

    func pageWillAnimateSidebar(opening: Bool) {
        if opening {
            // Predict final narrower width before sliding so extra columns never pop mid-slide.
            let targetWidth = max(200, tableCard.bounds.width - MainWindow.sidebarSpan - RX.Space.s4)
            applyResponsiveColumns(forWidth: targetWidth)
        }
    }

    func pageDidFinishSidebarAnimation() {
        updateResponsiveColumns(force: true)
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        liveTimer?.invalidate()
    }

    // MARK: - Lifecycle

    override func loadView() {
        let root = RXFlippedView()
        self.view = root

        containerStack.orientation = .vertical
        containerStack.alignment = .leading
        containerStack.spacing = RX.Space.s4
        containerStack.translatesAutoresizingMaskIntoConstraints = false

        redactionBanner.isHidden = (TamioStore.shared.machineRedacted == .none)
        redactionBanner.onTurnOff = { TamioStore.shared.machineRedacted = .none }

        setupTable()

        tableCard.translatesAutoresizingMaskIntoConstraints = false
        tableCard.addSubview(scrollView)
        scrollView.rxPinEdges(to: tableCard, insets: NSEdgeInsets(top: RX.Space.s2, left: RX.Space.s2, bottom: RX.Space.s2, right: RX.Space.s2))

        containerStack.addArrangedSubview(titleLabel)
        containerStack.addArrangedSubview(redactionBanner)
        containerStack.addArrangedSubview(tableCard)

        root.addSubview(containerStack)
        NSLayoutConstraint.activate([
            containerStack.topAnchor.constraint(equalTo: root.topAnchor, constant: MainWindow.toolbarHeight + RX.Space.s3),
            containerStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s6),
            containerStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s6),
            containerStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s6),

            redactionBanner.widthAnchor.constraint(equalTo: containerStack.widthAnchor),
            tableCard.widthAnchor.constraint(equalTo: containerStack.widthAnchor),
        ])

        bindState()
        reloadData()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updateResponsiveColumns()
    }

    private func setupTable() {
        tableView.backgroundColor = .clear
        tableView.rowHeight = RX.tableRowHeight
        tableView.intercellSpacing = NSSize(width: 8, height: 0)
        tableView.style = .plain
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = true
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked)

        let columns: [(NSUserInterfaceItemIdentifier, String, CGFloat, CGFloat)] = [
            (ColID.name, String(localized: "Name"), 140, 140),
            (ColID.address, String(localized: "Address"), 145, 110),
            (ColID.identity, String(localized: "Identity"), 120, 90),
            (ColID.cpu, "CPU", 62, 54),
            (ColID.mem, String(localized: "Mem"), 62, 54),
            (ColID.disk, String(localized: "Disk"), 62, 54),
            (ColID.net, "Net ↑ ↓", 148, 120),
            (ColID.lastUsed, String(localized: "Last used"), 100, 80),
            (ColID.actions, "", 238, 224),
        ]
        for (id, title, width, minW) in columns {
            let col = NSTableColumn(identifier: id)
            col.title = title
            col.width = width
            col.minWidth = minW
            col.resizingMask = (id == ColID.name) ? .autoresizingMask : []
            tableView.addTableColumn(col)
        }
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
    }

    private var lastColumns: ServerColumns?
    private var didInitialColumnFit = false

    private func updateResponsiveColumns(force: Bool = false) {
        if !force, MainWindowController.shared.isAnimatingSidebar { return }
        let w = tableCard.bounds.width - RX.Space.s4
        guard w > 100 else { return }
        applyResponsiveColumns(forWidth: w)
    }

    private func applyResponsiveColumns(forWidth w: CGFloat) {
        let cols = ServerColumns(width: w)
        let columnsChanged = (cols != lastColumns)
        if columnsChanged {
            lastColumns = cols
            tableView.tableColumn(withIdentifier: ColID.cpu)?.isHidden = !cols.showCPU
            tableView.tableColumn(withIdentifier: ColID.mem)?.isHidden = !cols.showMemory
            tableView.tableColumn(withIdentifier: ColID.disk)?.isHidden = !cols.showDisk
            tableView.tableColumn(withIdentifier: ColID.net)?.isHidden = !cols.showNetwork
            tableView.tableColumn(withIdentifier: ColID.identity)?.isHidden = !cols.showIdentity
            tableView.tableColumn(withIdentifier: ColID.lastUsed)?.isHidden = !cols.showLastUsed
        }
        // Only recompute nameCol width on initial appearance or column-set change;
        // continuous resize is handled synchronously by AppKit's firstColumnOnlyAutoresizingStyle
        // with zero 1-frame lag or horizontal wobble.
        guard columnsChanged || !didInitialColumnFit else { return }
        let contentW = floor(scrollView.contentSize.width)
        guard contentW > 200, let nameCol = tableView.tableColumn(withIdentifier: ColID.name) else { return }
        didInitialColumnFit = true
        let spacing = tableView.intercellSpacing.width
        let visibleCols = tableView.tableColumns.filter { !$0.isHidden }
        let otherW = visibleCols.filter { $0.identifier != ColID.name }.reduce(CGFloat(0)) { $0 + $1.width }
        let totalSpacing = CGFloat(visibleCols.count) * spacing
        nameCol.width = max(nameCol.minWidth, contentW - otherW - totalSpacing - 6)
    }

    // MARK: - Bindings & Live Refresh

    private func bindState() {
        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                guard let self else { return }
                self.redactionBanner.isHidden = (TamioStore.shared.machineRedacted == .none)
                self.reloadData()
                if AppRouter.shared.route == .servers {
                    MainWindowController.shared.rebuildToolbar(for: self)
                }
            }
            .store(in: &cancellables)
    }

    private func startLiveRefreshTimer() {
        liveTimer?.invalidate()
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVisibleLiveCells() }
        }
        RunLoop.main.add(t, forMode: .common)
        liveTimer = t
    }

    /// Updates ONLY the live-metric cells currently visible on screen (zero reloadData!).
    private func refreshVisibleLiveCells() {
        let visibleRows = tableView.rows(in: tableView.visibleRect)
        guard visibleRows.length > 0 else { return }
        let metricColIDs = [ColID.cpu, ColID.mem, ColID.disk, ColID.net]
        let metricCols = metricColIDs.compactMap { id -> (Int, NSUserInterfaceItemIdentifier)? in
            let idx = tableView.column(withIdentifier: id)
            guard idx >= 0, !tableView.tableColumns[idx].isHidden else { return nil }
            return (idx, id)
        }
        for row in visibleRows.location ..< (visibleRows.location + visibleRows.length) where machines.indices.contains(row) {
            let machine = machines[row]
            let live = LiveStatusCenter.shared.session(for: machine.id)
            for (colIdx, colID) in metricCols {
                guard let cell = tableView.view(atColumn: colIdx, row: row, makeIfNecessary: false) as? CenteredLabelCellView else { continue }
                applyLiveMetric(to: cell.label, column: colID, session: live)
            }
        }
    }

    private func reloadData() {
        let store = TamioStore.shared
        let all = store.machineGroup.machines
        let filtered = searchText.isEmpty ? all : all.filter { $0.isQualifiedForSearch(text: searchText) }
        machines = filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        emptyCard?.removeFromSuperview()
        emptyCard = nil

        if all.isEmpty {
            tableCard.isHidden = true
            let card = RXCardView()
            let empty = RXEmptyStateView(
                icon: "server.rack",
                title: String(localized: "No servers yet"),
                message: "",
                primaryTitle: String(localized: "New Server"),
                primaryAction: { AppRouter.shared.presentNewServer = true }
            )
            empty.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(empty)
            empty.rxPinEdges(to: card)
            card.heightAnchor.constraint(equalToConstant: 200).isActive = true
            containerStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: containerStack.widthAnchor).isActive = true
            emptyCard = card
        } else if machines.isEmpty {
            tableCard.isHidden = true
            let card = RXCardView()
            let empty = RXEmptyStateView(icon: "magnifyingglass", title: String(localized: "No matches"), message: "")
            empty.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(empty)
            empty.rxPinEdges(to: card)
            card.heightAnchor.constraint(equalToConstant: 160).isActive = true
            containerStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: containerStack.widthAnchor).isActive = true
            emptyCard = card
        } else {
            tableCard.isHidden = false
            tableView.reloadData()
            updateResponsiveColumns()
        }
    }

    // MARK: - Actions

    @objc private func openSSHImport() {
        SheetPresenter.presentController(size: CGSize(width: 680, height: 540)) { dismiss in
            SSHConfigImportViewController(dismiss: dismiss)
        }
    }

    private func buildRedactionMenu() -> NSMenu {
        let menu = NSMenu()
        let current = TamioStore.shared.machineRedacted
        let modes: [(RDMachine.RedactedLevel, String)] = [
            (.none, String(localized: "Show All Details")),
            (.sensitive, String(localized: "Hide Addresses")),
            (.all, String(localized: "Hide Names & Addresses")),
        ]
        for (mode, title) in modes {
            let item = RXMenuItem(title: title) {
                TamioStore.shared.machineRedacted = mode
            }
            item.state = (current == mode) ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    @objc private func openMultipleTerminals() {
        AppRouter.shared.openTerminals()
    }

    @objc private func tableDoubleClicked() {
        let row = tableView.clickedRow
        guard machines.indices.contains(row) else { return }
        ServerTool.terminal.show(machines[row].id)
    }

    private func selectedMachineIDs() -> [RDMachine.ID] {
        tableView.selectedRowIndexes.compactMap { row in
            machines.indices.contains(row) ? machines[row].id : nil
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  AppRouter.shared.serverEditor == nil,
                  !(self.view.window?.firstResponder is NSTextView)
            else { return event }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "a", !self.machines.isEmpty {
                self.tableView.selectAll(nil)
                return nil
            }
            if event.keyCode == 51, flags == .command || flags.isEmpty {
                let ids = self.selectedMachineIDs()
                guard !ids.isEmpty else { return event }
                ServerActions.delete(ids)
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in _: NSTableView) -> Int { machines.count }

    func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
        RXTableRowView(insetX: 4, insetY: 1, cornerRadius: RX.Radius.md)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, machines.indices.contains(row) else { return nil }
        let machine = machines[row]
        let store = TamioStore.shared
        let live = LiveStatusCenter.shared.session(for: machine.id)

        switch col.identifier {
        case ColID.name:
            let cell = (tableView.makeView(withIdentifier: ColID.name, owner: self) as? ServerNameCellView) ?? {
                let c = ServerNameCellView()
                c.identifier = ColID.name
                return c
            }()
            cell.configure(machine: machine, redacted: store.machineRedacted == .all)
            return cell

        case ColID.address:
            let cell = (tableView.makeView(withIdentifier: ColID.address, owner: self) as? CenteredRedactableCellView) ?? {
                let c = CenteredRedactableCellView(font: .rxCode, color: .rxInk, lineBreak: .byTruncatingMiddle)
                c.identifier = ColID.address
                return c
            }()
            cell.redactable.stringValue = machine.remoteAddress
            cell.redactable.isRedacted = (store.machineRedacted != .none)
            return cell

        case ColID.identity:
            let cell = reusableLabelCell(in: tableView, id: ColID.identity, font: .rxBody)
            if machine.signsInWithoutCredentials {
                cell.label.stringValue = String(localized: "None")
                cell.label.textColor = .rxInk
            } else if let raw = machine.associatedIdentity, let id = UUID(uuidString: raw) {
                let ident = store.identityGroup[id]
                cell.label.stringValue = ident.isPrivate ? String(localized: "Password") : ident.displayName
                cell.label.textColor = .rxInk
            } else {
                cell.label.stringValue = "—"
                cell.label.textColor = .rxInkSecondary
            }
            return cell

        case ColID.cpu, ColID.mem, ColID.disk, ColID.net:
            let cell = reusableLabelCell(in: tableView, id: col.identifier, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
            applyLiveMetric(to: cell.label, column: col.identifier, session: live)
            return cell

        case ColID.lastUsed:
            let cell = reusableLabelCell(in: tableView, id: ColID.lastUsed, font: .rxBody)
            cell.label.stringValue = RXFormat.relative(machine.lastConnection)
            cell.label.textColor = .rxInkSecondary
            return cell

        case ColID.actions:
            let cell = (tableView.makeView(withIdentifier: ColID.actions, owner: self) as? ServerActionsCellView) ?? {
                let c = ServerActionsCellView()
                c.identifier = ColID.actions
                return c
            }()
            cell.configure(machine: machine.id)
            return cell

        default:
            return nil
        }
    }

    private func reusableLabelCell(in tableView: NSTableView, id: NSUserInterfaceItemIdentifier, font: NSFont) -> CenteredLabelCellView {
        if let existing = tableView.makeView(withIdentifier: id, owner: self) as? CenteredLabelCellView {
            return existing
        }
        let cell = CenteredLabelCellView(font: font)
        cell.identifier = id
        return cell
    }

    private func applyLiveMetric(to tf: NSTextField, column: NSUserInterfaceItemIdentifier, session: MonitorSession?) {
        guard let session, session.status.hasData else {
            tf.stringValue = "—"
            tf.textColor = .rxInkTertiary
            return
        }
        let st = session.status
        switch column {
        case ColID.cpu:
            let pct = Double(st.processor.summary.sumUsed)
            tf.stringValue = "\(RXFormat.percent(pct))%"
            tf.textColor = rxUsageNSColor(pct, base: .rxInk)
        case ColID.mem:
            let pct = st.memoryUsedPercent
            tf.stringValue = "\(RXFormat.percent(pct))%"
            tf.textColor = rxUsageNSColor(pct, base: .rxInk)
        case ColID.disk:
            let root = st.fileSystem.elements.first { $0.mountPoint == "/" } ?? st.fileSystem.elements.max { $0.percent < $1.percent }
            if let root {
                let pct = Double(root.percent)
                tf.stringValue = "\(RXFormat.percent(pct))%"
                tf.textColor = rxUsageNSColor(pct, base: .rxInk)
            } else {
                tf.stringValue = "—"
                tf.textColor = .rxInkTertiary
            }
        case ColID.net:
            let tx = RXFormat.rateString(Double(st.totalTransmitPerSecond))
            let rx = RXFormat.rateString(Double(st.totalReceivePerSecond))
            tf.stringValue = "↑ \(tx)  ↓ \(rx)"
            tf.textColor = .rxInkSecondary
        default:
            break
        }
    }
}

extension ServersViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard machines.indices.contains(row) else { return }

        let built: NSMenu
        if tableView.selectedRowIndexes.contains(row), tableView.selectedRowIndexes.count > 1 {
            let ids = selectedMachineIDs()
            built = ServerMenuBuilder.multiMenu(for: ids) { [weak self] in
                self?.tableView.deselectAll(nil)
            }
        } else {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            built = ServerMenuBuilder.menu(for: machines[row].id, includesTools: true)
        }
        for item in built.items {
            built.removeItem(item)
            menu.addItem(item)
        }
    }
}

// MARK: - Table Cells & Hover

private final class HoverTrackingTableView: NSTableView {
    private var hoveredRow = -1
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        setHoveredRow(row(at: pt))
    }

    override func mouseExited(with _: NSEvent) {
        setHoveredRow(-1)
    }

    private func setHoveredRow(_ next: Int) {
        guard next != hoveredRow else { return }
        let old = hoveredRow
        hoveredRow = next
        if old >= 0, let rv = rowView(atRow: old, makeIfNecessary: false) { rv.needsDisplay = true }
        if next >= 0, let rv = rowView(atRow: next, makeIfNecessary: false) { rv.needsDisplay = true }
    }

    override func drawBackground(inClipRect clipRect: NSRect) {
        super.drawBackground(inClipRect: clipRect)
        if hoveredRow >= 0, hoveredRow < numberOfRows, !isRowSelected(hoveredRow) {
            let rect = self.rect(ofRow: hoveredRow).insetBy(dx: 2, dy: 1)
            NSColor.rxRowHover.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        }
    }
}

private final class ServerNameCellView: NSView {
    private let flagLabel = NSTextField.rxLabel("", font: .systemFont(ofSize: 13))
    private let nameLabel = RXRedactableLabel("", font: .rxBody, color: .rxInk, lineBreak: .byTruncatingTail)
    private let groupTag = RXTagView("")

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(flagLabel)
        addSubview(nameLabel)
        addSubview(groupTag)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    func configure(machine: RDMachine, redacted: Bool) {
        if let flag = machine.countryFlag {
            flagLabel.stringValue = flag
            flagLabel.isHidden = false
        } else {
            flagLabel.isHidden = true
        }
        nameLabel.stringValue = machine.name
        nameLabel.isRedacted = redacted
        if !machine.group.isEmpty {
            groupTag.configure(machine.group)
            groupTag.isHidden = false
        } else {
            groupTag.isHidden = true
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        var x: CGFloat = 0
        if !flagLabel.isHidden {
            let fs = flagLabel.intrinsicContentSize
            flagLabel.frame = NSRect(x: x, y: (h - fs.height) / 2, width: ceil(fs.width), height: ceil(fs.height))
            x += ceil(fs.width) + 6
        }
        let tagW: CGFloat = groupTag.isHidden ? 0 : groupTag.intrinsicContentSize.width + 6
        let maxNameW = max(20, bounds.width - x - tagW)
        let nameW = min(ceil(nameLabel.intrinsicContentSize.width), maxNameW)
        let nameH = ceil(nameLabel.intrinsicContentSize.height)
        nameLabel.frame = NSRect(x: x, y: (h - nameH) / 2, width: nameW, height: nameH)
        x += nameW + 6
        if !groupTag.isHidden {
            let ts = groupTag.intrinsicContentSize
            groupTag.frame = NSRect(x: x, y: (h - ts.height) / 2, width: ts.width, height: ts.height)
        }
    }
}

@MainActor
private final class ServerActionsCellView: NSView {
    private var machineID: RDMachine.ID?
    private let filesBtn = RXButton(title: ServerTool.files.title, kind: .bordered, size: .small, tracksHover: false)
    private let monitorBtn = RXButton(title: ServerTool.monitor.title, kind: .bordered, size: .small, tracksHover: false)
    private let termBtn = RXButton(title: ServerTool.terminal.title, kind: .bordered, size: .small, tracksHover: false)

    override init(frame: NSRect) {
        super.init(frame: frame)
        filesBtn.onAction = { [weak self] in if let id = self?.machineID { ServerTool.files.show(id) } }
        monitorBtn.onAction = { [weak self] in if let id = self?.machineID { ServerTool.monitor.show(id) } }
        termBtn.onAction = { [weak self] in if let id = self?.machineID { ServerTool.terminal.show(id) } }
        addSubview(filesBtn)
        addSubview(monitorBtn)
        addSubview(termBtn)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    func configure(machine: RDMachine.ID) {
        machineID = machine
    }

    override func layout() {
        super.layout()
        let h = RX.smallControlHeight
        let y = (bounds.height - h) / 2
        let gap: CGFloat = RX.Space.s1
        let tw = termBtn.intrinsicContentSize.width
        let mw = monitorBtn.intrinsicContentSize.width
        let fw = filesBtn.intrinsicContentSize.width
        var x = bounds.width - tw
        termBtn.frame = NSRect(x: x, y: y, width: tw, height: h)
        x -= gap + mw
        monitorBtn.frame = NSRect(x: x, y: y, width: mw, height: h)
        x -= gap + fw
        filesBtn.frame = NSRect(x: x, y: y, width: fw, height: h)
    }
}

private final class RedactionBannerNSView: NSView {
    var onTurnOff: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = RX.Radius.lg
        layer?.cornerCurve = .continuous

        let icon = NSImageView()
        icon.image = RXIcon.nsImage("eye.slash", pointSize: 13)
        icon.contentTintColor = .rxAccent

        let label = NSTextField.rxLabel(String(localized: "Screen-sharing mode: server details are hidden."), font: .rxBody, color: .rxInk, wraps: true)
        let btn = RXButton(title: String(localized: "Show Details"), kind: .bordered, size: .small) { [weak self] in
            self?.onTurnOff?()
        }

        let stack = NSStackView(views: [icon, label, NSView(), btn])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = RX.Space.s2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stack.rxPinEdges(to: self, insets: NSEdgeInsets(top: RX.Space.s2, left: RX.Space.s3, bottom: RX.Space.s2, right: RX.Space.s3))
        updateColor()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColor()
    }

    private func updateColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.rxAccentFill.cgColor
        }
    }
}

@MainActor
private final class CenteredLabelCellView: NSView {
    let label: NSTextField

    init(font: NSFont) {
        label = NSTextField.rxLabel("", font: font, color: .rxInk)
        label.lineBreakMode = .byTruncatingTail
        super.init(frame: .zero)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    override func layout() {
        super.layout()
        let lh = ceil(label.intrinsicContentSize.height)
        label.frame = NSRect(x: 0, y: floor((bounds.height - lh) / 2), width: bounds.width, height: lh)
    }
}

@MainActor
private final class CenteredRedactableCellView: NSView {
    let redactable: RXRedactableLabel

    init(font: NSFont, color: NSColor, lineBreak: NSLineBreakMode) {
        redactable = RXRedactableLabel("", font: font, color: color, lineBreak: lineBreak)
        super.init(frame: .zero)
        addSubview(redactable)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    override func layout() {
        super.layout()
        let lh = ceil(redactable.intrinsicContentSize.height)
        redactable.frame = NSRect(x: 0, y: floor((bounds.height - lh) / 2), width: bounds.width, height: lh)
    }
}
