//
//  PageFactory.swift
//  Tamio (macOS)
//
//  100% pure AppKit factory resolving every Route and sheet to its native
//  NSViewController. Zero SwiftUI or NSHostingController anywhere.
//

import AppKit
import MachineStatusView
import TamioModule

@MainActor
enum PageFactory {
    static func makePlaceController(for route: Route) -> NSViewController? {
        switch route {
        case .home:
            return HomeViewController()
        case .servers:
            return ServersViewController()
        case .identities:
            return IdentitiesViewController()
        case .snippets:
            return SnippetsViewController()
        case .portForward:
            return PortForwardViewController()
        default:
            return nil
        }
    }

    static func makeSettingsController() -> NSViewController {
        SettingsViewController()
    }

    static func makeTerminalController(context: TerminalManager.Context) -> NSViewController {
        TerminalViewController(context: context)
    }

    static func makeFileTransferController(context: FileTransferContext) -> NSViewController {
        FileTransferViewController(context: context)
    }

    static func makeMonitorController(session: MonitorSession) -> NSViewController {
        MonitorViewController(session: session)
    }

    static func makeServerEditorController(target: ServerEditorTarget) -> NSViewController {
        ServerEditorViewController(target: target)
    }

    static func presentSnippetEditor(snippetID: RDSnippet.ID?) {
        SheetPresenter.presentController(size: CGSize(width: 560, height: 560)) { dismiss in
            SnippetEditorViewController(snippetID: snippetID, onClose: dismiss)
        }
    }

    static func presentAgreementSheet() {
        SheetPresenter.presentController(size: CGSize(width: 560, height: 420)) { dismiss in
            AgreementSheetController(onDismiss: dismiss)
        }
    }
}
