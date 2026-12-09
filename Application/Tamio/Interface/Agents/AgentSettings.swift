//
//  AgentSettings.swift
//  Tamio (macOS)
//
//  Pure AppKit Settings › MCP sections: Server, Setup, and Activity.
//

import AppKit
import Combine
import TamioDesign
import TamioModule

@MainActor
enum AgentSettingsBuilder {
    static func makeServerSection() -> NSView {
        AgentServerSectionView()
    }

    static func makeSetupSection() -> NSView {
        AgentSetupSectionView()
    }

    static func makeActivitySection() -> NSView {
        AgentActivitySectionView()
    }
}

@MainActor
private final class AgentServerSectionView: RXFlippedView {
    private let stack = NSStackView()
    private var cancellable: AnyCancellable?

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stack.rxPinEdges(to: self)

        cancellable = AgentBridge.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuild() }
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func rebuild() {
        for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }
        let bridge = AgentBridge.shared

        let sw = NSSwitch()
        sw.controlSize = .small
        sw.state = bridge.isEnabled ? .on : .off
        let box = AgentSwitchBox { bridge.isEnabled = $0 }
        sw.target = box
        sw.action = #selector(AgentSwitchBox.changed(_:))
        objc_setAssociatedObject(sw, &AgentSwitchBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        let dot = RXStatusDotView(bridge.isRunning ? .success : .off, size: .small)
        let stLabel = NSTextField.rxLabel(bridge.isRunning ? String(localized: "Running") : String(localized: "Off"), font: .rxBody, color: .rxInkSecondary)
        let stRow = NSStackView(views: [dot, stLabel])
        stRow.orientation = .horizontal
        stRow.alignment = .centerY
        stRow.spacing = 6

        var rows: [NSView] = [
            RXFormRowView(
                title: String(localized: "MCP server"),
                description: String(localized: "Agents (Claude Code, Codex, any MCP client) can list your servers and their live status, and, when you approve, run commands and manage servers, keys, snippets and port forwards. They never get passwords or private keys."),
                control: sw
            ),
            RXFormRowView(title: String(localized: "Status"), control: stRow),
            RXFormRowView(
                title: String(localized: "Approvals"),
                description: String(localized: "Every command and change asks you first. “Allow for 1 Hour” lets that agent go on without asking until then; “Always Allow” lets it work on its own, while you are away, until you revoke it here."),
                control: NSView()
            ),
        ]

        for client in bridge.alwaysAllowed {
            let revoke = RXButton(title: String(localized: "Revoke"), kind: .bordered, size: .small) {
                bridge.revokeAlways(client)
            }
            rows.append(RXFormRowView(
                title: client,
                description: String(localized: "Always allowed: runs commands and makes changes without asking."),
                control: revoke
            ))
        }

        for (i, r) in rows.enumerated() {
            stack.addArrangedSubview(r)
            if i < rows.count - 1 { stack.addArrangedSubview(RXHairlineView()) }
        }
    }
}

@MainActor
private final class AgentSetupSectionView: RXFlippedView {
    private let skillDescLabel: NSTextField

    override init(frame: NSRect) {
        self.skillDescLabel = NSTextField.rxLabel(
            String(localized: "Teaches an agent the rules: read a server's activity first, run through Tamio, report what it does by other means."),
            font: .rxHelp,
            color: .rxInkSecondary,
            wraps: true
        )
        super.init(frame: frame)
        let bridge = AgentBridge.shared

        let copySkill = RXButton(title: String(localized: "Copy Command"), kind: .bordered) {
            Dialogs.sendPasteboard(str: bridge.skillInstallCommand)
        }
        copySkill.toolTip = bridge.skillInstallCommand

        let installSkill = RXButton(title: String(localized: "Install Skill"), kind: .primary) { [weak self] in
            let msg = bridge.installSkill().map { String(localized: "Not installed: \($0)") }
                ?? String(localized: "Installed in ~/.claude/skills/tamio.")
            self?.skillDescLabel.stringValue = msg
        }
        let skillButtons = NSStackView(views: [copySkill, installSkill])
        skillButtons.orientation = .horizontal
        skillButtons.spacing = RX.Space.s2

        let skillRow = RXFormRowView(
            title: String(localized: "Tamio skill"),
            description: skillDescLabel.stringValue,
            control: skillButtons
        )

        let rows: [NSView] = [
            makeCopyRow(String(localized: "Claude Code"), description: String(localized: "Run once in Terminal."), text: bridge.claudeCommand),
            makeCopyRow("Codex", description: String(localized: "Add to ~/.codex/config.toml."), text: bridge.codexConfig),
            skillRow,
            makeCopyRow(String(localized: "Prompt"), description: String(localized: "Paste into any agent: where Tamio's MCP server and skill are, and how to use them."), text: bridge.agentPrompt),
        ]

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (i, r) in rows.enumerated() {
            stack.addArrangedSubview(r)
            if i < rows.count - 1 { stack.addArrangedSubview(RXHairlineView()) }
        }
        addSubview(stack)
        stack.rxPinEdges(to: self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func makeCopyRow(_ title: String, description: String, text: String) -> NSView {
        let codeBox = NSView()
        codeBox.wantsLayer = true
        codeBox.layer?.cornerRadius = 8
        codeBox.layer?.backgroundColor = NSColor.rxSurfaceSunken.cgColor

        let code = NSTextField.rxLabel(text, font: .rxCode, color: .rxInk, wraps: true)
        code.isSelectable = true
        code.translatesAutoresizingMaskIntoConstraints = false
        codeBox.addSubview(code)
        code.rxPinEdges(to: codeBox, insets: NSEdgeInsets(top: RX.Space.s2, left: RX.Space.s2, bottom: RX.Space.s2, right: RX.Space.s2))
        codeBox.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true

        let copyBtn = RXButton(title: String(localized: "Copy"), kind: .bordered, size: .small) {
            Dialogs.sendPasteboard(str: text)
        }
        let col = NSStackView(views: [codeBox, copyBtn])
        col.orientation = .vertical
        col.alignment = .trailing
        col.spacing = RX.Space.s2
        return RXFormRowView(title: title, description: description, alignTop: true, control: col)
    }
}

@MainActor
private final class AgentActivitySectionView: RXFlippedView {
    private let stack = NSStackView()
    private var selectedServer: String?
    private var cancellable: AnyCancellable?

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stack.rxPinEdges(to: self)

        cancellable = AgentServer.shared.log.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuild() }
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func rebuild() {
        for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }
        let log = AgentServer.shared.log
        if log.entries.isEmpty {
            stack.addArrangedSubview(RXFormRowView(
                title: String(localized: "No activity yet"),
                description: String(localized: "What agents run and change, and what they report, shows here and on each server."),
                control: NSView()
            ))
            return
        }

        // Server filter popup
        var names: [String: String] = [:]
        for e in log.entries {
            for (id, name) in zip(e.hosts, e.hostNames) { names[id] = name }
        }
        for m in TamioStore.shared.machineGroup.machines where names[m.id.uuidString] != nil {
            names[m.id.uuidString] = m.name
        }
        let servers = names.map { ($0.key, $0.value) }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
        let pop = NSPopUpButton()
        pop.addItem(withTitle: String(localized: "All Servers"))
        pop.lastItem?.representedObject = ""
        for (id, name) in servers {
            pop.addItem(withTitle: name)
            pop.lastItem?.representedObject = id
        }
        if let sel = selectedServer, let idx = servers.firstIndex(where: { $0.0 == sel }) {
            pop.selectItem(at: idx + 1)
        }
        let box = AgentPopUpBox { [weak self] val in
            self?.selectedServer = val.isEmpty ? nil : val
            self?.rebuild()
        }
        pop.target = box
        pop.action = #selector(AgentPopUpBox.changed(_:))
        objc_setAssociatedObject(pop, &AgentPopUpBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        stack.addArrangedSubview(RXFormRowView(
            title: String(localized: "Server"),
            description: String(localized: "Show what agents did on one server, or on all of them."),
            control: pop
        ))
        stack.addArrangedSubview(RXHairlineView())

        let shown = selectedServer.map { id in log.entries.filter { $0.hosts.contains(id) } } ?? log.entries
        for entry in shown.suffix(50).reversed() {
            let summary = NSTextField.rxLabel(entry.summary, font: .rxBodyStrong, color: .rxInk, wraps: true)
            let time = NSTextField.rxLabel(RXFormat.relative(entry.date), font: .rxHelp, color: .rxInkSecondary)
            let top = NSStackView(views: [summary, NSView(), time])
            top.orientation = .horizontal
            let metaText = [entry.client, entry.device, selectedServer == nil ? entry.hostNames.joined(separator: ", ") : nil, entry.outcome]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            let meta = NSTextField.rxLabel(metaText, font: .rxHelp, color: entry.outcome.hasPrefix("declined") ? .rxWarning : .rxInkSecondary, wraps: true)

            let itemCol = NSStackView(views: [top, meta])
            itemCol.orientation = .vertical
            itemCol.alignment = .width
            itemCol.spacing = 3
            if !entry.detail.isEmpty {
                let detail = NSTextField.rxLabel(entry.detail, font: .rxCode, color: .rxInk, wraps: true)
                detail.isSelectable = true
                itemCol.addArrangedSubview(detail)
            }
            let wrap = NSView()
            itemCol.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(itemCol)
            itemCol.rxPinEdges(to: wrap, insets: NSEdgeInsets(top: RX.Space.s2, left: 0, bottom: RX.Space.s2, right: 0))
            stack.addArrangedSubview(wrap)
            stack.addArrangedSubview(RXHairlineView())
        }

        let clearBtn = RXButton(title: String(localized: "Clear Activity…"), kind: .bordered, size: .small) {
            Dialogs.requiresConfirmation(
                message: String(localized: "Clear all agent activity?"),
                informative: String(localized: "It is cleared on this Mac only; with iCloud sync, other Macs keep theirs."),
                confirmTitle: String(localized: "Clear"),
                destructive: true
            ) { if $0 { log.clear() } }
        }
        let footer = NSStackView(views: [NSView(), clearBtn])
        footer.orientation = .horizontal
        let footerWrap = NSView()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footerWrap.addSubview(footer)
        footer.rxPinEdges(to: footerWrap, insets: NSEdgeInsets(top: RX.Space.s2, left: 0, bottom: RX.Space.s2, right: 0))
        stack.addArrangedSubview(footerWrap)
    }
}

private final class AgentSwitchBox: NSObject {
    nonisolated(unsafe) static var key: UInt8 = 0
    private let handler: (Bool) -> Void
    init(_ handler: @escaping (Bool) -> Void) { self.handler = handler }
    @objc func changed(_ sender: NSSwitch) { handler(sender.state == .on) }
}

private final class AgentPopUpBox: NSObject {
    nonisolated(unsafe) static var key: UInt8 = 0
    private let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }
    @objc func changed(_ sender: NSPopUpButton) { handler((sender.selectedItem?.representedObject as? String) ?? "") }
}
