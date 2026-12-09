//
//  ServerActions.swift
//  Tamio (macOS)
//
//  Server CRUD actions and Mac ServerActionHandlers (pure AppKit / Foundation).
//

import Foundation
import MachineStatusView
import TamioModule

enum ServerActions {
    @MainActor
    static func edit(_ machine: RDMachine.ID) {
        AppRouter.shared.serverEditor = .edit(machine)
    }

    static func duplicate(_ machine: RDMachine.ID) {
        let store = TamioStore.shared
        let original = store.machineGroup[machine]
        guard original.isNotPlaceholder() else { return }
        Dialogs.requiresConfirmation(
            message: String(localized: "Duplicate \(original.name)?"),
            confirmTitle: String(localized: "Duplicate")
        ) { confirmed in
            guard confirmed else { return }
            var copy = original
            copy.id = UUID()
            copy.name = original.name + " copy"
            if let raw = original.associatedIdentity, let id = UUID(uuidString: raw),
               store.identityGroup[id].isPrivate
            {
                var identity = store.identityGroup[id]
                identity.id = UUID()
                store.identityGroup.insert(identity)
                copy.associatedIdentity = identity.id.uuidString
            }
            store.machineGroup.insert(copy)
        }
    }

    @MainActor
    static func delete(_ machines: [RDMachine.ID]) {
        let store = TamioStore.shared
        guard !machines.isEmpty else { return }
        let message = machines.count == 1
            ? String(localized: "Delete \(store.machineGroup[machines[0]].name)?")
            : String(localized: "Delete \(machines.count) servers?")
        let informative = machines.count == 1
            ? String(localized: "Port forwards through it stop working.")
            : String(localized: "Port forwards through them stop working.")
        Dialogs.requiresConfirmation(
            message: message,
            informative: informative,
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            guard confirmed else { return }
            for machine in machines {
                AppRouter.shared.closeAll(.server(machine))
                if let session = MonitorCenter.shared.session(for: machine) {
                    MonitorCenter.shared.end(session.id)
                }
                if let raw = store.machineGroup[machine].associatedIdentity, let id = UUID(uuidString: raw),
                   store.identityGroup[id].isPrivate
                {
                    store.identityGroup.delete(id)
                }
                store.machineGroup.delete(machine)
            }
            store.cleanRecentIfNeeded()
        }
    }

    static func forgetHostKey(_ machine: RDMachine.ID) {
        let read = TamioStore.shared.machineGroup[machine]
        guard read.isNotPlaceholder() else { return }
        Dialogs.requiresConfirmation(
            message: String(localized: "Forget the host key of \(read.name)?"),
            informative: String(localized: "The key the server presents on the next connection is saved as its key. Do this only when you know its keys were replaced."),
            confirmTitle: String(localized: "Forget")
        ) { confirmed in
            guard confirmed else { return }
            read.forgetHostKey()
        }
    }

    static func copyAddress(_ machine: RDMachine.ID) {
        let read = TamioStore.shared.machineGroup[machine]
        Dialogs.sendPasteboard(str: read.remoteAddress)
    }

    static func copyCommand(_ machine: RDMachine.ID) {
        Dialogs.sendPasteboard(str: TamioStore.shared.machineGroup[machine].getCommand())
    }
}

extension ServerTool {
    @MainActor
    func show(_ machine: RDMachine.ID) {
        let router = AppRouter.shared
        switch self {
        case .terminal:
            if let existing = router.preferredTerminal(of: .server(machine)) {
                router.route = .terminal(existing.id)
            } else {
                router.openTerminal(machine: machine)
            }
        case .files: router.openFileTransfer(machine: machine)
        case .monitor: router.openMonitor(machine: machine)
        }
    }
}

extension ServerActionHandlers {
    @MainActor static var mac: ServerActionHandlers {
        ServerActionHandlers(
            openTerminal: { ServerTool.terminal.show($0) },
            openTerminalRunning: { AppRouter.shared.openTerminal(machine: $0, initialCommand: $1) },
            openFiles: { ServerTool.files.show($0) },
            openMonitor: { ServerTool.monitor.show($0) },
            edit: { ServerActions.edit($0) },
            newServer: { AppRouter.shared.presentNewServer = true },
            copy: { Dialogs.sendPasteboard(str: $0) },
            confirm: { message, informative, confirmTitle, destructive, completion in
                Dialogs.requiresConfirmation(message: message, informative: informative, confirmTitle: confirmTitle, destructive: destructive, confirmation: completion)
            }
        )
    }
}
