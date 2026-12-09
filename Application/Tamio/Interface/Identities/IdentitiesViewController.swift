//
//  IdentitiesViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit Identities page (grouped NSTableView + inline detail editor)
//  and native IdentityEditorSheetController for creating new SSH keys.
//

import AppKit
import Combine
import TamioDesign
import TamioModule

enum IdentityActions {
    static func duplicate(_ id: RDIdentity.ID) {
        var copy = TamioStore.shared.identityGroup[id]
        guard copy.hasCredentials else { return }
        copy.id = UUID()
        copy.name = copy.displayName + " copy"
        TamioStore.shared.identityGroup.insert(copy)
    }

    static func delete(_ id: RDIdentity.ID) {
        let store = TamioStore.shared
        let identity = store.identityGroup[id]
        let users = store.machineGroup.machines.filter { $0.associatedIdentity == id.uuidString }.count
        Dialogs.requiresConfirmation(
            message: String(localized: "Delete identity \(identity.displayName)?"),
            informative: users > 0
                ? (users == 1 ? String(localized: "1 server uses it and will try automatic identities instead.") : String(localized: "\(users) servers use it and will try automatic identities instead."))
                : String(localized: "Its password and keys are removed from Tamio."),
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            guard confirmed else { return }
            store.identityGroup.delete(id)
        }
    }
}

struct IdentityDraft: Equatable {
    enum Method: Hashable { case key, agent, password }

    var name = ""
    var group = ""
    var method: Method = .key
    var password = ""
    var privateKey = ""
    var publicKey = ""
    var comment = ""
    var automatic = false
    var agentSocket = ""

    init() {}

    init(_ identity: RDIdentity) {
        name = identity.name
        group = identity.group
        method = identity.usesAgent ? .agent : (identity.privateKey.isEmpty && !identity.password.isEmpty ? .password : .key)
        agentSocket = identity.agentSocket ?? ""
        password = identity.password
        privateKey = identity.privateKey
        publicKey = identity.publicKey
        comment = identity.comment
        automatic = identity.authenticAutomatically
    }

    var trimmedPrivateKey: String { privateKey.trimmingCharacters(in: .whitespacesAndNewlines) }

    var problem: String? {
        switch method {
        case .password:
            return password.isEmpty ? String(localized: "Type the password.") : nil
        case .agent:
            return nil
        case .key:
            if trimmedPrivateKey.isEmpty { return String(localized: "Paste or load the private key.") }
            if !trimmedPrivateKey.contains("PRIVATE KEY") {
                return trimmedPrivateKey.hasPrefix("ssh-") || trimmedPrivateKey.hasPrefix("ecdsa-")
                    ? String(localized: "That is a public key. The private key starts with -----BEGIN … PRIVATE KEY-----.")
                    : String(localized: "This does not look like a private key: it starts with -----BEGIN … PRIVATE KEY-----.")
            }
            return nil
        }
    }

    var isValid: Bool { problem == nil }

    func apply(to identity: RDIdentity) -> RDIdentity {
        var result = identity
        result.name = name.trimmingCharacters(in: .whitespaces)
        result.group = group
        result.agentSocket = method == .agent ? agentSocket.trimmingCharacters(in: .whitespaces) : nil
        switch method {
        case .password:
            result.password = password; result.privateKey = ""; result.publicKey = ""
        case .agent:
            result.password = ""; result.privateKey = ""
            result.publicKey = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        case .key:
            result.password = password
            result.privateKey = trimmedPrivateKey + "\n"
            result.publicKey = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        result.comment = comment
        result.authenticAutomatically = automatic
        return result
    }

    func differs(from identity: RDIdentity) -> Bool {
        let edited = apply(to: identity)
        return edited.name != identity.name || edited.group != identity.group || edited.password != identity.password
            || edited.privateKey != identity.privateKey || edited.publicKey != identity.publicKey
            || edited.agentSocket != identity.agentSocket || edited.comment != identity.comment
            || edited.authenticAutomatically != identity.authenticAutomatically
    }
}

// MARK: - Identities Page

@MainActor
final class IdentitiesViewController: NSViewController, TamioPageController, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row { case header(String), identity(RDIdentity) }

    private let titleLabel = NSTextField.rxLabel(String(localized: "Identities"), font: .rxPageTitle, color: .rxInk)
    private let splitRow = NSView()
    private let listCard = RXCardView()
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let detailHost = NSView()
    private var emptyCard: RXCardView?

    private var detailForm: IdentityDetailPanel?
    private var searchText = ""
    private var rows: [Row] = []
    private var selectedID: RDIdentity.ID?
    private var cancellables = Set<AnyCancellable>()

    var toolbarPrimaryAction: TamioPrimaryAction? {
        TamioPrimaryAction(String(localized: "New Key"), systemImage: "plus") { [weak self] in
            self?.presentNewKeySheet()
        }
    }

    var toolbarSearchConfig: TamioSearchConfig? {
        TamioSearchConfig(placeholder: String(localized: "Search identities"), initialText: searchText) { [weak self] text in
            self?.searchText = text
            self?.reloadList()
        }
    }

    override func loadView() {
        let root = RXFlippedView()
        self.view = root

        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.style = .plain
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.selectionHighlightStyle = .regular
        tableView.dataSource = self
        tableView.delegate = self
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ident"))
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

        listCard.translatesAutoresizingMaskIntoConstraints = false
        listCard.addSubview(scrollView)
        scrollView.rxPinEdges(to: listCard, insets: NSEdgeInsets(top: RX.Space.s2, left: RX.Space.s2, bottom: RX.Space.s2, right: RX.Space.s2))
        listCard.widthAnchor.constraint(equalToConstant: 320).isActive = true

        detailHost.translatesAutoresizingMaskIntoConstraints = false

        splitRow.translatesAutoresizingMaskIntoConstraints = false
        splitRow.addSubview(listCard)
        splitRow.addSubview(detailHost)
        NSLayoutConstraint.activate([
            listCard.topAnchor.constraint(equalTo: splitRow.topAnchor),
            listCard.leadingAnchor.constraint(equalTo: splitRow.leadingAnchor),
            listCard.bottomAnchor.constraint(equalTo: splitRow.bottomAnchor),

            detailHost.topAnchor.constraint(equalTo: splitRow.topAnchor),
            detailHost.leadingAnchor.constraint(equalTo: listCard.trailingAnchor, constant: RX.Space.s4),
            detailHost.trailingAnchor.constraint(equalTo: splitRow.trailingAnchor),
            detailHost.bottomAnchor.constraint(equalTo: splitRow.bottomAnchor),
        ])

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(titleLabel)
        root.addSubview(splitRow)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: MainWindow.toolbarHeight + RX.Space.s3),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s6),

            splitRow.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: RX.Space.s5),
            splitRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s6),
            splitRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s6),
            splitRow.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s6),
        ])

        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(50), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.reloadList() }
            .store(in: &cancellables)

        reloadList()
    }

    private func presentNewKeySheet() {
        SheetPresenter.presentController(size: CGSize(width: 540, height: 600)) { [weak self] dismiss in
            IdentityEditorSheetController { created in
                dismiss()
                if let created {
                    self?.selectedID = created
                    self?.reloadList()
                }
            }
        }
    }

    private func reloadList() {
        let all = TamioStore.shared.identityGroup.shared
        emptyCard?.removeFromSuperview()
        emptyCard = nil

        if all.isEmpty {
            splitRow.isHidden = true
            let card = RXCardView()
            let empty = RXEmptyStateView(
                icon: "person",
                title: String(localized: "No identities yet"),
                message: String(localized: "SSH keys you can use on any server, as any user."),
                primaryTitle: String(localized: "New Key"),
                primaryAction: { [weak self] in self?.presentNewKeySheet() }
            )
            empty.translatesAutoresizingMaskIntoConstraints = false
            card.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(empty)
            empty.rxPinEdges(to: card)
            view.addSubview(card)
            NSLayoutConstraint.activate([
                card.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: RX.Space.s5),
                card.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: RX.Space.s6),
                card.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -RX.Space.s6),
                card.heightAnchor.constraint(equalToConstant: 240),
            ])
            emptyCard = card
            return
        }

        splitRow.isHidden = false
        let key = searchText.lowercased()
        let filtered = key.isEmpty ? all : all.filter {
            $0.name.lowercased().contains(key) || $0.group.lowercased().contains(key) || $0.comment.lowercased().contains(key)
        }
        let groupNames = Set(filtered.map(\.group)).sorted { lhs, rhs in
            if lhs.isEmpty { return false }
            if rhs.isEmpty { return true }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        var next: [Row] = []
        for g in groupNames {
            if !g.isEmpty { next.append(.header(g)) }
            let items = filtered.filter { $0.group == g }.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            for item in items { next.append(.identity(item)) }
        }
        rows = next
        tableView.reloadData()

        if selectedID == nil || !all.contains(where: { $0.id == selectedID }) {
            selectedID = filtered.first?.id
        }
        if let sel = selectedID, let idx = rows.firstIndex(where: { if case let .identity(i) = $0 { return i.id == sel }; return false }) {
            tableView.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
        }
        showDetail(for: selectedID)
    }

    private func showDetail(for id: RDIdentity.ID?) {
        if detailForm?.identityID == id, id != nil { return }
        detailForm?.commitIfValid()
        detailHost.subviews.forEach { $0.removeFromSuperview() }
        detailForm = nil

        guard let id, TamioStore.shared.identityGroup.shared.contains(where: { $0.id == id }) else {
            let card = RXCardView()
            let empty = RXEmptyStateView(icon: "person", title: String(localized: "Select an identity"), message: "")
            empty.translatesAutoresizingMaskIntoConstraints = false
            card.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(empty)
            empty.rxPinEdges(to: card)
            detailHost.addSubview(card)
            card.rxPinEdges(to: detailHost)
            return
        }

        let panel = IdentityDetailPanel(identityID: id)
        panel.translatesAutoresizingMaskIntoConstraints = false
        detailHost.addSubview(panel)
        panel.rxPinEdges(to: detailHost)
        detailForm = panel
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in _: NSTableView) -> Int { rows.count }

    func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { return 24 }
        return 44
    }

    func tableView(_: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .identity = rows[row] { return true }
        return false
    }

    func tableViewSelectionDidChange(_: Notification) {
        let idx = tableView.selectedRow
        guard rows.indices.contains(idx), case let .identity(ident) = rows[idx] else { return }
        selectedID = ident.id
        showDetail(for: ident.id)
    }

    func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
        RXTableRowView(insetX: 4, insetY: 1, cornerRadius: RX.Radius.md)
    }

    func tableView(_ tableView: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .header(name):
            let lbl = NSTextField.rxCapsLabel(name)
            let wrap = NSView()
            lbl.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(lbl)
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 8),
                lbl.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -2),
            ])
            return wrap

        case let .identity(ident):
            let id = NSUserInterfaceItemIdentifier("identCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: self) as? IdentityListCellView) ?? {
                let c = IdentityListCellView()
                c.identifier = id
                return c
            }()
            cell.configure(ident)
            return cell
        }
    }
}

extension IdentitiesViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard rows.indices.contains(row), case let .identity(ident) = rows[row] else { return }
        menu.addItem(RXMenuItem(title: String(localized: "Duplicate")) { IdentityActions.duplicate(ident.id) })
        let copy = RXMenuItem(title: String(localized: "Copy Public Key")) { Dialogs.sendPasteboard(str: ident.publicKey) }
        copy.isEnabled = !ident.publicKey.isEmpty
        menu.addItem(copy)
        menu.addItem(.separator())
        menu.addItem(RXMenuItem(title: String(localized: "Delete…"), destructive: true) { IdentityActions.delete(ident.id) })
    }
}

private final class IdentityListCellView: NSView {
    private let icon = RXSymbolTileView(systemImage: "key", size: 26, tinted: true)
    private let nameLabel = NSTextField.rxLabel("", font: .rxBodyStrong, color: .rxInk)
    private let subLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary)

    override init(frame: NSRect) {
        super.init(frame: frame)
        nameLabel.lineBreakMode = .byTruncatingTail
        subLabel.lineBreakMode = .byTruncatingTail
        addSubview(icon)
        addSubview(nameLabel)
        addSubview(subLabel)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(_ identity: RDIdentity) {
        icon.configure(systemImage: identity.usesAgent ? "person.badge.key" : "key", tinted: true)
        nameLabel.stringValue = identity.displayName
        let kind: String
        if identity.usesAgent { kind = identity.agentName ?? String(localized: "SSH agent") }
        else if let alg = identity.keyAlgorithm { kind = alg.uppercased() }
        else if !identity.privateKey.isEmpty { kind = String(localized: "SSH key") }
        else { kind = String(localized: "Password") }
        subLabel.stringValue = [kind, identity.comment].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    override func layout() {
        super.layout()
        icon.frame = NSRect(x: 8, y: (bounds.height - 26) / 2, width: 26, height: 26)
        let tx: CGFloat = 42
        let tw = max(10, bounds.width - tx - 8)
        nameLabel.frame = NSRect(x: tx, y: 22, width: tw, height: 16)
        subLabel.frame = NSRect(x: tx, y: 6, width: tw, height: 14)
    }
}

// MARK: - Reusable Native Identity Form

@MainActor
final class IdentityFormView: RXFlippedView, NSTextViewDelegate {
    var draft: IdentityDraft {
        didSet { onDraftChange?(draft) }
    }

    var onDraftChange: ((IdentityDraft) -> Void)?

    private let allowsPassword: Bool
    private let savedPrivateKey: Bool
    private var showsSecret = false
    private var agentKeys: [SSHAgentKeys.Key] = []

    private let stack = NSStackView()
    private let nameField = RXStyledTextField(placeholder: String(localized: "Deploy key"))
    private let groupField = RXStyledTextField(placeholder: String(localized: "Default"))
    private let methodStrip = RXTabStrip<IdentityDraft.Method>()

    // Key mode views
    private let keyModeStack = NSStackView()
    private let sealedRow = NSView()
    private let sealedLabel = NSTextField.rxLabel("", font: .rxBody, color: .rxInk)
    private let privateKeyWrap = NSView()
    private let privateKeyTextView = NSTextView()
    private let publicKeyTextView = NSTextView()
    private let copyPubBtn = RXButton(title: String(localized: "Copy"), kind: .bordered, size: .small)
    private let passphraseSecure = RXStyledTextField(placeholder: String(localized: "None"), secure: true)
    private let passphrasePlain = RXStyledTextField(placeholder: String(localized: "None"), secure: false)

    // Agent mode views
    private let agentModeStack = NSStackView()
    private let agentPopUp = NSPopUpButton()
    private let socketField = RXStyledTextField(placeholder: "~/.ssh/agent.sock", monospaced: true)
    private let socketFormRow: RXFormFieldView
    private let agentKeyPopUp = NSPopUpButton()
    private let agentProblemLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxDanger, wraps: true)

    // Password mode
    private let passwordModeField: RXFormFieldView
    private let passwordSecure = RXStyledTextField(placeholder: String(localized: "Required"), secure: true)

    private let commentField = RXStyledTextField(placeholder: String(localized: "Optional"))
    private let errorLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxDanger, wraps: true)

    init(draft: IdentityDraft, isSaved: Bool) {
        self.draft = draft
        self.allowsPassword = (draft.method == .password)
        self.savedPrivateKey = isSaved && !draft.privateKey.isEmpty
        self.socketFormRow = RXFormFieldView(label: String(localized: "Socket"), control: socketField)
        self.passwordModeField = RXFormFieldView(label: String(localized: "Password"), control: passwordSecure)
        super.init(frame: .zero)
        buildUI()
        syncFromDraft()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func reset(to next: IdentityDraft) {
        draft = next
        syncFromDraft()
    }

    private func buildUI() {
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false

        nameField.onChange = { [weak self] in self?.draft.name = $0 }
        groupField.onChange = { [weak self] in self?.draft.group = $0 }
        let nameGroupRow = NSStackView(views: [
            RXFormFieldView(label: String(localized: "Name"), control: nameField),
            RXFormFieldView(label: String(localized: "Group"), control: groupField),
        ])
        nameGroupRow.orientation = .horizontal
        nameGroupRow.distribution = .fillEqually
        nameGroupRow.spacing = RX.Space.s4

        var opts: [RXTabStrip<IdentityDraft.Method>.Option] = [
            .init(.key, String(localized: "SSH key")),
            .init(.agent, String(localized: "SSH agent")),
        ]
        if allowsPassword { opts.append(.init(.password, String(localized: "Password"))) }
        methodStrip.setOptions(opts, selection: draft.method, animated: false)
        methodStrip.onSelect = { [weak self] method in
            self?.draft.method = method
            self?.updateModeVisibility()
            if method == .agent { self?.refreshAgentKeys() }
        }
        let methodField = RXFormFieldView(label: String(localized: "Authentication"), control: methodStrip)

        buildKeyMode()
        buildAgentMode()

        passwordSecure.onChange = { [weak self] in self?.draft.password = $0 }
        commentField.onChange = { [weak self] in self?.draft.comment = $0 }
        let commentForm = RXFormFieldView(label: String(localized: "Comment"), control: commentField)

        for v: NSView in [nameGroupRow, methodField, keyModeStack, agentModeStack, passwordModeField, commentForm, errorLabel] {
            stack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        addSubview(stack)
        stack.rxPinEdges(to: self)
    }

    private func buildKeyMode() {
        keyModeStack.orientation = .vertical
        keyModeStack.alignment = .leading
        keyModeStack.spacing = 12

        // Sealed key box
        sealedRow.wantsLayer = true
        sealedRow.layer?.cornerRadius = RX.Radius.lg
        sealedRow.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        sealedRow.translatesAutoresizingMaskIntoConstraints = false
        sealedRow.heightAnchor.constraint(equalToConstant: 40).isActive = true
        let lockIcon = NSImageView()
        lockIcon.image = RXIcon.nsImage("lock.fill", pointSize: 12)
        lockIcon.contentTintColor = .rxInkSecondary
        let dots = NSTextField.rxLabel("••••••", font: .rxCode, color: .rxInkSecondary)
        let replaceBtn = RXButton(title: String(localized: "Replace…"), kind: .bordered, size: .small) { [weak self] in
            self?.replacePrivateKey()
        }
        let sRow = NSStackView(views: [lockIcon, dots, sealedLabel, NSView(), replaceBtn])
        sRow.orientation = .horizontal
        sRow.alignment = .centerY
        sRow.spacing = RX.Space.s2
        sRow.translatesAutoresizingMaskIntoConstraints = false
        sealedRow.addSubview(sRow)
        sRow.rxPinEdges(to: sealedRow, insets: NSEdgeInsets(top: 0, left: RX.Space.s3, bottom: 0, right: RX.Space.s3))

        // Editable private key box
        let privScroll = makeCodeTextView(privateKeyTextView, height: 110)
        let loadPrivBtn = RXButton(title: String(localized: "Load from File…"), kind: .bordered, size: .small) { [weak self] in
            self?.loadKeyFile { text in
                self?.draft.privateKey = text
                self?.privateKeyTextView.string = text
                self?.updateKeyVisibility()
            }
        }
        let genBtn = RXButton(title: String(localized: "Generate Ed25519 Key"), kind: .bordered, size: .small) { [weak self] in
            self?.generateEd25519()
        }
        let privBtns = NSStackView(views: [loadPrivBtn, genBtn, NSView()])
        privBtns.orientation = .horizontal
        privBtns.spacing = RX.Space.s2
        let privCol = NSStackView(views: [privScroll, privBtns])
        privCol.orientation = .vertical
        privCol.alignment = .width
        privCol.spacing = RX.Space.s2
        privCol.translatesAutoresizingMaskIntoConstraints = false
        privateKeyWrap.translatesAutoresizingMaskIntoConstraints = false
        privateKeyWrap.addSubview(privCol)
        privCol.rxPinEdges(to: privateKeyWrap)

        let privField = RXFormFieldView(
            label: String(localized: "Private key"),
            help: String(localized: "Ed25519, RSA and ECDSA keys work, in OpenSSH or PEM format."),
            control: NSStackView(views: [sealedRow, privateKeyWrap]).configuredVertical()
        )

        // Public key
        let pubScroll = makeCodeTextView(publicKeyTextView, height: 54)
        let loadPubBtn = RXButton(title: String(localized: "Load from File…"), kind: .bordered, size: .small) { [weak self] in
            self?.loadKeyFile { text in
                self?.draft.publicKey = text
                self?.publicKeyTextView.string = text
            }
        }
        copyPubBtn.onAction = { [weak self] in
            if let pk = self?.draft.publicKey, !pk.isEmpty { Dialogs.sendPasteboard(str: pk) }
        }
        let pubBtns = NSStackView(views: [loadPubBtn, copyPubBtn, NSView()])
        pubBtns.orientation = .horizontal
        pubBtns.spacing = RX.Space.s2
        let pubField = RXFormFieldView(
            label: String(localized: "Public key"),
            help: String(localized: "Goes in the server's ~/.ssh/authorized_keys. Optional for signing in."),
            control: NSStackView(views: [pubScroll, pubBtns]).configuredVertical()
        )

        // Passphrase
        passphraseSecure.onChange = { [weak self] in self?.draft.password = $0 }
        passphrasePlain.onChange = { [weak self] in self?.draft.password = $0 }
        passphrasePlain.isHidden = true
        let toggleEye = RXButton(title: String(localized: "Show"), systemImage: "eye", kind: .plain, iconOnly: true) { [weak self] in
            guard let self else { return }
            self.showsSecret.toggle()
            self.passphraseSecure.isHidden = self.showsSecret
            self.passphrasePlain.isHidden = !self.showsSecret
            if self.showsSecret { self.passphrasePlain.text = self.draft.password } else { self.passphraseSecure.text = self.draft.password }
        }
        let passRow = NSStackView(views: [passphraseSecure, passphrasePlain, toggleEye])
        passRow.orientation = .horizontal
        passRow.spacing = RX.Space.s1
        let passField = RXFormFieldView(label: String(localized: "Passphrase"), control: passRow)

        for v in [privField, pubField, passField] {
            keyModeStack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: keyModeStack.widthAnchor).isActive = true
        }
    }

    private func buildAgentMode() {
        agentModeStack.orientation = .vertical
        agentModeStack.alignment = .leading
        agentModeStack.spacing = 12

        agentPopUp.addItems(withTitles: [
            String(localized: "System agent (SSH_AUTH_SOCK)"),
            "1Password",
            String(localized: "Other socket"),
        ])
        agentPopUp.target = self
        agentPopUp.action = #selector(agentKindChanged)
        let agentField = RXFormFieldView(label: String(localized: "Agent"), control: agentPopUp)

        socketField.onChange = { [weak self] in
            self?.draft.agentSocket = $0
            self?.refreshAgentKeys()
        }

        agentKeyPopUp.target = self
        agentKeyPopUp.action = #selector(agentKeyChanged)
        let refreshBtn = RXButton(title: String(localized: "Refresh"), kind: .bordered, size: .small) { [weak self] in
            self?.refreshAgentKeys()
        }
        let keyRow = NSStackView(views: [agentKeyPopUp, refreshBtn])
        keyRow.orientation = .horizontal
        keyRow.spacing = RX.Space.s2
        let keyField = RXFormFieldView(label: String(localized: "Key"), control: keyRow)

        for v: NSView in [agentField, socketFormRow, keyField, agentProblemLabel] {
            agentModeStack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: agentModeStack.widthAnchor).isActive = true
        }
    }

    private func makeCodeTextView(_ tv: NSTextView, height: CGFloat) -> NSScrollView {
        tv.isEditable = true
        tv.isSelectable = true
        tv.isRichText = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.font = .rxCode
        tv.textColor = .rxInk
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 6, height: 6)
        tv.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = RX.Radius.lg
        scroll.layer?.cornerCurve = .continuous
        scroll.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
        scroll.layer?.borderWidth = 0.5
        scroll.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
        return scroll
    }

    func textDidChange(_ notification: Notification) {
        guard let tv = notification.object as? NSTextView else { return }
        if tv === privateKeyTextView {
            draft.privateKey = tv.string
            updateErrorUI()
        } else if tv === publicKeyTextView {
            draft.publicKey = tv.string
            copyPubBtn.isHidden = draft.publicKey.isEmpty
        }
    }

    private func syncFromDraft() {
        nameField.text = draft.name
        groupField.text = draft.group
        methodStrip.setSelection(draft.method, animated: false)
        privateKeyTextView.string = draft.privateKey
        publicKeyTextView.string = draft.publicKey
        passphraseSecure.text = draft.password
        passphrasePlain.text = draft.password
        passwordSecure.text = draft.password
        commentField.text = draft.comment

        if draft.agentSocket.isEmpty {
            agentPopUp.selectItem(at: 0)
            socketFormRow.isHidden = true
        } else if draft.agentSocket == RDIdentity.onePasswordAgentSocket {
            agentPopUp.selectItem(at: 1)
            socketFormRow.isHidden = true
        } else {
            agentPopUp.selectItem(at: 2)
            socketField.text = draft.agentSocket
            socketFormRow.isHidden = false
        }

        updateModeVisibility()
        if draft.method == .agent { refreshAgentKeys() }
    }

    private func updateModeVisibility() {
        keyModeStack.isHidden = (draft.method != .key)
        agentModeStack.isHidden = (draft.method != .agent)
        passwordModeField.isHidden = (draft.method != .password)
        updateKeyVisibility()
        updateErrorUI()
    }

    private func updateKeyVisibility() {
        let hasKey = !draft.privateKey.isEmpty
        sealedRow.isHidden = !hasKey
        privateKeyWrap.isHidden = hasKey
        if hasKey {
            let alg = RDIdentity.keyAlgorithm(publicKey: draft.publicKey, privateKey: draft.privateKey)
            sealedLabel.stringValue = alg.map { $0 == "ed25519" ? "Ed25519" : $0.uppercased() } ?? String(localized: "Private key")
        }
        copyPubBtn.isHidden = draft.publicKey.isEmpty
    }

    private func updateErrorUI() {
        if let prob = draft.problem, !(draft.method == .key && draft.trimmedPrivateKey.isEmpty) {
            errorLabel.stringValue = prob
            errorLabel.isHidden = false
        } else {
            errorLabel.isHidden = true
        }
    }

    private func replacePrivateKey() {
        let clear = { [weak self] in
            guard let self else { return }
            self.draft.privateKey = ""
            self.draft.publicKey = ""
            self.draft.password = ""
            self.privateKeyTextView.string = ""
            self.publicKeyTextView.string = ""
            self.passphraseSecure.text = ""
            self.passphrasePlain.text = ""
            self.updateKeyVisibility()
        }
        guard savedPrivateKey else { return clear() }
        Dialogs.requiresConfirmation(
            message: String(localized: "Replace this private key?"),
            informative: String(localized: "The saved key is discarded when you save."),
            confirmTitle: String(localized: "Replace"),
            destructive: true
        ) { confirmed in
            if confirmed { MainActor.assumeIsolated { clear() } }
        }
    }

    private func generateEd25519() {
        window?.makeFirstResponder(nil)
        let comment = draft.name.isEmpty ? "tamio" : draft.name.replacingOccurrences(of: " ", with: "-")
        let pair = SSHKeyGenerator.ed25519(comment: comment)
        draft.privateKey = pair.privateKey
        draft.publicKey = pair.publicKey
        draft.password = ""
        if draft.name.isEmpty { draft.name = "Ed25519 key" }
        syncFromDraft()
    }

    private func loadKeyFile(completion: @escaping (String) -> Void) {
        Mac.openPanel(
            message: nil, prompt: nil, directory: URL(fileURLWithPath: "\(NSHomeDirectory())/.ssh/"),
            canChooseFiles: true, canChooseDirectories: false, allowsMultipleSelection: false,
            canCreateDirectories: false, showsHiddenFiles: true
        ) { urls in
            guard let url = urls.first else { return }
            guard let data = try? Data(contentsOf: url), let str = String(data: data, encoding: .utf8) else {
                Dialogs.presentError(with: String(localized: "The file could not be read as text."))
                return
            }
            completion(str.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    @objc private func agentKindChanged() {
        switch agentPopUp.indexOfSelectedItem {
        case 0:
            draft.agentSocket = ""
            socketFormRow.isHidden = true
        case 1:
            draft.agentSocket = RDIdentity.onePasswordAgentSocket
            socketFormRow.isHidden = true
        default:
            if draft.agentSocket.isEmpty || draft.agentSocket == RDIdentity.onePasswordAgentSocket {
                draft.agentSocket = "~/.ssh/agent.sock"
            }
            socketField.text = draft.agentSocket
            socketFormRow.isHidden = false
        }
        refreshAgentKeys()
    }

    @objc private func agentKeyChanged() {
        draft.publicKey = (agentKeyPopUp.selectedItem?.representedObject as? String) ?? ""
    }

    private func refreshAgentKeys() {
        let socket = draft.agentSocket.isEmpty ? nil : draft.agentSocket
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                self.agentKeys = try await SSHAgentKeys.list(socket: socket)
                self.agentProblemLabel.stringValue = self.agentKeys.isEmpty ? String(localized: "The agent holds no keys yet.") : ""
                self.agentProblemLabel.isHidden = !self.agentKeys.isEmpty
            } catch {
                self.agentKeys = []
                self.agentProblemLabel.stringValue = error.localizedDescription
                self.agentProblemLabel.isHidden = false
            }
            self.rebuildAgentKeyPopUp()
        }
    }

    private func rebuildAgentKeyPopUp() {
        agentKeyPopUp.removeAllItems()
        agentKeyPopUp.addItem(withTitle: String(localized: "Any key the agent holds"))
        agentKeyPopUp.lastItem?.representedObject = ""
        for k in agentKeys {
            agentKeyPopUp.addItem(withTitle: k.title)
            agentKeyPopUp.lastItem?.representedObject = k.line
        }
        if !draft.publicKey.isEmpty, !agentKeys.contains(where: { $0.line == draft.publicKey }),
           let saved = SSHAgentKeys.Key(line: draft.publicKey)
        {
            agentKeyPopUp.addItem(withTitle: "\(saved.title) (\(String(localized: "not in the agent now")))")
            agentKeyPopUp.lastItem?.representedObject = draft.publicKey
        }
        if let idx = agentKeyPopUp.itemArray.firstIndex(where: { ($0.representedObject as? String) == draft.publicKey }) {
            agentKeyPopUp.selectItem(at: idx)
        }
    }
}

private extension NSStackView {
    func configuredVertical() -> NSStackView {
        orientation = .vertical
        alignment = .width
        spacing = RX.Space.s2
        return self
    }
}

// MARK: - Detail Panel beside List

@MainActor
private final class IdentityDetailPanel: RXCardView {
    let identityID: RDIdentity.ID
    private let form: IdentityFormView
    private let revertBtn = RXButton(title: String(localized: "Revert"), kind: .bordered)
    private let saveBtn = RXButton(title: String(localized: "Save"), kind: .primary)

    private var original: RDIdentity { TamioStore.shared.identityGroup[identityID] }

    init(identityID: RDIdentity.ID) {
        self.identityID = identityID
        let orig = TamioStore.shared.identityGroup[identityID]
        self.form = IdentityFormView(draft: IdentityDraft(orig), isSaved: true)
        super.init(cornerRadius: RX.Radius.card, glassy: true)

        let usedBy = TamioStore.shared.machineGroup.machines.filter { $0.associatedIdentity == identityID.uuidString }.map(\.name)
        let usageText: String
        if usedBy.isEmpty {
            usageText = String(localized: "Not used by any server")
        } else {
            let shown = usedBy.prefix(4).joined(separator: ", ")
            let extra = usedBy.count > 4 ? " " + String(localized: "and \(usedBy.count - 4) more") : ""
            usageText = String(localized: "Used by \(shown)\(extra)")
        }
        let usageLabel = NSTextField.rxLabel(usageText, font: .rxHelp, color: .rxInkSecondary, wraps: true)
        let moreBtn = RXButton(title: String(localized: "More"), systemImage: "ellipsis", kind: .plain, iconOnly: true)
        moreBtn.onAction = { [weak moreBtn] in
            guard let moreBtn else { return }
            let m = NSMenu()
            m.addItem(RXMenuItem(title: String(localized: "Duplicate")) { IdentityActions.duplicate(identityID) })
            m.addItem(.separator())
            m.addItem(RXMenuItem(title: String(localized: "Delete…"), destructive: true) { IdentityActions.delete(identityID) })
            m.popUp(positioning: nil, at: NSPoint(x: 0, y: moreBtn.bounds.height + 2), in: moreBtn)
        }
        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        headerSpacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let headerRow = NSStackView(views: [usageLabel, headerSpacer, moreBtn])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY

        revertBtn.onAction = { [weak self] in
            guard let self else { return }
            self.form.reset(to: IdentityDraft(self.original))
            self.updateButtons()
        }
        saveBtn.onAction = { [weak self] in
            guard let self else { return }
            TamioStore.shared.identityGroup.insert(self.form.draft.apply(to: self.original))
            self.updateButtons()
        }
        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        footerSpacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let footerRow = NSStackView(views: [footerSpacer, revertBtn, saveBtn])
        footerRow.orientation = .horizontal
        footerRow.spacing = RX.Space.s2

        let scroll = NSScrollView()
        let clip = RXFlippedClipView()
        clip.drawsBackground = false
        scroll.contentView = clip
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let doc = RXFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        let col = NSStackView(views: [headerRow, form, footerRow])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = RX.Space.s4
        col.translatesAutoresizingMaskIntoConstraints = false
        for item: NSView in [headerRow, form, footerRow] {
            item.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
        }
        doc.addSubview(col)
        scroll.documentView = doc
        addSubview(scroll)
        scroll.rxPinEdges(to: self)

        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            col.topAnchor.constraint(equalTo: doc.topAnchor, constant: RX.Space.s4),
            col.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s4),
            col.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s4),
            col.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s4),
        ])

        form.onDraftChange = { [weak self] _ in self?.updateButtons() }
        updateButtons()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func commitIfValid() {
        let store = TamioStore.shared
        guard store.identityGroup.identities.contains(where: { $0.id == identityID }),
              form.draft.differs(from: original),
              form.draft.isValid else { return }
        store.identityGroup.insert(form.draft.apply(to: original))
    }

    private func updateButtons() {
        let dirty = form.draft.differs(from: original)
        revertBtn.isEnabled = dirty
        saveBtn.isEnabled = dirty && form.draft.isValid
    }
}

// MARK: - New Key Sheet (Pure AppKit)

@MainActor
final class IdentityEditorSheetController: NSViewController {
    private let onComplete: (RDIdentity.ID?) -> Void
    private let form = IdentityFormView(draft: IdentityDraft(), isSaved: false)
    private let addBtn = RXButton(title: String(localized: "Add Key"), kind: .primary)

    init(onComplete: @escaping (RDIdentity.ID?) -> Void) {
        self.onComplete = onComplete
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.rxSurface.cgColor
        self.view = root

        let title = NSTextField.rxLabel(String(localized: "New SSH Key"), font: .rxSheetTitle, color: .rxInk)
        let header = NSView()
        title.translatesAutoresizingMaskIntoConstraints = false
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(title)
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 52),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: RX.Space.s5),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])

        let scroll = NSScrollView()
        let clip = RXFlippedClipView()
        clip.drawsBackground = false
        scroll.contentView = clip
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let doc = RXFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        form.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(form)
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            form.topAnchor.constraint(equalTo: doc.topAnchor, constant: RX.Space.s4),
            form.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s5),
            form.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s5),
            form.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s4),
        ])

        let cancelBtn = RXButton(title: String(localized: "Cancel"), kind: .bordered) { [weak self] in
            self?.onComplete(nil)
        }
        addBtn.isEnabled = form.draft.isValid
        addBtn.onAction = { [weak self] in
            guard let self, self.form.draft.isValid else { return }
            var base = RDIdentity(lastRecentUsed: Date(timeIntervalSince1970: 0))
            base = self.form.draft.apply(to: base)
            TamioStore.shared.identityGroup.insert(base)
            self.onComplete(base.id)
        }
        form.onDraftChange = { [weak self] draft in
            self?.addBtn.isEnabled = draft.isValid
        }

        let footer = NSStackView(views: [NSView(), cancelBtn, addBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = RX.Space.s2
        footer.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXHairlineView()
        let botLine = RXHairlineView()
        root.addSubview(header)
        root.addSubview(topLine)
        root.addSubview(scroll)
        root.addSubview(botLine)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topLine.topAnchor.constraint(equalTo: header.bottomAnchor),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: botLine.topAnchor),
            botLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            botLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            botLine.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s3),
            footer.heightAnchor.constraint(equalToConstant: 44),
        ])
    }
}
