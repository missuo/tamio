//
//  ServerInspectorViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit Server Inspector panel beside Home's card grid:
//  Overview (CPU, Memory, Network, Disks), Processes (NSTableView),
//  Containers (Docker), and Agent Activity.
//

import AppKit
import Combine
import MachineStatus
import MachineStatusView
import TamioDesign
import TamioModule

@MainActor
final class ServerInspectorViewController: NSViewController {
    private enum Tab: Hashable { case overview, processes, containers, activity }

    private var machineID: RDMachine.ID
    private let onClose: () -> Void

    private let panelView = NSView()
    private let flagLabel = NSTextField.rxLabel("", font: .systemFont(ofSize: 14))
    private let nameLabel = RXRedactableLabel("", font: .systemFont(ofSize: 13, weight: .bold), color: .rxInk, lineBreak: .byWordWrapping)
    private let closeButton = RXButton(title: String(localized: "Close"), systemImage: "xmark", kind: .plain, size: .small, iconOnly: true)
    private let tabStrip = RXTabStrip<Tab>()
    private let contentHost = NSView()

    private var activeTab: Tab = .overview
    private var activeChild: NSViewController?
    private var heldSession: MonitorSession?

    init(machine: RDMachine.ID, onClose: @escaping () -> Void) {
        self.machineID = machine
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit {
        MainActor.assumeIsolated {
            heldSession?.releaseDetail()
        }
    }

    override func loadView() {
        panelView.wantsLayer = true
        panelView.layer?.cornerRadius = RX.Radius.card
        panelView.layer?.cornerCurve = .continuous
        self.view = panelView

        closeButton.toolTip = String(localized: "Close (Esc)")
        closeButton.onAction = onClose

        let headerRow = NSStackView(views: [flagLabel, nameLabel, NSView(), closeButton])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = RX.Space.s2
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        tabStrip.setOptions([
            .init(.overview, String(localized: "Overview")),
            .init(.processes, String(localized: "Processes")),
            .init(.containers, String(localized: "Containers")),
            .init(.activity, String(localized: "Activity")),
        ], selection: .overview, animated: false)
        tabStrip.onSelect = { [weak self] tab in
            self?.activeTab = tab
            self?.rebuildTabContent()
        }
        tabStrip.translatesAutoresizingMaskIntoConstraints = false

        contentHost.translatesAutoresizingMaskIntoConstraints = false

        panelView.addSubview(headerRow)
        panelView.addSubview(tabStrip)
        panelView.addSubview(contentHost)

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: panelView.topAnchor, constant: RX.Space.s3),
            headerRow.leadingAnchor.constraint(equalTo: panelView.leadingAnchor, constant: RX.Space.s4),
            headerRow.trailingAnchor.constraint(equalTo: panelView.trailingAnchor, constant: -RX.Space.s4),

            tabStrip.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: RX.Space.s2),
            tabStrip.leadingAnchor.constraint(equalTo: panelView.leadingAnchor, constant: RX.Space.s4),
            tabStrip.trailingAnchor.constraint(lessThanOrEqualTo: panelView.trailingAnchor, constant: -RX.Space.s4),

            contentHost.topAnchor.constraint(equalTo: tabStrip.bottomAnchor, constant: RX.Space.s3),
            contentHost.leadingAnchor.constraint(equalTo: panelView.leadingAnchor),
            contentHost.trailingAnchor.constraint(equalTo: panelView.trailingAnchor),
            contentHost.bottomAnchor.constraint(equalTo: panelView.bottomAnchor),
        ])

        updateBackgroundColor()
        setMachine(machineID)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        updateBackgroundColor()
    }

    func setMachine(_ id: RDMachine.ID) {
        machineID = id
        let machine = TamioStore.shared.machineGroup[id]
        if let flag = machine.countryFlag {
            flagLabel.stringValue = flag
            flagLabel.isHidden = false
        } else {
            flagLabel.isHidden = true
        }
        nameLabel.stringValue = machine.name.uppercased()
        nameLabel.isRedacted = (TamioStore.shared.machineRedacted == .all)
        rebuildTabContent()
    }

    private func updateBackgroundColor() {
        panelView.effectiveAppearance.performAsCurrentDrawingAppearance {
            panelView.layer?.backgroundColor = NSColor.rxSurface.withAlphaComponent(0.65).cgColor
        }
    }

    private func rebuildTabContent() {
        heldSession?.releaseDetail()
        heldSession = nil

        activeChild?.view.removeFromSuperview()
        activeChild?.removeFromParent()
        activeChild = nil

        let next: NSViewController
        if activeTab == .activity {
            next = InspectorActivityVC(machine: machineID)
        } else if let session = LiveStatusCenter.shared.session(for: machineID) {
            switch activeTab {
            case .overview:
                session.holdDetail()
                heldSession = session
                next = InspectorOverviewVC(session: session)
            case .processes:
                next = InspectorProcessesVC(session: session)
            case .containers:
                next = InspectorContainersVC(session: session, machine: machineID)
            case .activity:
                next = InspectorActivityVC(machine: machineID)
            }
        } else {
            next = InspectorMessageVC(
                icon: "key",
                title: String(localized: "No live status"),
                message: String(localized: "Add a password or key to this server to see it.")
            )
        }

        addChild(next)
        next.view.translatesAutoresizingMaskIntoConstraints = false
        contentHost.addSubview(next.view)
        next.view.rxPinEdges(to: contentHost)
        activeChild = next
    }
}

// MARK: - Overview Tab

@MainActor
private final class InspectorOverviewVC: NSViewController {
    private let session: MonitorSession
    private let scrollView = NSScrollView()
    private let stack = NSStackView()
    private var cancellable: AnyCancellable?

    // System header
    private let osLogo = NSImageView()
    private let osLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary, wraps: true)
    private let sysRow = NSStackView()

    // CPU box
    private let cpuBig = NSTextField.rxLabel("0", font: .monospacedDigitSystemFont(ofSize: 30, weight: .semibold), color: .rxInk)
    private let cpuSys = FactColumn("Sys", dot: .rxDanger)
    private let cpuUser = FactColumn("User", dot: .rxSuccess)
    private let cpuIO = FactColumn("IO wait", dot: .systemPurple)
    private let cpuNice = FactColumn("Nice", dot: .systemYellow)
    private let cpuSpark = RXSparklineView()
    private let cpuCores = FactColumn("Cores")
    private let cpuIdle = FactColumn("Idle")
    private let cpuUptime = FactColumn("Uptime")
    private let loadRings = RXLoadRingsView()

    // Memory box
    private let memFree = FactColumn("Free")
    private let memUsed = FactColumn("Used", dot: .rxSuccess)
    private let memCache = FactColumn("Cache", dot: .rxInkTertiary)
    private let memRing = RXRingGaugeView(size: 40)
    private let swapRow = NSStackView()
    private let swapFact = FactColumn("Swap")
    private let swapBar = RXUsageBarView(height: 6)

    // Network box
    private let netRx = FactColumn("Recv", dot: .rxSuccess)
    private let netTx = FactColumn("Send", dot: .rxAccent)
    private let netTotalRx = FactColumn("Total ↓")
    private let netTotalTx = FactColumn("Total ↑")
    private let tcpRow = NSStackView()
    private let tcpRetrans = FactColumn("Retrans")
    private let tcpActive = FactColumn("Active")
    private let tcpPassive = FactColumn("Passive")
    private let tcpFails = FactColumn("Fails")

    // Disks stack
    private let disksStack = NSStackView()
    private let connectingLabel = NSTextField.rxLabel(String(localized: "Connecting…"), font: .rxBody, color: .rxInkSecondary)

    init(session: MonitorSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let clip = RXFlippedClipView()
        clip.drawsBackground = false
        scrollView.contentView = clip
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        self.view = scrollView

        let doc = RXFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = RX.Space.s3
        stack.translatesAutoresizingMaskIntoConstraints = false

        buildHeader()
        let cpuBox = buildCPUBox()
        let memBox = buildMemoryBox()
        let netBox = buildNetworkBox()

        disksStack.orientation = .vertical
        disksStack.alignment = .leading
        disksStack.spacing = RX.Space.s3

        for item: NSView in [sysRow, cpuBox, memBox, netBox, disksStack, connectingLabel] {
            stack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        doc.addSubview(stack)
        scrollView.documentView = doc
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),

            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s4),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s4),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s4),
        ])

        cancellable = session.objectWillChange
            .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func buildHeader() {
        osLogo.imageScaling = .scaleProportionallyDown
        osLogo.contentTintColor = .rxInkSecondary
        osLogo.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            osLogo.widthAnchor.constraint(equalToConstant: 13),
            osLogo.heightAnchor.constraint(equalToConstant: 13),
        ])
        osLabel.isSelectable = true
        sysRow.orientation = .horizontal
        sysRow.alignment = .centerY
        sysRow.spacing = 5
        sysRow.addArrangedSubview(osLogo)
        sysRow.addArrangedSubview(osLabel)
    }

    private func makeBox(_ children: [NSView]) -> NSView {
        let box = SunkenBoxView()
        let inner = NSStackView(views: children)
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = RX.Space.s3
        inner.translatesAutoresizingMaskIntoConstraints = false
        for child in children {
            child.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }
        box.addSubview(inner)
        inner.rxPinEdges(to: box, insets: NSEdgeInsets(top: RX.Space.s3, left: RX.Space.s3, bottom: RX.Space.s3, right: RX.Space.s3))
        return box
    }

    private func buildCPUBox() -> NSView {
        let pctUnit = NSTextField.rxLabel("%", font: .systemFont(ofSize: 12), color: .rxInkSecondary)
        let bigWrap = NSStackView(views: [cpuBig, pctUnit])
        bigWrap.orientation = .horizontal
        bigWrap.alignment = .firstBaseline
        bigWrap.spacing = 2
        bigWrap.widthAnchor.constraint(equalToConstant: 78).isActive = true

        let topRow = NSStackView(views: [bigWrap, cpuSys, cpuUser, cpuIO, cpuNice])
        topRow.orientation = .horizontal
        topRow.distribution = .fillEqually
        topRow.alignment = .top
        topRow.spacing = RX.Space.s2

        cpuSpark.range = 0 ... 100
        cpuSpark.strokeColor = .rxSuccess
        cpuSpark.translatesAutoresizingMaskIntoConstraints = false
        cpuSpark.heightAnchor.constraint(equalToConstant: 32).isActive = true

        let loadLabel = NSTextField.rxCapsLabel(String(localized: "Load"))
        let loadCol = NSStackView(views: [loadLabel, loadRings])
        loadCol.orientation = .vertical
        loadCol.alignment = .trailing
        loadCol.spacing = 2

        let bottomRow = NSStackView(views: [cpuCores, cpuIdle, cpuUptime, loadCol])
        bottomRow.orientation = .horizontal
        bottomRow.alignment = .bottom
        bottomRow.distribution = .fillEqually

        return makeBox([topRow, cpuSpark, bottomRow])
    }

    private func buildMemoryBox() -> NSView {
        let topRow = NSStackView(views: [memFree, memUsed, memCache, memRing])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.spacing = RX.Space.s2

        swapBar.translatesAutoresizingMaskIntoConstraints = false
        swapBar.widthAnchor.constraint(equalToConstant: 120).isActive = true
        swapRow.orientation = .horizontal
        swapRow.alignment = .centerY
        swapRow.addArrangedSubview(swapFact)
        swapRow.addArrangedSubview(swapBar)

        return makeBox([topRow, swapRow])
    }

    private func buildNetworkBox() -> NSView {
        let topRow = NSStackView(views: [netRx, netTx, netTotalRx, netTotalTx])
        topRow.orientation = .horizontal
        topRow.distribution = .fillEqually
        topRow.spacing = RX.Space.s2

        tcpRow.orientation = .horizontal
        tcpRow.distribution = .fillEqually
        tcpRow.spacing = RX.Space.s2
        for v in [tcpRetrans, tcpActive, tcpPassive, tcpFails] { tcpRow.addArrangedSubview(v) }

        return makeBox([topRow, tcpRow])
    }

    private func refresh() {
        let st = session.status
        connectingLabel.isHidden = st.hasData

        let rel = st.system.releaseName
        sysRow.isHidden = rel.isEmpty
        if !rel.isEmpty {
            osLogo.image = OSLogo.nsImage(for: rel)
            let up = st.system.uptimeSec > 0 ? " · " + String(localized: "up \(RXFormat.duration(st.system.uptimeSec))") : ""
            osLabel.stringValue = rel + up
        }

        let summary = st.processor.summary
        cpuBig.stringValue = RXFormat.percent(Double(summary.sumUsed))
        cpuSys.set(RXFormat.percent(Double(summary.sumSystem)), unit: "%")
        cpuUser.set(RXFormat.percent(Double(summary.sumUser)), unit: "%")
        cpuIO.set(RXFormat.percent(Double(summary.sumIOWait)), unit: "%")
        cpuNice.set(RXFormat.percent(Double(summary.sumNice)), unit: "%")
        cpuSpark.values = session.history.cpu
        cpuCores.set("\(st.cores)")
        cpuIdle.set(RXFormat.percent(max(0, 100 - Double(summary.sumUsed))), unit: "%")
        cpuUptime.set(RXFormat.duration(st.system.uptimeSec))
        loadRings.load = (Double(st.system.load1), Double(st.system.load5), Double(st.system.load15))
        loadRings.cores = st.cores

        let mem = st.memory
        let freeP = RXFormat.bytes(mem.memFree * 1000)
        let usedP = RXFormat.bytes(st.memoryUsedKB * 1000)
        let cacheP = RXFormat.bytes(st.memoryCacheKB * 1000)
        memFree.set(freeP.value, unit: freeP.unit)
        memUsed.set(usedP.value, unit: usedP.unit)
        memCache.set(cacheP.value, unit: cacheP.unit)
        memRing.fraction = st.memoryUsedPercent / 100
        memRing.cacheFraction = mem.memTotal > 0 ? st.memoryCacheKB / mem.memTotal : 0

        swapRow.isHidden = mem.swapTotal <= 0
        if mem.swapTotal > 0 {
            let usedSwap = max(0, mem.swapTotal - mem.swapFree)
            let sp = RXFormat.bytes(usedSwap * 1000)
            swapFact.set(sp.value, unit: "\(sp.unit) / \(RXFormat.bytesString(mem.swapTotal * 1000))")
            swapBar.setFraction(usedSwap / mem.swapTotal, color: .rxSuccess, thresholds: true)
        }

        let rxRate = RXFormat.bytes(Double(st.totalReceivePerSecond))
        let txRate = RXFormat.bytes(Double(st.totalTransmitPerSecond))
        netRx.set(rxRate.value, unit: "\(rxRate.unit)/s")
        netTx.set(txRate.value, unit: "\(txRate.unit)/s")
        let phys = st.network.elements.filter { !NetworkFilter.isVirtual($0.device) }
        let sumRx = phys.reduce(0.0) { $0 + Double($1.rxBytesTotal) }
        let sumTx = phys.reduce(0.0) { $0 + Double($1.txBytesTotal) }
        let tr = RXFormat.bytes(sumRx)
        let tt = RXFormat.bytes(sumTx)
        netTotalRx.set(tr.value, unit: tr.unit)
        netTotalTx.set(tt.value, unit: tt.unit)

        tcpRow.isHidden = st.tcp.outSegments <= 0
        if st.tcp.outSegments > 0 {
            tcpRetrans.set(String(format: "%.1f", st.tcp.retransmitPercent), unit: "%")
            tcpActive.set("\(st.tcp.activeOpens)")
            tcpPassive.set("\(st.tcp.passiveOpens)")
            tcpFails.set("\(st.tcp.attemptFails)")
        }

        // Disks
        for sub in disksStack.arrangedSubviews {
            disksStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let disks = st.fileSystem.elements.filter { $0.mountPoint == "/" || (!$0.mountPoint.hasPrefix("/System/Volumes") && !$0.size.isEmpty) }
        for disk in disks {
            let title = NSTextField.rxLabel(disk.mountPoint, font: .rxBodyStrong, color: .rxInk)
            let detail = NSTextField.rxLabel("\(disk.used) / \(disk.size) (\(disk.percent)%)", font: .rxHelp, color: .rxInkSecondary)
            let row = NSStackView(views: [title, NSView(), detail])
            row.orientation = .horizontal
            let bar = RXUsageBarView(height: 6)
            bar.setFraction(Double(disk.percent) / 100, color: .rxAccent, thresholds: true)
            let box = makeBox([row, bar])
            disksStack.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: disksStack.widthAnchor).isActive = true
        }
    }
}

// MARK: - Processes Tab (Native NSTableView)

@MainActor
private final class InspectorProcessesVC: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private struct Row { let pid: Int; let cpu: Double; let rssKB: Double; let command: String }
    private enum Sort { case cpu, memory, name }

    private let session: MonitorSession
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private var rows: [Row] = []
    private var sort: Sort = .cpu
    nonisolated(unsafe) private var refreshTask: Task<Void, Never>?

    init(session: MonitorSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit { refreshTask?.cancel() }

    override func loadView() {
        tableView.backgroundColor = .clear
        tableView.rowHeight = 26
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.style = .plain
        tableView.dataSource = self
        tableView.delegate = self

        let colProc = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("proc"))
        colProc.title = String(localized: "Process")
        colProc.resizingMask = .autoresizingMask
        colProc.minWidth = 140

        let colCPU = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cpu"))
        colCPU.title = "CPU%"
        colCPU.width = 56
        colCPU.headerCell.alignment = .right

        let colMem = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("mem"))
        colMem.title = String(localized: "Mem")
        colMem.width = 66
        colMem.headerCell.alignment = .right

        tableView.addTableColumn(colProc)
        tableView.addTableColumn(colCPU)
        tableView.addTableColumn(colMem)
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        self.view = scrollView

        startLoop()
    }

    private func startLoop() {
        refreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.fetch()
                try? await Task.sleep(nanoseconds: 3 * NSEC_PER_SEC)
            }
        }
    }

    private func fetch() async {
        let cmd = """
        if [ "$(uname -s)" = Darwin ]; then ps -Ao pid=,%cpu=,rss=,command= -r | head -100; \
        else ps -eo pid=,pcpu=,rss=,args= --sort=-pcpu | head -100; fi
        """
        guard let out = await session.run(cmd) else { return }
        let parsed = out.split(separator: "\n").compactMap { line -> Row? in
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, let pid = Int(fields[0]) else { return nil }
            return Row(pid: pid, cpu: Double(fields[1]) ?? 0, rssKB: Double(fields[2]) ?? 0, command: String(fields[3]))
        }
        rows = sorted(parsed)
        tableView.reloadData()
    }

    private func sorted(_ list: [Row]) -> [Row] {
        switch sort {
        case .cpu: return list.sorted { $0.cpu > $1.cpu }
        case .memory: return list.sorted { $0.rssKB > $1.rssKB }
        case .name: return list.sorted { $0.command.localizedStandardCompare($1.command) == .orderedAscending }
        }
    }

    func numberOfRows(in _: NSTableView) -> Int { rows.count }

    func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
        RXTableRowView(insetX: 2, insetY: 1, cornerRadius: RX.Radius.md)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, rows.indices.contains(row) else { return nil }
        let r = rows[row]
        let cell = (tableView.makeView(withIdentifier: col.identifier, owner: self) as? NSTextField) ?? {
            let tf = NSTextField.rxLabel("", font: col.identifier.rawValue == "proc" ? .rxCode : .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
            tf.identifier = col.identifier
            tf.lineBreakMode = .byTruncatingTail
            return tf
        }()
        switch col.identifier.rawValue {
        case "proc":
            cell.stringValue = r.command
            cell.toolTip = r.command
            cell.alignment = .left
        case "cpu":
            cell.stringValue = String(format: "%.1f", r.cpu)
            cell.alignment = .right
        default:
            cell.stringValue = RXFormat.bytesString(r.rssKB * 1024)
            cell.alignment = .right
        }
        return cell
    }

    func tableView(_: NSTableView, didClick tableColumn: NSTableColumn) {
        switch tableColumn.identifier.rawValue {
        case "proc": sort = .name
        case "mem": sort = .memory
        default: sort = .cpu
        }
        rows = sorted(rows)
        tableView.reloadData()
    }
}

extension InspectorProcessesVC: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let idx = tableView.clickedRow
        guard rows.indices.contains(idx) else { return }
        let row = rows[idx]
        menu.addItem(RXMenuItem(title: String(localized: "Copy PID")) {
            Dialogs.sendPasteboard(str: "\(row.pid)")
        })
        menu.addItem(.separator())
        menu.addItem(RXMenuItem(title: String(localized: "Kill…"), destructive: true) { [weak self] in
            self?.sendKill(row, signal: "TERM")
        })
        menu.addItem(RXMenuItem(title: String(localized: "Kill -9…"), destructive: true) { [weak self] in
            self?.sendKill(row, signal: "KILL")
        })
    }

    private func sendKill(_ row: Row, signal: String) {
        Dialogs.requiresConfirmation(
            message: String(localized: "Send SIG\(signal) to \(row.pid)?"),
            informative: row.command,
            confirmTitle: signal == "KILL" ? String(localized: "Kill -9") : String(localized: "Kill"),
            destructive: true
        ) { [weak self] confirmed in
            guard confirmed, let self else { return }
            Task {
                _ = await self.session.run("kill -\(signal) \(row.pid) 2>&1")
                await self.fetch()
            }
        }
    }
}

// MARK: - Containers Tab

@MainActor
private final class InspectorContainersVC: NSViewController {
    private struct Container {
        let id: String; let name: String; let state: String; let status: String
        var cpu = ""; var memory = ""; var blockIO = ""; var netIO = ""
        var running: Bool { state == "running" }
        var unhealthy: Bool { status.contains("unhealthy") }
    }

    private let session: MonitorSession
    private let machine: RDMachine.ID
    private let scrollView = NSScrollView()
    private let stack = NSStackView()
    private let statusLabel = NSTextField.rxLabel(String(localized: "Loading containers…"), font: .rxBody, color: .rxInkSecondary, wraps: true, alignment: .center)
    nonisolated(unsafe) private var loopTask: Task<Void, Never>?

    init(session: MonitorSession, machine: RDMachine.ID) {
        self.session = session
        self.machine = machine
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit { loopTask?.cancel() }

    override func loadView() {
        let clip = RXFlippedClipView()
        clip.drawsBackground = false
        scrollView.contentView = clip
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        self.view = scrollView

        let doc = RXFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = RX.Space.s2
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(statusLabel)
        statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

        doc.addSubview(stack)
        scrollView.documentView = doc
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s4),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s4),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s4),
        ])

        loopTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 5 * NSEC_PER_SEC)
            }
        }
    }

    private func refresh() async {
        let listing = """
        if ! command -v docker >/dev/null 2>&1; then echo 'TAMIO:NODOCKER'; \
        else docker ps -a --format '{{.ID}}\t{{.Names}}\t{{.State}}\t{{.Status}}' 2>&1; fi
        """
        guard let out = await session.run(listing, timeout: 20) else { return }
        if out.contains("TAMIO:NODOCKER") {
            renderEmpty(String(localized: "Docker isn't installed on this server."))
            return
        }
        if out.contains("permission denied") || out.contains("Got permission denied") {
            renderEmpty(String(localized: "Cannot reach the Docker socket. Add the user to the docker group."))
            return
        }
        var list = out.split(separator: "\n").compactMap { line -> Container? in
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 4 else { return nil }
            return Container(id: f[0], name: f[1], state: f[2], status: f[3])
        }
        if list.isEmpty {
            renderEmpty(String(localized: "No containers on this server."))
            return
        }
        if list.contains(where: \.running),
           let stats = await session.run("docker stats --no-stream --format '{{.ID}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.BlockIO}}\t{{.NetIO}}' 2>/dev/null", timeout: 30)
        {
            for line in stats.split(separator: "\n") {
                let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard f.count >= 5, let idx = list.firstIndex(where: { f[0].hasPrefix($0.id) || $0.id.hasPrefix(f[0]) }) else { continue }
                list[idx].cpu = f[1]; list[idx].memory = f[2]; list[idx].blockIO = f[3]; list[idx].netIO = f[4]
            }
        }
        render(list)
    }

    private func renderEmpty(_ message: String) {
        clearStack()
        statusLabel.stringValue = message
        stack.addArrangedSubview(statusLabel)
        statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }

    private func render(_ list: [Container]) {
        clearStack()
        for c in list {
            let box = SunkenBoxView()
            let title = NSTextField.rxLabel(c.name, font: .rxBodyStrong, color: .rxInk)
            let state = NSTextField.rxLabel(c.status, font: .rxHelp, color: (c.running && !c.unhealthy) ? .rxInkSecondary : .rxDanger)
            let more = RXButton(title: String(localized: "Actions"), systemImage: "ellipsis", kind: .plain, size: .small, iconOnly: true)
            more.onAction = { [weak self, weak more] in
                guard let self, let more else { return }
                let m = NSMenu()
                if c.running {
                    m.addItem(RXMenuItem(title: String(localized: "Restart")) { self.act("restart", c) })
                    m.addItem(RXMenuItem(title: String(localized: "Stop")) { self.act("stop", c) })
                } else {
                    m.addItem(RXMenuItem(title: String(localized: "Start")) { self.act("start", c) })
                }
                m.addItem(.separator())
                m.addItem(RXMenuItem(title: String(localized: "Logs")) {
                    AppRouter.shared.openTerminal(machine: self.machine, initialCommand: "docker logs -f --tail 200 \(c.name)")
                })
                if c.running {
                    m.addItem(RXMenuItem(title: String(localized: "Shell")) {
                        AppRouter.shared.openTerminal(machine: self.machine, initialCommand: "docker exec -it \(c.name) sh -c 'command -v bash >/dev/null && exec bash || exec sh'")
                    })
                }
                m.addItem(RXMenuItem(title: String(localized: "Copy ID")) { Dialogs.sendPasteboard(str: c.id) })
                m.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.height + 2), in: more)
            }
            let head = NSStackView(views: [title, NSView(), state, more])
            head.orientation = .horizontal
            head.alignment = .centerY

            let ring = RXRingGaugeView(size: 36)
            ring.fraction = (Double(c.cpu.replacingOccurrences(of: "%", with: "")) ?? 0) / 100
            ring.isEmpty = !c.running

            let mem = FactColumn("Mem")
            mem.set(c.memory.components(separatedBy: " / ").first ?? "—")
            let blk = FactColumn("Block R/W")
            blk.set(c.blockIO.isEmpty ? "—" : c.blockIO)
            let net = FactColumn("Net ↓/↑")
            net.set(c.netIO.isEmpty ? "—" : c.netIO)

            let body = NSStackView(views: [ring, mem, blk, net])
            body.orientation = .horizontal
            body.alignment = .centerY
            body.spacing = RX.Space.s2

            let col = NSStackView(views: [head, body])
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = RX.Space.s2
            col.translatesAutoresizingMaskIntoConstraints = false
            head.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
            body.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true

            box.addSubview(col)
            col.rxPinEdges(to: box, insets: NSEdgeInsets(top: RX.Space.s3, left: RX.Space.s3, bottom: RX.Space.s3, right: RX.Space.s3))
            stack.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }

    private func act(_ verb: String, _ container: Container) {
        Task {
            _ = await session.run("docker \(verb) \(container.name) 2>&1", timeout: 60)
            await refresh()
        }
    }

    private func clearStack() {
        for sub in stack.arrangedSubviews {
            stack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
    }
}

// MARK: - Agent Activity Tab

@MainActor
private final class InspectorActivityVC: NSViewController {
    private let machine: RDMachine.ID
    private let scrollView = NSScrollView()
    private let stack = NSStackView()
    private var cancellable: AnyCancellable?

    init(machine: RDMachine.ID) {
        self.machine = machine
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let clip = RXFlippedClipView()
        clip.drawsBackground = false
        scrollView.contentView = clip
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        self.view = scrollView

        let doc = RXFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = RX.Space.s3
        stack.translatesAutoresizingMaskIntoConstraints = false

        doc.addSubview(stack)
        scrollView.documentView = doc
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s4),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s4),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s4),
        ])

        cancellable = AgentServer.shared.log.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuild() }
        rebuild()
    }

    private func rebuild() {
        for sub in stack.arrangedSubviews {
            stack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let entries = Array(AgentServer.shared.log.entries(for: machine).reversed())
        if entries.isEmpty {
            let empty = RXEmptyStateView(
                icon: "sparkles",
                title: String(localized: "No agent activity"),
                message: String(localized: "What agents run or change here, through Tamio or reported by them, shows here.")
            )
            empty.translatesAutoresizingMaskIntoConstraints = false
            empty.heightAnchor.constraint(equalToConstant: 220).isActive = true
            stack.addArrangedSubview(empty)
            empty.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            return
        }
        for entry in entries {
            let box = SunkenBoxView()
            let summary = NSTextField.rxLabel(entry.summary, font: .rxBodyStrong, color: .rxInk, wraps: true)
            let time = NSTextField.rxLabel(RXFormat.relative(entry.date), font: .rxHelp, color: .rxInkSecondary)
            let top = NSStackView(views: [summary, NSView(), time])
            top.orientation = .horizontal
            top.alignment = .top

            let metaText = [entry.client, entry.device, entry.outcome].filter { !$0.isEmpty }.joined(separator: " · ")
            let meta = NSTextField.rxLabel(metaText, font: .rxHelp, color: entry.outcome.hasPrefix("declined") ? .rxWarning : .rxInkSecondary, wraps: true)

            let inner = NSStackView(views: [top, meta])
            inner.orientation = .vertical
            inner.alignment = .leading
            inner.spacing = 4
            inner.translatesAutoresizingMaskIntoConstraints = false
            top.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
            meta.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true

            if !entry.detail.isEmpty {
                let code = NSTextField.rxLabel(entry.detail, font: .rxCode, color: .rxInk, wraps: true)
                code.isSelectable = true
                inner.addArrangedSubview(code)
                code.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
            }

            box.addSubview(inner)
            inner.rxPinEdges(to: box, insets: NSEdgeInsets(top: RX.Space.s3, left: RX.Space.s3, bottom: RX.Space.s3, right: RX.Space.s3))
            stack.addArrangedSubview(box)
            box.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }
}

// MARK: - Helpers

private final class InspectorMessageVC: NSViewController {
    private let empty: RXEmptyStateView
    init(icon: String, title: String, message: String) {
        self.empty = RXEmptyStateView(icon: icon, title: title, message: message)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() { self.view = empty }
}

private final class SunkenBoxView: RXFlippedView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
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
            layer?.backgroundColor = NSColor.rxSurfaceSunken.cgColor
        }
    }
}

private final class FactColumn: NSView {
    private let titleLabel: NSTextField
    private let valueLabel = NSTextField.rxLabel("—", font: .monospacedDigitSystemFont(ofSize: 13, weight: .bold), color: .rxInk)
    private let unitLabel = NSTextField.rxLabel("", font: .systemFont(ofSize: 10, weight: .medium), color: .rxInkSecondary)
    private let dotView = NSView()

    init(_ title: String, dot: NSColor? = nil) {
        self.titleLabel = NSTextField.rxCapsLabel(title)
        super.init(frame: .zero)

        let top = NSStackView()
        top.orientation = .horizontal
        top.alignment = .centerY
        top.spacing = 4
        if let dot {
            dotView.wantsLayer = true
            dotView.layer?.cornerRadius = 1.5
            dotView.layer?.backgroundColor = dot.cgColor
            dotView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dotView.widthAnchor.constraint(equalToConstant: 3),
                dotView.heightAnchor.constraint(equalToConstant: 9),
            ])
            top.addArrangedSubview(dotView)
        }
        top.addArrangedSubview(titleLabel)

        let bottom = NSStackView(views: [valueLabel, unitLabel])
        bottom.orientation = .horizontal
        bottom.alignment = .firstBaseline
        bottom.spacing = 2

        let col = NSStackView(views: [top, bottom])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 3
        col.translatesAutoresizingMaskIntoConstraints = false
        addSubview(col)
        col.rxPinEdges(to: self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func set(_ value: String, unit: String = "") {
        valueLabel.stringValue = value
        unitLabel.stringValue = unit
        unitLabel.isHidden = unit.isEmpty
    }
}
