//
//  MonitorView.swift
//  TamioMobile
//
//  Pure UIKit server Monitor dashboard with CoreGraphics charts & live stats.
//

import Combine
import MachineStatus
import MachineStatusView
import TamioDesign
import TamioModule
import UIKit

@MainActor
final class MonitorViewController: UIViewController {
    private let session: MonitorSession
    private var cancellables = Set<AnyCancellable>()

    private let scroll = UIScrollView()
    private let stack = UIStackView()

    // Facts
    private let hostVal = UILabel.rxLabel("—", font: .rxMetricMD, color: .rxInk)
    private let sysVal = UILabel.rxLabel("—", font: .rxMetricMD, color: .rxInk, lines: 2)
    private let upVal = UILabel.rxLabel("—", font: .rxMetricMD, color: .rxInk)
    private let addrVal = RXUIRedactableLabel(font: .rxCode, color: .rxInk)

    // Placeholder
    private let placeholderCard = RXUICardView()
    private let placeholderLabel = UILabel.rxLabel("", font: .rxBody, color: .rxInkSecondary, lines: 0)

    // Dashboard cards (switches 2-column on wide iPad <-> 1-column on iPhone)
    private let dashboardStack = UIStackView()
    private let leftColumn = UIStackView()
    private let rightColumn = UIStackView()
    private var isTwoColumn = false
    private let cpuTitle = UILabel.rxLabel("0%", font: .rxMetricXL, color: .rxInk)
    private let cpuChart = RXUILineChartView(height: 110)
    private let coreGrid = RXUICoreGridView()

    private let memTitle = UILabel.rxLabel("—", font: .rxMetricMD, color: .rxInk)
    private let memSplit = RXUISplitBarView(height: 10)
    private let memDetail = UILabel.rxLabel("", font: .rxHelp, color: .rxInkSecondary)

    private let loadRings = RXUILoadRingsView(height: 68)

    private let netLabel = UILabel.rxLabel("↑ 0 B/s   ↓ 0 B/s", font: .rxCode, color: .rxInk)
    private let netChart = RXUILineChartView(height: 110)

    private let disksCard = RXUICardView()
    private let disksStack = UIStackView()
    private var diskRows: [(mount: String, label: UILabel, bar: RXUIUsageBarView)] = []

    init(session: MonitorSession) {
        self.session = session
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .rxWindow
        navigationItem.largeTitleDisplayMode = .never
        title = TamioStore.shared.machineRedacted == .all ? String(localized: "Monitor") : session.machine.name

        let termBtn = UIBarButtonItem(image: UIImage(systemName: "terminal"), style: .plain, target: self, action: #selector(openTerminalTapped))
        let moreMenu = UIMenu(children: [
            UIAction(title: String(localized: "Open File Transfer"), image: UIImage(systemName: "arrow.up.arrow.down")) { [weak self] _ in
                guard let self else { return }
                FileTransferManager.shared.begin(for: self.session.machine.id)
            },
            UIAction(title: String(localized: "Close Monitor"), image: UIImage(systemName: "xmark"), attributes: .destructive) { [weak self] _ in
                guard let self else { return }
                MonitorCenter.shared.end(self.session.id)
                if self.presentingViewController != nil {
                    self.dismiss(animated: true)
                } else {
                    self.navigationController?.popViewController(animated: true)
                }
            },
        ])
        let moreBtn = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: moreMenu)
        navigationItem.rightBarButtonItems = [moreBtn, termBtn]

        scroll.alwaysBounceVertical = true
        stack.axis = .vertical
        stack.spacing = RX.Space.s4
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        view.addSubview(scroll)
        scroll.rxPinSafeEdges(to: view)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: RX.Space.s4),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: RX.Space.s4),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -RX.Space.s4),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -RX.Space.s6),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -RX.Space.s4 * 2),
        ])

        buildLayout()

        session.objectWillChange
            .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        refresh()
    }

    private func buildLayout() {
        // Facts 2x2 grid
        let row1 = UIStackView(arrangedSubviews: [factCol("Hostname", hostVal), factCol("System", sysVal)])
        row1.axis = .horizontal
        row1.distribution = .fillEqually
        row1.spacing = RX.Space.s3
        let row2 = UIStackView(arrangedSubviews: [factCol("Uptime", upVal), factCol("Address", addrVal)])
        row2.axis = .horizontal
        row2.distribution = .fillEqually
        row2.spacing = RX.Space.s3
        let factsCard = RXUICardView()
        let factsStack = UIStackView(arrangedSubviews: [row1, row2])
        factsStack.axis = .vertical
        factsStack.spacing = RX.Space.s3
        factsCard.addSubview(factsStack)
        factsStack.rxPinEdges(to: factsCard, insets: UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        stack.addArrangedSubview(factsCard)

        // Placeholder
        placeholderCard.addSubview(placeholderLabel)
        placeholderLabel.rxPinEdges(to: placeholderCard, insets: UIEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
        stack.addArrangedSubview(placeholderCard)

        // Dashboard (adaptive 2-col on wide iPad, 1-col on iPhone)
        leftColumn.axis = .vertical
        leftColumn.spacing = RX.Space.s4
        rightColumn.axis = .vertical
        rightColumn.spacing = RX.Space.s4

        dashboardStack.axis = .vertical
        dashboardStack.spacing = RX.Space.s4
        dashboardStack.alignment = .fill
        dashboardStack.distribution = .fill

        // CPU
        cpuChart.fixedMax = 100
        let cpuCard = makeCard(title: "CPU", views: [cpuTitle, cpuChart, coreGrid])
        leftColumn.addArrangedSubview(cpuCard)

        // Memory
        let memCard = makeCard(title: String(localized: "Memory"), views: [memTitle, memSplit, memDetail])
        leftColumn.addArrangedSubview(memCard)

        // Load
        let loadCard = makeCard(title: String(localized: "Load"), views: [loadRings])
        leftColumn.addArrangedSubview(loadCard)

        // Network
        netChart.formatY = { RXFormat.rateString($0) }
        let netCard = makeCard(title: String(localized: "Network"), views: [netLabel, netChart])
        rightColumn.addArrangedSubview(netCard)

        // Disks
        disksStack.axis = .vertical
        disksStack.spacing = 8
        disksStack.addArrangedSubview(UILabel.rxCapsLabel(String(localized: "Disks")))
        disksCard.addSubview(disksStack)
        disksStack.rxPinEdges(to: disksCard, insets: UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        rightColumn.addArrangedSubview(disksCard)

        dashboardStack.addArrangedSubview(leftColumn)
        dashboardStack.addArrangedSubview(rightColumn)
        stack.addArrangedSubview(dashboardStack)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let shouldBeTwo = scroll.bounds.width >= 680
        if shouldBeTwo != isTwoColumn {
            isTwoColumn = shouldBeTwo
            dashboardStack.axis = shouldBeTwo ? .horizontal : .vertical
            dashboardStack.distribution = shouldBeTwo ? .fillEqually : .fill
            dashboardStack.alignment = shouldBeTwo ? .top : .fill
        }
    }

    private func factCol(_ title: String, _ value: UIView) -> UIStackView {
        let s = UIStackView(arrangedSubviews: [UILabel.rxCapsLabel(title), value])
        s.axis = .vertical
        s.spacing = 3
        return s
    }

    private func makeCard(title: String, views: [UIView]) -> RXUICardView {
        let card = RXUICardView()
        let col = UIStackView(arrangedSubviews: [UILabel.rxCapsLabel(title)] + views)
        col.axis = .vertical
        col.spacing = 10
        card.addSubview(col)
        col.rxPinEdges(to: card, insets: UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
        return card
    }

    private func refresh() {
        let st = session.status
        hostVal.text = st.system.hostname.isEmpty ? "—" : st.system.hostname
        sysVal.text = st.system.releaseName.isEmpty ? "—" : st.system.releaseName
        upVal.text = RXFormat.duration(st.system.uptimeSec)
        addrVal.rawText = session.machine.remoteAddress
        addrVal.isRedacted = TamioStore.shared.machineRedacted != .none

        let ready = session.phase == .connected && st.hasData
        placeholderCard.isHidden = ready
        dashboardStack.isHidden = !ready
        guard ready else {
            switch session.phase {
            case .connecting, .connected: placeholderLabel.text = String(localized: "Connecting to \(session.machine.name)…")
            case let .failed(msg): placeholderLabel.text = String(localized: "Offline · \(msg)")
            case .closed: placeholderLabel.text = String(localized: "Monitor closed.")
            }
            return
        }

        // CPU
        cpuTitle.text = "\(Int(st.processor.summary.sumUsed.rounded()))%"
        cpuChart.series = [
            .init(values: session.history.cpu.map { Double($0) }, stroke: .rxAccent, fill: .rxAccentFill),
        ]
        coreGrid.loads = st.processor.cores.map { Double($0.sumUsed) }

        // Memory
        let used = ShortBytes.string(st.memoryUsedKB * 1000)
        let total = ShortBytes.string(st.memory.memTotal * 1000)
        memTitle.text = "\(used) / \(total) (\(Int(st.memoryUsedPercent.rounded()))%)"
        let usedFrac = st.memoryUsedPercent / 100
        let cacheFrac = st.memory.memTotal > 0 ? st.memoryCacheKB / st.memory.memTotal : 0
        memSplit.segments = [.init(usedFrac, .rxAccent), .init(cacheFrac, .rxSeries2)]
        memDetail.text = String(localized: "Cache \(ShortBytes.string(st.memoryCacheKB * 1000))")

        // Load
        loadRings.cores = max(1, st.cores)
        loadRings.values = (Double(st.system.load1), Double(st.system.load5), Double(st.system.load15))

        // Network
        let tx = session.history.transmit.last ?? 0
        let rx = session.history.receive.last ?? 0
        netLabel.text = "↑ \(RXFormat.rateString(tx))   ↓ \(RXFormat.rateString(rx))"
        netChart.series = [
            .init(values: session.history.receive.map { Double($0) }, stroke: .rxAccent, fill: .rxAccentFill),
            .init(values: session.history.transmit.map { Double($0) }, stroke: .rxSeries2, fill: .rxSeries2Fill),
        ]

        // Disks (update in-place when mounts are unchanged to avoid subview churn)
        let disks = st.fileSystem.elements.filter { !$0.size.isEmpty }
        disksCard.isHidden = disks.isEmpty
        let mounts = disks.map(\.mountPoint)
        if mounts != diskRows.map(\.mount) {
            for v in disksStack.arrangedSubviews.dropFirst() {
                disksStack.removeArrangedSubview(v)
                v.removeFromSuperview()
            }
            diskRows.removeAll(keepingCapacity: true)
            for fs in disks {
                let lbl = UILabel.rxLabel("\(fs.mountPoint)  (\(fs.used) / \(fs.size) · \(fs.percent)%)", font: .rxHelp, color: .rxInk)
                let bar = RXUIUsageBarView(height: 6)
                bar.setFraction(Double(fs.percent) / 100)
                disksStack.addArrangedSubview(lbl)
                disksStack.addArrangedSubview(bar)
                diskRows.append((fs.mountPoint, lbl, bar))
            }
        } else {
            for (idx, fs) in disks.enumerated() {
                diskRows[idx].label.text = "\(fs.mountPoint)  (\(fs.used) / \(fs.size) · \(fs.percent)%)"
                diskRows[idx].bar.setFraction(Double(fs.percent) / 100)
            }
        }
    }

    @objc private func openTerminalTapped() {
        TerminalManager.shared.begin(for: session.machine.id)
    }
}
