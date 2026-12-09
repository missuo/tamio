//
//  AgreementView.swift
//  TamioMobile
//
//  Pure UIKit EULA agreement sheet.
//

import TamioDesign
import TamioModule
import UIKit

@MainActor
final class AgreementViewController: UIViewController {
    private let textView = UITextView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .rxWindow
        title = String(localized: "License Agreement")

        textView.isEditable = false
        textView.backgroundColor = .rxSurface
        textView.textColor = .rxInkSecondary
        textView.font = .preferredFont(forTextStyle: .footnote)
        textView.layer.cornerRadius = RX.Radius.card
        textView.layer.cornerCurve = .continuous
        textView.textContainerInset = UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        textView.translatesAutoresizingMaskIntoConstraints = false

        var cfg = UIButton.Configuration.filled()
        cfg.title = String(localized: "I Agree")
        cfg.baseBackgroundColor = .rxAccentSolid
        cfg.baseForegroundColor = .rxOnAccent
        cfg.cornerStyle = .large
        cfg.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 12, trailing: 20)
        let agreeBtn = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
            UIBridge.requiresConfirmation(
                message: String(localized: "Accept the license?"),
                confirmTitle: String(localized: "Agree"),
                destructive: false
            ) { yes in
                if yes {
                    TamioStore.shared.licenseAgreed = true
                    self?.dismiss(animated: true)
                }
            }
        })
        agreeBtn.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(textView)
        view.addSubview(agreeBtn)

        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: RX.Space.s4),
            textView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: RX.Space.s4),
            textView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -RX.Space.s4),
            textView.bottomAnchor.constraint(equalTo: agreeBtn.topAnchor, constant: -RX.Space.s4),

            agreeBtn.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: RX.Space.s4),
            agreeBtn.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -RX.Space.s4),
            agreeBtn.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -RX.Space.s4),
        ])

        Task { [weak self] in
            let text = await LicenseTextLoader.load(resource: "EULA")
            self?.textView.text = text
        }
    }
}
