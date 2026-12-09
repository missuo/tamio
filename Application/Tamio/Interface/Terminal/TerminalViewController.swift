//
//  TerminalViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit terminal page: mounts Ghostty's AppTerminalView directly (zero
//  NSViewRepresentable), paired with a native AppKit snippets sidebar panel
//  (NSTableView) and live monitor status bar.
//

import AppKit
import Combine
import MachineStatusView
import TamioDesign
import TamioModule
import TamioTerminal

@MainActor
final class TerminalViewController: NSViewController, TamioPageController {
    static let snippetsShownKey = "sb.moe.tamio.terminal.snippetsShown"

    private let context: TerminalManager.Context
    private let interfaceToken = UUID()

    private let mainStack = NSStackView()
    private let terminalColumn = NSView()
    private let surfaceCard = NSView()
    private let disconnectedBanner = NSView()
    private let disconnectedLabel = NSTextField.rxLabel("", font: .rxBody, color: .rxInk)
    private let surfaceHost = NSView()
    private let statusBar = TerminalStatusBarView()

    private var snippetsPanel: TerminalSnippetPanelViewController?
    private var snippetsWidthConstraint: NSLayoutConstraint?

    private var isActivePage = false
    private var cancellables = Set<AnyCancellable>()
    nonisolated(unsafe) private var keyMonitor: Any?

    private var snippetsShown: Bool {
        get { UserDefaults.standard.bool(forKey: Self.snippetsShownKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.snippetsShownKey)
            updateSnippetsPanelVisibility()
        }
    }

    init(context: TerminalManager.Context) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    // MARK: - TamioPageController

    var toolbarCenterView: NSView? {
        guard context.remoteType == .machine, context.machine.isNotPlaceholder() else { return nil }
        return ServerToolSwitcherView(machine: context.machine.id, current: .terminal)
    }

    var toolbarTrailingItems: [NSToolbarItem] {
        [
            MainWindowController.makePlainToolbarItem(
                id: "term.smaller",
                systemImage: "textformat.size.smaller",
                label: String(localized: "Smaller Text"),
                tooltip: String(localized: "Smaller Text (⌘-)"),
                enabled: TamioStore.shared.terminalFontSize > 4
            ) { [weak self] in
                self?.decreaseFontSize()
            },
            MainWindowController.makePlainToolbarItem(
                id: "term.larger",
                systemImage: "textformat.size.larger",
                label: String(localized: "Larger Text"),
                tooltip: String(localized: "Larger Text (⌘+)"),
                enabled: TamioStore.shared.terminalFontSize < 30
            ) { [weak self] in
                self?.increaseFontSize()
            },
            MainWindowController.makePlainToolbarItem(
                id: "term.snippets",
                systemImage: "sidebar.trailing",
                label: String(localized: "Snippets"),
                tooltip: String(localized: "Show or hide the snippets panel (⌥⌘S)")
            ) { [weak self] in
                self?.toggleSnippets()
            },
        ]
    }

    var toolbarPrimaryAction: TamioPrimaryAction? {
        guard context.closed else { return nil }
        let title = context.remoteType == .local ? String(localized: "New Shell") : String(localized: "Reconnect")
        return TamioPrimaryAction(title, systemImage: "arrow.clockwise") { [weak self] in
            self?.context.reconnect()
        }
    }

    func pageDidBecomeActive() {
        isActivePage = true
        context.interfaceToken = interfaceToken
        context.termInterface.setActive(true)
        installKeyMonitor()
    }

    func pageDidBecomeInactive() {
        isActivePage = false
        context.termInterface.setActive(false)
        removeKeyMonitor()
    }

    // MARK: - View Hierarchy

    override func loadView() {
        let root = NSView()
        self.view = root

        // Surface container with continuous rounded corners, transparent so Ghostty's glass shows through
        surfaceCard.wantsLayer = true
        surfaceCard.layer?.cornerRadius = RX.Radius.lg
        surfaceCard.layer?.cornerCurve = .continuous
        surfaceCard.layer?.masksToBounds = true
        surfaceCard.translatesAutoresizingMaskIntoConstraints = false

        // Disconnected banner
        disconnectedBanner.wantsLayer = true
        disconnectedBanner.translatesAutoresizingMaskIntoConstraints = false
        disconnectedBanner.isHidden = !context.closed
        disconnectedLabel.stringValue = context.remoteType == .local
            ? String(localized: "Shell exited")
            : String(localized: "Connection closed")
        disconnectedLabel.translatesAutoresizingMaskIntoConstraints = false
        disconnectedBanner.addSubview(disconnectedLabel)
        NSLayoutConstraint.activate([
            disconnectedBanner.heightAnchor.constraint(equalToConstant: 36),
            disconnectedLabel.leadingAnchor.constraint(equalTo: disconnectedBanner.leadingAnchor, constant: RX.Space.s3),
            disconnectedLabel.centerYAnchor.constraint(equalTo: disconnectedBanner.centerYAnchor),
        ])

        // Mount Ghostty native AppTerminalView + clipboard notice directly!
        surfaceHost.translatesAutoresizingMaskIntoConstraints = false
        let nativeTerminal = context.termInterface.makeNativeContainerView()
        nativeTerminal.translatesAutoresizingMaskIntoConstraints = false
        surfaceHost.addSubview(nativeTerminal)
        nativeTerminal.rxPinEdges(to: surfaceHost)
        context.termInterface.setTerminalFontSize(with: TamioStore.shared.terminalFontSize, preferConfigured: true)

        let surfaceStack = NSStackView(views: [disconnectedBanner, surfaceHost])
        surfaceStack.orientation = .vertical
        surfaceStack.alignment = .leading
        surfaceStack.spacing = 0
        surfaceStack.translatesAutoresizingMaskIntoConstraints = false
        disconnectedBanner.widthAnchor.constraint(equalTo: surfaceStack.widthAnchor).isActive = true
        surfaceHost.widthAnchor.constraint(equalTo: surfaceStack.widthAnchor).isActive = true
        surfaceCard.addSubview(surfaceStack)
        surfaceStack.rxPinEdges(to: surfaceCard)

        statusBar.configure(machineID: context.remoteType == .machine ? context.machine.id : nil)
        statusBar.translatesAutoresizingMaskIntoConstraints = false

        terminalColumn.translatesAutoresizingMaskIntoConstraints = false
        terminalColumn.addSubview(surfaceCard)
        terminalColumn.addSubview(statusBar)
        NSLayoutConstraint.activate([
            surfaceCard.topAnchor.constraint(equalTo: terminalColumn.topAnchor),
            surfaceCard.leadingAnchor.constraint(equalTo: terminalColumn.leadingAnchor),
            surfaceCard.trailingAnchor.constraint(equalTo: terminalColumn.trailingAnchor),
            surfaceCard.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: terminalColumn.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: terminalColumn.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: terminalColumn.bottomAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: RX.Space.s6),
        ])

        mainStack.orientation = .horizontal
        mainStack.alignment = .top
        mainStack.spacing = RX.Space.s3
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        mainStack.addArrangedSubview(terminalColumn)
        terminalColumn.heightAnchor.constraint(equalTo: mainStack.heightAnchor).isActive = true

        root.addSubview(mainStack)
        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: MainWindow.toolbarHeight + RX.Space.s3),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s6),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s6),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        updateBannerAppearance()
        updateSnippetsPanelVisibility()
        bindState()
    }

    private func updateBannerAppearance() {
        disconnectedBanner.effectiveAppearance.performAsCurrentDrawingAppearance {
            disconnectedBanner.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
        }
    }

    private func bindState() {
        context.objectWillChange
            .receive(on: DispatchQueue.main)
            .map { [weak context] _ in context?.closed ?? false }
            .removeDuplicates()
            .sink { [weak self] closed in
                guard let self else { return }
                self.disconnectedBanner.isHidden = !closed
                if self.isActivePage {
                    MainWindowController.shared.rebuildToolbar(for: self)
                }
            }
            .store(in: &cancellables)

        TamioStore.shared.$terminalFontSize
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newSize in
                guard let self else { return }
                self.context.termInterface.setTerminalFontSize(with: newSize)
                if self.isActivePage {
                    MainWindowController.shared.rebuildToolbar(for: self)
                }
            }
            .store(in: &cancellables)
    }

    private func updateSnippetsPanelVisibility() {
        if snippetsShown {
            if snippetsPanel == nil {
                let panel = TerminalSnippetPanelViewController(context: context) { [weak self] in
                    self?.snippetsShown = false
                }
                addChild(panel)
                let pv = panel.view
                pv.translatesAutoresizingMaskIntoConstraints = false
                mainStack.addArrangedSubview(pv)
                let wc = pv.widthAnchor.constraint(equalToConstant: TerminalSnippetPanelViewController.width)
                wc.isActive = true
                pv.bottomAnchor.constraint(equalTo: mainStack.bottomAnchor, constant: -RX.Space.s6).isActive = true
                snippetsWidthConstraint = wc
                snippetsPanel = panel
            }
        } else if let panel = snippetsPanel {
            mainStack.removeArrangedSubview(panel.view)
            panel.view.removeFromSuperview()
            panel.removeFromParent()
            snippetsPanel = nil
            snippetsWidthConstraint = nil
        }
    }

    // MARK: - Actions & Shortcuts

    @objc private func decreaseFontSize() {
        if TamioStore.shared.terminalFontSize > 4 { TamioStore.shared.terminalFontSize -= 1 }
    }

    @objc private func increaseFontSize() {
        if TamioStore.shared.terminalFontSize < 30 { TamioStore.shared.terminalFontSize += 1 }
    }

    @objc private func toggleSnippets() {
        snippetsShown.toggle()
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isActivePage else { return event }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods == [.command, .option], event.charactersIgnoringModifiers?.lowercased() == "s" {
                self.toggleSnippets()
                return nil
            }
            if mods == .command, event.charactersIgnoringModifiers == "-" {
                self.decreaseFontSize()
                return nil
            }
            if (mods == .command || mods == [.command, .shift]),
               event.charactersIgnoringModifiers == "+" || event.charactersIgnoringModifiers == "="
            {
                self.increaseFontSize()
                return nil
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

// MARK: - Live Status Bar under Terminal

@MainActor
private final class TerminalStatusBarView: NSView {
    private let label = NSTextField.rxLabel("", font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular), color: .rxInkSecondary, alignment: .right)
    private var machineID: RDMachine.ID?
    private var cancellables = Set<AnyCancellable>()
    private var sessionCancellable: AnyCancellable?

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -RX.Space.s1),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(machineID: RDMachine.ID?) {
        self.machineID = machineID
        cancellables.removeAll()
        MonitorCenter.shared.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebindSession() }
            .store(in: &cancellables)
        rebindSession()
    }

    private func rebindSession() {
        sessionCancellable?.cancel()
        sessionCancellable = nil
        guard let machineID, let session = MonitorCenter.shared.session(for: machineID) else {
            label.stringValue = ""
            return
        }
        sessionCancellable = session.objectWillChange
            .throttle(for: .milliseconds(500), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self, weak session] _ in
                guard let self, let session else { return }
                self.render(session)
            }
        render(session)
    }

    private func render(_ session: MonitorSession) {
        guard session.status.hasData else {
            label.stringValue = ""
            return
        }
        let st = session.status
        let cpu = RXFormat.percent(Double(st.processor.summary.sumUsed))
        let mem = RXFormat.percent(st.memoryUsedPercent)
        let rx = RXFormat.rateString(Double(st.totalReceivePerSecond))
        let tx = RXFormat.rateString(Double(st.totalTransmitPerSecond))
        label.stringValue = "CPU \(cpu)%   Mem \(mem)%   ↓ \(rx) ↑ \(tx)"
    }
}

// MARK: - Native AppKit Snippets Side Panel

@MainActor
final class TerminalSnippetPanelViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    static let width: CGFloat = 280

    private enum RowItem {
        case header(String)
        case snippet(RDSnippet)
    }

    private let context: TerminalManager.Context
    private let onClose: () -> Void

    private let panel = NSView()
    private let searchField = RXAppKitSearchField(placeholder: String(localized: "Search snippets"), width: nil)
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let footerLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary, wraps: true)
    private var emptyView: RXEmptyStateView?

    private var searchText = ""
    private var rows: [RowItem] = []
    private var cancellables = Set<AnyCancellable>()

    init(context: TerminalManager.Context, onClose: @escaping () -> Void) {
        self.context = context
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        panel.wantsLayer = true
        panel.layer?.cornerRadius = RX.Radius.card
        panel.layer?.cornerCurve = .continuous
        self.view = panel

        let title = NSTextField.rxLabel(String(localized: "Snippets").uppercased(), font: .systemFont(ofSize: 13, weight: .bold), color: .rxInk)
        let closeBtn = RXButton(title: String(localized: "Close"), systemImage: "xmark", kind: .plain, size: .small, iconOnly: true, action: onClose)
        closeBtn.toolTip = String(localized: "Hide Snippets (⌥⌘S)")
        let headRow = NSStackView(views: [title, NSView(), closeBtn])
        headRow.orientation = .horizontal
        headRow.alignment = .centerY

        searchField.onTextChange = { [weak self] text in
            self?.searchText = text
            self?.rebuildRows()
        }

        let headerStack = NSStackView(views: [headRow, searchField])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = RX.Space.s2
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        headRow.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true
        searchField.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true

        // Table
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("snippet"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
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

        // Footer
        let footerLine = RXHairlineView()
        let newBtn = RXButton(title: String(localized: "New Snippet…"), kind: .bordered, size: .small) { [weak self] in
            self?.presentEditor(snippetID: nil)
        }
        let footerRow = NSStackView(views: [footerLabel, NSView(), newBtn])
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.spacing = RX.Space.s2
        footerRow.translatesAutoresizingMaskIntoConstraints = false

        panel.addSubview(headerStack)
        panel.addSubview(scrollView)
        panel.addSubview(footerLine)
        panel.addSubview(footerRow)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: panel.topAnchor, constant: RX.Space.s3),
            headerStack.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: RX.Space.s4),
            headerStack.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -RX.Space.s4),

            scrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: RX.Space.s2),
            scrollView.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: RX.Space.s2),
            scrollView.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -RX.Space.s2),
            scrollView.bottomAnchor.constraint(equalTo: footerLine.topAnchor),

            footerLine.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
            footerLine.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            footerLine.bottomAnchor.constraint(equalTo: footerRow.topAnchor, constant: -RX.Space.s2),

            footerRow.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: RX.Space.s4),
            footerRow.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -RX.Space.s4),
            footerRow.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -RX.Space.s2),
        ])

        updateBackground()
        bindState()
        rebuildRows()
    }

    private func updateBackground() {
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            panel.layer?.backgroundColor = NSColor.rxSurface.withAlphaComponent(0.6).cgColor
        }
    }

    private func bindState() {
        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.rebuildRows() }
            .store(in: &cancellables)

        context.objectWillChange
            .receive(on: DispatchQueue.main)
            .map { [weak context] _ in context?.closed ?? false }
            .removeDuplicates()
            .sink { [weak self] _ in self?.rebuildRows() }
            .store(in: &cancellables)
    }

    private func rebuildRows() {
        let all = TamioStore.shared.snippetGroup.snippets
        searchField.isHidden = all.isEmpty
        footerLabel.stringValue = context.closed
            ? String(localized: "Reconnect to run snippets.")
            : String(localized: "\(all.count) saved")

        let needle = searchText.trimmingCharacters(in: .whitespaces)
        let filtered = (needle.isEmpty ? all : all.filter { $0.isQualifiedForSearch(text: needle) })
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let grouped = Dictionary(grouping: filtered, by: \.group)
        let groupNames = grouped.keys.sorted { lhs, rhs in
            if lhs.isEmpty != rhs.isEmpty { return lhs.isEmpty }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }

        var next: [RowItem] = []
        for g in groupNames {
            if !g.isEmpty { next.append(.header(g)) }
            for s in grouped[g] ?? [] { next.append(.snippet(s)) }
        }
        rows = next

        emptyView?.removeFromSuperview()
        emptyView = nil
        if all.isEmpty {
            scrollView.isHidden = true
            let empty = RXEmptyStateView(
                icon: "chevron.left.forwardslash.chevron.right",
                title: String(localized: "No snippets yet"),
                message: String(localized: "Save a command you run often; it runs in this terminal with one click."),
                primaryTitle: String(localized: "New Snippet"),
                primaryAction: { [weak self] in self?.presentEditor(snippetID: nil) }
            )
            empty.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(empty)
            NSLayoutConstraint.activate([
                empty.topAnchor.constraint(equalTo: scrollView.topAnchor),
                empty.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
                empty.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
                empty.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            ])
            emptyView = empty
        } else if rows.isEmpty {
            scrollView.isHidden = true
            let empty = RXEmptyStateView(icon: "magnifyingglass", title: String(localized: "No matches"), message: "")
            empty.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(empty)
            NSLayoutConstraint.activate([
                empty.topAnchor.constraint(equalTo: scrollView.topAnchor),
                empty.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
                empty.leadingAnchor.constraint(equalTo: panel.leadingAnchor),
                empty.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            ])
            emptyView = empty
        } else {
            scrollView.isHidden = false
            tableView.reloadData()
        }
    }

    private func send(_ snippet: RDSnippet, run: Bool) {
        guard !context.closed else { return }
        var typed = snippet.code.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\r")
            .replacingOccurrences(of: "\n", with: "\r")
        guard !typed.isEmpty else { return }
        if run { typed += "\r" }
        context.insertBuffer(typed)
        context.termInterface.setActive(true)
    }

    private func presentEditor(snippetID: RDSnippet.ID?) {
        PageFactory.presentSnippetEditor(snippetID: snippetID)
    }

    @objc private func rowClicked() {
        let idx = tableView.clickedRow
        guard rows.indices.contains(idx), case let .snippet(s) = rows[idx] else { return }
        send(s, run: true)
    }

    func numberOfRows(in _: NSTableView) -> Int { rows.count }

    func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 40 }
        if case .header = rows[row] { return 24 }
        return 42
    }

    func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        switch rows[row] {
        case let .header(name):
            let lbl = NSTextField.rxCapsLabel(name)
            let wrap = NSView()
            lbl.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(lbl)
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: RX.Space.s2),
                lbl.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -2),
            ])
            return wrap

        case let .snippet(s):
            let id = NSUserInterfaceItemIdentifier("snipCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? SnippetPanelCellView) ?? {
                let c = SnippetPanelCellView()
                c.identifier = id
                return c
            }()
            cell.configure(snippet: s, enabled: !context.closed)
            return cell
        }
    }
}

extension TerminalSnippetPanelViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let idx = tableView.clickedRow
        guard rows.indices.contains(idx), case let .snippet(snippet) = rows[idx] else { return }
        let enabled = !context.closed
        let runItem = RXMenuItem(title: String(localized: "Run")) { [weak self] in self?.send(snippet, run: true) }
        runItem.isEnabled = enabled
        let insertItem = RXMenuItem(title: String(localized: "Insert Without Running")) { [weak self] in self?.send(snippet, run: false) }
        insertItem.isEnabled = enabled
        menu.addItem(runItem)
        menu.addItem(insertItem)
        menu.addItem(RXMenuItem(title: String(localized: "Copy Command")) { Dialogs.sendPasteboard(str: snippet.code) })
        menu.addItem(.separator())
        menu.addItem(RXMenuItem(title: String(localized: "Edit…")) { [weak self] in self?.presentEditor(snippetID: snippet.id) })
    }
}

private final class SnippetPanelCellView: NSView {
    private let tile = RXSymbolTileView(systemImage: "terminal", size: 24, tinted: false)
    private let nameLabel = NSTextField.rxLabel("", font: .rxBody, color: .rxInk)
    private let codeLabel = NSTextField.rxLabel("", font: .monospacedSystemFont(ofSize: 11, weight: .regular), color: .rxInkSecondary)
    private let playIcon = NSImageView()
    private var tracking: NSTrackingArea?
    private var enabled = true
    private var hovered = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = RX.Radius.lg
        layer?.cornerCurve = .continuous
        nameLabel.lineBreakMode = .byTruncatingTail
        codeLabel.lineBreakMode = .byTruncatingTail
        playIcon.image = RXIcon.nsImage("play.fill", pointSize: 10, weight: .semibold)
        playIcon.contentTintColor = .rxAccent
        playIcon.isHidden = true
        addSubview(tile)
        addSubview(nameLabel)
        addSubview(codeLabel)
        addSubview(playIcon)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(snippet: RDSnippet, enabled: Bool) {
        self.enabled = enabled
        tile.configure(systemImage: snippet.getSFAvatar(), tinted: false)
        nameLabel.stringValue = snippet.name.isEmpty ? String(localized: "Untitled") : snippet.name
        let cmd = snippet.code.trimmingCharacters(in: .whitespacesAndNewlines)
        codeLabel.stringValue = cmd.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        alphaValue = enabled ? 1 : 0.6
        toolTip = enabled ? cmd : String(localized: "Reconnect to run \(snippet.name)")
        updateHover()
    }

    override func layout() {
        super.layout()
        tile.frame = NSRect(x: 8, y: (bounds.height - 24) / 2, width: 24, height: 24)
        playIcon.frame = NSRect(x: bounds.width - 20, y: (bounds.height - 12) / 2, width: 12, height: 12)
        let textX: CGFloat = 40
        let textW = max(10, bounds.width - textX - 24)
        nameLabel.frame = NSRect(x: textX, y: 20, width: textW, height: 16)
        codeLabel.frame = NSRect(x: textX, y: 4, width: textW, height: 14)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with _: NSEvent) { hovered = true; updateHover() }
    override func mouseExited(with _: NSEvent) { hovered = false; updateHover() }

    private func updateHover() {
        let show = hovered && enabled
        playIcon.isHidden = !show
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = show ? NSColor.rxRowHover.cgColor : NSColor.clear.cgColor
        }
    }
}

// MARK: - Session Actions & Context Helpers

enum TerminalSessionActions {
    @MainActor
    static func close(_ context: TerminalManager.Context) {
        let manager = TerminalManager.shared
        if manager.sessionAlive(forContext: context.id) {
            Dialogs.requiresConfirmation(
                message: String(localized: "Close the session on \(context.displayName)?"),
                confirmTitle: String(localized: "Close Session"),
                destructive: true
            ) { confirmed in
                if confirmed { manager.closeSession(withContextID: context.id) }
            }
        } else {
            manager.closeSession(withContextID: context.id)
        }
    }
}

extension TerminalManager.Context {
    var displayName: String {
        if remoteType == .machine { return machine.name }
        if let command { return "\(command.username)@\(command.remoteAddress)" }
        return navigationTitle
    }

    @MainActor
    func duplicate() {
        if remoteType == .machine {
            AppRouter.shared.openTerminal(machine: machine.id, force: true)
        } else if remoteType == .local {
            AppRouter.shared.openLocalTerminal()
        } else if let command {
            AppRouter.shared.openTerminal(command: command)
        }
    }

    @MainActor
    var sidebarTitle: String {
        let siblings = TerminalManager.shared.sessionContexts.filter { $0.remoteType == .machine && $0.machine.id == machine.id }
        if let index = siblings.firstIndex(where: { $0.id == id }), siblings.count > 1 { return String(localized: "Terminal \(index + 1)") }
        return String(localized: "Terminal")
    }

    @MainActor
    func reconnect() {
        guard closed else { return }
        if remoteType == .local {
            let fresh = TerminalManager.shared.restartLocalSession(self)
            if AppRouter.shared.route == .terminal(id) { AppRouter.shared.route = .terminal(fresh.id) }
            return
        }
        DispatchQueue.global().async {
            self.putInformation(String(localized: "[i] Reconnecting with the details from when this session started."))
            self.putInformation(String(localized: "    If the server was edited, open a new terminal instead."))
            self.processBootstrap()
        }
    }
}
