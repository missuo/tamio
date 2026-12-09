//
//  Generic.swift
//  Tamio (macOS)
//
//  Pure AppKit sheet presentation and server/identity picker panels.
//

import AppKit
import Foundation
import TamioModule

enum SheetPresenter {
    @MainActor
    static func presentController(
        size: CGSize? = nil,
        make: @escaping (_ dismiss: @escaping () -> Void) -> NSViewController
    ) {
        guard let parent = Mac.mainWindow else { return }
        var targetParent = parent
        while let attached = targetParent.attachedSheet { targetParent = attached }

        weak var sheet: NSWindow?
        let dismiss = {
            if let sheet { targetParent.endSheet(sheet) }
            sheet = nil
        }
        let vc = make(dismiss)
        if let size { vc.preferredContentSize = size }
        let window = NSWindow(contentViewController: vc)
        window.styleMask = [.titled, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        if let size { window.setContentSize(size) }
        sheet = window
        targetParent.beginSheet(window) { _ in }
    }
}

enum ServerPickerPanel {
    @MainActor
    static func present(
        title: String,
        lead: String? = nil,
        confirmTitle: String,
        allowsMany: Bool,
        preselected: Set<RDMachine.ID> = [],
        onComplete: @escaping ([RDMachine.ID]) -> Void
    ) {
        SheetPresenter.presentController(size: CGSize(width: 520, height: 470)) { dismiss in
            ServerPickerViewController(
                title: title,
                lead: lead,
                confirmTitle: confirmTitle,
                allowsMany: allowsMany,
                initialSelection: preselected
            ) { selection in
                dismiss()
                guard let selection, !selection.isEmpty else { return }
                onComplete(selection)
            }
        }
    }
}

enum IdentityPickerPanel {
    @MainActor
    static func present(onComplete: @escaping (RDIdentity.ID?) -> Void) {
        SheetPresenter.presentController(size: CGSize(width: 460, height: 390)) { dismiss in
            IdentityPickerViewController { selection in
                dismiss()
                onComplete(selection)
            }
        }
    }
}
