//
//  TerminalContext.swift
//  TamioMobile
//
//  Pure UIKit terminal context & modal presentation handler.
//

import Foundation
import TamioModule
import TamioTerminal
import UIKit

final class TerminalSurfaceBridge: TerminalSessionSurface {
    let termInterface = TamioTerminalView()

    func write(_ string: String) { termInterface.write(string) }
    func setupBellChain(_ callback: @escaping () -> Void) { termInterface.setupBellChain(callback: callback) }
    func setupBufferChain(_ callback: @escaping (String) -> Void) { termInterface.setupBufferChain(callback: callback) }
    func setupTitleChain(_ callback: @escaping (String) -> Void) { termInterface.setupTitleChain(callback: callback) }
    func setupSizeChain(_ callback: @escaping (CGSize) -> Void) { termInterface.setupSizeChain(callback: callback) }
}

final class TerminalContext: TamioModule.TerminalContext {
    private let surfaceBridge = TerminalSurfaceBridge()
    var termInterface: TamioTerminalView { surfaceBridge.termInterface }

    init(machine: RDMachine) {
        super.init(machine: machine, surface: surfaceBridge)
        termInterface.setTerminalFontSize(with: TamioStore.shared.terminalFontSize)
    }

    init(command: SSHCommandReader) {
        super.init(command: command, surface: surfaceBridge)
        termInterface.setTerminalFontSize(with: TamioStore.shared.terminalFontSize)
    }
}

final class IOSTerminalUIHandler: TerminalUIHandler {
    func autoOpenInterface(_ context: TamioModule.TerminalContext) {
        nonisolated(unsafe) let context = context
        MainActor.assumeIsolated { present(context) }
    }

    @MainActor private func present(_ context: TamioModule.TerminalContext) {
        guard let context = context as? TerminalContext else { return }
        let vc = TerminalViewController(context: context)
        TamioUtil.presentModalSheet(vc, wrapInNav: true, addsDoneButton: false, fullScreenOnPhone: true)
    }
}
