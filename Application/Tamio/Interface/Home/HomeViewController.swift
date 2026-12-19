//
//  HomeViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit Home page: NSCollectionView grid of recycled live status cards
//  (in-place updates per visible card, zero SwiftUI diffing) beside a native
//  ServerInspectorViewController panel.
//

import AppKit
import Combine
import MachineStatus
import MachineStatusView
import TamioDesign
import TamioModule

@MainActor
final class HomeViewController: NSViewController, TamioPageController, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let splitStack = NSView()
    private let scrollView = RXTopFadeScrollView()
    private let collectionView = HoverTrackingCollectionView()
    private let flowLayout = RXResponsiveGridFlowLayout(minItemWidth: StatusCardMetrics.minimumWidth, itemHeight: 114)
    private var emptyView: NSView?

    private var inspectorController: ServerInspectorViewController?
    private var inspectorWidthConstraint: NSLayoutConstraint?

    private let groupStrip = HomeGroupPicker()
    private var searchText = ""
    private var machines: [RDMachine] = []
    private var selectedMachineIDs: Set<RDMachine.ID> = []
    private var selectionAnchorID: RDMachine.ID?
    private var inspectorMachineID: RDMachine.ID?

    private var cancellables = Set<AnyCancellable>()
    nonisolated(unsafe) private var keyMonitor: Any?

    private static let itemID = NSUserInterfaceItemIdentifier("StatusCardItem")
    private static let cardHeight: CGFloat = 114
    private static let gridSpacing: CGFloat = RX.Space.s3

    // MARK: - TamioPageController

    var toolbarLeadingView: NSView? {
        rebuildGroupTabs()
        return groupStrip.isHidden ? nil : groupStrip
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
        installEscapeMonitor()
    }

    func pageDidBecomeInactive() {
        removeEscapeMonitor()
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    // MARK: - Lifecycle

    override func loadView() {
        let root = RXFlippedView()
        self.view = root

        groupStrip.onSelect = { filter in
            HomeGroupFilterStore.shared.selection = filter
        }

        flowLayout.minimumInteritemSpacing = Self.gridSpacing
        flowLayout.minimumLineSpacing = Self.gridSpacing
        flowLayout.sectionInset = NSEdgeInsets(
            top: RX.Space.s2,
            left: RX.Space.s4,
            bottom: RX.Space.s6,
            right: RX.Space.s4
        )

        collectionView.collectionViewLayout = flowLayout
        collectionView.isSelectable = false
        collectionView.backgroundColors = [.clear]
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.onBackgroundClick = { [weak self] in
            self?.clearSelection()
        }
        collectionView.register(StatusCardItem.self, forItemWithIdentifier: Self.itemID)

        scrollView.documentView = collectionView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        splitStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(splitStack)
        splitStack.addSubview(scrollView)

        NSLayoutConstraint.activate([
            splitStack.topAnchor.constraint(equalTo: root.topAnchor),
            splitStack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            splitStack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            splitStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            scrollView.topAnchor.constraint(equalTo: splitStack.topAnchor, constant: MainWindow.toolbarHeight),
            scrollView.leadingAnchor.constraint(equalTo: splitStack.leadingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: splitStack.bottomAnchor),
        ])

        scrollTrailingConstraint = scrollView.trailingAnchor.constraint(equalTo: splitStack.trailingAnchor)
        scrollTrailingConstraint.isActive = true

        bindState()
        reloadData()
    }

    private var scrollTrailingConstraint: NSLayoutConstraint!

    override func viewDidLayout() {
        super.viewDidLayout()
        updateInspectorWidth()
        if let window = view.window, groupStrip.updateAvailableWidth(window.frame.width),
           AppRouter.shared.route == .home {
            MainWindowController.shared.rebuildToolbar(for: self)
        }
    }

    // MARK: - Bindings

    private func bindState() {
        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                guard let self else { return }
                let previousSize = self.groupStrip.intrinsicContentSize
                self.rebuildGroupTabs()
                if previousSize != self.groupStrip.intrinsicContentSize, AppRouter.shared.route == .home {
                    MainWindowController.shared.rebuildToolbar(for: self)
                }
                self.reloadData()
            }
            .store(in: &cancellables)

        HomeGroupFilterStore.shared.$selection
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildGroupTabs()
                self?.reloadData()
            }
            .store(in: &cancellables)

        LiveStatusCenter.shared.$isEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refreshVisibleCards()
            }
            .store(in: &cancellables)

        LiveStatusCenter.shared.objectWillChange
            .throttle(for: .milliseconds(150), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                self?.refreshVisibleCards()
            }
            .store(in: &cancellables)
    }

    private func rebuildGroupTabs() {
        let all = TamioStore.shared.machineGroup.machines
        let groups = Set(all.map(\.group)).filter { !$0.isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !groups.isEmpty else {
            groupStrip.isHidden = true
            return
        }
        groupStrip.isHidden = false
        var options: [RXTabStrip<HomeGroupFilter>.Option] = [
            .init(.all, String(localized: "All"), tooltip: all.count == 1 ? String(localized: "1 server") : String(localized: "\(all.count) servers")),
        ]
        for g in groups {
            let count = all.filter { $0.group == g }.count
            options.append(.init(.group(g), g, tooltip: count == 1 ? String(localized: "1 server") : String(localized: "\(count) servers")))
        }
        let resolved = HomeGroupFilterStore.shared.selection.resolved(in: all)
        if resolved != HomeGroupFilterStore.shared.selection {
            HomeGroupFilterStore.shared.selection = resolved
        }
        groupStrip.setOptions(options, selection: resolved)
    }

    private func reloadData() {
        let store = TamioStore.shared
        let filter = HomeGroupFilterStore.shared.selection.resolved(in: store.machineGroup.machines)
        machines = filter.machines(in: store, search: searchText)

        let visibleIDs = Set(machines.map(\.id))
        let pruned = selectedMachineIDs.intersection(visibleIDs)
        if pruned != selectedMachineIDs {
            selectedMachineIDs = pruned
            if let anchor = selectionAnchorID, !visibleIDs.contains(anchor) {
                selectionAnchorID = nil
            }
            syncSelectionUI()
        }

        emptyView?.removeFromSuperview()
        emptyView = nil

        if store.machineGroup.machines.isEmpty {
            scrollView.isHidden = true
            let card = RXCardView()
            let empty = RXEmptyStateView(
                icon: "server.rack",
                title: String(localized: "Save a server to reach it in one click"),
                message: String(localized: "Its live load, CPU, memory, disk and traffic show here, and it opens a terminal or files in one click."),
                primaryTitle: String(localized: "New Server"),
                primaryAction: { AppRouter.shared.presentNewServer = true }
            )
            empty.translatesAutoresizingMaskIntoConstraints = false
            card.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(empty)
            splitStack.addSubview(card)
            NSLayoutConstraint.activate([
                card.topAnchor.constraint(equalTo: splitStack.topAnchor, constant: MainWindow.toolbarHeight + RX.Space.s2),
                card.leadingAnchor.constraint(equalTo: splitStack.leadingAnchor, constant: RX.Space.s4),
                card.trailingAnchor.constraint(equalTo: splitStack.trailingAnchor, constant: -RX.Space.s4),
                card.heightAnchor.constraint(equalToConstant: 240),
                empty.topAnchor.constraint(equalTo: card.topAnchor),
                empty.bottomAnchor.constraint(equalTo: card.bottomAnchor),
                empty.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                empty.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            ])
            emptyView = card
        } else if machines.isEmpty {
            scrollView.isHidden = true
            let card = RXCardView()
            let title: String
            switch filter {
            case .all: title = String(localized: "No servers match “\(searchText)”")
            case .ungrouped: title = String(localized: "No servers in no group match “\(searchText)”")
            case let .group(name): title = String(localized: "No servers in \(name) match “\(searchText)”")
            }
            let empty = RXEmptyStateView(icon: "magnifyingglass", title: title, message: "")
            empty.translatesAutoresizingMaskIntoConstraints = false
            card.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(empty)
            splitStack.addSubview(card)
            NSLayoutConstraint.activate([
                card.topAnchor.constraint(equalTo: splitStack.topAnchor, constant: MainWindow.toolbarHeight + RX.Space.s2),
                card.leadingAnchor.constraint(equalTo: splitStack.leadingAnchor, constant: RX.Space.s4),
                card.trailingAnchor.constraint(equalTo: splitStack.trailingAnchor, constant: -RX.Space.s4),
                card.heightAnchor.constraint(equalToConstant: 180),
                empty.topAnchor.constraint(equalTo: card.topAnchor),
                empty.bottomAnchor.constraint(equalTo: card.bottomAnchor),
                empty.leadingAnchor.constraint(equalTo: card.leadingAnchor),
                empty.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            ])
            emptyView = card
        } else {
            scrollView.isHidden = false
            collectionView.reloadData()
        }
    }

    private func refreshVisibleCards() {
        for item in collectionView.visibleItems() {
            (item as? StatusCardItem)?.rebindLiveSession()
        }
    }

    // MARK: - Selection & Inspector

    private var orderedSelectedMachineIDs: [RDMachine.ID] {
        machines.map(\.id).filter { selectedMachineIDs.contains($0) }
    }

    private func handleCardSelection(_ id: RDMachine.ID, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            if selectedMachineIDs.contains(id) {
                selectedMachineIDs.remove(id)
            } else {
                selectedMachineIDs.insert(id)
            }
            selectionAnchorID = id
        } else if modifiers.contains(.shift) {
            let anchor = selectionAnchorID ?? selectedMachineIDs.first ?? id
            let ordered = machines.map(\.id)
            if let a = ordered.firstIndex(of: anchor), let b = ordered.firstIndex(of: id) {
                selectedMachineIDs = Set(ordered[min(a, b) ... max(a, b)])
            } else {
                selectedMachineIDs = [id]
            }
            selectionAnchorID = anchor
        } else {
            selectedMachineIDs = [id]
            selectionAnchorID = id
        }
        syncSelectionUI()
    }

    private func clearSelection() {
        guard !selectedMachineIDs.isEmpty || inspectorController != nil else { return }
        selectedMachineIDs.removeAll()
        selectionAnchorID = nil
        syncSelectionUI()
    }

    private func syncSelectionUI() {
        for item in collectionView.visibleItems() {
            if let card = item as? StatusCardItem, let id = card.machineID {
                card.setSelected(selectedMachineIDs.contains(id))
            }
        }

        let targetInspectorID: RDMachine.ID? = selectedMachineIDs.count == 1 ? selectedMachineIDs.first : nil
        let old = inspectorMachineID
        inspectorMachineID = targetInspectorID

        if let id = targetInspectorID {
            if let existing = inspectorController {
                if old != id { existing.setMachine(id) }
            } else {
                let inspector = ServerInspectorViewController(machine: id) { [weak self] in
                    self?.clearSelection()
                }
                addChild(inspector)
                let iv = inspector.view
                iv.translatesAutoresizingMaskIntoConstraints = false
                splitStack.addSubview(iv)

                scrollTrailingConstraint.isActive = false
                let widthC = iv.widthAnchor.constraint(equalToConstant: computedInspectorWidth())
                inspectorWidthConstraint = widthC
                scrollTrailingConstraint = scrollView.trailingAnchor.constraint(equalTo: iv.leadingAnchor)

                NSLayoutConstraint.activate([
                    scrollTrailingConstraint,
                    iv.topAnchor.constraint(equalTo: splitStack.topAnchor, constant: MainWindow.toolbarHeight),
                    iv.trailingAnchor.constraint(equalTo: splitStack.trailingAnchor, constant: -RX.Space.s3),
                    iv.bottomAnchor.constraint(equalTo: splitStack.bottomAnchor, constant: -RX.Space.s4),
                    widthC,
                ])
                inspectorController = inspector
                splitStack.layoutSubtreeIfNeeded()
                flowLayout.invalidateLayout()
            }
        } else if let existing = inspectorController {
            existing.view.removeFromSuperview()
            existing.removeFromParent()
            inspectorController = nil
            inspectorWidthConstraint = nil
            scrollTrailingConstraint.isActive = false
            scrollTrailingConstraint = scrollView.trailingAnchor.constraint(equalTo: splitStack.trailingAnchor)
            scrollTrailingConstraint.isActive = true
            splitStack.layoutSubtreeIfNeeded()
            flowLayout.invalidateLayout()
        }
    }

    private func computedInspectorWidth() -> CGFloat {
        let pageW = max(600, view.bounds.width)
        return min(ServerInspector.width, max(300, pageW.rounded() - StatusCardMetrics.minimumWidth - RX.Space.s4 * 2))
    }

    private func updateInspectorWidth() {
        guard let inspectorWidthConstraint else { return }
        let target = computedInspectorWidth()
        if abs(inspectorWidthConstraint.constant - target) > 0.5 {
            inspectorWidthConstraint.constant = target
        }
    }

    private func installEscapeMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  AppRouter.shared.serverEditor == nil,
                  !(self.view.window?.firstResponder is NSTextView)
            else { return event }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 53, !self.selectedMachineIDs.isEmpty {
                self.clearSelection()
                return nil
            }
            if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "a", !self.machines.isEmpty {
                self.selectedMachineIDs = Set(self.machines.map(\.id))
                self.syncSelectionUI()
                return nil
            }
            if event.keyCode == 51, flags == .command || flags.isEmpty, !self.selectedMachineIDs.isEmpty {
                ServerActions.delete(self.orderedSelectedMachineIDs)
                return nil
            }
            return event
        }
    }

    private func removeEscapeMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    // MARK: - NSCollectionViewDataSource & DelegateFlowLayout

    func collectionView(_: NSCollectionView, numberOfItemsInSection _: Int) -> Int {
        machines.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: Self.itemID, for: indexPath) as! StatusCardItem
        let machine = machines[indexPath.item]
        item.configure(
            machine: machine,
            redacted: TamioStore.shared.machineRedacted == .all,
            selected: selectedMachineIDs.contains(machine.id),
            onSelect: { [weak self] modifiers in
                self?.handleCardSelection(machine.id, modifiers: modifiers)
            },
            onDoubleClick: { ServerTool.terminal.show(machine.id) },
            onContextMenu: { [weak self] in
                guard let self else { return ServerMenuBuilder.menu(for: machine.id, includesTools: true) }
                if self.selectedMachineIDs.contains(machine.id), self.selectedMachineIDs.count > 1 {
                    return ServerMenuBuilder.multiMenu(for: self.orderedSelectedMachineIDs) { [weak self] in
                        self?.clearSelection()
                    }
                }
                if self.selectedMachineIDs.count > 1 {
                    self.selectedMachineIDs = [machine.id]
                    self.selectionAnchorID = machine.id
                    self.syncSelectionUI()
                }
                return ServerMenuBuilder.menu(for: machine.id, includesTools: true)
            }
        )
        return item
    }
}

// MARK: - Recycled StatusCard NSCollectionViewItem

@MainActor
private final class StatusCardItem: NSCollectionViewItem {
    private(set) var machineID: RDMachine.ID?
    private let card = StatusCardContentView()
    private var sessionCancellable: AnyCancellable?
    private var boundSessionID: UUID?

    override func loadView() {
        self.view = card
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        sessionCancellable?.cancel()
        sessionCancellable = nil
        boundSessionID = nil
        machineID = nil
    }

    func configure(
        machine: RDMachine,
        redacted: Bool,
        selected: Bool,
        onSelect: @escaping (NSEvent.ModifierFlags) -> Void,
        onDoubleClick: @escaping () -> Void,
        onContextMenu: @escaping () -> NSMenu
    ) {
        machineID = machine.id
        card.configureHeader(machine: machine, redacted: redacted)
        card.isSelectedCard = selected
        card.onSelect = onSelect
        card.onDoubleClick = onDoubleClick
        card.onOpenTerminal = { ServerTool.terminal.show(machine.id) }
        card.onMoreMenu = { ServerMenuBuilder.menu(for: machine.id, includesTools: false) }
        card.onContextMenu = onContextMenu
        card.onEdit = { ServerActions.edit(machine.id) }
        rebindLiveSession()
    }

    func setSelected(_ selected: Bool) {
        card.isSelectedCard = selected
    }

    func rebindLiveSession() {
        guard let machineID else { return }
        let session = LiveStatusCenter.shared.session(for: machineID)
        if session?.id != boundSessionID {
            sessionCancellable?.cancel()
            boundSessionID = session?.id
            if let session {
                sessionCancellable = session.objectWillChange
                    .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
                    .sink { [weak self, weak session] _ in
                        guard let self, let session else { return }
                        self.card.updateLive(session: session)
                    }
            }
        }
        card.updateLive(session: session)
    }
}

@MainActor
private final class StatusCardContentView: RXCardView {
    var onSelect: ((NSEvent.ModifierFlags) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onOpenTerminal: (() -> Void)?
    var onMoreMenu: (() -> NSMenu)?
    var onContextMenu: (() -> NSMenu)?
    var onEdit: (() -> Void)?

    // Header
    private let dotView = NSView()
    private let flagLabel = NSTextField.rxLabel("", font: .systemFont(ofSize: 15))
    private let nameLabel = RXRedactableLabel("", font: .systemFont(ofSize: 13, weight: .bold), color: .rxInk, lineBreak: .byTruncatingTail)
    private let osImageView = NSImageView()
    private let osLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary)
    private let terminalButton = RXButton(title: String(localized: "Terminal"), systemImage: "terminal", kind: .plain, size: .small, iconOnly: true, tracksHover: false)
    private let moreButton = RXButton(title: String(localized: "More"), systemImage: "ellipsis", kind: .plain, size: .small, iconOnly: true, tracksHover: false)

    // Gauges container (CPU / MEM / DISK)
    private let gaugesView = NSView()
    private let cpuRing = RXRingGaugeView(size: 40)
    private let memRing = RXRingGaugeView(size: 40)
    private let diskRing = RXRingGaugeView(size: 40)
    private let cpuCap = NSTextField.rxLabel("CPU", font: .systemFont(ofSize: 11, weight: .medium), color: .rxInkSecondary, alignment: .center)
    private let memCap = NSTextField.rxLabel("MEM", font: .systemFont(ofSize: 11, weight: .medium), color: .rxInkSecondary, alignment: .center)
    private let diskCap = NSTextField.rxLabel("DISK", font: .systemFont(ofSize: 11, weight: .medium), color: .rxInkSecondary, alignment: .center)

    // Fallback state container (Connecting / Offline / Unfollowed)
    private let statusContainer = NSView()
    private let spinner = NSProgressIndicator()
    private let statusIcon = NSImageView()
    private let statusText = NSTextField.rxLabel("", font: .rxBody, color: .rxInkSecondary, wraps: true)
    private let editButton = RXButton(title: String(localized: "Edit Server"), kind: .bordered, size: .small, tracksHover: false)

    init() {
        super.init(cornerRadius: RX.Radius.card, glassy: true)

        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 3.5

        osImageView.imageScaling = .scaleProportionallyDown
        osImageView.contentTintColor = .rxInkSecondary

        terminalButton.toolTip = String(localized: "Open Terminal")
        terminalButton.onAction = { [weak self] in self?.onOpenTerminal?() }

        moreButton.toolTip = String(localized: "More actions")
        moreButton.onAction = { [weak self] in
            guard let self, let menu = self.onMoreMenu?() else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: self.moreButton.bounds.height + 2), in: self.moreButton)
        }

        editButton.onAction = { [weak self] in self?.onEdit?() }

        spinner.style = .spinning
        spinner.controlSize = .small
        statusIcon.imageScaling = .scaleProportionallyDown

        for sub: NSView in [dotView, flagLabel, nameLabel, osImageView, osLabel, terminalButton, moreButton, gaugesView, statusContainer] {
            addSubview(sub)
        }
        for sub: NSView in [cpuRing, memRing, diskRing, cpuCap, memCap, diskCap] {
            gaugesView.addSubview(sub)
        }
        for sub: NSView in [spinner, statusIcon, statusText, editButton] {
            statusContainer.addSubview(sub)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configureHeader(machine: RDMachine, redacted: Bool) {
        if let flag = machine.countryFlag {
            flagLabel.stringValue = flag
            flagLabel.isHidden = false
        } else {
            flagLabel.stringValue = ""
            flagLabel.isHidden = true
        }
        nameLabel.stringValue = machine.name.uppercased()
        nameLabel.isRedacted = redacted
        needsLayout = true
    }

    func updateLive(session: MonitorSession?) {
        guard let session else {
            dotView.layer?.backgroundColor = NSColor.rxInkTertiary.cgColor
            dotView.toolTip = nil
            osImageView.isHidden = true
            osLabel.isHidden = true
            gaugesView.isHidden = true
            statusContainer.isHidden = false
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            statusIcon.isHidden = false
            statusIcon.image = RXIcon.nsImage("key", pointSize: 13)
            statusIcon.contentTintColor = .rxInkSecondary
            let enabled = LiveStatusCenter.shared.isEnabled
            statusText.stringValue = enabled
                ? String(localized: "Add a password or key to see live status.")
                : String(localized: "Live status is off in Settings.")
            editButton.isHidden = !enabled
            needsLayout = true
            return
        }

        // Phase dot
        let dotColor: NSColor
        switch session.phase {
        case .connected:
            dotColor = session.status.hasData ? .rxSuccess : .rxWarning
            dotView.toolTip = String(localized: "Live")
        case .connecting:
            dotColor = .rxWarning
            dotView.toolTip = String(localized: "Connecting…")
        case let .failed(msg):
            dotColor = .rxDanger
            dotView.toolTip = String(localized: "Offline: \(msg)")
        case .closed:
            dotColor = .rxDanger
            dotView.toolTip = String(localized: "Closed")
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dotView.layer?.backgroundColor = dotColor.cgColor
        }

        let prevGaugesHidden = gaugesView.isHidden
        let prevStatusHidden = statusContainer.isHidden
        let prevOSHidden = osImageView.isHidden
        let prevOSLabel = osLabel.stringValue
        let prevSpinnerHidden = spinner.isHidden

        // OS badge + release/uptime
        let sys = session.status.system
        if let logo = OSLogo.nsImage(for: sys.releaseName) {
            if osImageView.image !== logo { osImageView.image = logo }
            osImageView.isHidden = false
            osImageView.toolTip = sys.releaseName
        } else {
            osImageView.isHidden = true
        }
        if !sys.releaseName.isEmpty {
            let up = sys.uptimeSec > 0 ? " · " + String(localized: "up \(RXFormat.duration(sys.uptimeSec))") : ""
            osLabel.stringValue = sys.releaseName + up
            osLabel.isHidden = false
        } else {
            osLabel.isHidden = true
        }

        // Body
        if case let .failed(msg) = session.phase, !session.status.hasData {
            gaugesView.isHidden = true
            statusContainer.isHidden = false
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            statusIcon.isHidden = false
            statusIcon.image = RXIcon.nsImage("exclamationmark.triangle", pointSize: 13)
            statusIcon.contentTintColor = .rxDanger
            statusText.stringValue = String(localized: "Offline · \(msg)")
            statusText.toolTip = msg
            editButton.isHidden = true
        } else if session.status.hasData {
            gaugesView.isHidden = false
            statusContainer.isHidden = true
            spinner.stopAnimation(nil)
            let st = session.status
            let root = st.fileSystem.elements.first { $0.mountPoint == "/" }
                ?? st.fileSystem.elements.max { $0.percent < $1.percent }

            cpuRing.fraction = Double(st.processor.summary.sumUsed) / 100
            cpuRing.isEmpty = false
            cpuRing.toolTip = st.cores == 1 ? String(localized: "1 core") : String(localized: "\(st.cores) cores")

            memRing.fraction = st.memoryUsedPercent / 100
            memRing.cacheFraction = st.memory.memTotal > 0 ? st.memoryCacheKB / st.memory.memTotal : 0
            memRing.isEmpty = false
            memRing.toolTip = String(localized: "\(ShortBytes.string(st.memoryUsedKB * 1000)) of \(ShortBytes.string(st.memory.memTotal * 1000))")

            diskRing.fraction = Double(root?.percent ?? 0) / 100
            diskRing.isEmpty = (root == nil)
            diskRing.toolTip = root.map { String(localized: "\($0.used) of \($0.size)") } ?? ""
        } else {
            gaugesView.isHidden = true
            statusContainer.isHidden = false
            statusIcon.isHidden = true
            spinner.isHidden = false
            spinner.startAnimation(nil)
            statusText.stringValue = String(localized: "Connecting…")
            editButton.isHidden = true
        }
        if prevGaugesHidden != gaugesView.isHidden
            || prevStatusHidden != statusContainer.isHidden
            || prevOSHidden != osImageView.isHidden
            || prevOSLabel != osLabel.stringValue
            || prevSpinnerHidden != spinner.isHidden
        {
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        let padX: CGFloat = RX.Space.s3
        let topY: CGFloat = RX.Space.s3
        let headerH: CGFloat = 22

        // Trailing action buttons
        let btnS = RX.smallControlHeight
        moreButton.frame = NSRect(x: bounds.width - padX - btnS, y: topY, width: btnS, height: btnS)
        terminalButton.frame = NSRect(x: moreButton.frame.minX - 2 - btnS, y: topY, width: btnS, height: btnS)
        let rightLimit = terminalButton.frame.minX - RX.Space.s2

        // Leading dot + flag + name + OS
        var x = padX
        dotView.frame = NSRect(x: x, y: topY + (headerH - 7) / 2, width: 7, height: 7)
        x += 7 + RX.Space.s2

        if !flagLabel.isHidden {
            let fs = flagLabel.intrinsicContentSize
            flagLabel.frame = NSRect(x: x, y: topY + (headerH - fs.height) / 2, width: ceil(fs.width), height: ceil(fs.height))
            x += ceil(fs.width) + RX.Space.s2
        }

        let osRoom: CGFloat = osImageView.isHidden ? 0 : 18
        let nameIntrinsic = ceil(nameLabel.intrinsicContentSize.width)
        let maxNameW = max(30, rightLimit - x - osRoom)
        let nameW = min(nameIntrinsic, maxNameW)
        let nameH = ceil(nameLabel.intrinsicContentSize.height)
        nameLabel.frame = NSRect(x: x, y: topY + (headerH - nameH) / 2, width: nameW, height: nameH)
        x += nameW + 4

        if !osImageView.isHidden, x + 12 <= rightLimit {
            osImageView.frame = NSRect(x: x, y: topY + (headerH - 12) / 2, width: 12, height: 12)
            x += 16
            let osW = ceil(osLabel.intrinsicContentSize.width) + 4
            if !osLabel.isHidden, x + osW <= rightLimit {
                let oh = ceil(osLabel.intrinsicContentSize.height)
                osLabel.frame = NSRect(x: x, y: topY + (headerH - oh) / 2, width: osW, height: oh)
            } else {
                osLabel.frame = .zero
            }
        } else {
            osImageView.frame = .zero
            osLabel.frame = .zero
        }

        // Body rect (leaves balanced 14pt bottom breathing room under the rings)
        let bodyRect = NSRect(x: padX, y: topY + headerH + 8, width: bounds.width - padX * 2, height: 58)
        gaugesView.frame = bodyRect
        statusContainer.frame = bodyRect

        // Layout 3 gauges evenly
        let colW = bodyRect.width / 3
        let rings = [(cpuRing, cpuCap), (memRing, memCap), (diskRing, diskCap)]
        for (i, pair) in rings.enumerated() {
            let cx = colW * (CGFloat(i) + 0.5)
            pair.0.frame = NSRect(x: cx - 20, y: 0, width: 40, height: 40)
            let ch = ceil(pair.1.intrinsicContentSize.height)
            pair.1.frame = NSRect(x: colW * CGFloat(i), y: 44, width: colW, height: ch)
        }

        // Layout fallback status row
        var sx: CGFloat = 0
        if !spinner.isHidden {
            spinner.frame = NSRect(x: sx, y: (bodyRect.height - 16) / 2, width: 16, height: 16)
            sx += 24
        } else if !statusIcon.isHidden {
            statusIcon.frame = NSRect(x: sx, y: (bodyRect.height - 14) / 2, width: 14, height: 14)
            sx += 22
        }
        let editW: CGFloat = editButton.isHidden ? 0 : editButton.intrinsicContentSize.width + 8
        if !editButton.isHidden {
            let ew = editButton.intrinsicContentSize.width
            editButton.frame = NSRect(x: bodyRect.width - ew, y: (bodyRect.height - RX.smallControlHeight) / 2, width: ew, height: RX.smallControlHeight)
        }
        let textW = max(40, bodyRect.width - sx - editW)
        let th = min(bodyRect.height, ceil(statusText.sizeThatFits(NSSize(width: textW, height: bodyRect.height)).height))
        statusText.frame = NSRect(x: sx, y: (bodyRect.height - th) / 2, width: textW, height: th)
    }

    override func mouseDown(with event: NSEvent) {
        onSelect?(event.modifierFlags)
        if event.clickCount == 2, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.shift) {
            onDoubleClick?()
        }
    }

    override func menu(for _: NSEvent) -> NSMenu? {
        onContextMenu?()
    }
}

/// Single tracking area for the whole Home grid so scrolling 40+ cards never
/// invalidates per-card tracking regions.
@MainActor
private final class HoverTrackingCollectionView: NSCollectionView {
    var onBackgroundClick: (() -> Void)?
    private var tracking: NSTrackingArea?
    private weak var hoveredCard: StatusCardContentView?

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if indexPathForItem(at: pt) == nil {
            onBackgroundClick?()
        }
        super.mouseDown(with: event)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let card: StatusCardContentView?
        if let ip = indexPathForItem(at: pt), let item = item(at: ip) {
            card = item.view as? StatusCardContentView
        } else {
            card = nil
        }
        if hoveredCard !== card {
            hoveredCard?.isHoveredCard = false
            card?.isHoveredCard = true
            hoveredCard = card
        }
    }

    override func mouseExited(with _: NSEvent) {
        hoveredCard?.isHoveredCard = false
        hoveredCard = nil
    }
}

/// Keep the toolbar usable at the minimum window width, including the search field.
@MainActor
private final class HomeGroupPicker: NSView {
    private let tabs = RXTabStrip<HomeGroupFilter>()
    private let menuButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private var options: [RXTabStrip<HomeGroupFilter>.Option] = []
    var onSelect: ((HomeGroupFilter) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        tabs.onSelect = { [weak self] in self?.onSelect?($0) }
        addSubview(tabs)
        addSubview(menuButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private var availableWidth: CGFloat = 340

    func updateAvailableWidth(_ windowWidth: CGFloat) -> Bool {
        let previous = intrinsicContentSize
        // Reserve the sidebar, search field, New button and toolbar spacing.
        availableWidth = 340 + max(0, windowWidth - MainWindow.minimumSize.width)
        return intrinsicContentSize != previous
    }

    override var intrinsicContentSize: NSSize {
        guard !isHidden else { return .zero }
        let width = tabs.intrinsicContentSize.width
        return NSSize(width: width <= availableWidth ? width : 180, height: 28)
    }

    func setOptions(_ options: [RXTabStrip<HomeGroupFilter>.Option], selection: HomeGroupFilter) {
        self.options = options
        tabs.setOptions(options, selection: selection)
        let menu = NSMenu()
        let title = options.first { $0.value == selection }?.title ?? String(localized: "All")
        let header = NSMenuItem()
        header.title = title
        menu.addItem(header)
        for (index, option) in options.enumerated() {
            let item = NSMenuItem(title: option.title, action: #selector(selectGroup(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.toolTip = option.tooltip
            item.state = option.value == selection ? .on : .off
            menu.addItem(item)
        }
        menuButton.menu = menu
        menuButton.toolTip = title
        menuButton.setAccessibilityLabel(title)
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    override func layout() {
        super.layout()
        tabs.isHidden = tabs.intrinsicContentSize.width > bounds.width
        menuButton.isHidden = !tabs.isHidden
        if tabs.isHidden {
            let title = menuButton.toolTip ?? ""
            let font = menuButton.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let width = (title as NSString).size(withAttributes: [.font: font]).width
            menuButton.title = width + 44 <= bounds.width ? title : String(localized: "Group")
            menuButton.frame = bounds
        } else {
            tabs.frame = bounds
        }
    }

    @objc private func selectGroup(_ sender: NSMenuItem) {
        guard options.indices.contains(sender.tag) else { return }
        onSelect?(options[sender.tag].value)
    }
}
