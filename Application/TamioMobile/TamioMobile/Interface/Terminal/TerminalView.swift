//
//  TerminalView.swift
//  TamioMobile
//
//  Pure UIKit Ghostty terminal screen (mounts UITerminalView directly).
//

import Combine
import TamioDesign
import TamioModule
import TamioTerminal
import UIKit

@MainActor
final class TerminalViewController: UIViewController {
    private let context: TerminalContext
    private let interfaceToken = UUID()
    private var terminalSize: CGSize = TerminalContext.defaultTerminalSize
    private var cancellables = Set<AnyCancellable>()

    private let surfaceHost = UIView()
    private var mountedSurface: UIView?
    private var movedOverlay: UIView?
    private var lastBoundsSize: CGSize = .zero

    init(context: TerminalContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private var displayTitle: String {
        switch context.remoteType {
        case .machine: return context.machine.name
        default: return context.navigationTitle
        }
    }

    private var subtitleText: String {
        guard context.remoteType == .machine else { return "" }
        let machine = context.machine
        let identity = machine.associatedIdentity.flatMap(UUID.init(uuidString:)).map { TamioStore.shared.identityGroup[$0] }
        let user = machine.loginUsername(with: identity)
        var text = user.isEmpty ? machine.remoteAddress : "\(user)@\(machine.remoteAddress)"
        if machine.remotePort != "22" { text += ":\(machine.remotePort)" }
        return text
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .rxWindow
        navigationItem.largeTitleDisplayMode = .never

        // Title + monospace subtitle in nav bar
        let titleLbl = UILabel.rxLabel(displayTitle, font: .systemFont(ofSize: 15, weight: .semibold), color: .rxInk, alignment: .center)
        titleLbl.adjustsFontSizeToFitWidth = true
        titleLbl.minimumScaleFactor = 0.7
        let titleStack = UIStackView(arrangedSubviews: [titleLbl])
        titleStack.axis = .vertical
        titleStack.alignment = .center
        titleStack.spacing = 1
        if !subtitleText.isEmpty {
            let subLbl = UILabel.rxLabel(subtitleText, font: .monospacedSystemFont(ofSize: 11, weight: .regular), color: .rxInkSecondary, alignment: .center)
            subLbl.adjustsFontSizeToFitWidth = true
            subLbl.minimumScaleFactor = 0.65
            titleStack.addArrangedSubview(subLbl)
        }
        navigationItem.titleView = titleStack

        if presentingViewController != nil, navigationController?.viewControllers.first === self {
            navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(doneTapped))
        }

        surfaceHost.backgroundColor = .clear
        surfaceHost.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(surfaceHost)
        // Pin bottom to keyboardLayoutGuide so raising the software keyboard
        // shrinks the terminal surface above it and keeps the prompt visible.
        NSLayoutConstraint.activate([
            surfaceHost.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 2),
            surfaceHost.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 2),
            surfaceHost.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -2),
            surfaceHost.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -2),
        ])

        context.interfaceToken = interfaceToken
        mountSurfaceIfOwner()
        updateToolbar()

        context.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.mountSurfaceIfOwner()
                self?.updateToolbar()
            }
            .store(in: &cancellables)

        TamioStore.shared.$terminalFontSize
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] size in
                self?.context.termInterface.setTerminalFontSize(with: size)
            }
            .store(in: &cancellables)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        context.interfaceToken = interfaceToken
        context.termInterface.setTerminalFontSize(with: TamioStore.shared.terminalFontSize, preferConfigured: true)
        context.termInterface.setActive(true)
        mountSurfaceIfOwner()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        context.termInterface.setActive(false)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let sz = surfaceHost.bounds.size
        guard sz != lastBoundsSize, sz.width > 10, sz.height > 10 else { return }
        lastBoundsSize = sz
        updateTerminalSize()
    }

    private func mountSurfaceIfOwner() {
        if context.interfaceToken == interfaceToken {
            movedOverlay?.removeFromSuperview()
            movedOverlay = nil
            if mountedSurface == nil {
                let container = context.termInterface.makeNativeUIKitContainerView()
                surfaceHost.addSubview(container)
                container.rxPinEdges(to: surfaceHost)
                mountedSurface = container
            }
        } else {
            mountedSurface?.removeFromSuperview()
            mountedSurface = nil
            if movedOverlay == nil {
                let empty = RXUIEmptyStateView(
                    icon: "macwindow",
                    title: String(localized: "Terminal moved to another window"),
                    message: String(localized: "This session is open in another window.")
                )
                surfaceHost.addSubview(empty)
                empty.rxPinEdges(to: surfaceHost)
                movedOverlay = empty
            }
        }
    }

    private func updateToolbar() {
        var items: [UIBarButtonItem] = []
        let closeBtn = UIBarButtonItem(
            image: UIImage(systemName: "xmark.circle"),
            style: .plain,
            target: self,
            action: #selector(closeSessionTapped)
        )
        closeBtn.tintColor = .rxDanger
        items.append(closeBtn)

        if context.closed {
            let reconnectBtn = UIBarButtonItem(
                image: UIImage(systemName: "arrow.clockwise"),
                style: .plain,
                target: self,
                action: #selector(reconnectTapped)
            )
            items.append(reconnectBtn)
        }
        navigationItem.rightBarButtonItems = items
    }

    @objc private func doneTapped() {
        dismiss(animated: true)
    }

    @objc private func reconnectTapped() {
        let ctx = context
        DispatchQueue.global().async {
            ctx.putInformation("[i] Reconnecting with the details from when this session started.")
            ctx.putInformation("    If the server was edited, open a new terminal instead.")
            ctx.processBootstrap()
        }
    }

    @objc private func closeSessionTapped() {
        if context.closed {
            closeAndDismissSession()
        } else {
            UIBridge.requiresConfirmation(
                message: String(localized: "Close this session?"),
                informative: String(localized: "Anything running in it is stopped."),
                confirmTitle: String(localized: "Close Session"),
                destructive: true
            ) { [weak self] yes in
                guard yes else { return }
                self?.closeAndDismissSession()
            }
        }
    }

    private func closeAndDismissSession() {
        view.endEditing(true)
        TerminalManager.shared.end(for: context.id)
        if presentingViewController != nil {
            dismiss(animated: true)
        } else {
            navigationController?.popViewController(animated: true)
        }
    }

    private func updateTerminalSize() {
        guard context.interfaceToken == interfaceToken else { return }
        let core = context.termInterface
        let orig = terminalSize
        let token = interfaceToken
        DispatchQueue.global().async { [weak self] in
            let newSize = core.requestTerminalSize()
            guard newSize.width > 5, newSize.height > 5, newSize != orig else { return }
            DispatchQueue.main.async {
                guard let self, self.context.interfaceToken == token else { return }
                self.terminalSize = newSize
                self.context.shell.explicitRequestStatusPickup()
            }
        }
    }
}
