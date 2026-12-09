//
//  SSHConfigImportViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit sheet for scanning, reviewing, and importing hosts from ~/.ssh/config.
//

import AppKit
import TamioDesign
import TamioModule

private struct SSHImportChoice {
    var selected = false
    var credential = "none"
    var passphrase = ""
    var importKey = false
    var replace = false
    var reviewed = false
}

@MainActor
final class SSHConfigImportViewController: NSViewController {
    private let dismissSheet: () -> Void
    private var sourcePath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config").path
    private var scan: OpenSSHScan?
    private var candidates: [OpenSSHImportCandidate] = []
    private var choices: [String: SSHImportChoice] = [:]
    private var busy = false
    private var errorText: String?
    private var summaryText: String?
    nonisolated(unsafe) private var operation: Task<Void, Never>?

    private let root = NSView()
    private let spinner = NSProgressIndicator()
    private let scrollView = NSScrollView()
    private let bodyStack = NSStackView()
    private let sourceField = RXStyledTextField(placeholder: "~/.ssh/config", monospaced: true)
    private let dynamicStack = NSStackView()
    private let footerNote = NSTextField.rxLabel(String(localized: "No changes until confirmed"), font: .rxHelp, color: .rxInkSecondary)
    private let cancelBtn = RXButton(title: String(localized: "Cancel"), kind: .bordered)
    private let importBtn = RXButton(title: String(localized: "Import Selected"), kind: .primary)

    init(dismiss: @escaping () -> Void) {
        self.dismissSheet = dismiss
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    deinit { operation?.cancel() }

    override func loadView() {
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.rxSurface.cgColor
        self.view = root

        // Header
        let header = NSView()
        let title = NSTextField.rxLabel(String(localized: "Import from SSH Config"), font: .rxSheetTitle, color: .rxInk)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isHidden = true
        title.translatesAutoresizingMaskIntoConstraints = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(title)
        header.addSubview(spinner)
        NSLayoutConstraint.activate([
            header.heightAnchor.constraint(equalToConstant: 52),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: RX.Space.s5),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            spinner.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -RX.Space.s5),
            spinner.centerYAnchor.constraint(equalTo: header.centerYAnchor),
        ])

        // Scroll body
        let clip = RXFlippedClipView()
        clip.drawsBackground = false
        scrollView.contentView = clip
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let doc = RXFlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        bodyStack.orientation = .vertical
        bodyStack.alignment = .leading
        bodyStack.spacing = RX.Space.s4
        bodyStack.translatesAutoresizingMaskIntoConstraints = false

        // Source section
        let lead = NSTextField.rxLabel(String(localized: "Discover existing OpenSSH hosts and choose what to import."), font: .rxBody, color: .rxInk, wraps: true)
        sourceField.text = sourcePath
        sourceField.onChange = { [weak self] text in
            guard let self else { return }
            self.sourcePath = text
            self.scan = nil
            self.candidates = []
            self.choices = [:]
            self.summaryText = nil
            self.errorText = nil
            self.rebuildDynamic()
        }
        sourceField.onSubmit = { [weak self] in self?.loadConfig() }

        let useDefault = RXButton(title: String(localized: "Use ~/.ssh/config"), kind: .bordered, size: .small) { [weak self] in
            guard let self else { return }
            self.sourcePath = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/config").path
            self.sourceField.text = self.sourcePath
            self.loadConfig()
        }
        let chooseBtn = RXButton(title: String(localized: "Choose another config file…"), kind: .bordered, size: .small) { [weak self] in
            self?.chooseFile()
        }
        let previewBtn = RXButton(title: String(localized: "Preview"), kind: .bordered, size: .small) { [weak self] in
            self?.loadConfig()
        }
        let btnRow = NSStackView(views: [useDefault, chooseBtn, previewBtn, NSView()])
        btnRow.orientation = .horizontal
        btnRow.spacing = RX.Space.s2

        dynamicStack.orientation = .vertical
        dynamicStack.alignment = .leading
        dynamicStack.spacing = RX.Space.s3

        for item: NSView in [lead, sourceField, btnRow, dynamicStack] {
            bodyStack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: bodyStack.widthAnchor).isActive = true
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

        // Footer
        cancelBtn.onAction = { [weak self] in
            self?.operation?.cancel()
            self?.dismissSheet()
        }
        importBtn.onAction = { [weak self] in self?.commitImport() }
        let footer = NSStackView(views: [footerNote, NSView(), cancelBtn, importBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = RX.Space.s2
        footer.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXHairlineView()
        let botLine = RXHairlineView()
        root.addSubview(header)
        root.addSubview(topLine)
        root.addSubview(scrollView)
        root.addSubview(botLine)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            topLine.topAnchor.constraint(equalTo: header.bottomAnchor),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topLine.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: botLine.topAnchor),
            botLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            botLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            botLine.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s4),
            footer.heightAnchor.constraint(equalToConstant: 44),
        ])

        rebuildDynamic()
    }

    private func chooseFile() {
        Mac.openPanel(
            message: String(localized: "Choose an OpenSSH configuration file"),
            prompt: nil,
            directory: nil,
            canChooseFiles: true,
            canChooseDirectories: false,
            allowsMultipleSelection: false,
            canCreateDirectories: false,
            showsHiddenFiles: true
        ) { [weak self] urls in
            guard let self, let url = urls.first else { return }
            self.sourcePath = url.path
            self.sourceField.text = url.path
            self.loadConfig()
        }
    }

    private func loadConfig() {
        operation?.cancel()
        scan = nil; candidates = []; choices = [:]; errorText = nil; summaryText = nil
        setBusy(true)
        let path = sourcePath
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let worker = Task.detached { try OpenSSHConfigScanner.scan(path: path) }
                let result = try await worker.value
                try Task.checkCancellation()
                self.scan = result
                if result.requiresTrust {
                    self.setBusy(false)
                    self.askTrustAndResolve(result)
                } else {
                    await self.resolve(result, trusted: false)
                }
            } catch is CancellationError {
            } catch {
                self.errorText = error.localizedDescription
                self.setBusy(false)
            }
        }
    }

    private func askTrustAndResolve(_ scan: OpenSSHScan) {
        Mac.alert(
            message: String(localized: "Trust this SSH configuration?"),
            informative: String(localized: "OpenSSH may execute local commands from Match exec or read files that could not be inspected. Continue only if you trust this configuration and every included file. No SSH connection is opened during resolution."),
            buttons: [String(localized: "Trust and Resolve"), String(localized: "Cancel")]
        ) { [weak self] idx, _ in
            guard let self, idx == 0 else { return }
            self.setBusy(true)
            self.operation = Task { @MainActor in await self.resolve(scan, trusted: true) }
        }
    }

    private func resolve(_ scan: OpenSSHScan, trusted: Bool) async {
        do {
            let resolved = try await OpenSSHConfigResolver.resolve(scan: scan, trusted: trusted)
            try Task.checkCancellation()
            let store = TamioStore.shared
            candidates = OpenSSHImportPlanner.plan(
                scan: scan,
                resolved: resolved,
                machines: store.machineGroup.machines,
                identities: store.identityGroup.identities
            )
            choices = Dictionary(uniqueKeysWithValues: candidates.map { c in
                var ch = SSHImportChoice()
                ch.selected = (c.status == .ready && c.existing == nil)
                if let ident = c.machine.associatedIdentity { ch.credential = ident }
                else if c.agentSocket != nil { ch.credential = "agent" }
                return (c.id, ch)
            })
            setBusy(false)
        } catch is CancellationError {
        } catch {
            errorText = error.localizedDescription
            setBusy(false)
        }
    }

    private var selectedCandidates: [OpenSSHImportCandidate] {
        candidates.filter { choices[$0.id]?.selected == true }
    }

    private var canImport: Bool {
        TamioStore.savesChanges && !busy && !selectedCandidates.isEmpty && selectedCandidates.allSatisfy { c in
            guard c.canImport, let ch = choices[c.id] else { return false }
            if c.existing != nil && !ch.replace { return false }
            if ch.credential.hasPrefix("file:") && !ch.importKey { return false }
            if ch.credential == "none" && !ch.reviewed { return false }
            if (c.status == .needsReview || c.status == .needsCredentials || !c.diagnostics.isEmpty) && !ch.reviewed { return false }
            return true
        }
    }

    private func commitImport() {
        guard canImport else { return }
        let store = TamioStore.shared
        let machinesBefore = store.machineGroup.machines
        let identitiesBefore = store.identityGroup.identities
        let candidatesBefore = candidates
        let selections = selectedCandidates.map { c in
            let ch = choices[c.id] ?? SSHImportChoice()
            let cred: OpenSSHCredentialChoice
            if ch.credential.hasPrefix("file:") {
                cred = .importFile(String(ch.credential.dropFirst(5)), passphrase: ch.passphrase)
            } else if ch.credential == "agent", let socket = c.agentSocket {
                cred = .agent(socket: socket, publicKey: c.agentPublicKey)
            } else if let id = UUID(uuidString: ch.credential) {
                cred = .existing(id)
            } else {
                cred = .none
            }
            return OpenSSHImportSelection(alias: c.id, credential: cred, replaceExisting: ch.replace, acknowledgeWarnings: ch.reviewed)
        }
        setBusy(true)
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let worker = Task.detached {
                    try OpenSSHImportPlanner.prepare(candidates: candidatesBefore, selections: selections, machines: machinesBefore, identities: identitiesBefore)
                }
                let batch = try await worker.value
                try Task.checkCancellation()
                guard store.machineGroup.machines == machinesBefore,
                      store.identityGroup.identities == identitiesBefore,
                      TamioStore.savesChanges else {
                    self.errorText = String(localized: "Saved servers or identities changed. Preview again before importing.")
                    self.setBusy(false)
                    return
                }
                var identities = store.identityGroup
                var machines = store.machineGroup
                identities.items = batch.identities
                machines.items = batch.machines
                store.identityGroup = identities
                store.machineGroup = machines
                self.summaryText = String(localized: "Created \(batch.created) servers and updated \(batch.updated) servers.")
                self.choices = [:]
                self.candidates = []
                self.errorText = nil
                self.setBusy(false)
            } catch is CancellationError {
            } catch {
                self.errorText = error.localizedDescription
                self.setBusy(false)
            }
        }
    }

    private func setBusy(_ value: Bool) {
        busy = value
        spinner.isHidden = !value
        if value { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        rebuildDynamic()
    }

    private func updateButtons() {
        let done = (summaryText != nil)
        footerNote.isHidden = done
        cancelBtn.titleText = done ? String(localized: "Done") : String(localized: "Cancel")
        importBtn.isHidden = done
        importBtn.isEnabled = canImport
    }

    private func rebuildDynamic() {
        for sub in dynamicStack.arrangedSubviews {
            dynamicStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        updateButtons()

        if !TamioStore.savesChanges {
            addLabel(String(localized: "Import is unavailable while Tamio’s encryption key is locked. Unlock the keychain and reopen Tamio."), color: .rxDanger)
        }
        if let errorText { addLabel(errorText, color: .rxDanger) }
        if let summaryText {
            addLabel(summaryText, font: .rxSectionTitle, color: .rxSuccess)
            return
        }

        addLabel(String(localized: "The original configuration is never modified. This is a one-time import, not background synchronization."), font: .rxHelp, color: .rxInkSecondary)
        addLabel(String(localized: "OpenSSH known_hosts is not imported. Tamio keeps its own host-key verification and records a key on first connection."), font: .rxHelp, color: .rxInkSecondary)

        if let scan {
            for w in scan.warnings { addLabel(w, font: .rxHelp, color: .rxInkSecondary) }
        }

        guard !candidates.isEmpty else {
            if scan != nil, !busy, errorText == nil {
                addLabel(String(localized: "No concrete Host aliases found. Wildcard-only blocks provide defaults, not servers."), color: .rxInkSecondary)
            }
            return
        }

        let summary = NSTextField.rxLabel(String(localized: "\(candidates.count) hosts found · \(selectedCandidates.count) selected"), font: .rxBodyStrong, color: .rxInk)
        let selAll = RXButton(title: String(localized: "Select importable hosts"), kind: .bordered, size: .small) { [weak self] in
            guard let self else { return }
            for c in self.candidates where c.canImport && c.existing == nil { self.choices[c.id]?.selected = true }
            self.rebuildDynamic()
        }
        let deselAll = RXButton(title: String(localized: "Deselect all"), kind: .bordered, size: .small) { [weak self] in
            guard let self else { return }
            for k in self.choices.keys { self.choices[k]?.selected = false }
            self.rebuildDynamic()
        }
        let bar = NSStackView(views: [summary, NSView(), selAll, deselAll])
        bar.orientation = .horizontal
        bar.alignment = .centerY
        bar.spacing = RX.Space.s2
        dynamicStack.addArrangedSubview(bar)
        bar.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true

        for candidate in candidates {
            let card = buildCandidateCard(candidate)
            dynamicStack.addArrangedSubview(card)
            card.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
        }
    }

    private func addLabel(_ text: String, font: NSFont = .rxBody, color: NSColor = .rxInk) {
        let l = NSTextField.rxLabel(text, font: font, color: color, wraps: true)
        l.isSelectable = true
        dynamicStack.addArrangedSubview(l)
        l.widthAnchor.constraint(equalTo: dynamicStack.widthAnchor).isActive = true
    }

    private func buildCandidateCard(_ candidate: OpenSSHImportCandidate) -> NSView {
        let choice = choices[candidate.id] ?? SSHImportChoice()
        let card = RXCardView(cornerRadius: RX.Radius.lg, glassy: false)
        let col = NSStackView()
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = RX.Space.s2
        col.translatesAutoresizingMaskIntoConstraints = false

        let check = RXCheckbox(title: candidate.id, isOn: choice.selected, enabled: candidate.canImport) { [weak self] on in
            self?.choices[candidate.id]?.selected = on
            self?.rebuildDynamic()
        }
        let statusStr: String
        switch candidate.status {
        case .ready: statusStr = String(localized: "Ready")
        case .needsCredentials: statusStr = choice.credential == "none" ? String(localized: "Needs credentials") : String(localized: "Needs review")
        case .needsReview: statusStr = String(localized: "Needs review")
        case .alreadyExists: statusStr = String(localized: "Already exists")
        case .unsupported: statusStr = String(localized: "Unsupported")
        }
        let statusLbl = NSTextField.rxLabel(statusStr, font: .rxHelp, color: .rxInkSecondary)
        let topRow = NSStackView(views: [check, NSView(), statusLbl])
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        col.addArrangedSubview(topRow)
        topRow.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true

        let addr = NSTextField.rxLabel("\(candidate.machine.username)@\(candidate.machine.remoteAddress):\(candidate.machine.remotePort)", font: .rxCode, color: .rxInk, wraps: true)
        addr.isSelectable = true
        col.addArrangedSubview(addr)

        for d in candidate.diagnostics {
            col.addArrangedSubview(NSTextField.rxLabel(d, font: .rxHelp, color: .rxInkSecondary, wraps: true))
        }

        if choice.selected {
            let pop = NSPopUpButton()
            var tags: [String] = ["none"]
            pop.addItem(withTitle: String(localized: "Configure credentials later"))
            if let socket = candidate.agentSocket {
                let agentLabel = socket.isEmpty ? "SSH_AUTH_SOCK" : (socket == RDIdentity.onePasswordAgentSocket ? "1Password" : socket)
                pop.addItem(withTitle: String(localized: "Use SSH agent (\(agentLabel))"))
                tags.append("agent")
            }
            let validIdents = TamioStore.shared.identityGroup.identities.filter {
                $0.hasCredentials && (!$0.isPrivate || $0.id.uuidString == candidate.existing?.associatedIdentity)
            }
            for ident in validIdents {
                pop.addItem(withTitle: ident.displayName)
                tags.append(ident.id.uuidString)
            }
            for path in candidate.identityFiles {
                pop.addItem(withTitle: String(localized: "Import key: \(path)"))
                tags.append("file:" + path)
            }
            if let idx = tags.firstIndex(of: choice.credential) { pop.selectItem(at: idx) }
            let box = PopUpActionBox { [weak self] index in
                guard tags.indices.contains(index) else { return }
                self?.choices[candidate.id]?.credential = tags[index]
                self?.choices[candidate.id]?.importKey = false
                self?.choices[candidate.id]?.passphrase = ""
                self?.choices[candidate.id]?.reviewed = false
                self?.rebuildDynamic()
            }
            pop.target = box
            pop.action = #selector(PopUpActionBox.changed(_:))
            objc_setAssociatedObject(pop, &PopUpActionBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            col.addArrangedSubview(pop)

            if choice.credential.hasPrefix("file:") {
                let impCheck = RXCheckbox(title: String(localized: "Import this private key into Tamio"), isOn: choice.importKey) { [weak self] on in
                    self?.choices[candidate.id]?.importKey = on
                    self?.updateButtons()
                }
                let passField = RXStyledTextField(placeholder: String(localized: "Key passphrase (only if encrypted)"), text: choice.passphrase, secure: true) { [weak self] text in
                    self?.choices[candidate.id]?.passphrase = text
                }
                col.addArrangedSubview(impCheck)
                col.addArrangedSubview(passField)
                passField.widthAnchor.constraint(equalTo: col.widthAnchor).isActive = true
            }
            if candidate.existing != nil {
                let rep = RXCheckbox(title: String(localized: "Replace this existing server’s connection settings"), isOn: choice.replace) { [weak self] on in
                    self?.choices[candidate.id]?.replace = on
                    self?.updateButtons()
                }
                col.addArrangedSubview(rep)
            }
            let rev = RXCheckbox(title: String(localized: "I reviewed the warnings and credential choice"), isOn: choice.reviewed) { [weak self] on in
                self?.choices[candidate.id]?.reviewed = on
                self?.updateButtons()
            }
            col.addArrangedSubview(rev)
        }

        card.addSubview(col)
        col.rxPinEdges(to: card, insets: NSEdgeInsets(top: RX.Space.s3, left: RX.Space.s3, bottom: RX.Space.s3, right: RX.Space.s3))
        return card
    }
}

private final class RXCheckbox: NSButton {
    private let onChange: (Bool) -> Void

    init(title: String, isOn: Bool, enabled: Bool = true, onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        super.init(frame: .zero)
        setButtonType(.switch)
        self.title = title
        self.state = isOn ? .on : .off
        self.isEnabled = enabled
        self.target = self
        self.action = #selector(toggled)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    @objc private func toggled() { onChange(state == .on) }
}

private final class PopUpActionBox: NSObject {
    nonisolated(unsafe) static var key: UInt8 = 0
    private let handler: (Int) -> Void
    init(_ handler: @escaping (Int) -> Void) { self.handler = handler }
    @objc func changed(_ sender: NSPopUpButton) { handler(sender.indexOfSelectedItem) }
}
