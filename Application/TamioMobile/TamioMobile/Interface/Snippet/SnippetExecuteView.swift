//
//  SnippetExecuteView.swift
//  TamioMobile
//
//  Pure UIKit batch snippet execution view with live native Ghostty terminals.
//

import Combine
import TamioDesign
import TamioModule
import TamioTerminal
import UIKit

@MainActor
final class SnippetExecuteViewController: UIViewController {
    private let context: SnippetExecuteContext
    private var cancellables = Set<AnyCancellable>()

    private let statusLabel = UILabel.rxLabel("", font: .rxBodyStrong, color: .rxInk)
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let scrollView = UIScrollView()
    private let terminalsStack = UIStackView()
    private var cardWidthConstraints: [NSLayoutConstraint] = []
    private var stopButtons: [UUID: UIButton] = [:]

    init(context: SnippetExecuteContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
        title = "Snippet - " + context.snippet.name
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .rxWindow
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "xmark"),
            style: .plain,
            target: self,
            action: #selector(terminateTapped)
        )

        let headerCard = RXUICardView(cornerRadius: RX.Radius.lg)
        progressBar.tintColor = .rxAccentSolid
        let headStack = UIStackView(arrangedSubviews: [statusLabel, progressBar])
        headStack.axis = .vertical
        headStack.spacing = 8
        headerCard.addSubview(headStack)
        headStack.rxPinEdges(to: headerCard, insets: UIEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        terminalsStack.axis = .horizontal
        terminalsStack.spacing = 12
        terminalsStack.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(terminalsStack)

        view.addSubview(headerCard)
        view.addSubview(scrollView)

        NSLayoutConstraint.activate([
            headerCard.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            headerCard.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            headerCard.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),

            scrollView.topAnchor.constraint(equalTo: headerCard.bottomAnchor, constant: 12),
            scrollView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),

            terminalsStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            terminalsStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            terminalsStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            terminalsStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            terminalsStack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
        ])

        buildTerminalCards()

        context.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshProgress() }
            .store(in: &cancellables)

        if !context.interfaceAllocated {
            context.beginBootstrap()
        }
        refreshProgress()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let available = max(260, scrollView.bounds.width)
        let cardW: CGFloat = context.machineGroup.count == 1 ? available : min(500, max(280, available * 0.88))
        for c in cardWidthConstraints { c.constant = cardW }
    }

    private func buildTerminalCards() {
        for idx in 0 ..< context.machineGroup.count {
            let machine = context.machineGroup[idx]
            let card = RXUICardView(cornerRadius: RX.Radius.lg)

            let nameLbl = UILabel.rxLabel(machine.name, font: .rxBodyStrong, color: .rxInk)
            var stopCfg = UIButton.Configuration.plain()
            stopCfg.image = UIImage(systemName: "xmark")
            stopCfg.baseForegroundColor = .rxDanger
            stopCfg.buttonSize = .small
            let stopBtn = UIButton(configuration: stopCfg, primaryAction: UIAction { [weak self] _ in
                self?.context.close(for: machine.id)
            })
            stopButtons[machine.id] = stopBtn

            let top = UIStackView(arrangedSubviews: [nameLbl, UIView(), stopBtn])
            top.axis = .horizontal
            top.alignment = .center

            let termView = context.terminalGroup[idx].makeNativeUIKitContainerView()
            termView.translatesAutoresizingMaskIntoConstraints = false

            let col = UIStackView(arrangedSubviews: [top, RXUIHairlineView(), termView])
            col.axis = .vertical
            col.spacing = 8
            card.addSubview(col)
            col.rxPinEdges(to: card, insets: UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12))

            let wConstraint = card.widthAnchor.constraint(equalToConstant: 320)
            wConstraint.isActive = true
            cardWidthConstraints.append(wConstraint)
            terminalsStack.addArrangedSubview(card)
        }
    }

    private func refreshProgress() {
        let total = max(1, context.totalProgress)
        progressBar.setProgress(context.completedProgress / total, animated: true)
        if context.running.isEmpty {
            statusLabel.text = context.hasError
                ? String(localized: "Execution Complete (with errors)")
                : String(localized: "Execution Complete")
            statusLabel.textColor = context.hasError ? .rxWarning : .rxSuccess
        } else {
            statusLabel.text = String(localized: "Running on \(context.running.count) server(s)…")
            statusLabel.textColor = .rxInk
        }
        for m in context.completed {
            stopButtons[m.id]?.isEnabled = false
        }
    }

    @objc private func terminateTapped() {
        if context.running.isEmpty {
            dismiss(animated: true)
            return
        }
        UIBridge.requiresConfirmation(message: String(localized: "Process in progress, terminate them all?")) { [weak self] yes in
            guard let self, yes else { return }
            for m in self.context.machineGroup { self.context.close(for: m.id) }
            self.dismiss(animated: true)
        }
    }
}
