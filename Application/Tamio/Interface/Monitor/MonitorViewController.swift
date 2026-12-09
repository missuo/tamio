//
//  MonitorViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit server monitor dashboard: CoreGraphics line charts, split bars,
//  CPU per-core tile grid, load rings, network interfaces, disks, and GPUs.
//  All values and charts update in-place on live ticks without rebuilding views.
//

import AppKit
import Combine
import MachineStatus
import MachineStatusView
import TamioDesign
import TamioModule

@MainActor
final class MonitorViewController: NSViewController, TamioPageController {
    private let session: MonitorSession
    private let scrollView = RXTopFadeScrollView()
    private let pageStack = NSStackView()
    private let titleLabel = NSTextField.rxLabel("", font: .rxPageTitle, color: .rxInk)

    // Facts header
    private let hostFact = MonitorFactCell(String(localized: "Hostname"))
    private let osFact = MonitorFactCell(String(localized: "OS"))
    private let uptimeFact = MonitorFactCell(String(localized: "Uptime"))
    private let addrFact = MonitorFactCell(String(localized: "Address"), monospaced: true)

    // Dashboard columns (switches 2-col <-> 1-col based on width)
    private let columnsContainer = RXFlippedView()
    private let leftCol = NSStackView()
    private let rightCol = NSStackView()
    private var twoColumnConstraints: [NSLayoutConstraint] = []
    private var oneColumnConstraints: [NSLayoutConstraint] = []
    private let placeholderCard = RXCardView()
    private let placeholderLabel = NSTextField.rxLabel(String(localized: "Connecting…"), font: .rxBody, color: .rxInkSecondary, wraps: true, alignment: .center)
    private let placeholderSpinner = NSProgressIndicator()

    // Left cards
    private let loadCard = MonitorLoadCardView()
    private let cpuCard = MonitorCPUCardView()
    private let memCard = MonitorMemoryCardView()
    private let diskCard = MonitorDisksCardView()

    // Right cards
    private let rxCard = MonitorThroughputCardView(title: String(localized: "Receive"), color: .rxSuccess)
    private let txCard = MonitorThroughputCardView(title: String(localized: "Transmit"), color: .rxAccent)
    private let netCard = MonitorNetworkCardView()
    private let gpuCard = MonitorGraphicsCardView()

    private var cancellables = Set<AnyCancellable>()
    private var isTwoColumn = true

    init(session: MonitorSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    // MARK: - TamioPageController

    var toolbarCenterView: NSView? {
        ServerToolSwitcherView(machine: session.machine.id, current: .monitor)
    }

    var toolbarTrailingItems: [NSToolbarItem] {
        [
            MainWindowController.makePlainToolbarItem(
                id: "mon.menubar",
                systemImage: "menubar.rectangle",
                label: String(localized: "Show in Menu Bar")
            ) { [weak self] in
                self?.showInMenuBar()
            },
            MainWindowController.makePlainToolbarItem(
                id: "mon.close",
                systemImage: "xmark",
                label: String(localized: "Close Monitor")
            ) { [weak self] in
                self?.closeMonitor()
            },
        ]
    }

    @objc private func showInMenuBar() {
        AppRouter.shared.showInMenuBar(machine: session.machine.id)
    }

    @objc private func closeMonitor() {
        MonitorCenter.shared.end(session.id)
    }

    // MARK: - Lifecycle

    override func loadView() {
        let root = RXFlippedView()
        self.view = root

        let clip = RXFlippedClipView()
        clip.drawsBackground = false
        scrollView.contentView = clip
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: root.topAnchor, constant: MainWindow.toolbarHeight),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        let doc = RXFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false

        pageStack.orientation = .vertical
        pageStack.alignment = .leading
        pageStack.spacing = RX.Space.s5
        pageStack.translatesAutoresizingMaskIntoConstraints = false

        let factsRow = NSView()
        factsRow.translatesAutoresizingMaskIntoConstraints = false
        let factCells: [NSView] = [hostFact, osFact, uptimeFact, addrFact]
        for cell in factCells {
            cell.translatesAutoresizingMaskIntoConstraints = false
            factsRow.addSubview(cell)
            NSLayoutConstraint.activate([
                cell.topAnchor.constraint(equalTo: factsRow.topAnchor),
                cell.bottomAnchor.constraint(equalTo: factsRow.bottomAnchor),
            ])
        }
        NSLayoutConstraint.activate([
            hostFact.leadingAnchor.constraint(equalTo: factsRow.leadingAnchor),
            osFact.leadingAnchor.constraint(equalTo: hostFact.trailingAnchor, constant: RX.Space.s4),
            uptimeFact.leadingAnchor.constraint(equalTo: osFact.trailingAnchor, constant: RX.Space.s4),
            addrFact.leadingAnchor.constraint(equalTo: uptimeFact.trailingAnchor, constant: RX.Space.s4),
            addrFact.trailingAnchor.constraint(equalTo: factsRow.trailingAnchor),
            osFact.widthAnchor.constraint(equalTo: hostFact.widthAnchor),
            uptimeFact.widthAnchor.constraint(equalTo: hostFact.widthAnchor),
            addrFact.widthAnchor.constraint(equalTo: hostFact.widthAnchor),
        ])

        // Placeholder
        placeholderSpinner.style = .spinning
        placeholderSpinner.controlSize = .regular
        let phStack = NSStackView(views: [placeholderSpinner, placeholderLabel])
        phStack.orientation = .vertical
        phStack.alignment = .centerX
        phStack.spacing = RX.Space.s3
        phStack.translatesAutoresizingMaskIntoConstraints = false
        placeholderCard.addSubview(phStack)
        NSLayoutConstraint.activate([
            placeholderCard.heightAnchor.constraint(equalToConstant: 180),
            phStack.centerXAnchor.constraint(equalTo: placeholderCard.centerXAnchor),
            phStack.centerYAnchor.constraint(equalTo: placeholderCard.centerYAnchor),
            phStack.widthAnchor.constraint(lessThanOrEqualToConstant: 400),
        ])

        // Columns — explicit Auto Layout constraints (never relying on
        // NSStackView.alignment = .width or .fillEqually, which shrink cards
        // with lower intrinsic widths and leave gaps between columns).
        leftCol.orientation = .vertical
        leftCol.alignment = .leading
        leftCol.spacing = RX.Space.s4
        leftCol.translatesAutoresizingMaskIntoConstraints = false
        for v: NSView in [loadCard, cpuCard, memCard, diskCard] {
            v.translatesAutoresizingMaskIntoConstraints = false
            leftCol.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: leftCol.widthAnchor).isActive = true
        }

        let throughputRow = NSView()
        throughputRow.translatesAutoresizingMaskIntoConstraints = false
        rxCard.translatesAutoresizingMaskIntoConstraints = false
        txCard.translatesAutoresizingMaskIntoConstraints = false
        throughputRow.addSubview(rxCard)
        throughputRow.addSubview(txCard)
        NSLayoutConstraint.activate([
            rxCard.topAnchor.constraint(equalTo: throughputRow.topAnchor),
            rxCard.leadingAnchor.constraint(equalTo: throughputRow.leadingAnchor),
            rxCard.bottomAnchor.constraint(equalTo: throughputRow.bottomAnchor),

            txCard.topAnchor.constraint(equalTo: throughputRow.topAnchor),
            txCard.leadingAnchor.constraint(equalTo: rxCard.trailingAnchor, constant: RX.Space.s4),
            txCard.trailingAnchor.constraint(equalTo: throughputRow.trailingAnchor),
            txCard.bottomAnchor.constraint(equalTo: throughputRow.bottomAnchor),
            txCard.widthAnchor.constraint(equalTo: rxCard.widthAnchor),
        ])

        rightCol.orientation = .vertical
        rightCol.alignment = .leading
        rightCol.spacing = RX.Space.s4
        rightCol.translatesAutoresizingMaskIntoConstraints = false
        for v: NSView in [throughputRow, netCard, gpuCard] {
            v.translatesAutoresizingMaskIntoConstraints = false
            rightCol.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: rightCol.widthAnchor).isActive = true
        }

        columnsContainer.translatesAutoresizingMaskIntoConstraints = false
        columnsContainer.addSubview(leftCol)
        columnsContainer.addSubview(rightCol)
        leftCol.setContentHuggingPriority(.required, for: .vertical)
        rightCol.setContentHuggingPriority(.required, for: .vertical)

        let compactHeight = columnsContainer.heightAnchor.constraint(equalToConstant: 0)
        compactHeight.priority = .init(1)

        twoColumnConstraints = [
            leftCol.topAnchor.constraint(equalTo: columnsContainer.topAnchor),
            leftCol.leadingAnchor.constraint(equalTo: columnsContainer.leadingAnchor),
            rightCol.topAnchor.constraint(equalTo: columnsContainer.topAnchor),
            rightCol.leadingAnchor.constraint(equalTo: leftCol.trailingAnchor, constant: RX.Space.s4),
            rightCol.trailingAnchor.constraint(equalTo: columnsContainer.trailingAnchor),
            rightCol.widthAnchor.constraint(equalTo: leftCol.widthAnchor),
            columnsContainer.bottomAnchor.constraint(greaterThanOrEqualTo: leftCol.bottomAnchor),
            columnsContainer.bottomAnchor.constraint(greaterThanOrEqualTo: rightCol.bottomAnchor),
            compactHeight,
        ]
        oneColumnConstraints = [
            leftCol.topAnchor.constraint(equalTo: columnsContainer.topAnchor),
            leftCol.leadingAnchor.constraint(equalTo: columnsContainer.leadingAnchor),
            leftCol.trailingAnchor.constraint(equalTo: columnsContainer.trailingAnchor),
            rightCol.topAnchor.constraint(equalTo: leftCol.bottomAnchor, constant: RX.Space.s4),
            rightCol.leadingAnchor.constraint(equalTo: columnsContainer.leadingAnchor),
            rightCol.trailingAnchor.constraint(equalTo: columnsContainer.trailingAnchor),
            rightCol.bottomAnchor.constraint(equalTo: columnsContainer.bottomAnchor),
        ]
        NSLayoutConstraint.activate(twoColumnConstraints)

        for item: NSView in [titleLabel, factsRow, placeholderCard, columnsContainer] {
            pageStack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: pageStack.widthAnchor).isActive = true
        }

        doc.addSubview(pageStack)
        scrollView.documentView = doc
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),

            pageStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: RX.Space.s3),
            pageStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s6),
            pageStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s6),
            pageStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s6),
        ])

        bindState()
        refresh()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let shouldBeTwo = (view.bounds.width - RX.Space.s6 * 2) >= 760
        if shouldBeTwo != isTwoColumn {
            isTwoColumn = shouldBeTwo
            if shouldBeTwo {
                NSLayoutConstraint.deactivate(oneColumnConstraints)
                NSLayoutConstraint.activate(twoColumnConstraints)
            } else {
                NSLayoutConstraint.deactivate(twoColumnConstraints)
                NSLayoutConstraint.activate(oneColumnConstraints)
            }
        }
    }

    private func bindState() {
        session.objectWillChange
            .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        TamioStore.shared.$machineRedacted
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
    }

    private func refresh() {
        let store = TamioStore.shared
        titleLabel.stringValue = store.machineRedacted == .all ? String(localized: "Server") : session.machine.name

        let st = session.status
        hostFact.set(st.system.hostname.isEmpty ? "—" : st.system.hostname)
        osFact.set(st.system.releaseName.isEmpty ? "—" : st.system.releaseName)
        uptimeFact.set(RXFormat.duration(st.system.uptimeSec))
        addrFact.set(session.machine.remoteAddress, redacted: store.machineRedacted != .none)

        let ready = (session.phase == .connected && st.hasData)
        placeholderCard.isHidden = ready
        columnsContainer.isHidden = !ready

        guard ready else {
            switch session.phase {
            case let .failed(msg):
                placeholderSpinner.stopAnimation(nil)
                placeholderSpinner.isHidden = true
                placeholderLabel.stringValue = String(localized: "Can't connect: \(msg)")
            case .closed:
                placeholderSpinner.stopAnimation(nil)
                placeholderSpinner.isHidden = true
                placeholderLabel.stringValue = String(localized: "Monitor closed")
            default:
                placeholderSpinner.isHidden = false
                placeholderSpinner.startAnimation(nil)
                placeholderLabel.stringValue = String(localized: "Connecting…")
            }
            return
        }

        loadCard.update(session: session)
        cpuCard.update(session: session)
        memCard.update(session: session)
        diskCard.update(session: session)
        rxCard.update(rate: Double(st.totalReceivePerSecond), history: session.history.receive)
        txCard.update(rate: Double(st.totalTransmitPerSecond), history: session.history.transmit)
        netCard.update(session: session)
        gpuCard.update(session: session)
    }
}

// MARK: - Monitor Cards

private final class MonitorFactCell: NSView {
    private let caption: NSTextField
    private let value: RXRedactableLabel

    init(_ title: String, monospaced: Bool = false) {
        caption = NSTextField.rxCapsLabel(title)
        value = RXRedactableLabel("—", font: monospaced ? .rxCode : .rxBodyStrong, color: .rxInk, lineBreak: .byTruncatingMiddle)
        super.init(frame: .zero)
        let stack = NSStackView(views: [caption, value])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stack.rxPinEdges(to: self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func set(_ text: String, redacted: Bool = false) {
        value.stringValue = text
        value.isRedacted = redacted
    }
}

private func makeFlexSpacer() -> NSView {
    let spacer = NSView()
    spacer.setContentHuggingPriority(.init(1), for: .horizontal)
    spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    return spacer
}

private final class MonitorLoadCardView: RXCardView {
    private let valueLabel = NSTextField.rxLabel("0.00", font: .rxMetricXL, color: .rxInk)
    private let subLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary)
    private let rings = RXLoadRingsView()

    init() {
        super.init(cornerRadius: RX.Radius.card, glassy: true)
        let head = NSTextField.rxCapsLabel(String(localized: "System Load"))
        let left = NSStackView(views: [valueLabel, subLabel])
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 4
        let body = NSStackView(views: [left, makeFlexSpacer(), rings])
        body.orientation = .horizontal
        body.alignment = .centerY
        let col = NSStackView(views: [head, body])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = RX.Space.s3
        col.translatesAutoresizingMaskIntoConstraints = false
        body.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        addSubview(col)
        col.rxPinEdges(to: self, insets: NSEdgeInsets(top: RX.Space.s4, left: RX.Space.s4, bottom: RX.Space.s4, right: RX.Space.s4))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(session: MonitorSession) {
        let sys = session.status.system
        valueLabel.stringValue = String(format: "%.2f", sys.load1)
        subLabel.stringValue = String(format: "5m %.2f  ·  15m %.2f  ·  %d cores", sys.load5, sys.load15, session.status.cores)
        rings.load = (Double(sys.load1), Double(sys.load5), Double(sys.load15))
        rings.cores = session.status.cores
    }
}

private final class MonitorCPUCardView: RXCardView {
    private let pctLabel = NSTextField.rxLabel("0%", font: .rxMetricXL, color: .rxInk)
    private let detailLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary)
    private let chart = RXLineChartView()
    private let coreGrid = RXCoreGridView()

    init() {
        super.init(cornerRadius: RX.Radius.card, glassy: true)
        let head = NSTextField.rxCapsLabel(String(localized: "Processor"))
        let top = NSStackView(views: [pctLabel, makeFlexSpacer(), detailLabel])
        top.orientation = .horizontal
        top.alignment = .firstBaseline

        chart.yRange = 0 ... 100
        chart.yAxisFormatter = { "\(Int($0))%" }
        chart.translatesAutoresizingMaskIntoConstraints = false
        chart.heightAnchor.constraint(equalToConstant: 120).isActive = true

        let col = NSStackView(views: [head, top, chart, coreGrid])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = RX.Space.s3
        col.translatesAutoresizingMaskIntoConstraints = false
        for v: NSView in [top, chart, coreGrid] { v.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true }
        addSubview(col)
        col.rxPinEdges(to: self, insets: NSEdgeInsets(top: RX.Space.s4, left: RX.Space.s4, bottom: RX.Space.s4, right: RX.Space.s4))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(session: MonitorSession) {
        let sum = session.status.processor.summary
        pctLabel.stringValue = "\(RXFormat.percent(Double(sum.sumUsed)))%"
        detailLabel.stringValue = String(
            localized: "User \(RXFormat.percent(Double(sum.sumUser)))% · Sys \(RXFormat.percent(Double(sum.sumSystem)))% · IO \(RXFormat.percent(Double(sum.sumIOWait)))%"
        )
        chart.series = [
            .init(name: "CPU", values: session.history.cpu, color: .rxAccent, fillColor: .rxAccentFill),
        ]
        coreGrid.usages = session.status.processor.cores.map { Double($0.sumUsed) }
        coreGrid.isHidden = session.status.processor.cores.isEmpty
    }
}

private final class MonitorMemoryCardView: RXCardView {
    private let metricLabel = NSTextField.rxLabel("0%", font: .rxMetricXL, color: .rxInk)
    private let subLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary)
    private let splitBar = RXSplitBarView()
    private let swapLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary)
    private let swapBar = RXUsageBarView(height: 6)

    init() {
        super.init(cornerRadius: RX.Radius.card, glassy: true)
        let head = NSTextField.rxCapsLabel(String(localized: "Memory"))
        let top = NSStackView(views: [metricLabel, makeFlexSpacer(), subLabel])
        top.orientation = .horizontal
        top.alignment = .firstBaseline

        let col = NSStackView(views: [head, top, splitBar, swapLabel, swapBar])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = RX.Space.s3
        col.translatesAutoresizingMaskIntoConstraints = false
        for v: NSView in [top, splitBar, swapLabel, swapBar] { v.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true }
        addSubview(col)
        col.rxPinEdges(to: self, insets: NSEdgeInsets(top: RX.Space.s4, left: RX.Space.s4, bottom: RX.Space.s4, right: RX.Space.s4))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(session: MonitorSession) {
        let st = session.status
        let mem = st.memory
        metricLabel.stringValue = "\(RXFormat.percent(st.memoryUsedPercent))%"
        subLabel.stringValue = "\(RXFormat.bytesString(st.memoryUsedKB * 1000)) / \(RXFormat.bytesString(mem.memTotal * 1000))  ·  Cache \(RXFormat.bytesString(st.memoryCacheKB * 1000))"
        splitBar.parts = [
            (st.memoryUsedKB, .rxAccent),
            (st.memoryCacheKB, .rxSeries2),
            (mem.memFree, .rxHairline),
        ]
        let hasSwap = mem.swapTotal > 0
        swapLabel.isHidden = !hasSwap
        swapBar.isHidden = !hasSwap
        if hasSwap {
            let used = max(0, mem.swapTotal - mem.swapFree)
            swapLabel.stringValue = String(localized: "Swap \(RXFormat.bytesString(used * 1000)) of \(RXFormat.bytesString(mem.swapTotal * 1000))")
            swapBar.setFraction(used / mem.swapTotal, color: .rxSuccess, thresholds: true)
        }
    }
}

private final class MonitorDisksCardView: RXCardView {
    private let listStack = NSStackView()

    init() {
        super.init(cornerRadius: RX.Radius.card, glassy: true)
        let head = NSTextField.rxCapsLabel(String(localized: "Disks"))
        listStack.orientation = .vertical
        listStack.alignment = .width
        listStack.spacing = RX.Space.s3

        let col = NSStackView(views: [head, listStack])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = RX.Space.s3
        col.translatesAutoresizingMaskIntoConstraints = false
        listStack.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        addSubview(col)
        col.rxPinEdges(to: self, insets: NSEdgeInsets(top: RX.Space.s4, left: RX.Space.s4, bottom: RX.Space.s4, right: RX.Space.s4))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(session: MonitorSession) {
        for sub in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let items = session.status.fileSystem.elements.filter { !$0.mountPoint.hasPrefix("/System/Volumes") && !$0.size.isEmpty }
        for disk in items {
            let mount = NSTextField.rxLabel(disk.mountPoint, font: .rxBodyStrong, color: .rxInk)
            let stats = NSTextField.rxLabel("\(disk.used) / \(disk.size) (\(Int(disk.percent))%)", font: .rxHelp, color: .rxInkSecondary)
            let row = NSStackView(views: [mount, makeFlexSpacer(), stats])
            row.orientation = .horizontal
            let bar = RXUsageBarView(height: 6)
            bar.setFraction(Double(disk.percent) / 100, color: .rxAccent, thresholds: true)
            let item = NSStackView(views: [row, bar])
            item.orientation = .vertical
            item.alignment = .leading
            item.spacing = 4
            row.widthAnchor.constraint(equalTo: item.widthAnchor).isActive = true
            bar.widthAnchor.constraint(equalTo: item.widthAnchor).isActive = true
            listStack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }
        isHidden = items.isEmpty
    }
}

private final class MonitorThroughputCardView: RXCardView {
    private let valueLabel = NSTextField.rxLabel("0 B/s", font: .rxMetricMD, color: .rxInk)
    private let chart = RXLineChartView()
    private let color: NSColor

    init(title: String, color: NSColor) {
        self.color = color
        super.init(cornerRadius: RX.Radius.card, glassy: true)
        let head = NSTextField.rxCapsLabel(title)
        chart.translatesAutoresizingMaskIntoConstraints = false
        chart.heightAnchor.constraint(equalToConstant: 96).isActive = true
        chart.yAxisFormatter = { RXFormat.rateString($0) }

        let col = NSStackView(views: [head, valueLabel, chart])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = RX.Space.s2
        col.translatesAutoresizingMaskIntoConstraints = false
        chart.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        addSubview(col)
        col.rxPinEdges(to: self, insets: NSEdgeInsets(top: RX.Space.s4, left: RX.Space.s4, bottom: RX.Space.s4, right: RX.Space.s4))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(rate: Double, history: [Double]) {
        valueLabel.stringValue = RXFormat.rateString(rate)
        chart.series = [.init(name: "rate", values: history, color: color)]
    }
}

private final class MonitorNetworkCardView: RXCardView {
    private let listStack = NSStackView()

    init() {
        super.init(cornerRadius: RX.Radius.card, glassy: true)
        let head = NSTextField.rxCapsLabel(String(localized: "Network"))
        listStack.orientation = .vertical
        listStack.alignment = .width
        listStack.spacing = RX.Space.s2

        let col = NSStackView(views: [head, listStack])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = RX.Space.s3
        col.translatesAutoresizingMaskIntoConstraints = false
        listStack.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        addSubview(col)
        col.rxPinEdges(to: self, insets: NSEdgeInsets(top: RX.Space.s4, left: RX.Space.s4, bottom: RX.Space.s4, right: RX.Space.s4))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(session: MonitorSession) {
        for sub in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let ifaces = session.status.network.elements
        for iface in ifaces {
            let name = NSTextField.rxLabel(iface.device, font: .rxCode, color: .rxInk)
            let rates = NSTextField.rxLabel(
                "↓ \(RXFormat.rateString(Double(iface.rxBytesPerSec)))  ↑ \(RXFormat.rateString(Double(iface.txBytesPerSec)))",
                font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                color: .rxInkSecondary
            )
            let row = NSStackView(views: [name, makeFlexSpacer(), rates])
            row.orientation = .horizontal
            listStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }
        isHidden = ifaces.isEmpty
    }
}

private final class MonitorGraphicsCardView: RXCardView {
    private let listStack = NSStackView()

    init() {
        super.init(cornerRadius: RX.Radius.card, glassy: true)
        let head = NSTextField.rxCapsLabel(String(localized: "Graphics"))
        listStack.orientation = .vertical
        listStack.alignment = .width
        listStack.spacing = RX.Space.s3

        let col = NSStackView(views: [head, listStack])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = RX.Space.s3
        col.translatesAutoresizingMaskIntoConstraints = false
        listStack.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        addSubview(col)
        col.rxPinEdges(to: self, insets: NSEdgeInsets(top: RX.Space.s4, left: RX.Space.s4, bottom: RX.Space.s4, right: RX.Space.s4))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func update(session: MonitorSession) {
        for sub in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let gpus = session.status.graphics?.units ?? []
        isHidden = gpus.isEmpty
        for gpu in gpus {
            let name = NSTextField.rxLabel(gpu.name, font: .rxBodyStrong, color: .rxInk)
            let stats = NSTextField.rxLabel(
                "\(Int(gpu.utilization.gpu_util))% · \(Int(gpu.memory.used)) / \(Int(gpu.memory.total)) MiB · \(gpu.fan_speed)",
                font: .rxHelp,
                color: .rxInkSecondary
            )
            let row = NSStackView(views: [name, makeFlexSpacer(), stats])
            row.orientation = .horizontal
            let bar = RXUsageBarView(height: 6)
            bar.setFraction(Double(gpu.utilization.gpu_util) / 100, color: .rxAccent, thresholds: true)
            let item = NSStackView(views: [row, bar])
            item.orientation = .vertical
            item.alignment = .leading
            item.spacing = 4
            row.widthAnchor.constraint(equalTo: item.widthAnchor).isActive = true
            bar.widthAnchor.constraint(equalTo: item.widthAnchor).isActive = true
            listStack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }
    }
}
