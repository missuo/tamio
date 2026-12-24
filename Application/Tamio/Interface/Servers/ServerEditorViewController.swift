//
//  ServerEditorViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit New / Edit Server dialog matching ServerEditorDialog's full
//  feature set: Address, General (Label, Group + picker, Tags), SSH (Username,
//  Port), Credentials (Password / SSH key / None + Copy Public Key), Advanced
//  disclosure (SFTP start folder, Startup snippet, Comment, ProxyCommand,
//  Shell integration, Last banner), Save and live Connect verification.
//

import AppKit
import Combine
import NSRemoteShell
import TamioDesign
import TamioModule

extension Notification.Name {
    static let serverEditorWantsClose = Notification.Name("sb.moe.tamio.serverEditorWantsClose")
}

struct ServerDraft: Equatable {
    enum Credential: Hashable { case password, key, none }

    var address = ""
    var label = ""
    var group = ""
    var tags = ""
    var port = "22"
    var username = ""
    var credential: Credential = .password
    var password = ""
    var key: RDIdentity.ID?
    var startFolder = ""
    var startupSnippet: RDSnippet.ID?
    var comment = ""
    var proxyCommand = ""
    var shellIntegration = false
    /// The shell agent commands wrap in: "" (the default, `sh -c`), "cmd"
    /// or "powershell" for a Windows login.
    var agentShell = ""
    /// The encoding agent command output arrives in: an IANA name ("gbk",
    /// …) or "" (the default, UTF-8).
    var agentOutputEncoding = ""
}

@MainActor
final class ServerEditorViewController: NSViewController {
    private let target: ServerEditorTarget
    private var draft = ServerDraft()
    private var loaded = ServerDraft()
    private var banner = ""
    private var showsPassword = false
    private var showsAdvanced = false
    private var connecting = false

    private let card = RXCardView(cornerRadius: RX.Radius.card, glassy: false)
    private let scrollView = NSScrollView()
    private let bodyStack = NSStackView()

    // Address
    private let addressField = NSTextField()
    private let addressErrorLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxDanger, wraps: true)

    // General
    private let labelField = RXStyledTextField(placeholder: "prod-web-01")
    private let groupField = RXStyledTextField(placeholder: String(localized: "None"))
    private let groupMenuBtn = RXButton(title: String(localized: "Existing Groups"), systemImage: "chevron.down", kind: .bordered, iconOnly: true)
    private let tagsField = RXStyledTextField(placeholder: "prod, tokyo")

    // SSH
    private let usernameField = RXStyledTextField(placeholder: RDMachine.defaultUsername, monospaced: true)
    private let portField = RXStyledTextField(placeholder: "22", monospaced: true)
    private let portErrorLabel = NSTextField.rxLabel("1–65535", font: .rxHelp, color: .rxDanger)

    // Credentials
    private let credStrip = RXTabStrip<ServerDraft.Credential>()
    private let passwordRow = NSView()
    private let passwordSecureField = RXStyledTextField(placeholder: String(localized: "Required"), monospaced: true, secure: true)
    private let passwordPlainField = RXStyledTextField(placeholder: String(localized: "Required"), monospaced: true, secure: false)
    private let showPwdBtn = RXButton(title: String(localized: "Show"), systemImage: "eye", kind: .plain, iconOnly: true)
    private let passwordNote = NSTextField.rxLabel(String(localized: "Kept with this server only."), font: .rxHelp, color: .rxInkSecondary, wraps: true)

    private let keySectionStack = NSStackView()
    private let keyPopUp = NSPopUpButton()
    private let copyPubKeyBtn = RXButton(title: String(localized: "Copy Public Key"), kind: .bordered, size: .small)
    private let keyNote = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary, wraps: true)
    private let noneNote = NSTextField.rxLabel("", font: .rxHelp, color: .rxInkSecondary, wraps: true)
    private let credErrorLabel = NSTextField.rxLabel("", font: .rxHelp, color: .rxDanger, wraps: true)

    // Advanced
    private let advancedToggle = RXButton(title: String(localized: "Advanced"), systemImage: "chevron.right", kind: .plain, size: .small)
    private let advancedStack = NSStackView()
    private let startFolderField = RXStyledTextField(placeholder: String(localized: "Home folder"), monospaced: true)
    private let snippetPopUp = NSPopUpButton()
    private let commentField = RXStyledTextField(placeholder: String(localized: "Optional"))
    private let proxyField = RXStyledTextField(placeholder: "cloudflared access ssh --hostname %h", monospaced: true)
    private let agentShellPopUp = NSPopUpButton()
    private let agentShellHelp = NSTextField.rxLabel(String(localized: "Which shell agent commands run in. POSIX is `sh -c`, the default. A Windows server whose login shell is `cmd.exe` uses `cmd`, one running `powershell.exe` uses `powershell`. Commands the agent runs on this server follow the choice; the terminal and Files are not affected."), font: .rxHelp, color: .rxInkSecondary, wraps: true)
    private let agentEncodingPopUp = NSPopUpButton()
    private let agentEncodingHelp = NSTextField.rxLabel(String(localized: "The encoding this server's command output arrives in. The agent switches the console to the matching code page and decodes the output with it, so a Windows server printing in GBK is not garbled. UTF-8 is the default; the terminal and Files are not affected."), font: .rxHelp, color: .rxInkSecondary, wraps: true)
    private let shellIntegrationSwitch = NSSwitch()
    private let bannerField = RXValueFieldView("", placeholder: String(localized: "None"), monospaced: true)

    // Footer
    private let spinner = NSProgressIndicator()
    private let connectingLabel = NSTextField.rxLabel(String(localized: "Connecting…"), font: .rxBody, color: .rxInkSecondary)
    private let saveBtn = RXButton(title: String(localized: "Save"), kind: .bordered)
    private let connectBtn = RXButton(title: String(localized: "Connect"), kind: .primary)

    nonisolated(unsafe) private var closeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var keyMonitor: Any?
    private var storeCancellable: AnyCancellable?

    private var machineID: RDMachine.ID? { target.machine }
    private var isNew: Bool { machineID == nil }
    private var trimmedAddress: String { draft.address.trimmingCharacters(in: .whitespaces) }
    private var portIsValid: Bool { UInt16(draft.port).map { $0 > 0 } ?? false }
    private var canSave: Bool { !trimmedAddress.isEmpty && portIsValid }
    private var isDirty: Bool { draft != loaded }
    private var trimmedUsername: String {
        let t = draft.username.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? RDMachine.defaultUsername : t
    }

    private var availableKeys: [RDIdentity] {
        TamioStore.shared.identityGroup.shared.filter { !$0.privateKey.isEmpty || $0.usesAgent }
    }

    init(target: ServerEditorTarget) {
        self.target = target
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    override func loadView() {
        card.translatesAutoresizingMaskIntoConstraints = false
        self.view = card

        let header = buildHeader()
        let footer = buildFooter()
        buildBody()

        let topLine = RXHairlineView()
        let botLine = RXHairlineView()

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        header.translatesAutoresizingMaskIntoConstraints = false
        footer.translatesAutoresizingMaskIntoConstraints = false

        card.addSubview(header)
        card.addSubview(topLine)
        card.addSubview(scrollView)
        card.addSubview(botLine)
        card.addSubview(footer)

        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(equalToConstant: 540),
            card.heightAnchor.constraint(lessThanOrEqualToConstant: 740),
            card.heightAnchor.constraint(greaterThanOrEqualToConstant: 520),

            header.topAnchor.constraint(equalTo: card.topAnchor),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 52),

            topLine.topAnchor.constraint(equalTo: header.bottomAnchor),
            topLine.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: card.trailingAnchor),

            scrollView.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: botLine.topAnchor),

            botLine.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            botLine.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            botLine.bottomAnchor.constraint(equalTo: footer.topAnchor),

            footer.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 56),
        ])

        loadDraft()
        syncUIToDraft()

        closeObserver = NotificationCenter.default.addObserver(forName: .serverEditorWantsClose, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.requestClose() }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 { // Esc
                self.requestClose()
                return nil
            }
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "s" {
                self.saveAndClose()
                return nil
            }
            return event
        }
        storeCancellable = TamioStore.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildKeyAndSnippetMenus() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if isNew { view.window?.makeFirstResponder(addressField) }
    }

    // MARK: - Build UI

    private func buildHeader() -> NSView {
        let wrap = NSView()
        let title = NSTextField.rxLabel(isNew ? String(localized: "New Server") : String(localized: "Edit Server"), font: .rxSheetTitle, color: .rxInk)
        let close = RXButton(title: String(localized: "Close"), systemImage: "xmark", kind: .plain, iconOnly: true) { [weak self] in
            self?.requestClose()
        }
        close.toolTip = String(localized: "Close (Esc)")
        title.translatesAutoresizingMaskIntoConstraints = false
        close.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(title)
        wrap.addSubview(close)
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: RX.Space.s5),
            title.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            close.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -RX.Space.s5),
            close.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
        ])
        return wrap
    }

    private func buildFooter() -> NSView {
        let wrap = NSView()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isHidden = true
        connectingLabel.isHidden = true

        saveBtn.toolTip = String(localized: "Save without connecting (⌘S)")
        saveBtn.onAction = { [weak self] in self?.saveAndClose() }
        connectBtn.toolTip = String(localized: "Check the connection, save, and open a terminal (↩)")
        connectBtn.onAction = { [weak self] in self?.connect() }

        let row = NSStackView(views: [spinner, connectingLabel, NSView(), saveBtn, connectBtn])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = RX.Space.s2
        row.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(row)
        row.rxPinEdges(to: wrap, insets: NSEdgeInsets(top: 0, left: RX.Space.s5, bottom: 0, right: RX.Space.s5))
        return wrap
    }

    private func buildBody() {
        let clip = RXFlippedClipView()
        clip.drawsBackground = false
        scrollView.contentView = clip
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let doc = RXFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false

        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = RX.Space.s5
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        // Address
        let addrBox = NSView()
        addrBox.wantsLayer = true
        addrBox.layer?.cornerRadius = 10
        addrBox.layer?.cornerCurve = .continuous
        addrBox.layer?.backgroundColor = NSColor.rxSurfaceSunken.cgColor
        addrBox.translatesAutoresizingMaskIntoConstraints = false
        addrBox.heightAnchor.constraint(equalToConstant: 38).isActive = true

        addressField.isBordered = false
        addressField.drawsBackground = false
        addressField.focusRingType = .none
        addressField.font = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        addressField.textColor = .rxInk
        addressField.placeholderString = String(localized: "IP or hostname")
        addressField.delegate = self
        addressField.translatesAutoresizingMaskIntoConstraints = false
        addrBox.addSubview(addressField)
        NSLayoutConstraint.activate([
            addressField.leadingAnchor.constraint(equalTo: addrBox.leadingAnchor, constant: RX.Space.s3),
            addressField.trailingAnchor.constraint(equalTo: addrBox.trailingAnchor, constant: -RX.Space.s3),
            addressField.centerYAnchor.constraint(equalTo: addrBox.centerYAnchor),
        ])
        addressErrorLabel.isHidden = true
        let addrStack = makeVStack([addrBox, addressErrorLabel], spacing: 6)

        // General
        labelField.onChange = { [weak self] in self?.draft.label = $0 }
        groupField.onChange = { [weak self] in self?.draft.group = $0 }
        groupMenuBtn.onAction = { [weak self] in self?.popExistingGroupsMenu() }
        tagsField.onChange = { [weak self] in self?.draft.tags = $0 }
        let groupRowControl = makeHStack([groupField, groupMenuBtn], spacing: RX.Space.s1)
        let generalSec = makeSection(String(localized: "General"), rows: [
            makeLabeledRow(String(localized: "Label"), labelField),
            makeLabeledRow(String(localized: "Group"), groupRowControl),
            makeLabeledRow(String(localized: "Tags"), tagsField),
        ])

        // SSH
        usernameField.onChange = { [weak self] in
            self?.draft.username = $0
            self?.updateCredentialNotes()
        }
        portField.onChange = { [weak self] in
            self?.draft.port = $0
            self?.updateValidationUI()
        }
        portField.widthAnchor.constraint(equalToConstant: 80).isActive = true
        let portControl = makeHStack([portField, portErrorLabel, NSView()], spacing: RX.Space.s2)
        let sshSec = makeSection("SSH", rows: [
            makeLabeledRow(String(localized: "Username"), usernameField),
            makeLabeledRow(String(localized: "Port"), portControl),
        ])

        // Credentials
        credStrip.setOptions([
            .init(.password, String(localized: "Password")),
            .init(.key, String(localized: "SSH key")),
            .init(.none, String(localized: "None")),
        ], selection: .password, animated: false)
        credStrip.onSelect = { [weak self] cred in
            self?.draft.credential = cred
            self?.updateCredentialSectionVisibility()
        }

        passwordSecureField.onChange = { [weak self] in self?.draft.password = $0 }
        passwordPlainField.onChange = { [weak self] in self?.draft.password = $0 }
        passwordPlainField.isHidden = true
        showPwdBtn.onAction = { [weak self] in self?.togglePasswordVisibility() }
        let pwdInputStack = makeHStack([passwordSecureField, passwordPlainField, showPwdBtn], spacing: RX.Space.s1)
        let pwdRowWrapped = makeLabeledRow(String(localized: "Password"), pwdInputStack)
        let pwdGroup = makeVStack([pwdRowWrapped, makeIndented(passwordNote)], spacing: RX.Space.s2)
        passwordRow.translatesAutoresizingMaskIntoConstraints = false
        passwordRow.addSubview(pwdGroup)
        pwdGroup.rxPinEdges(to: passwordRow)

        keyPopUp.target = self
        keyPopUp.action = #selector(keyPopUpChanged)
        let newKeyBtn = RXButton(title: String(localized: "New Key…"), kind: .bordered) { [weak self] in
            self?.openNewKeySheet()
        }
        let keyPickerRow = makeLabeledRow(String(localized: "Key"), makeHStack([keyPopUp, newKeyBtn], spacing: RX.Space.s2))
        copyPubKeyBtn.onAction = { [weak self] in
            guard let id = self?.draft.key else { return }
            Dialogs.sendPasteboard(str: TamioStore.shared.identityGroup[id].publicKey)
        }
        let keyNoteRow = makeIndented(makeHStack([keyNote, copyPubKeyBtn], spacing: RX.Space.s2))
        keySectionStack.orientation = .vertical
        keySectionStack.alignment = .leading
        keySectionStack.spacing = RX.Space.s2
        keySectionStack.addArrangedSubview(keyPickerRow)
        keySectionStack.addArrangedSubview(keyNoteRow)
        keyPickerRow.widthAnchor.constraint(equalTo: keySectionStack.widthAnchor).isActive = true
        keyNoteRow.widthAnchor.constraint(equalTo: keySectionStack.widthAnchor).isActive = true

        let noneNoteWrapped = makeIndented(noneNote)
        let credErrorWrapped = makeIndented(credErrorLabel)
        credErrorLabel.isHidden = true

        let credSec = makeSection(String(localized: "Credentials"), rows: [
            makeLabeledRow(String(localized: "Sign in with"), makeHStack([credStrip, NSView()])),
            passwordRow,
            keySectionStack,
            noneNoteWrapped,
            credErrorWrapped,
        ])

        // Advanced
        advancedToggle.onAction = { [weak self] in
            guard let self else { return }
            self.showsAdvanced.toggle()
            self.advancedStack.isHidden = !self.showsAdvanced
            self.advancedToggle.systemImage = self.showsAdvanced ? "chevron.down" : "chevron.right"
        }
        startFolderField.onChange = { [weak self] in self?.draft.startFolder = $0 }
        snippetPopUp.target = self
        snippetPopUp.action = #selector(snippetPopUpChanged)
        commentField.onChange = { [weak self] in self?.draft.comment = $0 }
        proxyField.onChange = { [weak self] in self?.draft.proxyCommand = $0 }
        agentShellPopUp.target = self
        agentShellPopUp.action = #selector(agentShellChanged)
        agentEncodingPopUp.target = self
        agentEncodingPopUp.action = #selector(agentEncodingChanged)
        shellIntegrationSwitch.controlSize = .small
        shellIntegrationSwitch.target = self
        shellIntegrationSwitch.action = #selector(shellIntegrationToggled)

        advancedStack.orientation = .vertical
        advancedStack.alignment = .leading
        advancedStack.spacing = RX.Space.s3
        let advRows: [NSView] = [
            makeLabeledRow(String(localized: "SFTP start folder"), startFolderField),
            makeLabeledRow(String(localized: "Startup snippet"), snippetPopUp),
            makeLabeledRow(String(localized: "Comment"), commentField),
            makeLabeledRow(String(localized: "Proxy command"), proxyField),
            makeIndented(NSTextField.rxLabel(String(localized: "The connection goes through this command instead of directly to the address. %h is the address and %p the port. Leave empty to connect directly."), font: .rxHelp, color: .rxInkSecondary, wraps: true)),
            makeLabeledRow(String(localized: "Shell integration"), makeHStack([shellIntegrationSwitch, NSView()])),
            makeIndented(NSTextField.rxLabel(String(localized: "Files follows the terminal's folder. Each new terminal types a line that has bash, zsh or fish tell Tamio its folder at every prompt; nothing is changed on the server."), font: .rxHelp, color: .rxInkSecondary, wraps: true)),
            makeLabeledRow(String(localized: "Agent shell"), makeHStack([agentShellPopUp, NSView()])),
            makeIndented(agentShellHelp),
            makeLabeledRow(String(localized: "Agent output encoding"), makeHStack([agentEncodingPopUp, NSView()])),
            makeIndented(agentEncodingHelp),
        ]
        for r in advRows {
            advancedStack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: advancedStack.widthAnchor).isActive = true
        }
        if !isNew {
            let bannerRow = makeLabeledRow(String(localized: "Last banner"), bannerField)
            advancedStack.addArrangedSubview(bannerRow)
            bannerRow.widthAnchor.constraint(equalTo: advancedStack.widthAnchor).isActive = true
        }
        let advSection = makeVStack([advancedToggle, advancedStack], spacing: RX.Space.s3)

        for section in [addrStack, generalSec, sshSec, credSec, advSection] {
            bodyStack.addArrangedSubview(section)
            section.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
        }

        doc.addSubview(bodyStack)
        scrollView.documentView = doc
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: clip.topAnchor),
            doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
            bodyStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: RX.Space.s5),
            bodyStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s5),
            bodyStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s5),
            bodyStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s5),
        ])
    }

    private func makeVStack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = spacing
        for v in views { v.widthAnchor.constraint(equalTo: s.widthAnchor).isActive = true }
        return s
    }

    private func makeHStack(_ views: [NSView], spacing: CGFloat = RX.Space.s2) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = spacing
        return s
    }

    private func makeSection(_ title: String, rows: [NSView]) -> NSView {
        let header = NSTextField.rxCapsLabel(title)
        return makeVStack([header] + rows, spacing: RX.Space.s3)
    }

    private func makeLabeledRow(_ title: String, _ control: NSView) -> NSView {
        let label = NSTextField.rxLabel(title, font: .rxBody, color: .rxInkSecondary)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: 110).isActive = true
        let row = makeHStack([label, control], spacing: RX.Space.s3)
        return row
    }

    private func makeIndented(_ view: NSView) -> NSView {
        let wrap = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: wrap.topAnchor),
            view.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 110 + RX.Space.s3),
            view.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
        ])
        return wrap
    }

    // MARK: - Data Loading & Sync

    private func loadDraft() {
        defer { loaded = draft }
        guard let machineID else {
            if let first = availableKeys.first {
                draft.credential = .key
                draft.key = first.id
            }
            return
        }
        let store = TamioStore.shared
        let read = store.machineGroup[machineID]
        draft.address = read.remoteAddress
        draft.label = read.name == read.remoteAddress ? "" : read.name
        draft.port = read.remotePort.isEmpty ? "22" : read.remotePort
        draft.group = read.group
        draft.tags = read.tags.joined(separator: ", ")
        draft.comment = read.comment
        draft.startFolder = read.startsInHomeFolder ? "" : read.fileTransferLoginPath
        draft.startupSnippet = read.startupSnippet
        draft.proxyCommand = read.proxyCommand
        draft.shellIntegration = read.shellIntegration
        draft.agentShell = read.agentShell
        draft.agentOutputEncoding = read.agentOutputEncoding
        banner = read.lastBanner
        showsAdvanced = read.startupSnippet != nil || !read.comment.isEmpty || !read.startsInHomeFolder || !read.proxyCommand.isEmpty || read.shellIntegration || !read.agentShell.isEmpty || !read.agentOutputEncoding.isEmpty

        let identity = read.associatedIdentity.flatMap(UUID.init(uuidString:)).map { store.identityGroup[$0] }
        let user = read.loginUsername(with: identity)
        draft.username = (user == RDMachine.defaultUsername && read.username.isEmpty) ? "" : user
        if read.signsInWithoutCredentials {
            draft.credential = .none
            return
        }
        guard let identity, identity.hasCredentials else { return }
        if identity.privateKey.isEmpty, !identity.usesAgent {
            draft.password = identity.password
            draft.credential = .password
        } else {
            draft.key = identity.id
            draft.credential = .key
        }
    }

    private func syncUIToDraft() {
        addressField.stringValue = draft.address
        labelField.text = draft.label
        groupField.text = draft.group
        tagsField.text = draft.tags
        usernameField.text = draft.username
        portField.text = draft.port
        passwordSecureField.text = draft.password
        passwordPlainField.text = draft.password
        startFolderField.text = draft.startFolder
        commentField.text = draft.comment
        proxyField.text = draft.proxyCommand
        shellIntegrationSwitch.state = draft.shellIntegration ? .on : .off
        bannerField.setText(banner)

        let existingGroups = Set(TamioStore.shared.machineGroup.machines.map(\.group)).filter { !$0.isEmpty }
        groupMenuBtn.isHidden = existingGroups.isEmpty

        advancedStack.isHidden = !showsAdvanced
        advancedToggle.systemImage = showsAdvanced ? "chevron.down" : "chevron.right"

        credStrip.setSelection(draft.credential, animated: false)
        rebuildKeyAndSnippetMenus()
        updateCredentialSectionVisibility()
        updateValidationUI()
    }

    private func rebuildKeyAndSnippetMenus() {
        keyPopUp.removeAllItems()
        let keys = availableKeys
        if keys.isEmpty {
            keyPopUp.addItem(withTitle: String(localized: "No keys yet"))
            keyPopUp.isEnabled = false
        } else {
            keyPopUp.isEnabled = true
            for k in keys {
                let agent = k.agentName.flatMap { k.displayName.contains($0) ? nil : $0 }
                let title = [k.displayName, agent, k.keyAlgorithm?.uppercased()].compactMap { $0 }.joined(separator: " · ")
                keyPopUp.addItem(withTitle: title)
                keyPopUp.lastItem?.representedObject = k.id
            }
            if let sel = draft.key, let idx = keys.firstIndex(where: { $0.id == sel }) {
                keyPopUp.selectItem(at: idx)
            } else {
                draft.key = keys.first?.id
                keyPopUp.selectItem(at: 0)
            }
        }

        snippetPopUp.removeAllItems()
        snippetPopUp.addItem(withTitle: String(localized: "None"))
        for s in TamioStore.shared.snippetGroup.snippets {
            snippetPopUp.addItem(withTitle: s.name)
            snippetPopUp.lastItem?.representedObject = s.id
        }
        if let sel = draft.startupSnippet,
           let idx = TamioStore.shared.snippetGroup.snippets.firstIndex(where: { $0.id == sel })
        {
            snippetPopUp.selectItem(at: idx + 1)
        } else {
            snippetPopUp.selectItem(at: 0)
        }

        agentShellPopUp.removeAllItems()
        agentShellPopUp.addItem(withTitle: String(localized: "POSIX (default)"))
        agentShellPopUp.lastItem?.representedObject = ""
        agentShellPopUp.addItem(withTitle: "cmd")
        agentShellPopUp.lastItem?.representedObject = "cmd"
        agentShellPopUp.addItem(withTitle: "powershell")
        agentShellPopUp.lastItem?.representedObject = "powershell"
        let shellIndex = draft.agentShell == "cmd" ? 1 : draft.agentShell == "powershell" ? 2 : 0
        agentShellPopUp.selectItem(at: shellIndex)
        agentShellHelp.isHidden = draft.agentShell.isEmpty

        // A server saved with an encoding outside the list (the agent's
        // add_host takes any name CoreFoundation resolves) keeps it as an
        // extra item, so opening and saving does not silently drop it.
        let encodingValues = ["", "gbk", "gb18030", "big5", "shift_jis", "euc_kr", "windows-1252"]
        let encodingTitles = [String(localized: "UTF-8 (default)"), "GBK (CP936)", "GB18030", "Big5 (CP950)", "Shift-JIS (CP932)", "EUC-KR (CP949)", "Windows-1252"]
        var values = encodingValues
        var titles = encodingTitles
        if !values.contains(draft.agentOutputEncoding) {
            values.append(draft.agentOutputEncoding)
            titles.append(draft.agentOutputEncoding)
        }
        agentEncodingPopUp.removeAllItems()
        for (title, value) in zip(titles, values) {
            agentEncodingPopUp.addItem(withTitle: title)
            agentEncodingPopUp.lastItem?.representedObject = value
        }
        agentEncodingPopUp.selectItem(at: values.firstIndex(of: draft.agentOutputEncoding) ?? 0)
        agentEncodingHelp.isHidden = draft.agentOutputEncoding.isEmpty

        updateCredentialNotes()
    }

    private func updateCredentialSectionVisibility() {
        passwordRow.isHidden = (draft.credential != .password)
        keySectionStack.isHidden = (draft.credential != .key)
        noneNote.superview?.isHidden = (draft.credential != .none)
        updateCredentialNotes()
    }

    private func updateCredentialNotes() {
        noneNote.stringValue = String(localized: "Signs in as \(trimmedUsername) with no password or key, for a server that trusts the connection itself, such as Tailscale SSH.")
        if let id = draft.key {
            let key = TamioStore.shared.identityGroup[id]
            keyNote.stringValue = key.usesAgent
                ? String(localized: "Signs in as \(trimmedUsername) with a key the SSH agent holds.")
                : String(localized: "Signs in as \(trimmedUsername). The key is kept in Identities, for other servers too.")
            copyPubKeyBtn.isHidden = key.publicKey.isEmpty
        } else {
            keyNote.stringValue = ""
            copyPubKeyBtn.isHidden = true
        }
    }

    private func updateValidationUI() {
        portErrorLabel.isHidden = portIsValid
        labelField.field.placeholderString = trimmedAddress.isEmpty ? "prod-web-01" : trimmedAddress
        saveBtn.isEnabled = canSave && !connecting
        connectBtn.isEnabled = canSave && !connecting
        spinner.isHidden = !connecting
        connectingLabel.isHidden = !connecting
        if connecting { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    // MARK: - Control Handlers

    private func togglePasswordVisibility() {
        showsPassword.toggle()
        if showsPassword {
            passwordPlainField.text = draft.password
            passwordSecureField.isHidden = true
            passwordPlainField.isHidden = false
            showPwdBtn.systemImage = "eye.slash"
        } else {
            passwordSecureField.text = draft.password
            passwordPlainField.isHidden = true
            passwordSecureField.isHidden = false
            showPwdBtn.systemImage = "eye"
        }
    }

    private func popExistingGroupsMenu() {
        let groups = Set(TamioStore.shared.machineGroup.machines.map(\.group)).filter { !$0.isEmpty }.sorted()
        let menu = NSMenu()
        for g in groups {
            menu.addItem(RXMenuItem(title: g) { [weak self] in
                self?.draft.group = g
                self?.groupField.text = g
            })
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: groupMenuBtn.bounds.height + 2), in: groupMenuBtn)
    }

    @objc private func keyPopUpChanged() {
        draft.key = keyPopUp.selectedItem?.representedObject as? RDIdentity.ID
        updateCredentialNotes()
    }

    @objc private func snippetPopUpChanged() {
        draft.startupSnippet = snippetPopUp.selectedItem?.representedObject as? RDSnippet.ID
    }

    @objc private func shellIntegrationToggled() {
        draft.shellIntegration = (shellIntegrationSwitch.state == .on)
    }

    @objc private func agentShellChanged() {
        draft.agentShell = agentShellPopUp.titleOfSelectedItem ?? ""
        agentShellHelp.isHidden = draft.agentShell.isEmpty
    }

    @objc private func agentEncodingChanged() {
        draft.agentOutputEncoding = agentEncodingPopUp.selectedItem?.representedObject as? String ?? ""
        agentEncodingHelp.isHidden = draft.agentOutputEncoding.isEmpty
    }

    private func openNewKeySheet() {
        SheetPresenter.presentController(size: CGSize(width: 540, height: 600)) { [weak self] dismiss in
            IdentityEditorSheetController { created in
                dismiss()
                if let created {
                    self?.draft.key = created
                    self?.rebuildKeyAndSnippetMenus()
                }
            }
        }
    }

    // MARK: - Save & Connect

    private var existingPrivateIdentity: RDIdentity? {
        guard let machineID,
              let raw = TamioStore.shared.machineGroup[machineID].associatedIdentity,
              let id = UUID(uuidString: raw)
        else { return nil }
        let identity = TamioStore.shared.identityGroup[id]
        return identity.isPrivate ? identity : nil
    }

    private func credentialsToUse() -> RDIdentity? {
        switch draft.credential {
        case .none:
            return nil
        case .key:
            return draft.key.map { TamioStore.shared.identityGroup[$0] }
        case .password:
            guard !draft.password.isEmpty else { return nil }
            var identity = existingPrivateIdentity ?? RDIdentity(authenticAutomatically: false)
            identity.username = ""
            identity.password = draft.password
            identity.privateKey = ""
            identity.publicKey = ""
            identity.authenticAutomatically = false
            identity.isPrivate = true
            return identity
        }
    }

    private func credentialsProblem() -> String? {
        switch draft.credential {
        case .password where draft.password.isEmpty:
            return String(localized: "Type the password.")
        case .key where draft.key == nil:
            return availableKeys.isEmpty
                ? String(localized: "Add a key with New Key…")
                : String(localized: "Choose a key, or add one with New Key…")
        default:
            return nil
        }
    }

    @discardableResult
    private func save(banner capturedBanner: String? = nil) -> RDMachine {
        let store = TamioStore.shared
        var target = machineID.map { store.machineGroup[$0] } ?? RDMachine(lastConnection: Date(timeIntervalSince1970: 0))
        target.remoteAddress = trimmedAddress
        target.remotePort = draft.port
        target.username = trimmedUsername
        target.name = draft.label.trimmingCharacters(in: .whitespaces).isEmpty ? trimmedAddress : draft.label
        target.group = draft.group.trimmingCharacters(in: .whitespaces)
        target.tags = draft.tags.split(separator: ",").map(String.init)
        target.comment = draft.comment
        target.fileTransferLoginPath = draft.startFolder.trimmingCharacters(in: .whitespaces)
        target.startupSnippet = draft.startupSnippet
        target.proxyCommand = draft.proxyCommand
        target.shellIntegration = draft.shellIntegration
        target.agentShell = draft.agentShell
        target.agentOutputEncoding = draft.agentOutputEncoding

        let previousPrivate = existingPrivateIdentity
        let identity = credentialsToUse()
        if let identity, identity.isPrivate { store.identityGroup.insert(identity) }
        if let previousPrivate, previousPrivate.id != identity?.id { store.identityGroup.delete(previousPrivate.id) }
        target.associatedIdentity = identity?.id.uuidString
        target.signsInWithoutCredentials = (draft.credential == .none)

        if let capturedBanner {
            target.lastBanner = capturedBanner
            target.lastConnection = Date()
        }
        store.machineGroup.insert(target)
        loaded = draft
        return target
    }

    private func saveAndClose() {
        guard canSave, !connecting else { return }
        save()
        close()
    }

    private func requestClose() {
        guard isDirty else { return close() }
        Dialogs.requiresConfirmation(
            message: isNew ? String(localized: "Discard this new server?") : String(localized: "Discard your changes?"),
            confirmTitle: String(localized: "Discard"),
            destructive: true,
            always: true
        ) { [weak self] confirmed in
            if confirmed { MainActor.assumeIsolated { self?.close() } }
        }
    }

    private func close() {
        AppRouter.shared.serverEditor = nil
    }

    private func connect() {
        guard canSave, !connecting else { return }
        addressErrorLabel.isHidden = true
        if let prob = credentialsProblem() {
            credErrorLabel.stringValue = prob
            credErrorLabel.isHidden = false
            return
        }
        credErrorLabel.isHidden = true
        connecting = true
        updateValidationUI()

        let host = trimmedAddress
        let port = draft.port
        let username = trimmedUsername
        let proxyCommand = draft.proxyCommand
        let chosen = credentialsToUse()
        let timeout = TamioStore.shared.timeoutNumber

        DispatchQueue.global().async { [weak self] in
            let shell = NSRemoteShell.configured(host: host, port: port, timeout: timeout)
                .setupProxyCommand(proxyCommand)
            shell.requestConnectAndWait()
            guard shell.isConnected else {
                let refusal = shell.hostKeyRefusal
                let proxyFailure = shell.getLastError()
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.connecting = false
                    self.updateValidationUI()
                    self.addressErrorLabel.stringValue = refusal ?? proxyFailure ?? String(localized: "Could not reach \(host) on port \(port).")
                    self.addressErrorLabel.isHidden = false
                }
                return
            }
            if let chosen {
                chosen.callAuthenticationWith(remote: shell, username: username)
            } else {
                shell.authenticateWithoutCredentials(username)
            }
            let authenticated = shell.isAuthenticated
            let wanted = authenticated ? nil : shell.getLastError()
            let remoteBanner = shell.remoteBanner ?? ""
            shell.requestDisconnectAndWait()

            DispatchQueue.main.async {
                guard let self else { return }
                self.connecting = false
                self.updateValidationUI()
                if authenticated {
                    let created = self.save(banner: remoteBanner)
                    self.close()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        AppRouter.shared.openTerminal(machine: created.id)
                    }
                } else {
                    let msg: String
                    if let chosen {
                        let refused = String(localized: "\(host) did not accept this key for \(username). Add its public key to ~/.ssh/authorized_keys there.")
                        if chosen.usesAgent {
                            msg = wanted ?? refused
                        } else {
                            msg = chosen.privateKey.isEmpty
                                ? String(localized: "\(username) could not sign in to \(host) with this password.")
                                : refused
                        }
                    } else {
                        msg = [String(localized: "\(host) did not let \(username) in without a password or key."), wanted]
                            .compactMap { $0 }.joined(separator: " ")
                    }
                    self.credErrorLabel.stringValue = msg
                    self.credErrorLabel.isHidden = false
                }
            }
        }
    }
}

extension ServerEditorViewController: NSTextFieldDelegate {
    func controlTextDidChange(_: Notification) {
        draft.address = addressField.stringValue
        updateValidationUI()
    }

    func control(_: NSControl, textView _: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            connect()
            return true
        }
        return false
    }
}
