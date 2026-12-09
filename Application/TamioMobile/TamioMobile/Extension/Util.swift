//
//  Util.swift
//  TamioMobile
//
//  Pure UIKit modal presentation and picker helpers.
//

import Foundation
import LocalAuthentication
import TamioDesign
import TamioModule
import UIKit

let preferredPopOverSize = CGSize(width: 700, height: 555)

enum TamioUtil {
    private static func deviceHasPassword() -> Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    typealias DeviceOwnershipCheckSuccess = Bool
    static func deviceOwnershipAuthenticate(onComplete: @escaping (DeviceOwnershipCheckSuccess) -> Void) {
        DispatchQueue.global().async {
            guard deviceHasPassword() else {
                onMainThread { onComplete(true) }
                return
            }
            let context = LAContext()
            let reason = "Performing privacy sensitive operation requires device ownership authenticated"
            context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: reason
            ) { success, error in
                onMainThread {
                    if success {
                        onComplete(true)
                    } else {
                        debugPrint(#function, "failure", error?.localizedDescription ?? "Unknown Error")
                        onComplete(false)
                    }
                }
            }
        }
    }

    @MainActor static func presentModalSheet(
        _ controller: UIViewController,
        wrapInNav: Bool = true,
        addsDoneButton: Bool = false,
        fullScreenOnPhone: Bool = false,
        modalInPresentation: Bool = false,
        completion: ((Bool) -> Void)? = nil
    ) {
        let presented: UIViewController
        if wrapInNav {
            let nav = UINavigationController(rootViewController: controller)
            nav.view.tintColor = .rxAccent
            if addsDoneButton {
                controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
                    barButtonSystemItem: .done,
                    target: controller,
                    action: #selector(UIViewController.rxDismissSelf)
                )
            }
            presented = nav
        } else {
            presented = controller
        }
        presented.isModalInPresentation = modalInPresentation
        presented.modalTransitionStyle = .coverVertical
        presented.modalPresentationStyle = (fullScreenOnPhone && UIDevice.current.userInterfaceIdiom == .phone) ? .fullScreen : .formSheet
        presented.preferredContentSize = preferredPopOverSize
        PresentationQueue.present(presented, completion: completion)
    }

    static func selectIdentity() async -> RDIdentity.ID? {
        await withCheckedContinuation { continuation in
            Task { @MainActor in
                var resumed = false
                let picker = PickIdentityViewController { id in
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: id)
                }
                presentModalSheet(picker, wrapInNav: true, modalInPresentation: true) { presented in
                    if !presented, !resumed {
                        resumed = true
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }

    static func selectMachine(canSelectMany: Bool = true) async -> [RDMachine.ID] {
        await withCheckedContinuation { continuation in
            Task { @MainActor in
                var resumed = false
                let picker = PickMachineViewController(canSelectMany: canSelectMany) { ids in
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: ids)
                }
                presentModalSheet(picker, wrapInNav: true, modalInPresentation: true) { presented in
                    if !presented, !resumed {
                        resumed = true
                        continuation.resume(returning: [])
                    }
                }
            }
        }
    }

    static func selectOneMachine() async -> [RDMachine.ID] {
        await selectMachine(canSelectMany: false)
    }

    static func createExecuteFor(snippet: RDSnippet) {
        Task {
            let machineIds = await selectMachine()
            guard !machineIds.isEmpty else { return }
            await MainActor.run {
                let context = SnippetExecuteContext(
                    snippet: snippet,
                    machineGroup: machineIds.map { TamioStore.shared.machineGroup[$0] }
                )
                let vc = SnippetExecuteViewController(context: context)
                presentModalSheet(vc, wrapInNav: true, modalInPresentation: true)
            }
        }
    }
}
