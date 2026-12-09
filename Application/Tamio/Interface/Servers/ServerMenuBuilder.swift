//
//  ServerMenuBuilder.swift
//  Tamio (macOS)
//
//  Pure AppKit NSMenu builder for servers and native ServerToolSwitcher toolbar control.
//

import AppKit
import MachineStatusView
import TamioDesign
import TamioModule

@MainActor
enum ServerMenuBuilder {
    static func menu(for machine: RDMachine.ID, includesTools: Bool = true) -> NSMenu {
        let menu = NSMenu()
        let router = AppRouter.shared

        if includesTools {
            menu.addItem(RXMenuItem(title: String(localized: "Open Terminal"), systemImage: ServerTool.terminal.systemImage) {
                ServerTool.terminal.show(machine)
            })
            menu.addItem(RXMenuItem(title: String(localized: "Open Files"), systemImage: ServerTool.files.systemImage) {
                ServerTool.files.show(machine)
            })
            menu.addItem(RXMenuItem(title: String(localized: "Open Monitor"), systemImage: ServerTool.monitor.systemImage) {
                ServerTool.monitor.show(machine)
            })
        }

        menu.addItem(RXMenuItem(title: String(localized: "New Terminal"), systemImage: "plus.rectangle") {
            router.openTerminal(machine: machine)
        })
        menu.addItem(RXMenuItem(title: String(localized: "Show in Menu Bar"), systemImage: "menubar.rectangle") {
            router.showInMenuBar(machine: machine)
        })

        menu.addItem(.separator())

        menu.addItem(RXMenuItem(title: String(localized: "Edit…"), systemImage: "pencil") {
            ServerActions.edit(machine)
        })
        menu.addItem(RXMenuItem(title: String(localized: "Duplicate"), systemImage: "plus.square.on.square") {
            ServerActions.duplicate(machine)
        })
        menu.addItem(RXMenuItem(title: String(localized: "Copy Address"), systemImage: "doc.on.doc") {
            ServerActions.copyAddress(machine)
        })
        menu.addItem(RXMenuItem(title: String(localized: "Copy SSH Command"), systemImage: "chevron.left.forwardslash.chevron.right") {
            ServerActions.copyCommand(machine)
        })
        menu.addItem(RXMenuItem(title: String(localized: "Forget Host Key…"), systemImage: "key.slash") {
            ServerActions.forgetHostKey(machine)
        })

        menu.addItem(.separator())

        menu.addItem(RXMenuItem(title: String(localized: "Delete…"), systemImage: "trash", destructive: true) {
            ServerActions.delete([machine])
        })

        return menu
    }

    static func multiMenu(for machines: [RDMachine.ID], onClearSelection: (() -> Void)? = nil) -> NSMenu {
        let menu = NSMenu()
        let count = machines.count

        menu.addItem(RXMenuItem(title: String(localized: "Open Terminal (\(count))"), systemImage: ServerTool.terminal.systemImage) {
            for id in machines {
                ServerTool.terminal.show(id)
            }
        })
        menu.addItem(RXMenuItem(title: String(localized: "Copy Addresses (\(count))"), systemImage: "doc.on.doc") {
            let store = TamioStore.shared
            let addresses = machines.map { store.machineGroup[$0].remoteAddress }.filter { !$0.isEmpty }
            if !addresses.isEmpty {
                Dialogs.sendPasteboard(str: addresses.joined(separator: "\n"))
            }
        })

        menu.addItem(.separator())

        menu.addItem(RXMenuItem(title: String(localized: "Delete \(count) Servers…"), systemImage: "trash", destructive: true) {
            ServerActions.delete(machines)
        })

        if let onClearSelection {
            menu.addItem(.separator())
            menu.addItem(RXMenuItem(title: String(localized: "Deselect All")) {
                onClearSelection()
            })
        }

        return menu
    }
}

/// Native AppKit Terminal · Files · Monitor tab strip for session page toolbars.
@MainActor
final class ServerToolSwitcherView: NSView {
    private let strip: RXTabStrip<ServerTool>

    init(machine: RDMachine.ID, current: ServerTool) {
        let options = ServerTool.allCases.map { tool in
            let tip: String
            switch tool {
            case .terminal: tip = String(localized: "Open an SSH terminal on this server")
            case .files: tip = String(localized: "Browse, upload and download files over SFTP")
            case .monitor: tip = String(localized: "Watch CPU, memory, disk and network usage")
            }
            return RXTabStrip<ServerTool>.Option(tool, tool.title, tooltip: tip)
        }
        strip = RXTabStrip(options: options, selection: current) { tool in
            tool.show(machine)
        }
        super.init(frame: .zero)
        toolTip = String(localized: "Switch between this server's terminal, files and monitor")
        strip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(strip)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: topAnchor),
            strip.bottomAnchor.constraint(equalTo: bottomAnchor),
            strip.leadingAnchor.constraint(equalTo: leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { nil }

    override var intrinsicContentSize: NSSize { strip.intrinsicContentSize }
}
