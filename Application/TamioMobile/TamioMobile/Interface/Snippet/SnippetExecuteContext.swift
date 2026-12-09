//
//  SnippetExecuteContext.swift
//  TamioMobile
//
//  Batch snippet execution context (zero SwiftUI).
//

import Combine
import Foundation
import NSRemoteShell
import TamioModule
import TamioTerminal

class SnippetExecuteContext: ObservableObject {
    let snippet: RDSnippet
    let machineGroup: [RDMachine]
    var shellGroup: [NSRemoteShell]
    let terminalGroup: [TamioTerminalView]

    @Published var interfaceAllocated = false
    @Published var running: [RDMachine] = []
    @Published var completed: [RDMachine] = []
    @Published var hasError: Bool = false
    @Published var completedProgress: Float = 0
    @Published var totalProgress: Float = 0

    static let queue = DispatchQueue(label: "sb.moe.tamio.snippet.exec", attributes: .concurrent)

    init(snippet: RDSnippet, machineGroup: [RDMachine]) {
        self.snippet = snippet
        self.machineGroup = machineGroup
        terminalGroup = machineGroup.map { _ in TamioTerminalView() }
        totalProgress = Float(machineGroup.count)
        shellGroup = machineGroup.map { NSRemoteShell.configured(for: $0, timeout: TamioStore.shared.timeoutNumber) }
    }

    func beginBootstrap() {
        interfaceAllocated = true
        running = machineGroup
        updateProgress()
        for idx in 0 ..< machineGroup.count {
            let machine = machineGroup[idx]
            let shell = shellGroup[idx]
            let term = terminalGroup[idx]
            SnippetExecuteContext.queue.async {
                self.createExecute(for: machine, shell: shell, term: term)
            }
        }
    }

    func updateProgress() {
        onMainThread { [self] in
            completedProgress = Float(completed.count)
            totalProgress = Float(machineGroup.count)
        }
    }

    func reportError() {
        onMainThread { self.hasError = true }
    }

    func createExecute(for machine: RDMachine, shell: NSRemoteShell, term: TamioTerminalView) {
        defer { moveToComplete(for: machine.id) }
        term.setTerminalFontSize(with: TamioStore.shared.workerTerminalFontSize)
        term.write("[*] connecting to host...\r\n")
        let outcome = SnippetExecSession(machine: machine, shell: shell).execute(
            snippet.code,
            onBegin: { term.write("[*] Execute Begin\r\n") },
            onOutput: { term.write($0) },
            withContinuationHandler: { true }
        )
        switch outcome {
        case .completed:
            term.write("\r\n\r\n[*] Execution Completed ")
        case .connectFailed:
            term.write("[E] failed to connect\r\n")
            reportError()
        case .authenticateFailed:
            term.write("[E] failed to authenticate session\r\n")
            reportError()
        }
    }

    func moveToComplete(for mid: RDMachine.ID) {
        onMainThread { [self] in
            defer { updateProgress() }
            if let index = running.firstIndex(where: { $0.id == mid }) {
                let get = running.remove(at: index)
                completed.append(get)
            }
            if let shellIndex = machineGroup.firstIndex(where: { $0.id == mid }) {
                shellGroup[shellIndex] = .init()
            }
        }
    }

    func close(for mid: RDMachine.ID) {
        onMainThread { [self] in
            defer { updateProgress() }
            if let index = machineGroup.firstIndex(where: { $0.id == mid }) {
                let shell = shellGroup[index]
                SnippetExecuteContext.queue.async {
                    shell.requestDisconnectAndWait()
                }
            }
        }
    }
}
