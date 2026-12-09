//
//  LogView.swift
//  TamioMobile
//
//  Pure UIKit diagnostic log viewer mounting StripedTextTableViewController directly.
//

import StripedTextTable
import TamioDesign
import TamioModule
import UIKit

@MainActor
final class LogViewController: UIViewController {
    private var logController: StripedTextTableViewController!

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Diagnostic")
        view.backgroundColor = .rxWindow
        navigationItem.largeTitleDisplayMode = .never

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "doc.on.doc"),
            style: .plain,
            target: self,
            action: #selector(copyLogsTapped)
        )

        let controller = StripedTextTableViewController(path: LogRedirect.shared.path?.path ?? "")
        controller.autoReload = true
        controller.maximumNumberOfRows = 65535
        controller.reversed = true
        controller.allowTrash = false
        controller.allowSearch = true
        controller.allowMultiline = true
        controller.pullToReload = true
        controller.tapToCopy = false
        controller.pressToCopy = true
        controller.preserveEmptyLines = false
        controller.removeDuplicates = false
        controller.rowSeparator = "\n"

        addChild(controller)
        view.addSubview(controller.view)
        controller.view.rxPinSafeEdges(to: view)
        controller.didMove(toParent: self)
        logController = controller
    }

    @objc private func copyLogsTapped() {
        guard let url = LogRedirect.shared.path else { return }
        DispatchQueue.global().async {
            guard let str = try? String(contentsOfFile: url.path), !str.isEmpty else { return }
            onMainThread { UIBridge.sendPasteboard(str: str) }
        }
    }
}
