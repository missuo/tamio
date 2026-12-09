//
//  ServersView.swift
//  TamioMobile
//
//  Pure UIKit Servers list (UITableView), Redaction menu, ServerMenuBuilder,
//  and ServerActions.
//

import Combine
import MachineStatusView
import TamioDesign
import TamioModule
import UIKit

@MainActor
final class ServersViewController: UITableViewController, UISearchResultsUpdating {
    private var machines: [RDMachine] = []
    private var searchText = ""
    private var cancellables = Set<AnyCancellable>()
    nonisolated(unsafe) private var liveTimer: Timer?
    private var selectBtn: UIBarButtonItem!
    private var redactionBtn: UIBarButtonItem!
    private var openTerminalsBtn: UIBarButtonItem!
    private var batchOpenBtn: UIBarButtonItem!
    private var batchDeleteBtn: UIBarButtonItem!

    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "Servers")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .rxWindow
        tableView.register(MobileServerRowCell.self, forCellReuseIdentifier: "server")
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.allowsMultipleSelectionDuringEditing = true

        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        search.searchBar.placeholder = String(localized: "Search servers")
        navigationItem.searchController = search

        selectBtn = UIBarButtonItem(title: String(localized: "Select"), style: .plain, target: self, action: #selector(toggleSelectMode))
        navigationItem.leftBarButtonItem = selectBtn

        let newBtn = UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: self, action: #selector(newServerTapped))
        openTerminalsBtn = UIBarButtonItem(image: UIImage(systemName: "rectangle.stack.badge.plus"), style: .plain, target: self, action: #selector(openTerminalsTapped))
        redactionBtn = UIBarButtonItem(image: UIImage(systemName: "eye"), menu: buildRedactionMenu())
        navigationItem.rightBarButtonItems = [newBtn, openTerminalsBtn, redactionBtn]

        batchOpenBtn = UIBarButtonItem(title: String(localized: "Open Terminal"), style: .plain, target: self, action: #selector(batchOpenTapped))
        batchDeleteBtn = UIBarButtonItem(title: String(localized: "Delete"), style: .plain, target: self, action: #selector(batchDeleteTapped))
        batchDeleteBtn.tintColor = .rxDanger
        toolbarItems = [batchOpenBtn, UIBarButtonItem.flexibleSpace(), batchDeleteBtn]

        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(80), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)

        LiveStatusCenter.shared.objectWillChange
            .throttle(for: .milliseconds(300), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refreshVisibleRows() }
            .store(in: &cancellables)

        reloadData()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        startLiveRefreshTimer()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        liveTimer?.invalidate()
        liveTimer = nil
        if isEditing { setEditing(false, animated: false) }
    }

    deinit {
        liveTimer?.invalidate()
    }

    private func startLiveRefreshTimer() {
        liveTimer?.invalidate()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshVisibleRows() }
        }
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        selectBtn.title = editing ? String(localized: "Done") : String(localized: "Select")
        navigationController?.setToolbarHidden(!editing, animated: animated)
        updateBatchToolbar()
    }

    @objc private func toggleSelectMode() {
        setEditing(!isEditing, animated: true)
    }

    private func selectedMachineIDs() -> [RDMachine.ID] {
        (tableView.indexPathsForSelectedRows ?? []).compactMap { ip in
            machines.indices.contains(ip.row) ? machines[ip.row].id : nil
        }
    }

    private func updateBatchToolbar() {
        let count = tableView.indexPathsForSelectedRows?.count ?? 0
        batchOpenBtn.isEnabled = count > 0
        batchDeleteBtn.isEnabled = count > 0
        batchOpenBtn.title = count > 0 ? String(localized: "Open Terminal (\(count))") : String(localized: "Open Terminal")
        batchDeleteBtn.title = count > 0 ? String(localized: "Delete (\(count))") : String(localized: "Delete")
    }

    @objc private func batchOpenTapped() {
        let ids = selectedMachineIDs()
        guard !ids.isEmpty else { return }
        setEditing(false, animated: true)
        for id in ids { TerminalManager.shared.begin(for: id) }
    }

    @objc private func batchDeleteTapped() {
        let ids = selectedMachineIDs()
        guard !ids.isEmpty else { return }
        ServerActions.delete(ids)
        setEditing(false, animated: true)
    }

    private func buildRedactionMenu() -> UIMenu {
        let level = TamioStore.shared.machineRedacted
        let items: [(String, RDMachine.RedactedLevel)] = [
            (String(localized: "Show All"), .none),
            (String(localized: "Hide Sensitive"), .sensitive),
            (String(localized: "Hide All"), .all),
        ]
        return UIMenu(title: String(localized: "Privacy"), children: items.map { title, target in
            UIAction(title: title, state: level == target ? .on : .off) { [weak self] _ in
                TamioStore.shared.machineRedacted = target
                self?.redactionBtn.menu = self?.buildRedactionMenu()
                self?.redactionBtn.image = UIImage(systemName: target == .none ? "eye" : "eye.slash")
                self?.reloadData()
            }
        })
    }

    private func reloadData() {
        let all = TamioStore.shared.machineGroup.machines
        let filtered = searchText.isEmpty ? all : all.filter { $0.isQualifiedForSearch(text: searchText) }
        machines = filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        openTerminalsBtn.isEnabled = !all.isEmpty
        selectBtn.isEnabled = !machines.isEmpty
        if machines.isEmpty, isEditing { setEditing(false, animated: false) }
        redactionBtn.image = UIImage(systemName: TamioStore.shared.machineRedacted == .none ? "eye" : "eye.slash")

        if all.isEmpty {
            tableView.backgroundView = RXUIEmptyStateView(
                icon: "server.rack",
                title: String(localized: "No servers yet"),
                message: "",
                primaryTitle: String(localized: "New Server")
            ) { ServerActions.edit(nil) }
        } else if machines.isEmpty {
            tableView.backgroundView = RXUIEmptyStateView(icon: "magnifyingglass", title: String(localized: "No matches"), message: "")
        } else {
            tableView.backgroundView = nil
        }
        tableView.reloadData()
        updateBatchToolbar()
    }

    private func refreshVisibleRows() {
        var needsHeightUpdate = false
        for cell in tableView.visibleCells {
            if let row = cell as? MobileServerRowCell, row.refreshMetrics() {
                needsHeightUpdate = true
            }
        }
        if needsHeightUpdate {
            UIView.performWithoutAnimation {
                tableView.beginUpdates()
                tableView.endUpdates()
            }
        }
    }

    @objc private func newServerTapped() { ServerActions.edit(nil) }
    @objc private func openTerminalsTapped() { ServerActions.openTerminals() }

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != searchText else { return }
        searchText = text
        reloadData()
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int { machines.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "server", for: indexPath) as! MobileServerRowCell
        cell.configure(machine: machines[indexPath.row], redacted: TamioStore.shared.machineRedacted)
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if isEditing {
            updateBatchToolbar()
            return
        }
        tableView.deselectRow(at: indexPath, animated: true)
        TerminalManager.shared.begin(for: machines[indexPath.row].id)
    }

    override func tableView(_: UITableView, didDeselectRowAt _: IndexPath) {
        if isEditing { updateBatchToolbar() }
    }

    override func tableView(_: UITableView, shouldBeginMultipleSelectionInteractionAt _: IndexPath) -> Bool {
        true
    }

    override func tableView(_: UITableView, didBeginMultipleSelectionInteractionAt _: IndexPath) {
        setEditing(true, animated: true)
    }

    override func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        let id = machines[indexPath.row].id
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            ServerMenuBuilder.menu(for: id, includesTools: true)
        }
    }

    override func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let id = machines[indexPath.row].id
        let delete = UIContextualAction(style: .destructive, title: String(localized: "Delete")) { _, _, done in
            ServerActions.delete([id])
            done(true)
        }
        let edit = UIContextualAction(style: .normal, title: String(localized: "Edit")) { _, _, done in
            ServerActions.edit(id)
            done(true)
        }
        edit.backgroundColor = .rxAccentSolid
        return UISwipeActionsConfiguration(actions: [delete, edit])
    }
}

@MainActor
private final class MobileServerRowCell: UITableViewCell {
    private var machineID: RDMachine.ID?
    private let dot = RXUIStatusDotView(size: 8)
    private let flagLabel = UILabel.rxLabel("", font: .systemFont(ofSize: 14))
    private let nameLabel = RXUIRedactableLabel(font: .rxBodyStrong, color: .rxInk)
    private let groupTag = RXUITagView()
    private let addressLabel = RXUIRedactableLabel(font: .rxCode, color: .rxInkSecondary)
    private let metricsLabel = UILabel.rxLabel("", font: .rxHelp, color: .rxInkTertiary)
    private let moreBtn = UIButton(type: .system)

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .rxSurface

        var cfg = UIButton.Configuration.plain()
        cfg.image = UIImage(systemName: "ellipsis")
        cfg.buttonSize = .small
        moreBtn.configuration = cfg
        moreBtn.tintColor = .rxInkSecondary
        moreBtn.showsMenuAsPrimaryAction = true
        moreBtn.setContentHuggingPriority(.required, for: .horizontal)

        flagLabel.setContentHuggingPriority(.required, for: .horizontal)
        flagLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let topRow = UIStackView(arrangedSubviews: [dot, flagLabel, nameLabel, groupTag, UIView()])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 6

        let leftStack = UIStackView(arrangedSubviews: [topRow, addressLabel, metricsLabel])
        leftStack.axis = .vertical
        leftStack.spacing = 3

        let hStack = UIStackView(arrangedSubviews: [leftStack, moreBtn])
        hStack.axis = .horizontal
        hStack.alignment = .center
        hStack.spacing = 8
        contentView.addSubview(hStack)
        hStack.rxPinEdges(to: contentView, insets: UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 8))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(machine: RDMachine, redacted: RDMachine.RedactedLevel) {
        machineID = machine.id
        if let flag = machine.countryFlag {
            flagLabel.text = flag
            flagLabel.isHidden = false
        } else {
            flagLabel.text = ""
            flagLabel.isHidden = true
        }
        nameLabel.rawText = machine.name
        nameLabel.isRedacted = redacted == .all
        groupTag.text = machine.group
        groupTag.isHidden = machine.group.isEmpty
        addressLabel.rawText = "\(machine.remoteAddress):\(machine.remotePort)"
        addressLabel.isRedacted = redacted != .none
        moreBtn.menu = ServerMenuBuilder.menu(for: machine.id, includesTools: true)
        refreshMetrics()
    }

    @discardableResult
    func refreshMetrics() -> Bool {
        let wasHidden = metricsLabel.isHidden
        guard let machineID, let session = LiveStatusCenter.shared.session(for: machineID) else {
            dot.dotColor = .rxInkTertiary
            metricsLabel.isHidden = true
            return wasHidden != metricsLabel.isHidden
        }
        switch session.phase {
        case .connected: dot.dotColor = session.status.hasData ? .rxSuccess : .rxWarning
        case .connecting: dot.dotColor = .rxWarning
        case .failed, .closed: dot.dotColor = .rxDanger
        }
        if session.status.hasData {
            let st = session.status
            let cpu = Int(st.processor.summary.sumUsed.rounded())
            let mem = Int(st.memoryUsedPercent.rounded())
            let tx = session.history.transmit.last ?? 0
            let rx = session.history.receive.last ?? 0
            metricsLabel.text = "CPU \(cpu)% · Mem \(mem)% · ↑\(RXFormat.rateString(tx)) ↓\(RXFormat.rateString(rx))"
            metricsLabel.isHidden = false
        } else {
            metricsLabel.isHidden = true
        }
        return wasHidden != metricsLabel.isHidden
    }
}

// MARK: - Server Context Menu Builder

@MainActor
enum ServerMenuBuilder {
    static func menu(for machine: RDMachine.ID, includesTools: Bool = true) -> UIMenu {
        var sections: [UIMenuElement] = []

        var primary: [UIAction] = []
        if includesTools {
            primary.append(UIAction(title: String(localized: "Open Terminal"), image: UIImage(systemName: "terminal")) { _ in
                TerminalManager.shared.begin(for: machine)
            })
            primary.append(UIAction(title: String(localized: "Open Files"), image: UIImage(systemName: "folder")) { _ in
                FileTransferManager.shared.begin(for: machine)
            })
            primary.append(UIAction(title: String(localized: "Open Monitor"), image: UIImage(systemName: "waveform.path.ecg")) { _ in
                ServerActions.openMonitor(machine)
            })
        }
        primary.append(UIAction(title: String(localized: "New Terminal"), image: UIImage(systemName: "plus.rectangle")) { _ in
            TerminalManager.shared.begin(for: machine, force: true)
        })
        sections.append(UIMenu(options: .displayInline, children: primary))

        let manage = UIMenu(options: .displayInline, children: [
            UIAction(title: String(localized: "Edit…"), image: UIImage(systemName: "pencil")) { _ in
                ServerActions.edit(machine)
            },
            UIAction(title: String(localized: "Duplicate"), image: UIImage(systemName: "plus.square.on.square")) { _ in
                ServerActions.duplicate(machine)
            },
            UIAction(title: String(localized: "Copy Address"), image: UIImage(systemName: "doc.on.doc")) { _ in
                ServerActions.copyAddress(machine)
            },
            UIAction(title: String(localized: "Copy SSH Command"), image: UIImage(systemName: "chevron.left.forwardslash.chevron.right")) { _ in
                ServerActions.copyCommand(machine)
            },
            UIAction(title: String(localized: "Forget Host Key…"), image: UIImage(systemName: "key.slash")) { _ in
                ServerActions.forgetHostKey(machine)
            },
        ])
        sections.append(manage)

        let danger = UIMenu(options: .displayInline, children: [
            UIAction(title: String(localized: "Delete…"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                ServerActions.delete([machine])
            },
        ])
        sections.append(danger)

        return UIMenu(children: sections)
    }
}

// MARK: - Server Actions

@MainActor
enum ServerActions {
    static func edit(_ machine: RDMachine.ID?) {
        let vc = EditMachineViewController(requestMachine: machine)
        TamioUtil.presentModalSheet(vc, wrapInNav: true)
    }

    static func openMonitor(_ machine: RDMachine.ID) {
        do {
            let existing = MonitorCenter.shared.session(for: machine)
            let session = try MonitorCenter.shared.begin(for: machine)
            guard existing != nil || TamioStore.shared.openInterfaceAutomatically else { return }
            let vc = MonitorViewController(session: session)
            TamioUtil.presentModalSheet(vc, wrapInNav: true, addsDoneButton: true)
        } catch {
            UIBridge.presentError(with: "Cannot open monitor")
        }
    }

    static func duplicate(_ machine: RDMachine.ID) {
        let store = TamioStore.shared
        let original = store.machineGroup[machine]
        guard original.isNotPlaceholder() else { return }
        UIBridge.requiresConfirmation(
            message: String(localized: "Duplicate \(original.name)?"),
            confirmTitle: String(localized: "Duplicate"),
            destructive: false
        ) { confirmed in
            guard confirmed else { return }
            var copy = original
            copy.id = UUID()
            copy.name = original.name + " copy"
            if let raw = original.associatedIdentity, let id = UUID(uuidString: raw),
               store.identityGroup[id].isPrivate
            {
                var identity = store.identityGroup[id]
                identity.id = UUID()
                store.identityGroup.insert(identity)
                copy.associatedIdentity = identity.id.uuidString
            }
            store.machineGroup.insert(copy)
        }
    }

    static func delete(_ machines: [RDMachine.ID]) {
        let store = TamioStore.shared
        guard !machines.isEmpty else { return }
        let message = machines.count == 1
            ? String(localized: "Delete \(store.machineGroup[machines[0]].name)?")
            : String(localized: "Delete \(machines.count) servers?")
        UIBridge.requiresConfirmation(
            message: message,
            informative: String(localized: "Port forwards through it stop working."),
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            guard confirmed else { return }
            for machine in machines {
                for term in TerminalManager.shared.terminals where term.machine.id == machine {
                    TerminalManager.shared.end(for: term.id)
                }
                for transfer in FileTransferManager.shared.transfers where transfer.machine.id == machine {
                    FileTransferManager.shared.end(for: transfer.id)
                }
                if let session = MonitorCenter.shared.session(for: machine) {
                    MonitorCenter.shared.end(session.id)
                }
                if let raw = store.machineGroup[machine].associatedIdentity, let id = UUID(uuidString: raw),
                   store.identityGroup[id].isPrivate
                {
                    store.identityGroup.delete(id)
                }
                store.machineGroup.delete(machine)
            }
            store.cleanRecentIfNeeded()
        }
    }

    static func forgetHostKey(_ machine: RDMachine.ID) {
        let read = TamioStore.shared.machineGroup[machine]
        guard read.isNotPlaceholder() else { return }
        UIBridge.requiresConfirmation(
            message: String(localized: "Forget the host key of \(read.name)?"),
            informative: String(localized: "The key the server presents on the next connection is saved as its key. Do this only when you know its keys were replaced."),
            confirmTitle: String(localized: "Forget"),
            destructive: false
        ) { confirmed in
            guard confirmed else { return }
            read.forgetHostKey()
        }
    }

    static func copyAddress(_ machine: RDMachine.ID) {
        UIBridge.sendPasteboard(str: TamioStore.shared.machineGroup[machine].remoteAddress)
    }

    static func copyCommand(_ machine: RDMachine.ID) {
        UIBridge.sendPasteboard(str: TamioStore.shared.machineGroup[machine].getCommand())
    }

    static func openTerminals() {
        Task {
            let machines = await TamioUtil.selectMachine()
            await MainActor.run {
                for machine in machines {
                    TerminalManager.shared.begin(for: machine, force: true)
                }
            }
        }
    }
}
