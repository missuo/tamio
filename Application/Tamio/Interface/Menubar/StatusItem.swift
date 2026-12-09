//
//  StatusItem.swift
//  Tamio (macOS)
//
//  Pure AppKit menu bar status item and live popover controller (zero SwiftUI).
//

import AppKit
import Combine
import MachineStatus
import MachineStatusView
import TamioDesign
import TamioModule

@MainActor
class MenubarStatusItem: NSObject, Identifiable {
    nonisolated let id: UUID = .init()
    nonisolated var key: String { id.uuidString }

    let machine: RDMachine
    let identity: RDIdentity?
    let session: MonitorSession
    let item: MacStatusItem

    var cancellables = Set<AnyCancellable>()

    static let frames = (0 ... 4).map { "cat_frame_\($0)" }
    static let crashFrame = "cat_frame_crash"

    init(machine: RDMachine, identity: RDIdentity?, session: MonitorSession? = nil) {
        self.machine = machine
        self.identity = identity
        self.session = session ?? MonitorSession(machine: machine, identity: identity, detailed: false)
        var toggle: (() -> Void)?
        item = MacStatusItem(
            toolTip: machine.name,
            frames: Self.frames.compactMap { NSImage(named: $0) },
            idleFrame: NSImage(named: Self.crashFrame)
        ) { toggle?() }
        super.init()
        toggle = { [weak self] in self?.togglePopover() }
        item.onOpenApp = { Mac.openApp?() }
        item.onNewLocalTerminal = {
            Mac.openApp?()
            AppRouter.shared.openLocalTerminal()
        }
        observeSession()
    }

    enum CatSpeed: TimeInterval {
        case light = 0.05
        case fast = 0.1
        case run = 0.25
        case walk = 0.5
        case hang = 1
        case broken = -1
    }

    func togglePopover() {
        if item.popover == nil {
            let vc = MenubarPopoverViewController(
                session: session,
                onRemove: { [weak self] in self?.closeThisItem() },
                onDismiss: { [weak self] in self?.item.close() }
            )
            item.setContentController(vc, width: MenubarPopoverViewController.width, height: 480)
        }
        item.toggle()
    }

    func closeThisItem() {
        item.remove()
        session.shutdown()
        cancellables.removeAll()
        MenubarTool.shared.remove(menubarItem: id)
    }
}

@MainActor
final class MenubarPopoverViewController: NSViewController {
    static let width: CGFloat = 380

    private let session: MonitorSession
    private let onRemove: () -> Void
    private let onDismiss: () -> Void

    private let nameLabel = NSTextField.rxLabel("", font: .rxBodyStrong, color: .rxInk)
    private let addrLabel = NSTextField.rxLabel("", font: .rxCode, color: .rxInkSecondary)
    private let cpuRing = RXRingGaugeView(size: 40)
    private let memRing = RXRingGaugeView(size: 40)
    private let diskRing = RXRingGaugeView(size: 40)
    private let loadLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary, wraps: true)
    private let netLabel = NSTextField.rxLabel("", font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), color: .rxInk, wraps: true)
    private let rxSpark = RXSparklineView()
    private let txSpark = RXSparklineView()
    private let statusLabel = NSTextField.rxLabel(String(localized: "Connecting…"), font: .rxBody, color: .rxInkSecondary, alignment: .center)
    private let metricsCard = RXCardView(cornerRadius: RX.Radius.lg, glassy: true)

    private var cancellable: AnyCancellable?

    init(session: MonitorSession, onRemove: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.session = session
        self.onRemove = onRemove
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        self.view = root

        // Header
        nameLabel.stringValue = session.machine.name
        addrLabel.stringValue = "\(session.machine.remoteAddress):\(session.machine.remotePort)"
        let titleCol = NSStackView(views: [nameLabel, addrLabel])
        titleCol.orientation = .vertical
        titleCol.alignment = .leading
        titleCol.spacing = 1
        let removeBtn = RXButton(title: String(localized: "Remove"), systemImage: "xmark", kind: .plain, size: .small, iconOnly: true) { [weak self] in
            self?.onRemove()
        }
        removeBtn.toolTip = String(localized: "Remove from Menu Bar")
        let header = NSStackView(views: [titleCol, NSView(), removeBtn])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.translatesAutoresizingMaskIntoConstraints = false

        // Metrics card
        let ringsRow = NSStackView(views: [
            labeledRing("CPU", cpuRing),
            labeledRing("MEM", memRing),
            labeledRing("DISK", diskRing),
        ])
        ringsRow.orientation = .horizontal
        ringsRow.distribution = .fillEqually
        ringsRow.spacing = RX.Space.s3

        rxSpark.strokeColor = .rxSuccess
        txSpark.strokeColor = .rxAccent
        rxSpark.translatesAutoresizingMaskIntoConstraints = false
        txSpark.translatesAutoresizingMaskIntoConstraints = false
        rxSpark.heightAnchor.constraint(equalToConstant: 44).isActive = true
        txSpark.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let sparksRow = NSStackView(views: [rxSpark, txSpark])
        sparksRow.orientation = .horizontal
        sparksRow.distribution = .fillEqually
        sparksRow.spacing = RX.Space.s3

        let bodyStack = NSStackView(views: [ringsRow, loadLabel, netLabel, sparksRow])
        bodyStack.orientation = .vertical
        bodyStack.alignment = .width
        bodyStack.spacing = RX.Space.s3
        bodyStack.translatesAutoresizingMaskIntoConstraints = false
        metricsCard.translatesAutoresizingMaskIntoConstraints = false
        metricsCard.addSubview(bodyStack)
        bodyStack.rxPinEdges(to: metricsCard, insets: NSEdgeInsets(top: RX.Space.s4, left: RX.Space.s4, bottom: RX.Space.s4, right: RX.Space.s4))

        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        // Footer actions
        let termBtn = RXButton(title: String(localized: "Terminal"), systemImage: "terminal", kind: .bordered, size: .small) { [weak self] in
            guard let self else { return }
            self.onDismiss()
            MainWindow.show()
            ServerTool.terminal.show(self.session.machine.id)
        }
        let monBtn = RXButton(title: String(localized: "Monitor"), systemImage: "waveform.path.ecg", kind: .bordered, size: .small) { [weak self] in
            guard let self else { return }
            self.onDismiss()
            MainWindow.show()
            ServerTool.monitor.show(self.session.machine.id)
        }
        let openBtn = RXButton(title: String(localized: "Open Tamio"), kind: .primary, size: .small) { [weak self] in
            self?.onDismiss()
            MainWindow.show()
        }
        let footer = NSStackView(views: [termBtn, monBtn, NSView(), openBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = RX.Space.s2
        footer.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXHairlineView()
        let botLine = RXHairlineView()
        root.addSubview(header)
        root.addSubview(topLine)
        root.addSubview(metricsCard)
        root.addSubview(statusLabel)
        root.addSubview(botLine)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: RX.Space.s3),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s4),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s4),

            topLine.topAnchor.constraint(equalTo: header.bottomAnchor, constant: RX.Space.s3),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            metricsCard.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: RX.Space.s4),
            metricsCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s4),
            metricsCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s4),

            statusLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            statusLabel.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -32),

            botLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            botLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            botLine.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -RX.Space.s3),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s4),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s4),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s3),
        ])

        cancellable = session.objectWillChange
            .throttle(for: .milliseconds(300), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.refresh() }
        refresh()
    }

    private func labeledRing(_ title: String, _ ring: RXRingGaugeView) -> NSView {
        let lbl = NSTextField.rxLabel(title, font: .systemFont(ofSize: 11, weight: .medium), color: .rxInkSecondary, alignment: .center)
        let col = NSStackView(views: [ring, lbl])
        col.orientation = .vertical
        col.alignment = .centerX
        col.spacing = 4
        return col
    }

    private func refresh() {
        let ready = (session.phase == .connected && session.status.hasData)
        metricsCard.isHidden = !ready
        statusLabel.isHidden = ready
        guard ready else {
            if case let .failed(msg) = session.phase {
                statusLabel.stringValue = String(localized: "Offline · \(msg)")
            } else {
                statusLabel.stringValue = String(localized: "Connecting…")
            }
            return
        }
        let st = session.status
        let root = st.fileSystem.elements.first { $0.mountPoint == "/" } ?? st.fileSystem.elements.max { $0.percent < $1.percent }
        cpuRing.fraction = Double(st.processor.summary.sumUsed) / 100
        memRing.fraction = st.memoryUsedPercent / 100
        memRing.cacheFraction = st.memory.memTotal > 0 ? st.memoryCacheKB / st.memory.memTotal : 0
        diskRing.fraction = Double(root?.percent ?? 0) / 100
        diskRing.isEmpty = (root == nil)

        loadLabel.stringValue = String(format: "Load %.2f · %.2f · %.2f   ·   %d cores   ·   up %@", st.system.load1, st.system.load5, st.system.load15, st.cores, RXFormat.duration(st.system.uptimeSec))
        netLabel.stringValue = "↓ \(RXFormat.rateString(Double(st.totalReceivePerSecond)))   ↑ \(RXFormat.rateString(Double(st.totalTransmitPerSecond)))"
        rxSpark.values = session.history.receive
        txSpark.values = session.history.transmit
    }
}
