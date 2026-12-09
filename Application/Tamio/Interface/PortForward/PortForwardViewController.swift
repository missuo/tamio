//
//  PortForwardViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit Port Forward page (NSTableView with live running toggles & ⌘⌫
//  delete) and native PortForwardEditorViewController sheet.
//

import AppKit
import Combine
import TamioDesign
import TamioModule

enum PortForwardActions {
    static func duplicate(_ id: RDPortForward.ID) {
        var copy = TamioStore.shared.portForwardGroup[id]
        copy.id = UUID()
        TamioStore.shared.portForwardGroup.insert(copy)
    }

    @MainActor
    static func delete(_ id: RDPortForward.ID) {
        let forward = TamioStore.shared.portForwardGroup[id]
        Dialogs.requiresConfirmation(
            message: String(localized: "Delete the forward on port \(forward.bindPort)?"),
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            guard confirmed else { return }
            PortForwardBackend.shared.endSession(withPortForwardID: id)
            TamioStore.shared.portForwardGroup.delete(id)
        }
    }
}

@MainActor
final class PortForwardViewController: NSViewController, TamioPageController, NSTableViewDataSource, NSTableViewDelegate {
    private let titleLabel = NSTextField.rxLabel(String(localized: "Port Forward"), font: .rxPageTitle, color: .rxInk)
    private let tableCard = RXCardView()
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private var emptyCard: RXCardView?

    private var searchText = ""
    private var forwards: [RDPortForward] = []
    private var cancellables = Set<AnyCancellable>()
    nonisolated(unsafe) private var keyMonitor: Any?

    private enum ColID {
        static let orientation = NSUserInterfaceItemIdentifier("orientation")
        static let bind = NSUserInterfaceItemIdentifier("bind")
        static let server = NSUserInterfaceItemIdentifier("server")
        static let target = NSUserInterfaceItemIdentifier("target")
        static let status = NSUserInterfaceItemIdentifier("status")
        static let toggle = NSUserInterfaceItemIdentifier("toggle")
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    // MARK: - TamioPageController

    var toolbarTrailingItems: [NSToolbarItem] {
        [
            MainWindowController.makePlainToolbarItem(
                id: "pf.stopAll",
                systemImage: "stop.circle",
                label: String(localized: "Stop All"),
                enabled: !PortForwardBackend.shared.container.isEmpty
            ) { [weak self] in
                self?.stopAllClicked()
            },
        ]
    }

    var toolbarPrimaryAction: TamioPrimaryAction? {
        TamioPrimaryAction(String(localized: "New Port Forward"), systemImage: "plus") { [weak self] in
            self?.presentEditor(nil)
        }
    }

    var toolbarSearchConfig: TamioSearchConfig? {
        TamioSearchConfig(placeholder: String(localized: "Search forwards"), initialText: searchText) { [weak self] text in
            self?.searchText = text
            self?.reloadData()
        }
    }

    func pageDidBecomeActive() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  event.modifierFlags.contains(.command),
                  event.keyCode == 51,
                  self.tableView.selectedRow >= 0,
                  self.forwards.indices.contains(self.tableView.selectedRow),
                  !(self.view.window?.firstResponder is NSTextView)
            else { return event }
            PortForwardActions.delete(self.forwards[self.tableView.selectedRow].id)
            return nil
        }
    }

    func pageDidBecomeInactive() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    override func loadView() {
        let root = RXFlippedView()
        self.view = root

        tableView.backgroundColor = .clear
        tableView.rowHeight = RX.tableRowHeight
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.dataSource = self
        tableView.delegate = self

        let cols: [(NSUserInterfaceItemIdentifier, String, CGFloat)] = [
            (ColID.orientation, String(localized: "Direction"), 120),
            (ColID.bind, String(localized: "Bind"), 90),
            (ColID.server, String(localized: "Through"), 180),
            (ColID.target, String(localized: "Target"), 200),
            (ColID.status, String(localized: "Status"), 100),
            (ColID.toggle, "", 60),
        ]
        for (id, title, w) in cols {
            let col = NSTableColumn(identifier: id)
            col.title = title
            col.width = w
            col.resizingMask = (id == ColID.target) ? .autoresizingMask : []
            tableView.addTableColumn(col)
        }
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        tableCard.translatesAutoresizingMaskIntoConstraints = false
        tableCard.addSubview(scrollView)
        scrollView.rxPinEdges(to: tableCard, insets: NSEdgeInsets(top: RX.Space.s2, left: RX.Space.s2, bottom: RX.Space.s2, right: RX.Space.s2))

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(titleLabel)
        root.addSubview(tableCard)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: MainWindow.toolbarHeight + RX.Space.s3),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s6),

            tableCard.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: RX.Space.s5),
            tableCard.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s6),
            tableCard.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s6),
            tableCard.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s6),
        ])

        Publishers.Merge(
            TamioStore.shared.objectWillChange.map { _ in () },
            PortForwardBackend.shared.objectWillChange.map { _ in () }
        )
        .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
        .sink { [weak self] _ in
            guard let self else { return }
            self.reloadData()
            if AppRouter.shared.route == .portForward {
                MainWindowController.shared.rebuildToolbar(for: self)
            }
        }
        .store(in: &cancellables)

        reloadData()
    }

    @objc private func stopAllClicked() {
        let backend = PortForwardBackend.shared
        for ctx in backend.container {
            backend.endSession(withPortForwardID: ctx.info.id)
        }
    }

    private func presentEditor(_ id: RDPortForward.ID?) {
        SheetPresenter.presentController(size: CGSize(width: 520, height: 420)) { dismiss in
            PortForwardEditorViewController(forwardID: id, onClose: dismiss)
        }
    }

    private func reloadData() {
        let all = TamioStore.shared.portForwardGroup.forwards
        let key = searchText.lowercased()
        forwards = key.isEmpty ? all : all.filter {
            $0.targetHost.lowercased().contains(key)
                || String($0.targetPort).contains(key)
                || String($0.bindPort).contains(key)
                || ($0.getMachineName() ?? "").lowercased().contains(key)
        }

        emptyCard?.removeFromSuperview()
        emptyCard = nil

        if all.isEmpty {
            tableCard.isHidden = true
            showEmpty(icon: "arrow.right", title: String(localized: "No port forwards"), actionTitle: String(localized: "New Port Forward")) { [weak self] in
                self?.presentEditor(nil)
            }
        } else if forwards.isEmpty {
            tableCard.isHidden = true
            showEmpty(icon: "magnifyingglass", title: String(localized: "No matches"), actionTitle: nil, action: nil)
        } else {
            tableCard.isHidden = false
            tableView.reloadData()
        }
    }

    private func showEmpty(icon: String, title: String, actionTitle: String?, action: (() -> Void)?) {
        let card = RXCardView()
        let empty = RXEmptyStateView(icon: icon, title: title, message: "", primaryTitle: actionTitle, primaryAction: action)
        empty.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(empty)
        empty.rxPinEdges(to: card)
        view.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: RX.Space.s5),
            card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: RX.Space.s6),
            card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -RX.Space.s6),
            card.heightAnchor.constraint(equalToConstant: 200),
        ])
        emptyCard = card
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in _: NSTableView) -> Int { forwards.count }

    func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
        RXTableRowView(insetX: 4, insetY: 1, cornerRadius: RX.Radius.md)
    }

    func tableView(_: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn, forwards.indices.contains(row) else { return nil }
        let fwd = forwards[row]
        let running = PortForwardBackend.shared.sessionExists(withPortForwardID: fwd.id)

        switch col.identifier {
        case ColID.orientation:
            let tag = RXTagView(
                fwd.forwardOrientation == .listenLocal ? String(localized: "Local") : String(localized: "Remote"),
                style: fwd.forwardOrientation == .listenLocal ? .accent : .neutral
            )
            let wrap = NSView()
            tag.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(tag)
            NSLayoutConstraint.activate([
                tag.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 4),
                tag.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            ])
            return wrap

        case ColID.bind:
            return centeredCellLabel(":\(fwd.bindPort)", font: .rxCode, color: .rxInk)

        case ColID.server:
            return centeredCellLabel(fwd.getMachineName() ?? "—", font: .rxBody, color: .rxInk)

        case ColID.target:
            return centeredCellLabel("\(fwd.targetHost):\(fwd.targetPort)", font: .rxCode, color: .rxInk)

        case ColID.status:
            let dot = RXStatusDotView(running ? .success : .off, size: .small)
            let lbl = NSTextField.rxLabel(running ? String(localized: "Active") : String(localized: "Off"), font: .rxHelp, color: running ? .rxSuccess : .rxInkSecondary)
            let s = NSStackView(views: [dot, lbl])
            s.orientation = .horizontal
            s.alignment = .centerY
            s.spacing = 6
            return s

        case ColID.toggle:
            let sw = NSSwitch()
            sw.controlSize = .small
            sw.state = running ? .on : .off
            let box = SwitchActionBox { on in
                if on { PortForwardBackend.shared.createSession(withPortForwardID: fwd.id) }
                else { PortForwardBackend.shared.endSession(withPortForwardID: fwd.id) }
            }
            sw.target = box
            sw.action = #selector(SwitchActionBox.toggled(_:))
            objc_setAssociatedObject(sw, &SwitchActionBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            let wrap = NSView()
            sw.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(sw)
            NSLayoutConstraint.activate([
                sw.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -8),
                sw.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            ])
            return wrap

        default:
            return nil
        }
    }

    private func centeredCellLabel(_ text: String, font: NSFont, color: NSColor) -> NSView {
        let lbl = NSTextField.rxLabel(text, font: font, color: color)
        lbl.lineBreakMode = .byTruncatingTail
        lbl.translatesAutoresizingMaskIntoConstraints = false
        let wrap = NSView()
        wrap.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 2),
            lbl.trailingAnchor.constraint(lessThanOrEqualTo: wrap.trailingAnchor, constant: -4),
            lbl.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
        ])
        return wrap
    }
}

extension PortForwardViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard forwards.indices.contains(row) else { return }
        let fwd = forwards[row]
        let running = PortForwardBackend.shared.sessionExists(withPortForwardID: fwd.id)
        let edit = RXMenuItem(title: String(localized: "Edit…")) { [weak self] in self?.presentEditor(fwd.id) }
        edit.isEnabled = !running
        menu.addItem(edit)
        menu.addItem(RXMenuItem(title: String(localized: "Duplicate")) { PortForwardActions.duplicate(fwd.id) })
        let copy = RXMenuItem(title: String(localized: "Copy SSH Command")) { Dialogs.sendPasteboard(str: fwd.getCommand() ?? "") }
        copy.isEnabled = (fwd.getCommand() != nil)
        menu.addItem(copy)
        menu.addItem(.separator())
        menu.addItem(RXMenuItem(title: String(localized: "Delete…"), destructive: true) { PortForwardActions.delete(fwd.id) })
    }
}

private final class SwitchActionBox: NSObject {
    nonisolated(unsafe) static var key: UInt8 = 0
    private let handler: (Bool) -> Void
    init(_ handler: @escaping (Bool) -> Void) { self.handler = handler }
    @objc func toggled(_ sender: NSSwitch) { handler(sender.state == .on) }
}

// MARK: - Port Forward Editor Sheet (Pure AppKit)

@MainActor
final class PortForwardEditorViewController: NSViewController {
    private let forwardID: RDPortForward.ID?
    private let onClose: () -> Void

    private var orientation: RDPortForward.ForwardOrientation = .listenLocal
    private var selectedMachine: RDMachine.ID?

    private let leadLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary)
    private let orientationStrip = RXTabStrip<RDPortForward.ForwardOrientation>()
    private let bindPortField = RXStyledTextField(placeholder: "5433", monospaced: true)
    private let serverPopUp = NSPopUpButton()
    private let targetHostField = RXStyledTextField(placeholder: "127.0.0.1", text: "127.0.0.1", monospaced: true)
    private let targetPortField = RXStyledTextField(placeholder: "5432", monospaced: true)
    private let cmdPreview = RXValueFieldView("", placeholder: "", monospaced: true)
    private let saveBtn = RXButton(title: String(localized: "Save"), kind: .bordered)
    private let saveStartBtn = RXButton(title: String(localized: "Save and Start"), kind: .primary)

    init(forwardID: RDPortForward.ID?, onClose: @escaping () -> Void) {
        self.forwardID = forwardID
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private var draft: RDPortForward {
        var result = forwardID.map { TamioStore.shared.portForwardGroup[$0] } ?? RDPortForward()
        result.forwardOrientation = orientation
        result.bindPort = Int(bindPortField.text) ?? 0
        result.usingMachine = selectedMachine
        result.targetHost = targetHostField.text.trimmingCharacters(in: .whitespaces)
        result.targetPort = Int(targetPortField.text) ?? 0
        return result
    }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.rxSurface.cgColor
        self.view = root

        if let forwardID {
            let read = TamioStore.shared.portForwardGroup[forwardID]
            orientation = read.forwardOrientation
            bindPortField.text = read.bindPort > 0 ? String(read.bindPort) : ""
            selectedMachine = read.usingMachine
            targetHostField.text = read.targetHost
            targetPortField.text = read.targetPort > 0 ? String(read.targetPort) : ""
        }

        let title = NSTextField.rxLabel(forwardID == nil ? String(localized: "New Port Forward") : String(localized: "Edit Port Forward"), font: .rxSheetTitle, color: .rxInk)
        let headerStack = NSStackView(views: [title, leadLabel])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 2
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        orientationStrip.setOptions([
            .init(.listenLocal, String(localized: "Listen local")),
            .init(.listenRemote, String(localized: "Listen remote")),
        ], selection: orientation, animated: false)
        orientationStrip.onSelect = { [weak self] val in
            self?.orientation = val
            self?.refreshPreview()
        }

        let machines = TamioStore.shared.machineGroup.machines
        serverPopUp.addItem(withTitle: String(localized: "Choose a server"))
        for m in machines {
            serverPopUp.addItem(withTitle: m.name)
            serverPopUp.lastItem?.representedObject = m.id
        }
        if let sel = selectedMachine, let idx = machines.firstIndex(where: { $0.id == sel }) {
            serverPopUp.selectItem(at: idx + 1)
        }
        serverPopUp.target = self
        serverPopUp.action = #selector(serverChanged)

        bindPortField.onChange = { [weak self] _ in self?.refreshPreview() }
        targetHostField.onChange = { [weak self] _ in self?.refreshPreview() }
        targetPortField.onChange = { [weak self] _ in self?.refreshPreview() }

        let row1 = NSStackView(views: [
            RXFormFieldView(label: String(localized: "Bind port"), control: bindPortField),
            RXFormFieldView(label: String(localized: "Forward through"), control: serverPopUp),
        ])
        row1.orientation = .horizontal
        row1.spacing = RX.Space.s4

        let row2 = NSStackView(views: [
            RXFormFieldView(label: String(localized: "Target host"), control: targetHostField),
            RXFormFieldView(label: String(localized: "Target port"), control: targetPortField),
        ])
        row2.orientation = .horizontal
        row2.spacing = RX.Space.s4

        let body = NSStackView(views: [
            RXFormFieldView(label: String(localized: "Orientation"), control: orientationStrip),
            row1,
            row2,
            RXFormFieldView(label: String(localized: "Equivalent command"), control: cmdPreview),
        ])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 14
        body.translatesAutoresizingMaskIntoConstraints = false
        for v in body.arrangedSubviews { v.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true }

        let cancelBtn = RXButton(title: String(localized: "Cancel"), kind: .bordered, action: onClose)
        saveBtn.onAction = { [weak self] in
            guard let self, self.draft.isValid() else { return }
            TamioStore.shared.portForwardGroup.insert(self.draft)
            self.onClose()
        }
        saveStartBtn.onAction = { [weak self] in
            guard let self, self.draft.isValid() else { return }
            let saved = self.draft
            TamioStore.shared.portForwardGroup.insert(saved)
            PortForwardBackend.shared.createSession(withPortForwardID: saved.id)
            self.onClose()
        }
        let footer = NSStackView(views: [NSView(), cancelBtn, saveBtn, saveStartBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = RX.Space.s2
        footer.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXHairlineView()
        let botLine = RXHairlineView()
        root.addSubview(headerStack)
        root.addSubview(topLine)
        root.addSubview(body)
        root.addSubview(botLine)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: root.topAnchor, constant: RX.Space.s4),
            headerStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            headerStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),

            topLine.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: RX.Space.s3),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            body.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: RX.Space.s4),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),

            botLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            botLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            botLine.bottomAnchor.constraint(equalTo: footer.topAnchor),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s3),
            footer.heightAnchor.constraint(equalToConstant: 44),
        ])

        refreshPreview()
    }

    @objc private func serverChanged() {
        selectedMachine = serverPopUp.selectedItem?.representedObject as? RDMachine.ID
        refreshPreview()
    }

    private func refreshPreview() {
        leadLabel.stringValue = orientation == .listenLocal
            ? String(localized: "This Mac :port → server → target")
            : String(localized: "Server :port → this Mac → target")
        let d = draft
        let valid = d.isValid()
        saveBtn.isEnabled = valid
        saveStartBtn.isEnabled = valid
        cmdPreview.setText(valid ? (d.getCommand() ?? "") : "")
    }
}
