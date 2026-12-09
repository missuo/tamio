//
//  HomeView.swift
//  TamioMobile
//
//  Pure UIKit Home page: recycled UICollectionView of live StatusCardCells,
//  group filter segmented strip, UISearchController, and adaptive Inspector
//  (side-by-side on wide iPad, modal sheet on iPhone).
//

import Combine
import MachineStatus
import MachineStatusView
import TamioDesign
import TamioModule
import UIKit

@MainActor
final class HomeViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UISearchResultsUpdating {
    private let groupSegment = UISegmentedControl()
    private let groupBar = UIScrollView()
    private var groupBarHeightConstraint: NSLayoutConstraint!
    private var collectionTopToGroupBar: NSLayoutConstraint!
    private var collectionTopToView: NSLayoutConstraint!
    private var needsScrollToTop = false
    private var collectionView: UICollectionView!
    private let flowLayout = UICollectionViewFlowLayout()
    private let inspectorHost = UIView()
    private var inspectorWidthConstraint: NSLayoutConstraint!
    private var inspectorVC: MobileServerInspectorViewController?

    private var groupFilters: [HomeGroupFilter] = [.all]
    private var machines: [RDMachine] = []
    private var searchText = ""
    private var selectedMachineID: RDMachine.ID?
    private var multiSelectedIDs: Set<RDMachine.ID> = []
    private var isSelecting = false
    private var lastLayoutWidth: CGFloat = 0
    private var cancellables = Set<AnyCancellable>()
    private var emptyView: UIView?
    private var selectBtn: UIBarButtonItem!
    private var batchOpenBtn: UIBarButtonItem!
    private var batchDeleteBtn: UIBarButtonItem!

    private static let cellID = "StatusCardCell"
    private static let sideBySideThreshold: CGFloat = 720
    private static let inspectorWidth: CGFloat = 340

    private var sideBySide: Bool {
        traitCollection.horizontalSizeClass == .regular && view.safeAreaLayoutGuide.layoutFrame.width >= Self.sideBySideThreshold
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Home")
        view.backgroundColor = .rxWindow
        navigationItem.largeTitleDisplayMode = .never

        selectBtn = UIBarButtonItem(title: String(localized: "Select"), style: .plain, target: self, action: #selector(toggleSelectMode))
        navigationItem.leftBarButtonItem = selectBtn

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            style: .plain,
            target: self,
            action: #selector(newServerTapped)
        )

        batchOpenBtn = UIBarButtonItem(title: String(localized: "Open Terminal"), style: .plain, target: self, action: #selector(batchOpenTapped))
        batchDeleteBtn = UIBarButtonItem(title: String(localized: "Delete"), style: .plain, target: self, action: #selector(batchDeleteTapped))
        batchDeleteBtn.tintColor = .rxDanger
        toolbarItems = [batchOpenBtn, UIBarButtonItem.flexibleSpace(), batchDeleteBtn]

        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        search.searchBar.placeholder = String(localized: "Search servers")
        navigationItem.searchController = search

        // Group filter strip
        groupSegment.addTarget(self, action: #selector(groupChanged), for: .valueChanged)
        groupSegment.translatesAutoresizingMaskIntoConstraints = false
        groupBar.showsHorizontalScrollIndicator = false
        groupBar.translatesAutoresizingMaskIntoConstraints = false
        groupBar.addSubview(groupSegment)
        NSLayoutConstraint.activate([
            groupSegment.topAnchor.constraint(equalTo: groupBar.contentLayoutGuide.topAnchor, constant: 6),
            groupSegment.bottomAnchor.constraint(equalTo: groupBar.contentLayoutGuide.bottomAnchor, constant: -6),
            groupSegment.leadingAnchor.constraint(equalTo: groupBar.contentLayoutGuide.leadingAnchor, constant: RX.Space.s4),
            groupSegment.trailingAnchor.constraint(equalTo: groupBar.contentLayoutGuide.trailingAnchor, constant: -RX.Space.s4),
            groupSegment.heightAnchor.constraint(equalToConstant: 32),
        ])

        flowLayout.minimumInteritemSpacing = RX.Space.s3
        flowLayout.minimumLineSpacing = RX.Space.s3
        flowLayout.sectionInset = UIEdgeInsets(top: RX.Space.s2, left: RX.Space.s4, bottom: RX.Space.s6, right: RX.Space.s4)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .onDrag
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(MobileStatusCardCell.self, forCellWithReuseIdentifier: Self.cellID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false

        inspectorHost.backgroundColor = .clear
        inspectorHost.translatesAutoresizingMaskIntoConstraints = false
        inspectorWidthConstraint = inspectorHost.widthAnchor.constraint(equalToConstant: 0)
        groupBarHeightConstraint = groupBar.heightAnchor.constraint(equalToConstant: 0)
        collectionTopToGroupBar = collectionView.topAnchor.constraint(equalTo: groupBar.bottomAnchor)
        collectionTopToView = collectionView.topAnchor.constraint(equalTo: view.topAnchor)

        view.addSubview(groupBar)
        view.addSubview(collectionView)
        view.addSubview(inspectorHost)

        NSLayoutConstraint.activate([
            groupBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            groupBar.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            groupBar.trailingAnchor.constraint(equalTo: inspectorHost.leadingAnchor),
            groupBarHeightConstraint,

            collectionTopToGroupBar,
            collectionView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: inspectorHost.leadingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            inspectorHost.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            inspectorHost.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            inspectorHost.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            inspectorWidthConstraint,
        ])

        bindState()
        rebuildGroups()
        reloadData()

        #if DEBUG
            if ProcessInfo.processInfo.environment["TAMIO_PREVIEW_OPEN"] == "inspector" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    if let first = TamioStore.shared.machineGroup.machines.first?.id {
                        self?.selectMachine(first)
                    }
                }
            }
        #endif
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isSelecting { setSelectMode(false, animated: false) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if needsScrollToTop {
            needsScrollToTop = false
            collectionView.contentOffset = CGPoint(x: collectionView.contentOffset.x, y: -collectionView.adjustedContentInset.top)
        }
        let w = collectionView.bounds.width
        if abs(w - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = w
            flowLayout.invalidateLayout()
        }
    }

    @objc private func toggleSelectMode() {
        setSelectMode(!isSelecting, animated: true)
    }

    private func setSelectMode(_ active: Bool, animated: Bool) {
        guard isSelecting != active else { return }
        isSelecting = active
        multiSelectedIDs.removeAll()
        if active { selectMachine(nil) }
        selectBtn.title = active ? String(localized: "Done") : String(localized: "Select")
        navigationController?.setToolbarHidden(!active, animated: animated)
        updateBatchToolbar()
        for cell in collectionView.visibleCells {
            if let c = cell as? MobileStatusCardCell, let id = c.machineID {
                c.setSelectedCard(active ? multiSelectedIDs.contains(id) : id == selectedMachineID)
            }
        }
    }

    private func updateBatchToolbar() {
        let count = multiSelectedIDs.count
        batchOpenBtn.isEnabled = count > 0
        batchDeleteBtn.isEnabled = count > 0
        batchOpenBtn.title = count > 0 ? String(localized: "Open Terminal (\(count))") : String(localized: "Open Terminal")
        batchDeleteBtn.title = count > 0 ? String(localized: "Delete (\(count))") : String(localized: "Delete")
    }

    @objc private func batchOpenTapped() {
        let ids = machines.map(\.id).filter { multiSelectedIDs.contains($0) }
        guard !ids.isEmpty else { return }
        setSelectMode(false, animated: true)
        for id in ids { TerminalManager.shared.begin(for: id) }
    }

    @objc private func batchDeleteTapped() {
        let ids = machines.map(\.id).filter { multiSelectedIDs.contains($0) }
        guard !ids.isEmpty else { return }
        ServerActions.delete(ids)
        setSelectMode(false, animated: true)
    }

    private func bindState() {
        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(80), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                self?.rebuildGroups()
                self?.reloadData()
            }
            .store(in: &cancellables)

        HomeGroupFilterStore.shared.$selection
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)

        LiveStatusCenter.shared.$isEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshVisibleCards() }
            .store(in: &cancellables)

        LiveStatusCenter.shared.objectWillChange
            .throttle(for: .milliseconds(200), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refreshVisibleCards() }
            .store(in: &cancellables)
    }

    private func rebuildGroups() {
        let all = TamioStore.shared.machineGroup.machines
        let groups = Set(all.map(\.group)).filter { !$0.isEmpty }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !groups.isEmpty else {
            groupFilters = [.all]
            setGroupBarVisible(false)
            return
        }
        groupFilters = [.all] + groups.map { .group($0) }
        groupSegment.removeAllSegments()
        groupSegment.insertSegment(withTitle: String(localized: "All"), at: 0, animated: false)
        for (i, g) in groups.enumerated() {
            groupSegment.insertSegment(withTitle: g, at: i + 1, animated: false)
        }
        let resolved = HomeGroupFilterStore.shared.selection.resolved(in: all)
        if resolved != HomeGroupFilterStore.shared.selection {
            HomeGroupFilterStore.shared.selection = resolved
        }
        groupSegment.selectedSegmentIndex = groupFilters.firstIndex(of: resolved) ?? 0
        setGroupBarVisible(true)
    }

    /// Without groups the card list fills the whole view and scrolls under the
    /// navigation and search bars, as Servers and Snippets do, so its empty
    /// state centres at the same height as theirs. With groups it starts below
    /// the group strip.
    private func setGroupBarVisible(_ visible: Bool) {
        groupBar.isHidden = !visible
        groupBarHeightConstraint.constant = visible ? 44 : 0
        let fillsView = collectionTopToView.isActive
        guard fillsView == visible else { return }
        let wasAtTop = collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 0.5
        collectionTopToGroupBar.isActive = false
        collectionTopToView.isActive = false
        (visible ? collectionTopToGroupBar : collectionTopToView).isActive = true
        if wasAtTop {
            needsScrollToTop = true
            view.setNeedsLayout()
        }
    }

    private func reloadData() {
        let store = TamioStore.shared
        let filter = HomeGroupFilterStore.shared.selection.resolved(in: store.machineGroup.machines)
        machines = filter.machines(in: store, search: searchText)

        let visibleIDs = Set(machines.map(\.id))
        multiSelectedIDs.formIntersection(visibleIDs)
        selectBtn.isEnabled = !machines.isEmpty
        if machines.isEmpty, isSelecting { setSelectMode(false, animated: false) }
        updateBatchToolbar()

        if let sel = selectedMachineID, !store.machineGroup.machines.contains(where: { $0.id == sel }) {
            selectMachine(nil)
        }

        emptyView?.removeFromSuperview()
        emptyView = nil
        if store.machineGroup.machines.isEmpty {
            let empty = RXUIEmptyStateView(
                icon: "server.rack",
                title: String(localized: "Save a server to reach it in one click"),
                message: String(localized: "Its live load, CPU, memory, disk and traffic show here, and it opens a terminal or files in one click."),
                primaryTitle: String(localized: "New Server")
            ) {
                ServerActions.edit(nil)
            }
            collectionView.backgroundView = empty
            emptyView = empty
        } else if machines.isEmpty {
            let empty = RXUIEmptyStateView(icon: "magnifyingglass", title: String(localized: "No matches"), message: "")
            collectionView.backgroundView = empty
            emptyView = empty
        } else {
            collectionView.backgroundView = nil
        }

        collectionView.reloadData()
    }

    private func refreshVisibleCards() {
        for cell in collectionView.visibleCells {
            (cell as? MobileStatusCardCell)?.rebindLiveSession()
        }
    }

    @objc private func groupChanged() {
        let idx = groupSegment.selectedSegmentIndex
        guard groupFilters.indices.contains(idx) else { return }
        HomeGroupFilterStore.shared.selection = groupFilters[idx]
    }

    @objc private func newServerTapped() {
        ServerActions.edit(nil)
    }

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != searchText else { return }
        searchText = text
        reloadData()
    }

    private func selectMachine(_ id: RDMachine.ID?) {
        selectedMachineID = id
        for cell in collectionView.visibleCells {
            if let c = cell as? MobileStatusCardCell {
                c.setSelectedCard(c.machineID == id)
            }
        }

        if let id {
            if sideBySide {
                if let existing = inspectorVC {
                    existing.setMachine(id)
                } else {
                    let vc = MobileServerInspectorViewController(machine: id) { [weak self] in
                        self?.selectMachine(nil)
                    }
                    addChild(vc)
                    inspectorHost.addSubview(vc.view)
                    vc.view.rxPinEdges(to: inspectorHost)
                    vc.didMove(toParent: self)
                    inspectorVC = vc
                    inspectorWidthConstraint.constant = Self.inspectorWidth
                    UIView.animate(withDuration: 0.22) { self.view.layoutIfNeeded() }
                }
            } else {
                let vc = MobileServerInspectorViewController(machine: id) { [weak self] in
                    self?.selectedMachineID = nil
                }
                let nav = UINavigationController(rootViewController: vc)
                nav.view.tintColor = .rxAccent
                nav.modalPresentationStyle = .pageSheet
                if let sheet = nav.sheetPresentationController {
                    sheet.detents = [.medium(), .large()]
                    sheet.prefersGrabberVisible = true
                }
                present(nav, animated: true)
            }
        } else if let existing = inspectorVC {
            existing.willMove(toParent: nil)
            existing.view.removeFromSuperview()
            existing.removeFromParent()
            inspectorVC = nil
            inspectorWidthConstraint.constant = 0
            UIView.animate(withDuration: 0.2) { self.view.layoutIfNeeded() }
        }
    }

    // MARK: - UICollectionViewDataSource & FlowLayout

    func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int { machines.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.cellID, for: indexPath) as! MobileStatusCardCell
        let machine = machines[indexPath.item]
        let isSelected = isSelecting ? multiSelectedIDs.contains(machine.id) : (machine.id == selectedMachineID)
        cell.configure(
            machine: machine,
            redacted: TamioStore.shared.machineRedacted == .all,
            selected: isSelected
        )
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let id = machines[indexPath.item].id
        if isSelecting {
            if multiSelectedIDs.contains(id) {
                multiSelectedIDs.remove(id)
            } else {
                multiSelectedIDs.insert(id)
            }
            if let cell = collectionView.cellForItem(at: indexPath) as? MobileStatusCardCell {
                cell.setSelectedCard(multiSelectedIDs.contains(id))
            }
            updateBatchToolbar()
            return
        }
        selectMachine(id)
    }

    func collectionView(
        _: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        let id = machines[indexPath.item].id
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            ServerMenuBuilder.menu(for: id, includesTools: true)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView,
        layout _: UICollectionViewLayout,
        sizeForItemAt _: IndexPath
    ) -> CGSize {
        let inset = flowLayout.sectionInset.left + flowLayout.sectionInset.right
        let available = max(260, collectionView.bounds.width - inset)
        let columns = max(1, Int(((available + RX.Space.s3) / (280 + RX.Space.s3)).rounded(.down)))
        let width = floor((available - CGFloat(columns - 1) * RX.Space.s3) / CGFloat(columns))
        return CGSize(width: width, height: 118)
    }
}

// MARK: - Recycled StatusCard Cell

@MainActor
private final class MobileStatusCardCell: UICollectionViewCell {
    private(set) var machineID: RDMachine.ID?
    private let card = RXUICardView(cornerRadius: RX.Radius.card)
    private let dot = RXUIStatusDotView(size: 8)
    private let flagLabel = UILabel.rxLabel("", font: .systemFont(ofSize: 14))
    private let nameLabel = RXUIRedactableLabel(font: .rxBodyStrong, color: .rxInk)
    private let osImageView = UIImageView()
    private let osLabel = UILabel.rxLabel("", font: .rxHelp, color: .rxInkSecondary)
    private let terminalBtn = UIButton(type: .system)
    private let moreBtn = UIButton(type: .system)

    private let gaugesStack = UIStackView()
    private let cpuRing = RXUIRingGaugeView(size: 40)
    private let memRing = RXUIRingGaugeView(size: 40)
    private let diskRing = RXUIRingGaugeView(size: 40)

    private let statusLabel = UILabel.rxLabel("", font: .rxHelp, color: .rxInkSecondary, lines: 2)
    private var hasOSReleaseText = false
    private var sessionCancellable: AnyCancellable?
    private var boundSessionID: UUID?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(card)
        card.rxPinEdges(to: contentView)

        osImageView.contentMode = .scaleAspectFit
        osImageView.tintColor = .rxInkSecondary
        osImageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            osImageView.widthAnchor.constraint(equalToConstant: 13),
            osImageView.heightAnchor.constraint(equalToConstant: 13),
        ])

        var termCfg = UIButton.Configuration.plain()
        termCfg.image = UIImage(systemName: "terminal")
        termCfg.buttonSize = .mini
        terminalBtn.configuration = termCfg
        terminalBtn.tintColor = .rxInkSecondary
        terminalBtn.addAction(UIAction { [weak self] _ in
            guard let id = self?.machineID else { return }
            TerminalManager.shared.begin(for: id)
        }, for: .touchUpInside)

        var moreCfg = UIButton.Configuration.plain()
        moreCfg.image = UIImage(systemName: "ellipsis")
        moreCfg.buttonSize = .mini
        moreBtn.configuration = moreCfg
        moreBtn.tintColor = .rxInkSecondary
        moreBtn.showsMenuAsPrimaryAction = true

        flagLabel.setContentHuggingPriority(.required, for: .horizontal)
        flagLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let headerRow = UIStackView(arrangedSubviews: [dot, flagLabel, nameLabel, osImageView, osLabel, UIView(), terminalBtn, moreBtn])
        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = 6
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        osLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        func ringCol(_ ring: RXUIRingGaugeView, _ title: String) -> UIStackView {
            let cap = UILabel.rxLabel(title, font: .systemFont(ofSize: 10, weight: .medium), color: .rxInkSecondary, alignment: .center)
            let s = UIStackView(arrangedSubviews: [ring, cap])
            s.axis = .vertical
            s.alignment = .center
            s.spacing = 2
            return s
        }

        gaugesStack.axis = .horizontal
        gaugesStack.distribution = .fillEqually
        gaugesStack.alignment = .center
        gaugesStack.addArrangedSubview(ringCol(cpuRing, "CPU"))
        gaugesStack.addArrangedSubview(ringCol(memRing, "MEM"))
        gaugesStack.addArrangedSubview(ringCol(diskRing, "DISK"))
        gaugesStack.translatesAutoresizingMaskIntoConstraints = false

        let bodyBox = UIView()
        bodyBox.translatesAutoresizingMaskIntoConstraints = false
        bodyBox.addSubview(gaugesStack)
        bodyBox.addSubview(statusLabel)
        gaugesStack.rxPinEdges(to: bodyBox)
        NSLayoutConstraint.activate([
            statusLabel.centerYAnchor.constraint(equalTo: bodyBox.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: bodyBox.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: bodyBox.trailingAnchor),
        ])

        card.addSubview(headerRow)
        card.addSubview(bodyBox)
        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            headerRow.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            headerRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -6),
            headerRow.heightAnchor.constraint(equalToConstant: 24),

            bodyBox.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 8),
            bodyBox.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
            bodyBox.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
            bodyBox.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Never ellipsis-truncate the OS release label; show it whole or hide it.
        if hasOSReleaseText {
            let fits = !osLabel.isHidden && osLabel.bounds.width + 1 >= ceil(osLabel.intrinsicContentSize.width)
            osLabel.alpha = fits ? 1 : 0
        } else {
            osLabel.alpha = 0
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        sessionCancellable?.cancel()
        sessionCancellable = nil
        boundSessionID = nil
        machineID = nil
        hasOSReleaseText = false
    }

    func setSelectedCard(_ selected: Bool) {
        card.isSelectedCard = selected
    }

    func configure(machine: RDMachine, redacted: Bool, selected: Bool) {
        machineID = machine.id
        if let flag = machine.countryFlag {
            flagLabel.text = flag
            flagLabel.isHidden = false
        } else {
            flagLabel.text = ""
            flagLabel.isHidden = true
        }
        nameLabel.rawText = machine.name
        nameLabel.isRedacted = redacted
        card.isSelectedCard = selected
        moreBtn.menu = ServerMenuBuilder.menu(for: machine.id, includesTools: false)
        rebindLiveSession()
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
                        self?.updateLive(session: session)
                    }
            }
        }
        updateLive(session: session)
    }

    private func updateLive(session: MonitorSession?) {
        guard let session else {
            dot.dotColor = .rxInkTertiary
            osImageView.isHidden = true
            osLabel.isHidden = true
            hasOSReleaseText = false
            gaugesStack.isHidden = true
            statusLabel.isHidden = false
            statusLabel.text = LiveStatusCenter.shared.isEnabled
                ? String(localized: "Add an identity to show live status.")
                : String(localized: "Live status is off in Settings.")
            return
        }

        switch session.phase {
        case .connected: dot.dotColor = session.status.hasData ? .rxSuccess : .rxWarning
        case .connecting: dot.dotColor = .rxWarning
        case .failed, .closed: dot.dotColor = .rxDanger
        }

        let sys = session.status.system
        if let logo = OSLogo.uiImage(for: sys.releaseName) {
            osImageView.image = logo
            osImageView.isHidden = false
        } else {
            osImageView.isHidden = true
        }
        if !sys.releaseName.isEmpty {
            osLabel.text = sys.releaseName
            osLabel.isHidden = false
            hasOSReleaseText = true
            setNeedsLayout()
        } else {
            osLabel.isHidden = true
            hasOSReleaseText = false
        }

        if case let .failed(msg) = session.phase, !session.status.hasData {
            gaugesStack.isHidden = true
            statusLabel.isHidden = false
            statusLabel.text = String(localized: "Offline · \(msg)")
        } else if session.status.hasData {
            gaugesStack.isHidden = false
            statusLabel.isHidden = true
            let st = session.status
            let root = st.fileSystem.elements.first { $0.mountPoint == "/" }
                ?? st.fileSystem.elements.max { $0.percent < $1.percent }
            cpuRing.fraction = Double(st.processor.summary.sumUsed) / 100
            cpuRing.isEmpty = false
            memRing.fraction = st.memoryUsedPercent / 100
            memRing.cacheFraction = st.memory.memTotal > 0 ? st.memoryCacheKB / st.memory.memTotal : 0
            memRing.isEmpty = false
            diskRing.fraction = Double(root?.percent ?? 0) / 100
            diskRing.isEmpty = (root == nil)
        } else {
            gaugesStack.isHidden = true
            statusLabel.isHidden = false
            statusLabel.text = String(localized: "Connecting…")
        }
    }
}

// MARK: - Native UIKit Server Inspector

@MainActor
final class MobileServerInspectorViewController: UIViewController {
    private var machineID: RDMachine.ID
    private let onClose: () -> Void
    private var cancellables = Set<AnyCancellable>()
    nonisolated(unsafe) private weak var heldSession: MonitorSession?

    private let scroll = UIScrollView()
    private let stack = UIStackView()

    init(machine: RDMachine.ID, onClose: @escaping () -> Void) {
        machineID = machine
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit {
        if let s = heldSession {
            Task { @MainActor in s.releaseDetail() }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .rxWindow
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(closeTapped))

        scroll.alwaysBounceVertical = true
        stack.axis = .vertical
        stack.spacing = RX.Space.s3
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)
        scroll.rxPinSafeEdges(to: view)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: RX.Space.s3),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: RX.Space.s4),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -RX.Space.s4),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -RX.Space.s6),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -RX.Space.s4 * 2),
        ])

        setMachine(machineID)
    }

    func setMachine(_ id: RDMachine.ID) {
        heldSession?.releaseDetail()
        heldSession = nil
        machineID = id
        cancellables.removeAll()

        if let session = LiveStatusCenter.shared.session(for: id) {
            session.holdDetail()
            heldSession = session
            session.objectWillChange
                .throttle(for: .milliseconds(350), scheduler: DispatchQueue.main, latest: true)
                .sink { [weak self] _ in self?.rebuild() }
                .store(in: &cancellables)
        }
        rebuild()
    }

    @objc private func closeTapped() {
        onClose()
        if presentingViewController != nil {
            dismiss(animated: true)
        }
    }

    private func rebuild() {
        for v in stack.arrangedSubviews {
            stack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let machine = TamioStore.shared.machineGroup[machineID]
        title = machine.name

        // Quick action bar
        let actionRow = UIStackView()
        actionRow.axis = .horizontal
        actionRow.distribution = .fillEqually
        actionRow.spacing = RX.Space.s2
        for (label, icon, handler) in [
            (String(localized: "Terminal"), "terminal", { TerminalManager.shared.begin(for: self.machineID) }),
            (String(localized: "Files"), "folder", { FileTransferManager.shared.begin(for: self.machineID) }),
            (String(localized: "Monitor"), "waveform.path.ecg", { ServerActions.openMonitor(self.machineID) }),
            (String(localized: "Edit"), "pencil", { ServerActions.edit(self.machineID) }),
        ] as [(String, String, () -> Void)] {
            var cfg = UIButton.Configuration.tinted()
            cfg.title = label
            cfg.image = UIImage(systemName: icon)
            cfg.imagePlacement = .top
            cfg.imagePadding = 4
            cfg.baseForegroundColor = .rxAccent
            cfg.baseBackgroundColor = .rxAccent.withAlphaComponent(0.1)
            cfg.buttonSize = .small
            let b = UIButton(configuration: cfg, primaryAction: UIAction { _ in handler() })
            actionRow.addArrangedSubview(b)
        }
        stack.addArrangedSubview(actionRow)

        guard let session = LiveStatusCenter.shared.session(for: machineID), session.status.hasData else {
            let card = RXUICardView()
            let lbl = UILabel.rxLabel(String(localized: "Waiting for live metrics…"), font: .rxBody, color: .rxInkSecondary, lines: 0)
            card.addSubview(lbl)
            lbl.rxPinEdges(to: card, insets: UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14))
            stack.addArrangedSubview(card)
            return
        }

        let st = session.status

        // System card
        let sysCard = RXUICardView()
        let sysStack = UIStackView(arrangedSubviews: [
            UILabel.rxCapsLabel(String(localized: "System")),
            UILabel.rxLabel(st.system.releaseName.isEmpty ? "—" : st.system.releaseName, font: .rxBodyStrong, color: .rxInk, lines: 0),
            UILabel.rxLabel(
                "\(st.system.hostname) · up \(RXFormat.duration(st.system.uptimeSec)) · \(st.cores) cores",
                font: .rxHelp,
                color: .rxInkSecondary,
                lines: 0
            ),
        ])
        sysStack.axis = .vertical
        sysStack.spacing = 4
        sysCard.addSubview(sysStack)
        sysStack.rxPinEdges(to: sysCard, insets: UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        stack.addArrangedSubview(sysCard)

        // CPU / Mem / Net card
        let metricCard = RXUICardView()
        let cpuBar = RXUIUsageBarView(height: 6)
        cpuBar.setFraction(Double(st.processor.summary.sumUsed) / 100)
        let memBar = RXUIUsageBarView(height: 6)
        memBar.setFraction(st.memoryUsedPercent / 100)

        let tx = session.history.transmit.last ?? 0
        let rx = session.history.receive.last ?? 0
        let metricStack = UIStackView(arrangedSubviews: [
            UILabel.rxCapsLabel("CPU · \(Int(st.processor.summary.sumUsed.rounded()))%"),
            cpuBar,
            UILabel.rxCapsLabel(String(localized: "Memory · \(ShortBytes.string(st.memoryUsedKB * 1000)) / \(ShortBytes.string(st.memory.memTotal * 1000))")),
            memBar,
            UILabel.rxLabel(
                "Net ↑ \(RXFormat.rateString(tx))   ↓ \(RXFormat.rateString(rx))",
                font: .rxCode,
                color: .rxInkSecondary
            ),
        ])
        metricStack.axis = .vertical
        metricStack.spacing = 8
        metricCard.addSubview(metricStack)
        metricStack.rxPinEdges(to: metricCard, insets: UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        stack.addArrangedSubview(metricCard)

        // Disks
        let disks = st.fileSystem.elements.filter { !$0.size.isEmpty }
        if !disks.isEmpty {
            let diskCard = RXUICardView()
            let diskStack = UIStackView()
            diskStack.axis = .vertical
            diskStack.spacing = 8
            diskStack.addArrangedSubview(UILabel.rxCapsLabel(String(localized: "Disks")))
            for fs in disks.prefix(6) {
                let title = UILabel.rxLabel("\(fs.mountPoint)  (\(fs.used) / \(fs.size))", font: .rxHelp, color: .rxInk)
                let bar = RXUIUsageBarView(height: 5)
                bar.setFraction(Double(fs.percent) / 100)
                diskStack.addArrangedSubview(title)
                diskStack.addArrangedSubview(bar)
            }
            diskCard.addSubview(diskStack)
            diskStack.rxPinEdges(to: diskCard, insets: UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
            stack.addArrangedSubview(diskCard)
        }
    }
}
