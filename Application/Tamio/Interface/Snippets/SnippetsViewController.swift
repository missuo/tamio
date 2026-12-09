//
//  SnippetsViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit Snippets page (NSCollectionView card grid + group tabs),
//  native SnippetEditorViewController, and native BatchRunViewController
//  (NSTableView server status list + persistent Ghostty terminal output views).
//

import AppKit
import Combine
import TamioDesign
import TamioModule
import TamioTerminal

let snippetSymbolChoices = [
    "terminal", "chevron.left.forwardslash.chevron.right", "arrow.clockwise", "power",
    "trash", "externaldrive", "cpu", "memorychip", "network", "globe", "lock", "key",
    "shippingbox", "hammer", "wrench.and.screwdriver", "doc.text", "folder", "clock",
    "bolt", "flame", "ladybug", "chart.bar", "server.rack", "magnifyingglass",
]

enum SnippetActions {
    @MainActor
    static func run(_ id: RDSnippet.ID) {
        let snippet = TamioStore.shared.snippetGroup[id]
        guard !snippet.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            Dialogs.presentError(with: String(localized: "This snippet has no command to run."))
            return
        }
        ServerPickerPanel.present(
            title: "Run \(snippet.name)",
            lead: "Servers need an identity set.",
            confirmTitle: "Run",
            allowsMany: true
        ) { machines in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                SheetPresenter.presentController(size: CGSize(width: 820, height: 470)) { dismiss in
                    BatchRunViewController(snippet: snippet, machines: machines, onClose: dismiss)
                }
            }
        }
    }

    static func duplicate(_ id: RDSnippet.ID) {
        var copy = TamioStore.shared.snippetGroup[id]
        copy.id = UUID()
        copy.name += " copy"
        TamioStore.shared.snippetGroup.insert(copy)
    }

    static func delete(_ id: RDSnippet.ID) {
        let snippet = TamioStore.shared.snippetGroup[id]
        Dialogs.requiresConfirmation(
            message: snippet.name.isEmpty ? String(localized: "Delete this snippet?") : String(localized: "Delete \(snippet.name)?"),
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            if confirmed { TamioStore.shared.snippetGroup.delete(id) }
        }
    }
}

// MARK: - Snippets Grid Page

@MainActor
final class SnippetsViewController: NSViewController, TamioPageController, NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout {
    private let titleLabel = NSTextField.rxLabel(String(localized: "Snippets"), font: .rxPageTitle, color: .rxInk)
    private let scrollView = NSScrollView()
    private let collectionView = NSCollectionView()
    private let flowLayout = RXResponsiveGridFlowLayout(minItemWidth: 280, itemHeight: 172)
    private let groupStrip = RXTabStrip<String?>()
    private var emptyCard: RXCardView?

    private var searchText = ""
    private var groupFilter: String?
    private var snippets: [RDSnippet] = []
    private var cancellables = Set<AnyCancellable>()
    private var lastGridWidth: CGFloat = 0

    private static let itemID = NSUserInterfaceItemIdentifier("SnippetCardItem")

    var toolbarLeadingView: NSView? {
        rebuildGroupTabs()
        return groupStrip.isHidden ? nil : groupStrip
    }

    var toolbarPrimaryAction: TamioPrimaryAction? {
        TamioPrimaryAction(String(localized: "New Snippet"), systemImage: "plus") { [weak self] in
            self?.presentEditor(nil)
        }
    }

    var toolbarSearchConfig: TamioSearchConfig? {
        TamioSearchConfig(placeholder: String(localized: "Search snippets"), initialText: searchText) { [weak self] text in
            self?.searchText = text
            self?.reloadData()
        }
    }

    override func loadView() {
        let root = RXFlippedView()
        self.view = root

        groupStrip.onSelect = { [weak self] filter in
            self?.groupFilter = filter
            self?.reloadData()
        }

        flowLayout.minimumInteritemSpacing = RX.Space.s4
        flowLayout.minimumLineSpacing = RX.Space.s4
        flowLayout.sectionInset = NSEdgeInsets(top: 0, left: 0, bottom: RX.Space.s6, right: 0)

        collectionView.collectionViewLayout = flowLayout
        collectionView.isSelectable = false
        collectionView.backgroundColors = [.clear]
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(SnippetCardItem.self, forItemWithIdentifier: Self.itemID)

        scrollView.documentView = collectionView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(titleLabel)
        root.addSubview(scrollView)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: MainWindow.toolbarHeight + RX.Space.s3),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s6),

            scrollView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: RX.Space.s5),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s6),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s6),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])

        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in
                guard let self else { return }
                let hadTabs = !self.groupStrip.isHidden
                self.rebuildGroupTabs()
                if hadTabs != !self.groupStrip.isHidden, AppRouter.shared.route == .snippets {
                    MainWindowController.shared.rebuildToolbar(for: self)
                }
                self.reloadData()
            }
            .store(in: &cancellables)

        reloadData()
    }

    private func rebuildGroupTabs() {
        let names = Set(TamioStore.shared.snippetGroup.snippets.map(\.group)).filter { !$0.isEmpty }.sorted()
        guard !names.isEmpty else {
            groupStrip.isHidden = true
            groupFilter = nil
            return
        }
        groupStrip.isHidden = false
        if let g = groupFilter, !names.contains(g) { groupFilter = nil }
        var opts: [RXTabStrip<String?>.Option] = [.init(nil, String(localized: "All"))]
        opts += names.map { .init($0, $0) }
        groupStrip.setOptions(opts, selection: groupFilter, animated: false)
    }

    private func reloadData() {
        let all = TamioStore.shared.snippetGroup.snippets
        var list = all
        if let groupFilter { list = list.filter { $0.group == groupFilter } }
        if !searchText.isEmpty { list = list.filter { $0.isQualifiedForSearch(text: searchText) } }
        snippets = list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        emptyCard?.removeFromSuperview()
        emptyCard = nil

        if all.isEmpty {
            scrollView.isHidden = true
            showEmpty(
                icon: "chevron.left.forwardslash.chevron.right",
                title: String(localized: "No snippets yet"),
                actionTitle: String(localized: "New Snippet"),
                action: { [weak self] in self?.presentEditor(nil) }
            )
        } else if snippets.isEmpty {
            scrollView.isHidden = true
            showEmpty(icon: "magnifyingglass", title: String(localized: "No matches"), actionTitle: nil, action: nil)
        } else {
            scrollView.isHidden = false
            collectionView.reloadData()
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

    private func presentEditor(_ id: RDSnippet.ID?) {
        SheetPresenter.presentController(size: CGSize(width: 560, height: 560)) { dismiss in
            SnippetEditorViewController(snippetID: id, onClose: dismiss)
        }
    }

    func collectionView(_: NSCollectionView, numberOfItemsInSection _: Int) -> Int { snippets.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: Self.itemID, for: indexPath) as! SnippetCardItem
        let snippet = snippets[indexPath.item]
        item.configure(
            snippet: snippet,
            onRun: { SnippetActions.run(snippet.id) },
            onEdit: { [weak self] in self?.presentEditor(snippet.id) }
        )
        return item
    }
}

@MainActor
private final class SnippetCardItem: NSCollectionViewItem {
    private let card = SnippetCardView()
    override func loadView() { self.view = card }

    func configure(snippet: RDSnippet, onRun: @escaping () -> Void, onEdit: @escaping () -> Void) {
        card.configure(snippet: snippet, onRun: onRun, onEdit: onEdit)
    }
}

@MainActor
private final class SnippetCardView: RXCardView {
    private var snippetID: RDSnippet.ID?
    private var snippetCode = ""
    private var onRun: (() -> Void)?
    private var onEdit: (() -> Void)?

    private let tile = RXSymbolTileView(systemImage: "terminal", size: 28, tinted: true)
    private let nameLabel = NSTextField.rxLabel("", font: .rxBodyStrong, color: .rxInk)
    private let groupTag = RXTagView("")
    private let commentLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary)
    private let codeBox = NSView()
    private let codeLabel = NSTextField.rxLabel("", font: .rxCode, color: .rxTerminalForeground, wraps: true)
    private let runBtn = RXButton(title: String(localized: "Run…"), systemImage: "play.fill", kind: .bordered, size: .small, tracksHover: false)
    private let editBtn = RXButton(title: String(localized: "Edit"), kind: .plain, size: .small, tracksHover: false)

    init() {
        super.init(cornerRadius: RX.Radius.card, glassy: true)
        nameLabel.lineBreakMode = .byTruncatingTail
        commentLabel.lineBreakMode = .byTruncatingTail
        codeBox.wantsLayer = true
        codeBox.layer?.cornerRadius = RX.Radius.md
        codeBox.layer?.cornerCurve = .continuous
        codeBox.layer?.backgroundColor = NSColor.rxTerminalBackground.cgColor
        codeLabel.maximumNumberOfLines = 3
        codeLabel.lineBreakMode = .byTruncatingTail

        runBtn.onAction = { [weak self] in self?.onRun?() }
        editBtn.onAction = { [weak self] in self?.onEdit?() }

        codeBox.addSubview(codeLabel)
        for sub: NSView in [tile, nameLabel, groupTag, commentLabel, codeBox, runBtn, editBtn] {
            addSubview(sub)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(snippet: RDSnippet, onRun: @escaping () -> Void, onEdit: @escaping () -> Void) {
        snippetID = snippet.id
        snippetCode = snippet.code
        self.onRun = onRun
        self.onEdit = onEdit
        tile.configure(systemImage: snippet.getSFAvatar(), tinted: true)
        nameLabel.stringValue = snippet.name.isEmpty ? String(localized: "Untitled") : snippet.name
        if !snippet.group.isEmpty {
            groupTag.configure(snippet.group)
            groupTag.isHidden = false
        } else {
            groupTag.isHidden = true
        }
        commentLabel.stringValue = snippet.comment
        commentLabel.isHidden = snippet.comment.isEmpty
        codeLabel.stringValue = snippet.code.trimmingCharacters(in: .whitespacesAndNewlines)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let pad: CGFloat = RX.Space.s4
        tile.frame = NSRect(x: pad, y: pad, width: 28, height: 28)

        let tagW: CGFloat = groupTag.isHidden ? 0 : groupTag.intrinsicContentSize.width + 6
        if !groupTag.isHidden {
            let ts = groupTag.intrinsicContentSize
            groupTag.frame = NSRect(x: bounds.width - pad - ts.width, y: pad + 4, width: ts.width, height: ts.height)
        }
        let tx = pad + 36
        let tw = max(20, bounds.width - tx - pad - tagW)
        nameLabel.frame = NSRect(x: tx, y: pad, width: tw, height: 17)
        if !commentLabel.isHidden {
            commentLabel.frame = NSRect(x: tx, y: pad + 18, width: max(20, bounds.width - tx - pad), height: 14)
        }

        let codeY: CGFloat = pad + 40
        let footerH: CGFloat = RX.smallControlHeight + pad
        let codeH = max(44, bounds.height - codeY - footerH - RX.Space.s2)
        codeBox.frame = NSRect(x: pad, y: codeY, width: bounds.width - pad * 2, height: codeH)
        codeLabel.frame = codeBox.bounds.insetBy(dx: 8, dy: 6)

        let fy = bounds.height - pad - RX.smallControlHeight
        let rw = runBtn.intrinsicContentSize.width
        let ew = editBtn.intrinsicContentSize.width
        runBtn.frame = NSRect(x: bounds.width - pad - rw, y: fy, width: rw, height: RX.smallControlHeight)
        editBtn.frame = NSRect(x: runBtn.frame.minX - RX.Space.s2 - ew, y: fy, width: ew, height: RX.smallControlHeight)
    }

    override func menu(for _: NSEvent) -> NSMenu? {
        guard let id = snippetID else { return nil }
        let m = NSMenu()
        m.addItem(RXMenuItem(title: String(localized: "Run…")) { SnippetActions.run(id) })
        m.addItem(RXMenuItem(title: String(localized: "Edit…")) { [weak self] in self?.onEdit?() })
        m.addItem(RXMenuItem(title: String(localized: "Duplicate")) { SnippetActions.duplicate(id) })
        m.addItem(RXMenuItem(title: String(localized: "Copy Command")) { Dialogs.sendPasteboard(str: self.snippetCode) })
        m.addItem(.separator())
        m.addItem(RXMenuItem(title: String(localized: "Delete…"), destructive: true) { SnippetActions.delete(id) })
        return m
    }
}

// MARK: - Snippet Editor Sheet (Pure AppKit)

@MainActor
final class SnippetEditorViewController: NSViewController, NSTextViewDelegate {
    private let snippetID: RDSnippet.ID?
    private let onClose: () -> Void

    private var symbol = "terminal"
    private let nameField = RXStyledTextField(placeholder: "Restart nginx")
    private let groupField = RXStyledTextField(placeholder: String(localized: "Default"))
    private let commentField = RXStyledTextField(placeholder: String(localized: "Optional"))
    private let commandTextView = NSTextView()
    private let saveBtn = RXButton(title: "", kind: .primary)
    private var symbolButtons: [(String, RXButton)] = []

    init(snippetID: RDSnippet.ID?, onClose: @escaping () -> Void) {
        self.snippetID = snippetID
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.rxSurface.cgColor
        self.view = root

        let isNew = (snippetID == nil)
        let title = NSTextField.rxLabel(isNew ? String(localized: "New Snippet") : String(localized: "Edit Snippet"), font: .rxSheetTitle, color: .rxInk)
        let header = NSView()
        title.translatesAutoresizingMaskIntoConstraints = false
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(title)
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 52),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: RX.Space.s5),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])

        // Load values
        if let snippetID {
            let read = TamioStore.shared.snippetGroup[snippetID]
            nameField.text = read.name
            groupField.text = read.group
            commentField.text = read.comment
            commandTextView.string = read.code
            symbol = read.getSFAvatar()
        } else {
            commandTextView.string = "#!/bin/bash\n"
        }

        nameField.onChange = { [weak self] _ in self?.updateSaveState() }
        let nameGroup = NSStackView(views: [
            RXFormFieldView(label: String(localized: "Name"), control: nameField),
            RXFormFieldView(label: String(localized: "Group"), control: groupField),
        ])
        nameGroup.orientation = .horizontal
        nameGroup.distribution = .fillEqually
        nameGroup.spacing = RX.Space.s4

        // Symbol grid (2 rows x 12)
        let choices = snippetSymbolChoices.contains(symbol) ? snippetSymbolChoices : [symbol] + snippetSymbolChoices.dropLast()
        let gridStack = NSStackView()
        gridStack.orientation = .vertical
        gridStack.spacing = 4
        for rowIdx in 0 ..< 2 {
            let row = NSStackView()
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 4
            for colIdx in 0 ..< 12 {
                let idx = rowIdx * 12 + colIdx
                guard choices.indices.contains(idx) else { continue }
                let sym = choices[idx]
                let btn = RXButton(title: sym, systemImage: sym, kind: sym == symbol ? .primary : .plain, size: .regular, iconOnly: true) { [weak self] in
                    self?.selectSymbol(sym)
                }
                btn.toolTip = sym
                symbolButtons.append((sym, btn))
                row.addArrangedSubview(btn)
            }
            gridStack.addArrangedSubview(row)
        }
        let symBox = NSView()
        symBox.wantsLayer = true
        symBox.layer?.cornerRadius = RX.Radius.lg
        symBox.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        gridStack.translatesAutoresizingMaskIntoConstraints = false
        symBox.addSubview(gridStack)
        gridStack.rxPinEdges(to: symBox, insets: NSEdgeInsets(top: RX.Space.s2, left: RX.Space.s2, bottom: RX.Space.s2, right: RX.Space.s2))
        let iconField = RXFormFieldView(label: String(localized: "Icon"), control: symBox)

        // Command editor on terminal background
        commandTextView.isEditable = true
        commandTextView.isSelectable = true
        commandTextView.isRichText = false
        commandTextView.isAutomaticQuoteSubstitutionEnabled = false
        commandTextView.isAutomaticDashSubstitutionEnabled = false
        commandTextView.font = .rxCode
        commandTextView.textColor = .rxTerminalForeground
        commandTextView.insertionPointColor = .rxTerminalCursor
        commandTextView.drawsBackground = false
        commandTextView.textContainerInset = NSSize(width: 8, height: 8)
        let cmdScroll = NSScrollView()
        cmdScroll.documentView = commandTextView
        cmdScroll.hasVerticalScroller = true
        cmdScroll.autohidesScrollers = true
        cmdScroll.drawsBackground = false
        cmdScroll.wantsLayer = true
        cmdScroll.layer?.cornerRadius = RX.Radius.md
        cmdScroll.layer?.cornerCurve = .continuous
        cmdScroll.layer?.backgroundColor = NSColor.rxTerminalBackground.cgColor
        cmdScroll.translatesAutoresizingMaskIntoConstraints = false
        cmdScroll.heightAnchor.constraint(equalToConstant: 160).isActive = true
        let cmdField = RXFormFieldView(label: String(localized: "Command"), control: cmdScroll)

        let commentForm = RXFormFieldView(label: String(localized: "Comment"), control: commentField)

        let body = NSStackView(views: [nameGroup, iconField, cmdField, commentForm])
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 14
        body.translatesAutoresizingMaskIntoConstraints = false
        for v: NSView in [nameGroup, iconField, cmdField, commentForm] {
            v.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }

        // Footer
        var footerViews: [NSView] = []
        if let snippetID {
            footerViews.append(RXButton(title: String(localized: "Delete…"), kind: .bordered) { [weak self] in
                SnippetActions.delete(snippetID)
                self?.onClose()
            })
        }
        footerViews.append(NSView())
        footerViews.append(RXButton(title: String(localized: "Cancel"), kind: .bordered, action: onClose))
        saveBtn.titleText = isNew ? String(localized: "Create") : String(localized: "Save")
        saveBtn.onAction = { [weak self] in self?.save() }
        footerViews.append(saveBtn)
        let footer = NSStackView(views: footerViews)
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = RX.Space.s2
        footer.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXHairlineView()
        let botLine = RXHairlineView()
        root.addSubview(header)
        root.addSubview(topLine)
        root.addSubview(body)
        root.addSubview(botLine)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topLine.topAnchor.constraint(equalTo: header.bottomAnchor),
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

        updateSaveState()
    }

    private func selectSymbol(_ sym: String) {
        symbol = sym
        for (name, btn) in symbolButtons {
            btn.kind = (name == sym) ? .primary : .plain
        }
    }

    private func updateSaveState() {
        saveBtn.isEnabled = !nameField.text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func save() {
        let store = TamioStore.shared
        var target = snippetID.map { store.snippetGroup[$0] } ?? RDSnippet(name: "", group: "", code: "", comment: "")
        target.name = nameField.text.trimmingCharacters(in: .whitespaces)
        target.group = groupField.text
        target.code = commandTextView.string
        target.comment = commentField.text
        target.setSFAvatar(sfSymbol: symbol)
        store.snippetGroup.insert(target)
        onClose()
    }
}

// MARK: - Batch Run Sheet (Pure AppKit)

@MainActor
final class BatchRunViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let snippet: RDSnippet
    private let machines: [RDMachine.ID]
    private let onClose: () -> Void
    private let context: BatchSnippetExecContext

    private let tableView = NSTableView()
    private let outputHost = NSView()
    private let progressBar = RXUsageBarView(height: 6)
    private let statusLabel = NSTextField.rxLabel("", font: .monospacedDigitSystemFont(ofSize: 13, weight: .regular), color: .rxInkSecondary)
    private let stopBtn = RXButton(title: String(localized: "Stop"), kind: .bordered)
    private let doneBtn = RXButton(title: String(localized: "Done"), kind: .primary)

    private var terminals: [RDMachine.ID: (id: UUID, term: TamioTerminalView, view: NSView)] = [:]
    private var selectedMachine: RDMachine.ID?
    nonisolated(unsafe) private var pollTimer: Timer?
    private var settled = false

    init(snippet: RDSnippet, machines: [RDMachine.ID], onClose: @escaping () -> Void) {
        self.snippet = snippet
        self.machines = machines
        self.onClose = onClose
        self.context = BatchSnippetExecContext(snippet: snippet, machines: machines)
        self.selectedMachine = machines.first
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit { pollTimer?.invalidate() }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.rxSurface.cgColor
        self.view = root

        let title = NSTextField.rxLabel(String(localized: "Run \(snippet.name)"), font: .rxSheetTitle, color: .rxInk)
        let header = NSView()
        title.translatesAutoresizingMaskIntoConstraints = false
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(title)
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 52),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: RX.Space.s5),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])

        // Left server list
        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.rowHeight = RX.tableRowHeight
        tableView.style = .plain
        tableView.dataSource = self
        tableView.delegate = self
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("srv"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let listScroll = NSScrollView()
        listScroll.documentView = tableView
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.autohidesScrollers = true
        listScroll.wantsLayer = true
        listScroll.layer?.cornerRadius = RX.Radius.lg
        listScroll.layer?.borderWidth = 1
        listScroll.layer?.borderColor = NSColor.rxHairline.cgColor
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listScroll.widthAnchor.constraint(equalToConstant: 220).isActive = true

        // Right terminal output container
        outputHost.wantsLayer = true
        outputHost.layer?.cornerRadius = RX.Radius.lg
        outputHost.layer?.masksToBounds = true
        outputHost.layer?.borderWidth = 1
        outputHost.layer?.borderColor = NSColor.rxHairline.cgColor
        outputHost.translatesAutoresizingMaskIntoConstraints = false

        for m in machines {
            let tv = TamioTerminalView()
            let v = tv.makeNativeContainerView()
            v.translatesAutoresizingMaskIntoConstraints = false
            outputHost.addSubview(v)
            v.rxPinEdges(to: outputHost)
            v.isHidden = (m != selectedMachine)
            terminals[m] = (UUID(), tv, v)
        }

        let mid = NSStackView(views: [listScroll, outputHost])
        mid.orientation = .horizontal
        mid.alignment = .top
        mid.spacing = RX.Space.s3
        mid.translatesAutoresizingMaskIntoConstraints = false
        listScroll.heightAnchor.constraint(equalTo: mid.heightAnchor).isActive = true
        outputHost.heightAnchor.constraint(equalTo: mid.heightAnchor).isActive = true

        progressBar.translatesAutoresizingMaskIntoConstraints = false

        stopBtn.onAction = { [weak self] in self?.context.stopAll() }
        doneBtn.onAction = { [weak self] in self?.handleDone() }
        let footer = NSStackView(views: [statusLabel, NSView(), stopBtn, doneBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = RX.Space.s2
        footer.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXHairlineView()
        let botLine = RXHairlineView()
        root.addSubview(header)
        root.addSubview(topLine)
        root.addSubview(mid)
        root.addSubview(progressBar)
        root.addSubview(botLine)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topLine.topAnchor.constraint(equalTo: header.bottomAnchor),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            mid.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: RX.Space.s4),
            mid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            mid.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
            mid.bottomAnchor.constraint(equalTo: progressBar.topAnchor, constant: -RX.Space.s3),

            progressBar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            progressBar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
            progressBar.bottomAnchor.constraint(equalTo: botLine.topAnchor, constant: -RX.Space.s4),

            botLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            botLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            botLine.bottomAnchor.constraint(equalTo: footer.topAnchor),

            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s3),
            footer.heightAnchor.constraint(equalToConstant: 44),
        ])

        if !machines.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        context.start()
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
        poll()
    }

    private func poll() {
        for (m, entry) in terminals {
            let incoming = context.requestBuffer(for: entry.id, machine: m)
            if !incoming.isEmpty { entry.term.write(incoming) }
        }
        guard !settled else { return }
        let done = context.safeAccessCompletedMachines.count
        let total = machines.count
        statusLabel.stringValue = String(localized: "\(done) of \(total) finished")
        progressBar.setFraction(total == 0 ? 1 : Double(done) / Double(total), color: .rxAccent)
        let isFinished = done >= total
        stopBtn.isHidden = isFinished
        tableView.reloadData()
        if let sel = selectedMachine, let idx = machines.firstIndex(of: sel) {
            tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        }
        if isFinished { settled = true }
    }

    private func handleDone() {
        if context.safeAccessCompletedMachines.count >= machines.count {
            pollTimer?.invalidate()
            onClose()
        } else {
            Dialogs.requiresConfirmation(
                message: String(localized: "Stop running \(snippet.name)?"),
                confirmTitle: String(localized: "Stop and Close"),
                destructive: true
            ) { [weak self] confirmed in
                guard confirmed else { return }
                MainActor.assumeIsolated {
                    self?.context.stopAll()
                    self?.pollTimer?.invalidate()
                    self?.onClose()
                }
            }
        }
    }

    func numberOfRows(in _: NSTableView) -> Int { machines.count }

    func tableViewSelectionDidChange(_: Notification) {
        let idx = tableView.selectedRow
        guard machines.indices.contains(idx) else { return }
        selectedMachine = machines[idx]
        for (m, entry) in terminals { entry.view.isHidden = (m != selectedMachine) }
    }

    func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
        RXTableRowView(insetX: 4, insetY: 1, cornerRadius: RX.Radius.md)
    }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard machines.indices.contains(row) else { return nil }
        let m = machines[row]
        let name = context.names[m] ?? String(localized: "Unknown server")
        let st = context.state(for: m)
        let statusText: String
        let statusColor: NSColor
        switch st {
        case .waiting: statusText = String(localized: "Waiting"); statusColor = .rxInkTertiary
        case let .running(since):
            statusText = String(format: "%.1f s", max(0, Date().timeIntervalSince(since)))
            statusColor = .rxAccent
        case let .done(dur):
            statusText = "✓ " + String(format: "%.1f s", max(0, dur))
            statusColor = .rxSuccess
        case let .failed(dur):
            statusText = "✕ " + String(format: "%.1f s", max(0, dur))
            statusColor = .rxDanger
        }
        let wrap = NSView()
        let nameL = NSTextField.rxLabel(name, font: .rxBody, color: .rxInk)
        nameL.lineBreakMode = .byTruncatingTail
        let stL = NSTextField.rxLabel(statusText, font: .monospacedDigitSystemFont(ofSize: 12, weight: .medium), color: statusColor)
        let rowStack = NSStackView(views: [nameL, NSView(), stL])
        rowStack.orientation = .horizontal
        rowStack.alignment = .centerY
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(rowStack)
        rowStack.rxPinEdges(to: wrap, insets: NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8))
        return wrap
    }
}
