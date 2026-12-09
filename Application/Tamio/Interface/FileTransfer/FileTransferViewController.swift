//
//  FileTransferViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit dual-pane SFTP file browser:
//  - NSSplitView with two recycled NSTableView panes (Local & Remote, or any pair).
//  - Native column sorting, instant live filtering, multi-selection, drag & drop
//    between panes and with Finder, ⌘V paste, collision dialogs, breadcrumb bar.
//  - Isolated TransferBarView at bottom so transfer progress ticks NEVER touch
//    or reload either file table.
//

import AppKit
import Combine
import MachineStatusView
import TamioDesign
import TamioModule
import UniformTypeIdentifiers
import UserNotifications

enum FilesPreference {
    static let showsHiddenKey = "sb.moe.tamio.files.showsHidden"
}

struct FileDragPayload: Codable {
    var machine: String?
    var paths: [String]
    static let pasteboardType = NSPasteboard.PasteboardType("sb.moe.tamio.file-selection")
}

extension Notification.Name {
    static let transferFinished = Notification.Name("sb.moe.tamio.transferFinished")
}

@MainActor
final class FileTransferViewController: NSViewController, TamioPageController {
    private let context: FileTransferContext
    private let splitView = NSSplitView()
    private let leftPane: FileBrowserPaneController
    private let rightPane: FileBrowserPaneController
    private let transferBar = TransferBarView()

    private var isActivePage = false
    private var followedSerial: Int?
    private var cancellables = Set<AnyCancellable>()

    init(context: FileTransferContext) {
        self.context = context
        self.leftPane = FileBrowserPaneController(browser: LocalBrowser())
        self.rightPane = FileBrowserPaneController(browser: RemoteBrowser(machine: context.machine))
        super.init(nibName: nil, bundle: nil)
        leftPane.peer = rightPane
        rightPane.peer = leftPane
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    // MARK: - TamioPageController

    var toolbarCenterView: NSView? {
        ServerToolSwitcherView(machine: context.machine.id, current: .files)
    }

    func pageDidBecomeActive() {
        isActivePage = true
        arrive()
    }

    func pageDidBecomeInactive() {
        isActivePage = false
    }

    // MARK: - View Hierarchy

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        self.view = root

        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.translatesAutoresizingMaskIntoConstraints = false

        addChild(leftPane)
        addChild(rightPane)
        splitView.addArrangedSubview(leftPane.view)
        splitView.addArrangedSubview(rightPane.view)

        transferBar.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(splitView)
        root.addSubview(transferBar)

        NSLayoutConstraint.activate([
            splitView.topAnchor.constraint(equalTo: root.topAnchor, constant: MainWindow.toolbarHeight),
            splitView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            splitView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            splitView.bottomAnchor.constraint(equalTo: transferBar.topAnchor),

            transferBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            transferBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            transferBar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        TerminalDirectories.shared.$latest
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.isActivePage else { return }
                self.followTerminalDirectory()
            }
            .store(in: &cancellables)

        #if DEBUG
            NotificationCenter.default.publisher(for: .benchFiles)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] note in
                    guard let self, let pane = self.serverPane else { return }
                    if let index = note.userInfo?["select"] as? Int {
                        pane.benchSelect(index: index)
                    }
                    if let text = note.userInfo?["filter"] as? String {
                        pane.benchFilter(text)
                    }
                }
                .store(in: &cancellables)
        #endif

        updateBackground()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        let half = floor(splitView.bounds.width / 2)
        if half > 100 { splitView.setPosition(half, ofDividerAt: 0) }
    }

    private func updateBackground() {
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.layer?.backgroundColor = NSColor.rxSurface.withAlphaComponent(0.4).cgColor
        }
    }

    private func arrive() {
        serverPane?.focusTable()
        followTerminalDirectory()
    }

    private func followTerminalDirectory() {
        guard let report = TerminalDirectories.shared.latest[context.machine.id], report.serial != followedSerial else { return }
        followedSerial = report.serial
        serverPane?.browser?.open(report.path)
    }

    private var serverPane: FileBrowserPaneController? {
        [rightPane, leftPane].first { $0.browser?.machine?.id == context.machine.id }
    }
}

// MARK: - Single File Browser Pane (Native NSTableView)

@MainActor
private final class FileBrowserPaneController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    enum SortColumn { case name, modified, size, kind }

    weak var peer: FileBrowserPaneController?
    private(set) var browser: FileBrowser?

    private var filterText = ""
    private var sortColumn: SortColumn = .name
    private var ascending = true
    private var entries: [FileEntry] = []

    // Header
    private let sourceIconBox = NSView()
    private let sourceIcon = NSImageView()
    private let sourceButton = NSButton()
    private let connectingSpinner = NSProgressIndicator()
    private let filterField = RXAppKitSearchField(placeholder: String(localized: "Filter"), width: 140)
    private let actionsButton = RXButton(title: String(localized: "Actions"), systemImage: "chevron.down", kind: .plain, size: .small)

    // Nav bar
    private let backBtn = RXButton(title: String(localized: "Back"), systemImage: "chevron.left", kind: .plain, size: .small, iconOnly: true)
    private let forwardBtn = RXButton(title: String(localized: "Forward"), systemImage: "chevron.right", kind: .plain, size: .small, iconOnly: true)
    private let crumbScroll = NSScrollView()
    private let crumbStack = NSStackView()

    // Main table & overlays
    private let scrollView = NSScrollView()
    private let tableView = FilePaneTableView()
    private var emptyHost: NSView?
    private let problemBanner = NSView()
    private let problemLabel = NSTextField.rxLabel("", font: .rxBody, color: .rxInk, wraps: true)

    private var browserCancellables = Set<AnyCancellable>()
    private var globalCancellables = Set<AnyCancellable>()

    private enum ColID {
        static let name = NSUserInterfaceItemIdentifier("name")
        static let modified = NSUserInterfaceItemIdentifier("modified")
        static let size = NSUserInterfaceItemIdentifier("size")
        static let kind = NSUserInterfaceItemIdentifier("kind")
    }

    private var isLocal: Bool { browser?.machine == nil }
    private var showsHidden: Bool {
        get { UserDefaults.standard.bool(forKey: FilesPreference.showsHiddenKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: FilesPreference.showsHiddenKey)
            recomputeAndReload()
        }
    }

    private var showsParentRow: Bool {
        guard let browser else { return false }
        return browser.path != "/"
    }

    init(browser: FileBrowser?) {
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func focusTable() {
        view.window?.makeFirstResponder(tableView)
    }

    #if DEBUG
        func benchSelect(index: Int) {
            let row = (showsParentRow ? 1 : 0) + index
            guard row >= 0, row < tableView.numberOfRows else { return }
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            tableView.scrollRowToVisible(row)
        }

        func benchFilter(_ text: String) {
            filterField.text = text
            filterText = text
            recomputeAndReload()
        }
    #endif

    override func loadView() {
        let root = NSView()
        self.view = root

        let header = buildHeader()
        let navBar = buildNavBar()
        let topLine = RXHairlineView()
        setupTable()
        buildProblemBanner()

        header.translatesAutoresizingMaskIntoConstraints = false
        navBar.translatesAutoresizingMaskIntoConstraints = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        problemBanner.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(header)
        root.addSubview(navBar)
        root.addSubview(topLine)
        root.addSubview(scrollView)
        root.addSubview(problemBanner)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 44),

            navBar.topAnchor.constraint(equalTo: header.bottomAnchor),
            navBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            navBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            navBar.heightAnchor.constraint(equalToConstant: 34),

            topLine.topAnchor.constraint(equalTo: navBar.bottomAnchor),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            problemBanner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s3),
            problemBanner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s3),
            problemBanner.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s3),
        ])

        NotificationCenter.default.publisher(for: .transferFinished)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, let browser = self.browser, let job = note.object as? TransferJob else { return }
                let targetMachine = job.direction == .download ? nil : job.to
                if targetMachine?.id == browser.machine?.id, job.destination == browser.path {
                    browser.reload()
                }
                if job.direction == .download, self.isLocal, job.destination == browser.path {
                    browser.reload()
                }
            }
            .store(in: &globalCancellables)

        #if DEBUG
            NotificationCenter.default.publisher(for: .benchFiles)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] note in
                    guard let self, !self.isLocal else { return }
                    if let filter = note.userInfo?["filter"] as? String {
                        self.filterField.text = filter
                        self.filterText = filter
                        self.recomputeAndReload()
                    }
                    if let idx = note.userInfo?["select"] as? Int, idx >= 0, idx < self.tableView.numberOfRows {
                        self.tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
                    }
                }
                .store(in: &globalCancellables)
        #endif

        attach(browser: browser)
    }

    private func buildHeader() -> NSView {
        let wrap = NSView()

        sourceIconBox.wantsLayer = true
        sourceIconBox.layer?.cornerRadius = 7
        sourceIconBox.layer?.cornerCurve = .continuous
        sourceIconBox.layer?.backgroundColor = NSColor.rxAccentSolid.cgColor
        sourceIconBox.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sourceIconBox.widthAnchor.constraint(equalToConstant: 26),
            sourceIconBox.heightAnchor.constraint(equalToConstant: 26),
        ])
        sourceIcon.imageScaling = .scaleProportionallyDown
        sourceIcon.contentTintColor = .rxOnAccent
        sourceIcon.translatesAutoresizingMaskIntoConstraints = false
        sourceIconBox.addSubview(sourceIcon)
        NSLayoutConstraint.activate([
            sourceIcon.centerXAnchor.constraint(equalTo: sourceIconBox.centerXAnchor),
            sourceIcon.centerYAnchor.constraint(equalTo: sourceIconBox.centerYAnchor),
            sourceIcon.widthAnchor.constraint(equalToConstant: 14),
            sourceIcon.heightAnchor.constraint(equalToConstant: 14),
        ])

        sourceButton.isBordered = false
        sourceButton.font = .rxBodyStrong
        sourceButton.contentTintColor = .rxInk
        sourceButton.target = self
        sourceButton.action = #selector(showSourceMenu(_:))
        sourceButton.toolTip = String(localized: "Show this Mac or another server")

        connectingSpinner.style = .spinning
        connectingSpinner.controlSize = .small
        connectingSpinner.isHidden = true

        filterField.onTextChange = { [weak self] text in
            self?.filterText = text
            self?.recomputeAndReload()
        }

        actionsButton.onAction = { [weak self] in self?.showActionsMenu() }

        let row = NSStackView(views: [sourceIconBox, sourceButton, connectingSpinner, NSView(), filterField, actionsButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = RX.Space.s2
        row.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(row)
        row.rxPinEdges(to: wrap, insets: NSEdgeInsets(top: 0, left: RX.Space.s3, bottom: 0, right: RX.Space.s3))
        return wrap
    }

    private func buildNavBar() -> NSView {
        let wrap = NSView()
        backBtn.onAction = { [weak self] in self?.browser?.goBack() }
        forwardBtn.onAction = { [weak self] in self?.browser?.goForward() }

        crumbStack.orientation = .horizontal
        crumbStack.alignment = .centerY
        crumbStack.spacing = 2
        crumbStack.translatesAutoresizingMaskIntoConstraints = false

        let doc = NSView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(crumbStack)
        crumbStack.rxPinEdges(to: doc)

        crumbScroll.documentView = doc
        crumbScroll.drawsBackground = false
        crumbScroll.hasHorizontalScroller = false
        crumbScroll.hasVerticalScroller = false
        crumbScroll.borderType = .noBorder
        crumbScroll.translatesAutoresizingMaskIntoConstraints = false

        let row = NSStackView(views: [backBtn, forwardBtn, crumbScroll])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = RX.Space.s1
        row.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(row)
        row.rxPinEdges(to: wrap, insets: NSEdgeInsets(top: 0, left: RX.Space.s2, bottom: 0, right: RX.Space.s2))
        return wrap
    }

    private func setupTable() {
        tableView.backgroundColor = .clear
        tableView.rowHeight = 38
        tableView.intercellSpacing = NSSize(width: 8, height: 0)
        tableView.style = .plain
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(tableDoubleClicked)
        tableView.registerForDraggedTypes([FileDragPayload.pasteboardType, .fileURL])
        tableView.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)
        tableView.onPasteFiles = { [weak self] urls in
            guard let self, let browser = self.browser else { return }
            self.receivePayload(FileDragPayload(machine: nil, paths: urls.map(\.path)), into: browser.path)
        }

        let cols: [(NSUserInterfaceItemIdentifier, String, CGFloat, CGFloat)] = [
            (ColID.name, String(localized: "Name"), 220, 120),
            (ColID.modified, String(localized: "Date Modified"), 132, 90),
            (ColID.size, String(localized: "Size"), 70, 56),
            (ColID.kind, String(localized: "Kind"), 68, 54),
        ]
        for (id, title, w, minW) in cols {
            let col = NSTableColumn(identifier: id)
            col.title = title
            col.width = w
            col.minWidth = minW
            col.resizingMask = (id == ColID.name) ? .autoresizingMask : .userResizingMask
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
    }

    private func buildProblemBanner() {
        problemBanner.wantsLayer = true
        problemBanner.layer?.cornerRadius = 12
        problemBanner.layer?.cornerCurve = .continuous
        problemBanner.layer?.backgroundColor = NSColor.rxSurface.cgColor
        problemBanner.layer?.shadowColor = NSColor.black.cgColor
        problemBanner.layer?.shadowOpacity = 0.2
        problemBanner.layer?.shadowRadius = 8
        problemBanner.isHidden = true

        let icon = NSImageView()
        icon.image = RXIcon.nsImage("exclamationmark.triangle.fill", pointSize: 14)
        icon.contentTintColor = .rxWarning
        let ok = RXButton(title: String(localized: "OK"), kind: .bordered, size: .small) { [weak self] in
            self?.problemBanner.isHidden = true
        }
        let row = NSStackView(views: [icon, problemLabel, NSView(), ok])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = RX.Space.s2
        row.translatesAutoresizingMaskIntoConstraints = false
        problemBanner.addSubview(row)
        row.rxPinEdges(to: problemBanner, insets: NSEdgeInsets(top: RX.Space.s3, left: RX.Space.s3, bottom: RX.Space.s3, right: RX.Space.s3))
    }

    // MARK: - Attach Browser

    func attach(browser newBrowser: FileBrowser?) {
        browserCancellables.removeAll()
        browser = newBrowser
        filterText = ""
        filterField.text = ""
        entries = []

        emptyHost?.removeFromSuperview()
        emptyHost = nil

        guard let browser = newBrowser else {
            sourceIcon.image = RXIcon.nsImage("server.rack", pointSize: 13)
            sourceButton.title = String(localized: "No server") + " ▾"
            scrollView.isHidden = true
            let empty = RXEmptyStateView(
                icon: "folder.fill",
                title: String(localized: "Connect to host"),
                message: String(localized: "Start by connecting to a saved host to manage your files with SFTP."),
                primaryTitle: String(localized: "Select host"),
                primaryAction: { [weak self] in
                    ServerPickerPanel.present(title: "Select Host", confirmTitle: "Connect", allowsMany: false) { picked in
                        guard let id = picked.first else { return }
                        self?.attach(browser: RemoteBrowser(machine: TamioStore.shared.machineGroup[id]))
                    }
                }
            )
            empty.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(empty)
            NSLayoutConstraint.activate([
                empty.topAnchor.constraint(equalTo: scrollView.topAnchor),
                empty.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
                empty.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                empty.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
            emptyHost = empty
            return
        }

        scrollView.isHidden = false
        sourceIcon.image = RXIcon.nsImage(browser.machine == nil ? "laptopcomputer" : "server.rack", pointSize: 13)
        sourceButton.title = browser.title + " ▾"

        browser.objectWillChange
            .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                self?.syncFromBrowser()
            }
            .store(in: &browserCancellables)

        browser.reload()
        syncFromBrowser()
    }

    private func syncFromBrowser() {
        guard let browser else { return }
        if let remote = browser as? RemoteBrowser, remote.connecting {
            connectingSpinner.isHidden = false
            connectingSpinner.startAnimation(nil)
        } else {
            connectingSpinner.stopAnimation(nil)
            connectingSpinner.isHidden = true
        }
        backBtn.isEnabled = !browser.back.isEmpty
        forwardBtn.isEnabled = !browser.forward.isEmpty
        rebuildCrumbs()
        recomputeAndReload()
        if let err = browser.error {
            showProblem(err)
        }
    }

    private func rebuildCrumbs() {
        for sub in crumbStack.arrangedSubviews {
            crumbStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        guard let browser else { return }
        var crumbs: [(String, String)] = [("/", "/")]
        var acc = ""
        for part in browser.path.split(separator: "/") {
            acc += "/" + part
            crumbs.append((String(part), acc))
        }
        if isLocal, crumbs.count > 1 { crumbs.removeFirst() }

        for (idx, item) in crumbs.enumerated() {
            if idx > 0 {
                let chev = NSImageView()
                chev.image = RXIcon.nsImage("chevron.right", pointSize: 9, weight: .bold)
                chev.contentTintColor = .rxInkTertiary
                crumbStack.addArrangedSubview(chev)
            }
            let btn = RXButton(title: item.0, systemImage: "folder.fill", kind: .plain, size: .small) { [weak self] in
                self?.browser?.open(item.1)
            }
            crumbStack.addArrangedSubview(btn)
        }
    }

    private func recomputeAndReload() {
        guard let browser else { return }
        let needle = filterText.trimmingCharacters(in: .whitespaces).lowercased()
        let visible = showsHidden ? browser.entries : browser.entries.filter { !$0.name.hasPrefix(".") }
        let filtered = needle.isEmpty ? visible : visible.filter { $0.name.lowercased().contains(needle) }
        entries = filtered.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let ordered: Bool
            switch sortColumn {
            case .name: ordered = lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .modified: ordered = (lhs.modified ?? .distantPast) < (rhs.modified ?? .distantPast)
            case .size: ordered = (lhs.size ?? 0) < (rhs.size ?? 0)
            case .kind: ordered = lhs.kind.localizedStandardCompare(rhs.kind) == .orderedAscending
            }
            return ascending ? ordered : !ordered
        }
        tableView.reloadData()
    }

    private func entry(atRow row: Int) -> FileEntry? {
        if showsParentRow {
            if row == 0 { return nil }
            let idx = row - 1
            return entries.indices.contains(idx) ? entries[idx] : nil
        }
        return entries.indices.contains(row) ? entries[row] : nil
    }

    private var selectedEntries: [FileEntry] {
        tableView.selectedRowIndexes.compactMap { entry(atRow: $0) }
    }

    private func showProblem(_ message: String) {
        problemLabel.stringValue = message
        problemBanner.isHidden = false
    }

    private func report(_ error: FileBrowserError?) {
        if let error { showProblem(error.message) }
    }

    // MARK: - Menus & Actions

    @objc private func showSourceMenu(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(RXMenuItem(title: String(localized: "Local"), systemImage: "laptopcomputer") { [weak self] in
            self?.attach(browser: LocalBrowser())
        })
        let machines = TamioStore.shared.machineGroup.machines
        if !machines.isEmpty {
            menu.addItem(.separator())
            for m in machines {
                let name = [m.countryFlag, m.name].compactMap { $0 }.joined(separator: " ")
                menu.addItem(RXMenuItem(title: name, systemImage: "server.rack") { [weak self] in
                    self?.attach(browser: RemoteBrowser(machine: m))
                })
            }
        }
        if browser != nil {
            menu.addItem(.separator())
            menu.addItem(RXMenuItem(title: String(localized: "Disconnect")) { [weak self] in
                self?.attach(browser: nil)
            })
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
    }

    private func showActionsMenu() {
        guard let browser else { return }
        let menu = NSMenu()
        menu.addItem(RXMenuItem(title: String(localized: "New Folder…")) { [weak self] in
            self?.ask(String(localized: "New folder"), value: String(localized: "untitled folder")) { name in
                Task { self?.report(await browser.makeFolder(named: name)) }
            }
        })
        if !isLocal {
            menu.addItem(RXMenuItem(title: String(localized: "Upload Files…")) { [weak self] in self?.uploadFromPanel() })
        }
        let sel = selectedEntries
        if !sel.isEmpty, let target = peer?.browser {
            menu.addItem(RXMenuItem(title: String(localized: "Copy \(sel.count) to \(target.title)")) { [weak self] in
                self?.copyEntries(sel, to: target, folder: target.path)
            })
        }
        menu.addItem(.separator())
        menu.addItem(RXMenuItem(title: String(localized: "Go to Folder…")) { [weak self] in
            self?.ask(String(localized: "Go to folder"), value: browser.path) { browser.open($0) }
        })
        if let machine = browser.machine, let folder = TerminalDirectories.shared.latest[machine.id]?.path {
            menu.addItem(RXMenuItem(title: String(localized: "Go to Terminal's Folder")) { browser.open(folder) })
        }
        menu.addItem(RXMenuItem(title: String(localized: "Refresh")) { browser.reload() })
        let hiddenItem = RXMenuItem(title: String(localized: "Show Hidden Files")) { [weak self] in
            self?.showsHidden.toggle()
        }
        hiddenItem.state = showsHidden ? .on : .off
        menu.addItem(hiddenItem)
        menu.addItem(RXMenuItem(title: String(localized: "Copy Path")) { Dialogs.sendPasteboard(str: browser.path) })
        if isLocal {
            menu.addItem(RXMenuItem(title: String(localized: "Show in Finder")) {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: browser.path)])
            })
        } else if let machine = browser.machine {
            menu.addItem(RXMenuItem(title: String(localized: "Open Terminal Here")) {
                let quoted = "'" + browser.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
                AppRouter.shared.openTerminal(machine: machine.id, initialCommand: "cd \(quoted)")
            })
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: actionsButton.bounds.height + 2), in: actionsButton)
    }

    @objc private func tableDoubleClicked() {
        let row = tableView.clickedRow
        guard row >= 0, let browser else { return }
        if showsParentRow, row == 0 {
            browser.open((browser.path as NSString).deletingLastPathComponent)
            return
        }
        guard let item = entry(atRow: row) else { return }
        if item.isDirectory {
            browser.open(item.path)
        } else if isLocal {
            NSWorkspace.shared.open(URL(fileURLWithPath: item.path))
        }
    }

    private func ask(_ title: String, value: String, completion: @escaping (String) -> Void) {
        Mac.alert(message: title, informative: nil, buttons: [String(localized: "OK"), String(localized: "Cancel")], textField: value) { idx, text in
            guard idx == 0, let trimmed = text?.trimmingCharacters(in: .whitespaces), !trimmed.isEmpty else { return }
            completion(trimmed)
        }
    }

    private func uploadFromPanel() {
        guard let browser, let machine = browser.machine else { return }
        Mac.openPanel(
            message: String(localized: "Choose files or folders to upload to \(browser.path)"),
            prompt: String(localized: "Upload"),
            directory: nil,
            canChooseFiles: true,
            canChooseDirectories: true,
            allowsMultipleSelection: true,
            canCreateDirectories: false,
            showsHiddenFiles: false
        ) { [weak self] urls in
            guard let self, !urls.isEmpty else { return }
            let folder = browser.path
            self.settleNames(urls.map(\.path), into: folder, on: browser) { collision in
                TransferQueue.shared.enqueue(TransferJob(direction: .upload, sources: urls.map(\.path), from: nil, to: machine, destination: folder, collision: collision))
            }
        }
    }

    // MARK: - Copy, Move & Collision Handling

    private func settleNames(
        _ paths: [String], into folder: String, on destination: FileBrowser,
        mergesFolders: Bool = true, proceed: @escaping (TransferJob.Collision) -> Void
    ) {
        Task { @MainActor in
            let names = Set(paths.map { ($0 as NSString).lastPathComponent })
            let taken = (await destination.contents(of: folder) ?? []).filter { names.contains($0.name) }
            guard !taken.isEmpty else { return proceed(.replace) }
            let skips = names.count > taken.count
            let message = taken.count == 1
                ? String(localized: "“\(taken[0].name)” already exists in \(folder).")
                : String(localized: "\(taken.count) items already exist in \(folder).")
            var info = [taken.count == 1
                ? String(localized: "Replace it with the one you are copying, or keep both and give the copy a new name?")
                : String(localized: "Replace them with the ones you are copying, or keep both and give the copies new names?")]
            if skips { info.append(String(localized: "Skip copies only the others.")) }
            if taken.contains(where: \.isDirectory) {
                info.append(mergesFolders
                    ? String(localized: "A folder copied onto a folder is merged with it: files of the same name are replaced, and the rest are kept.")
                    : String(localized: "A folder that is replaced goes to the Trash."))
            }
            var buttons = [String(localized: "Keep Both"), String(localized: "Replace")]
            if skips { buttons.append(String(localized: "Skip")) }
            buttons.append(String(localized: "Cancel"))
            Mac.alert(message: message, informative: info.joined(separator: " "), buttons: buttons) { idx, _ in
                switch idx {
                case 0: proceed(.keepBoth)
                case 1: proceed(.replace)
                case 2 where skips: proceed(.skip)
                default: break
                }
            }
        }
    }

    private func copyEntries(_ items: [FileEntry], to target: FileBrowser, folder: String) {
        guard let browser else { return }
        let paths = items.map(\.path)
        switch (browser.machine, target.machine) {
        case (nil, nil):
            copyLocally(paths, into: folder, on: target)
        case let (nil, server?):
            settleNames(paths, into: folder, on: target) { collision in
                TransferQueue.shared.enqueue(TransferJob(direction: .upload, sources: paths, from: nil, to: server, destination: folder, collision: collision))
            }
        case let (server?, nil):
            settleNames(paths, into: folder, on: target) { collision in
                TransferQueue.shared.enqueue(TransferJob(direction: .download, sources: paths, from: server, to: nil, destination: folder, collision: collision))
            }
        case let (src?, dst?):
            settleNames(paths, into: folder, on: target) { collision in
                TransferQueue.shared.enqueue(TransferJob(direction: .relay, sources: paths, from: src, to: dst, destination: folder, collision: collision))
            }
        }
    }

    private func receivePayload(_ payload: FileDragPayload, into folder: String) {
        guard let browser else { return }
        let from = payload.machine.flatMap(UUID.init(uuidString:)).map { TamioStore.shared.machineGroup[$0] }
        let to = browser.machine
        let paths = payload.paths.filter { ($0 as NSString).deletingLastPathComponent != folder || from?.id != to?.id }
        guard !paths.isEmpty else { return }
        switch (from, to) {
        case (nil, nil):
            copyLocally(paths, into: folder, on: browser)
        case let (nil, server?):
            settleNames(paths, into: folder, on: browser) { collision in
                TransferQueue.shared.enqueue(TransferJob(direction: .upload, sources: paths, from: nil, to: server, destination: folder, collision: collision))
            }
        case let (server?, nil):
            settleNames(paths, into: folder, on: browser) { collision in
                TransferQueue.shared.enqueue(TransferJob(direction: .download, sources: paths, from: server, to: nil, destination: folder, collision: collision))
            }
        case let (src?, dst?) where src.id == dst.id:
            Task { @MainActor [weak self] in
                for path in paths {
                    let name = (path as NSString).lastPathComponent
                    self?.report(await browser.move(path, to: (folder as NSString).appendingPathComponent(name)))
                }
            }
        case let (src?, dst?):
            settleNames(paths, into: folder, on: browser) { collision in
                TransferQueue.shared.enqueue(TransferJob(direction: .relay, sources: paths, from: src, to: dst, destination: folder, collision: collision))
            }
        }
    }

    private func copyLocally(_ paths: [String], into folder: String, on destination: FileBrowser) {
        settleNames(paths, into: folder, on: destination, mergesFolders: false) { [weak self] collision in
            do {
                try TransferPlacement.copyLocally(paths, into: folder, collision)
            } catch {
                self?.showProblem(error.localizedDescription)
            }
            destination.reload()
        }
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in _: NSTableView) -> Int {
        entries.count + (showsParentRow ? 1 : 0)
    }

    func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
        RXTableRowView(insetX: 4, insetY: 1, cornerRadius: RX.Radius.md)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let col = tableColumn else { return nil }
        let isParent = showsParentRow && row == 0
        let item = isParent ? nil : entry(atRow: row)

        switch col.identifier {
        case ColID.name:
            let cell = (tableView.makeView(withIdentifier: ColID.name, owner: self) as? FileNameCellView) ?? {
                let c = FileNameCellView()
                c.identifier = ColID.name
                return c
            }()
            if isParent {
                cell.configureParent()
            } else if let item {
                cell.configure(entry: item)
            }
            return cell

        case ColID.modified:
            let tf = reusableText(in: tableView, id: ColID.modified, mono: false)
            tf.stringValue = item?.modified?.formatted(date: .numeric, time: .shortened) ?? ""
            return tf

        case ColID.size:
            let tf = reusableText(in: tableView, id: ColID.size, mono: true)
            if let item {
                tf.stringValue = item.isDirectory ? "- -" : RXFormat.bytesString(Double(item.size ?? 0))
            } else {
                tf.stringValue = ""
            }
            return tf

        case ColID.kind:
            let tf = reusableText(in: tableView, id: ColID.kind, mono: false)
            tf.stringValue = item?.kind ?? ""
            return tf

        default:
            return nil
        }
    }

    private func reusableText(in tableView: NSTableView, id: NSUserInterfaceItemIdentifier, mono: Bool) -> NSTextField {
        if let existing = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField { return existing }
        let tf = NSTextField.rxLabel("", font: mono ? .monospacedDigitSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12), color: .rxInkSecondary)
        tf.identifier = id
        tf.lineBreakMode = .byTruncatingTail
        return tf
    }

    func tableView(_: NSTableView, didClick tableColumn: NSTableColumn) {
        let next: SortColumn
        switch tableColumn.identifier {
        case ColID.modified: next = .modified
        case ColID.size: next = .size
        case ColID.kind: next = .kind
        default: next = .name
        }
        if sortColumn == next { ascending.toggle() } else { sortColumn = next; ascending = true }
        recomputeAndReload()
    }

    // MARK: - Native AppKit Drag & Drop

    func tableView(_: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        guard let item = entry(atRow: row), let browser else { return nil }
        let paths: [String]
        if tableView.isRowSelected(row) {
            paths = selectedEntries.map(\.path)
        } else {
            paths = [item.path]
        }
        let pbItem = NSPasteboardItem()
        let payload = FileDragPayload(machine: browser.machine?.id.uuidString, paths: paths)
        if let data = try? JSONEncoder().encode(payload) {
            pbItem.setData(data, forType: FileDragPayload.pasteboardType)
        }
        if isLocal, paths.count == 1 {
            pbItem.setString(URL(fileURLWithPath: paths[0]).absoluteString, forType: .fileURL)
        }
        return pbItem
    }

    func tableView(_: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard browser != nil else { return [] }
        if op == .on {
            if showsParentRow, row == 0 { return .copy }
            if let item = entry(atRow: row), item.isDirectory { return .copy }
            return []
        }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(_: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation op: NSTableView.DropOperation) -> Bool {
        guard let browser else { return false }
        let destFolder: String
        if op == .on, showsParentRow, row == 0 {
            destFolder = (browser.path as NSString).deletingLastPathComponent
        } else if op == .on, let item = entry(atRow: row), item.isDirectory {
            destFolder = item.path
        } else {
            destFolder = browser.path
        }

        let pb = info.draggingPasteboard
        if let data = pb.data(forType: FileDragPayload.pasteboardType),
           let payload = try? JSONDecoder().decode(FileDragPayload.self, from: data)
        {
            receivePayload(payload, into: destFolder)
            return true
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            receivePayload(FileDragPayload(machine: nil, paths: urls.map(\.path)), into: destFolder)
            return true
        }
        return false
    }
}

extension FileBrowserPaneController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let browser else { return }
        let row = tableView.clickedRow
        guard let item = entry(atRow: row) else {
            menu.addItem(RXMenuItem(title: String(localized: "New Folder…")) { [weak self] in
                self?.ask(String(localized: "New folder"), value: String(localized: "untitled folder")) { name in
                    Task { self?.report(await browser.makeFolder(named: name)) }
                }
            })
            menu.addItem(RXMenuItem(title: String(localized: "Refresh")) { browser.reload() })
            return
        }

        let targets = tableView.isRowSelected(row) ? selectedEntries : [item]
        if item.isDirectory {
            menu.addItem(RXMenuItem(title: String(localized: "Open")) { browser.open(item.path) })
        } else if isLocal {
            menu.addItem(RXMenuItem(title: String(localized: "Open")) { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) })
        }
        if let target = peer?.browser {
            menu.addItem(RXMenuItem(title: String(localized: "Copy to \(target.title)")) { [weak self] in
                self?.copyEntries(targets, to: target, folder: target.path)
            })
        }
        menu.addItem(.separator())
        menu.addItem(RXMenuItem(title: String(localized: "Rename…")) { [weak self] in
            self?.ask(String(localized: "Rename"), value: item.name) { name in
                Task { self?.report(await browser.rename(item, to: name)) }
            }
        })
        menu.addItem(RXMenuItem(title: String(localized: "Copy Path")) { Dialogs.sendPasteboard(str: item.path) })
        menu.addItem(.separator())
        menu.addItem(RXMenuItem(title: String(localized: "Delete…"), destructive: true) { [weak self] in
            guard let self else { return }
            Dialogs.requiresConfirmation(
                message: targets.count == 1 ? String(localized: "Delete \(item.name)?") : String(localized: "Delete \(targets.count) items?"),
                informative: self.isLocal ? String(localized: "They go to the Trash.") : String(localized: "Deleting on \(browser.title) cannot be undone."),
                confirmTitle: String(localized: "Delete"),
                destructive: true
            ) { confirmed in
                guard confirmed else { return }
                Task { self.report(await browser.delete(targets)) }
            }
        })
    }
}

private final class FilePaneTableView: NSTableView {
    var onPasteFiles: (([URL]) -> Void)?

    @objc func paste(_: Any?) {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            onPasteFiles?(urls)
        }
    }
}

private final class FileNameCellView: NSView {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField.rxLabel("", font: .rxBody, color: .rxInk)
    private let permLabel = NSTextField.rxLabel("", font: .monospacedSystemFont(ofSize: 10, weight: .regular), color: .rxInkSecondary)

    override init(frame: NSRect) {
        super.init(frame: frame)
        iconView.imageScaling = .scaleProportionallyDown
        nameLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(iconView)
        addSubview(nameLabel)
        addSubview(permLabel)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configureParent() {
        iconView.image = RXIcon.nsImage("folder.fill", pointSize: 15)
        iconView.contentTintColor = NSColor(srgbRed: 0.42, green: 0.71, blue: 0.96, alpha: 1)
        nameLabel.stringValue = ".."
        permLabel.stringValue = ""
        permLabel.isHidden = true
        needsLayout = true
    }

    func configure(entry: FileEntry) {
        let sym = entry.isDirectory ? "folder.fill" : FileIcon.symbol(for: entry)
        iconView.image = RXIcon.nsImage(sym, pointSize: 15)
        iconView.contentTintColor = entry.isDirectory ? NSColor(srgbRed: 0.42, green: 0.71, blue: 0.96, alpha: 1) : .rxInkSecondary
        nameLabel.stringValue = entry.name
        nameLabel.toolTip = entry.name
        permLabel.stringValue = entry.permissions
        permLabel.isHidden = entry.permissions.isEmpty
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        iconView.frame = NSRect(x: 4, y: (h - 16) / 2, width: 18, height: 16)
        let tx: CGFloat = 28
        let tw = max(10, bounds.width - tx - 4)
        if permLabel.isHidden {
            let nh = ceil(nameLabel.intrinsicContentSize.height)
            nameLabel.frame = NSRect(x: tx, y: (h - nh) / 2, width: tw, height: nh)
        } else {
            nameLabel.frame = NSRect(x: tx, y: 18, width: tw, height: 16)
            permLabel.frame = NSRect(x: tx, y: 4, width: tw, height: 12)
        }
    }
}

enum FileIcon {
    static func symbol(for entry: FileEntry) -> String {
        switch entry.kind {
        case "image": return "photo"
        case "archive": return "doc.zipper"
        case "video": return "film"
        case "audio": return "waveform"
        case "pdf": return "doc.richtext"
        case "script": return "chevron.left.forwardslash.chevron.right"
        case "alias": return "arrowshape.turn.up.right"
        default: return "doc.text"
        }
    }
}

// MARK: - Isolated Transfer Queue Bar

@MainActor
private final class TransferBarView: NSView {
    private var expanded = false
    private let topLine = RXHairlineView()
    private let listScroll = NSScrollView()
    private let listStack = NSStackView()
    private let listHeightConstraint: NSLayoutConstraint

    private let summaryBar = NSView()
    private let toggleBtn = RXButton(title: "", systemImage: "chevron.up", kind: .plain, size: .small)
    private let dirIcon = NSImageView()
    private let currentName = NSTextField.rxLabel("", font: .rxBody, color: .rxInk)
    private let progressBar = RXUsageBarView(height: 6)
    private let pctLabel = NSTextField.rxLabel("", font: .monospacedDigitSystemFont(ofSize: 12, weight: .semibold), color: .rxInk, alignment: .right)
    private let rateLabel = NSTextField.rxLabel("", font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular), color: .rxInkSecondary, alignment: .right)
    private let cancelBtn = RXButton(title: String(localized: "Cancel"), systemImage: "xmark.circle.fill", kind: .plain, size: .small, iconOnly: true)
    private let statusLabel = NSTextField.rxLabel("", font: .rxBody, color: .rxInkSecondary)
    private let clearBtn = RXButton(title: String(localized: "Clear"), kind: .bordered, size: .small)

    private var cancellables = Set<AnyCancellable>()
    private var runningJobCancellable: AnyCancellable?
    private weak var observedJob: TransferJob?

    override init(frame: NSRect) {
        listHeightConstraint = listScroll.heightAnchor.constraint(equalToConstant: 0)
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.rxSurface.cgColor

        let clip = RXFlippedClipView()
        clip.drawsBackground = false
        listScroll.contentView = clip
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.borderType = .noBorder
        listScroll.translatesAutoresizingMaskIntoConstraints = false

        let doc = RXFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        listStack.orientation = .vertical
        listStack.alignment = .width
        listStack.spacing = 0
        listStack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(listStack)
        listStack.rxPinEdges(to: doc)
        listScroll.documentView = doc
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
        ])

        toggleBtn.onAction = { [weak self] in
            guard let self else { return }
            self.expanded.toggle()
            self.toggleBtn.systemImage = self.expanded ? "chevron.down" : "chevron.up"
            self.rebuildUI()
        }
        clearBtn.onAction = { TransferQueue.shared.clearFinished() }
        cancelBtn.onAction = { [weak self] in
            if let job = self?.observedJob { TransferQueue.shared.cancel(job) }
        }
        dirIcon.contentTintColor = .rxAccent
        currentName.lineBreakMode = .byTruncatingMiddle
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true

        let summaryRow = NSStackView(views: [toggleBtn, dirIcon, currentName, progressBar, pctLabel, rateLabel, cancelBtn, statusLabel, NSView(), clearBtn])
        summaryRow.orientation = .horizontal
        summaryRow.alignment = .centerY
        summaryRow.spacing = RX.Space.s3
        summaryRow.translatesAutoresizingMaskIntoConstraints = false
        summaryBar.translatesAutoresizingMaskIntoConstraints = false
        summaryBar.addSubview(summaryRow)
        summaryRow.rxPinEdges(to: summaryBar, insets: NSEdgeInsets(top: 0, left: RX.Space.s4, bottom: 0, right: RX.Space.s4))

        addSubview(topLine)
        addSubview(listScroll)
        addSubview(summaryBar)
        NSLayoutConstraint.activate([
            topLine.topAnchor.constraint(equalTo: topAnchor),
            topLine.leadingAnchor.constraint(equalTo: leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: trailingAnchor),

            listScroll.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            listScroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            listHeightConstraint,

            summaryBar.topAnchor.constraint(equalTo: listScroll.bottomAnchor),
            summaryBar.leadingAnchor.constraint(equalTo: leadingAnchor),
            summaryBar.trailingAnchor.constraint(equalTo: trailingAnchor),
            summaryBar.bottomAnchor.constraint(equalTo: bottomAnchor),
            summaryBar.heightAnchor.constraint(equalToConstant: 44),
        ])

        TransferQueue.shared.onFinish = { job in
            NotificationCenter.default.post(name: .transferFinished, object: job)
            TransferNotifier.finished(job)
        }
        TransferQueue.shared.$jobs
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildUI() }
            .store(in: &cancellables)
        rebuildUI()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func rebuildUI() {
        let jobs = TransferQueue.shared.jobs
        isHidden = jobs.isEmpty
        guard !jobs.isEmpty else {
            listHeightConstraint.constant = 0
            return
        }

        toggleBtn.titleText = String(localized: "Transfers (\(jobs.count))")
        let running = jobs.first { $0.state == .running }

        if running !== observedJob {
            runningJobCancellable?.cancel()
            observedJob = running
            if let running {
                runningJobCancellable = running.objectWillChange
                    .throttle(for: .milliseconds(100), scheduler: DispatchQueue.main, latest: true)
                    .sink { [weak self, weak running] _ in
                        guard let self, let running else { return }
                        self.updateProgress(running)
                    }
            }
        }

        if let running {
            dirIcon.isHidden = false
            currentName.isHidden = false
            progressBar.isHidden = false
            pctLabel.isHidden = false
            rateLabel.isHidden = false
            cancelBtn.isHidden = false
            statusLabel.isHidden = true
            clearBtn.isHidden = true
            updateProgress(running)
        } else {
            dirIcon.isHidden = true
            currentName.isHidden = true
            progressBar.isHidden = true
            pctLabel.isHidden = true
            rateLabel.isHidden = true
            cancelBtn.isHidden = true
            statusLabel.isHidden = false
            clearBtn.isHidden = false
            statusLabel.stringValue = jobs.contains { $0.state == .failed }
                ? String(localized: "Some transfers failed")
                : String(localized: "All done")
        }

        for sub in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        if expanded {
            for job in jobs.reversed() {
                listStack.addArrangedSubview(makeJobRow(job))
                listStack.addArrangedSubview(RXHairlineView())
            }
            listHeightConstraint.constant = min(220, CGFloat(jobs.count) * 51)
        } else {
            listHeightConstraint.constant = 0
        }
    }

    private func updateProgress(_ job: TransferJob) {
        dirIcon.image = RXIcon.nsImage(job.direction == .download ? "arrow.down" : "arrow.up", pointSize: 11, weight: .bold)
        currentName.stringValue = job.currentFile.isEmpty ? job.title : job.currentFile
        progressBar.setFraction(job.fraction, color: .rxAccent)
        pctLabel.stringValue = "\(Int(job.fraction * 100))%"
        var rateText = RXFormat.rateString(Double(job.bytesPerSecond))
        if let left = job.secondsLeft { rateText += " · \(RXFormat.duration(left))" }
        rateLabel.stringValue = rateText
    }

    private func makeJobRow(_ job: TransferJob) -> NSView {
        let wrap = NSView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.heightAnchor.constraint(equalToConstant: 50).isActive = true

        let icon = NSImageView()
        let sym: String
        let col: NSColor
        switch job.state {
        case .done: sym = "checkmark.circle.fill"; col = .rxSuccess
        case .failed: sym = "exclamationmark.triangle.fill"; col = .rxDanger
        case .cancelled: sym = "xmark.circle"; col = .rxAccent
        default: sym = job.direction == .download ? "arrow.down.circle" : "arrow.up.circle"; col = .rxAccent
        }
        icon.image = RXIcon.nsImage(sym, pointSize: 15)
        icon.contentTintColor = col

        let title = NSTextField.rxLabel(job.title, font: .rxBody, color: .rxInk)
        let subText: String
        switch job.state {
        case .queued: subText = String(localized: "Waiting")
        case .running: subText = String(localized: "\(RXFormat.bytesString(Double(job.doneBytes))) of \(RXFormat.bytesString(Double(job.totalBytes))) · \(RXFormat.rateString(Double(job.bytesPerSecond)))")
        case .done: subText = String(localized: "Done · \(RXFormat.bytesString(Double(job.totalBytes))) into \(job.destination)")
        case .failed: subText = job.error ?? String(localized: "Failed")
        case .cancelled: subText = String(localized: "Cancelled")
        }
        let sub = NSTextField.rxLabel(subText, font: .rxHelp, color: job.error == nil ? .rxInkSecondary : .rxDanger)
        let textCol = NSStackView(views: [title, sub])
        textCol.orientation = .vertical
        textCol.alignment = .leading
        textCol.spacing = 2

        var views: [NSView] = [icon, textCol, NSView()]
        if job.state == .running || job.state == .queued {
            views.append(RXButton(title: String(localized: "Cancel"), kind: .bordered, size: .small) { TransferQueue.shared.cancel(job) })
        } else if job.state == .failed || job.state == .cancelled {
            views.append(RXButton(title: String(localized: "Retry"), kind: .bordered, size: .small) { TransferQueue.shared.retry(job) })
        }
        let row = NSStackView(views: views)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = RX.Space.s3
        row.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(row)
        row.rxPinEdges(to: wrap, insets: NSEdgeInsets(top: 0, left: RX.Space.s4, bottom: 0, right: RX.Space.s4))
        return wrap
    }
}

enum FileTransferSessionActions {
    @MainActor
    static func close(_ context: FileTransferContext) {
        if context.isProgressRunning || !TransferQueue.shared.active.isEmpty {
            Dialogs.requiresConfirmation(
                message: String(localized: "Close the file transfer on \(context.machine.name)?"),
                informative: String(localized: "A transfer is still running and will be interrupted."),
                confirmTitle: String(localized: "Close"),
                destructive: true
            ) { confirmed in
                if confirmed { FileTransferManager.shared.end(for: context.id) }
            }
        } else {
            FileTransferManager.shared.end(for: context.id)
        }
    }
}

@MainActor
enum TransferNotifier {
    private static var asked = false

    static func finished(_ job: TransferJob) {
        guard !Mac.isFrontmost, job.state != .cancelled else { return }
        let center = UNUserNotificationCenter.current()
        let content = UNMutableNotificationContent()
        switch job.state {
        case .done:
            content.title = job.direction == .download ? String(localized: "Download finished") : String(localized: "Upload finished")
            content.body = job.title
        default:
            content.title = String(localized: "Transfer failed")
            content.body = [job.title, job.error].compactMap { $0 }.joined(separator: "\n")
        }
        content.sound = .default
        let request = UNNotificationRequest(identifier: job.id.uuidString, content: content, trigger: nil)
        if asked {
            center.add(request) { _ in }
        } else {
            asked = true
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                if granted { center.add(request) { _ in } }
            }
        }
    }
}
