//
//  LicenseView.swift
//  TamioMobile
//
//  Pure UIKit bundled license viewer.
//

import TamioDesign
import UIKit

enum LicenseTextLoader {
    static func load(resource: String) async -> String {
        await Task.detached {
            guard let url = Bundle.main.url(forResource: resource, withExtension: nil),
                  let str = try? String(contentsOfFile: url.path)
            else {
                return "Failed to load license info."
            }
            return str
        }.value
    }
}

@MainActor
final class LicenseViewController: UIViewController {
    private let textView = UITextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "License")
        view.backgroundColor = .rxWindow

        textView.isEditable = false
        textView.backgroundColor = .clear
        textView.textColor = .rxInkSecondary
        textView.font = .preferredFont(forTextStyle: .footnote)
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 24, right: 16)
        view.addSubview(textView)
        textView.rxPinSafeEdges(to: view)

        Task { [weak self] in
            let text = await LicenseTextLoader.load(resource: "LICENSE")
            self?.textView.text = text
        }
    }
}
