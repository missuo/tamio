//
//  TamioMobileApp.swift
//  TamioMobile
//
//  Pure UIKit entry point (AppDelegate + SceneDelegate, zero SwiftUI).
//

import Combine
import MachineStatusView
import TamioDesign
import TamioModule
import TamioTerminal
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    private var fallbackDelegates: [ObjectIdentifier: SceneDelegate] = [:]

    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        #if DEBUG
            NSLog("\nCommand Arguments:\n" + CommandLine.arguments.joined(separator: "\n"))
        #endif

        FileTransferInterface.uiHandler = IOSFileTransferUIHandler()
        _ = TerminalManager.shared
        _ = LogRedirect.shared
        _ = TamioStore.shared
        CloudSync.shared.preferences = SyncedSettings.all
        CloudSync.shared.start()
        LiveStatusCenter.shared.start()
        PortForwardBackend.shared.reportProblem = { UIBridge.presentError(with: $0) }

        #if DEBUG
            Self.addPreviewServer()
        #endif

        // Safety net for persisted scenes upgraded from earlier SwiftUI builds
        // where UIKit reconnects a UIWindowScene without invoking
        // configurationForConnecting and leaves delegate nil.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSceneWillConnect(_:)),
            name: UIScene.willConnectNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSceneDidDisconnect(_:)),
            name: UIScene.didDisconnectNotification,
            object: nil
        )

        NSLog("static main completed")
        return true
    }

    @objc private func handleSceneWillConnect(_ note: Notification) {
        guard let windowScene = note.object as? UIWindowScene else { return }
        if windowScene.delegate is SceneDelegate { return }
        // Persisted scene reconnected without our SceneDelegate — attach one
        // immediately so the app never opens to a black window.
        let delegate = SceneDelegate()
        fallbackDelegates[ObjectIdentifier(windowScene)] = delegate
        windowScene.delegate = delegate
        delegate.attachWindow(to: windowScene)
    }

    @objc private func handleSceneDidDisconnect(_ note: Notification) {
        guard let windowScene = note.object as? UIWindowScene else { return }
        fallbackDelegates.removeValue(forKey: ObjectIdentifier(windowScene))
    }

    func application(
        _: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options _: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let cfg = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        cfg.delegateClass = SceneDelegate.self
        return cfg
    }

    #if DEBUG
        private static func addPreviewServer() {
            let environment = ProcessInfo.processInfo.environment
            guard let server = environment["TAMIO_PREVIEW_SERVER"], let keyPath = environment["TAMIO_PREVIEW_KEY"],
                  let command = SSHCommandReader(command: "ssh \(server)")
            else { return }
            let store = TamioStore.shared
            guard !store.machineGroup.machines.contains(where: { $0.remoteAddress == command.remoteAddress && $0.remotePort == command.remotePort }),
                  let privateKey = try? String(contentsOfFile: keyPath, encoding: .utf8)
            else { return }
            let publicKey = (try? String(contentsOfFile: keyPath + ".pub", encoding: .utf8)) ?? ""
            var identity = RDIdentity(privateKey: privateKey, publicKey: publicKey, authenticAutomatically: true)
            identity.name = "Preview key"
            var machine = RDMachine(remoteAddress: command.remoteAddress, remotePort: command.remotePort, name: "Preview server")
            machine.username = command.username
            machine.associatedIdentity = identity.id.uuidString
            store.identityGroup.insert(identity)
            store.machineGroup.insert(machine)
            if store.snippetGroup.snippets.isEmpty {
                var snippet = RDSnippet()
                snippet.name = "Disk usage"
                snippet.group = "Checks"
                snippet.comment = "Every mounted file system"
                snippet.code = "df -h"
                store.snippetGroup.insert(snippet)
            }
            if store.portForwardGroup.forwards.isEmpty {
                var forward = RDPortForward()
                forward.forwardOrientation = .listenLocal
                forward.bindPort = 8080
                forward.usingMachine = machine.id
                forward.targetHost = "127.0.0.1"
                forward.targetPort = 80
                store.portForwardGroup.insert(forward)
            }
            if environment["TAMIO_PREVIEW_OPEN"] == "terminal" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    TerminalManager.shared.begin(for: machine.id)
                }
            }
        }
    #endif
}

@objc(TamioSceneDelegate)
@MainActor
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var licenseCancellable: AnyCancellable?

    func scene(
        _ scene: UIScene,
        willConnectTo _: UISceneSession,
        options _: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        attachWindow(to: windowScene)
    }

    func attachWindow(to windowScene: UIWindowScene) {
        guard window == nil else { return }
        let win = UIWindow(windowScene: windowScene)
        win.backgroundColor = .rxWindow
        win.tintColor = .rxAccent
        win.rootViewController = RootContainerViewController()
        window = win
        win.makeKeyAndVisible()

        AppearancePreference.applyStored()
        checkAgreement()

        licenseCancellable = TamioStore.shared.$licenseAgreed
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.checkAgreement() }

        #if DEBUG
            if ProcessInfo.processInfo.environment["TAMIO_PREVIEW_EDITOR"] != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    let preview = EditorPreviewViewController()
                    TamioUtil.presentModalSheet(preview, wrapInNav: true, addsDoneButton: true, fullScreenOnPhone: true)
                }
            }
        #endif
    }

    func sceneWillEnterForeground(_: UIScene) {
        LiveStatusCenter.shared.setPaused(false)
        MonitorCenter.shared.setPaused(false)
    }

    func sceneDidBecomeActive(_: UIScene) {
        LiveStatusCenter.shared.setPaused(false)
        MonitorCenter.shared.setPaused(false)
    }

    func sceneDidEnterBackground(_: UIScene) {
        LiveStatusCenter.shared.setPaused(true)
        MonitorCenter.shared.setPaused(true)
    }

    private func checkAgreement() {
        guard !TamioStore.shared.licenseAgreed else { return }
        let vc = AgreementViewController()
        TamioUtil.presentModalSheet(vc, wrapInNav: true, modalInPresentation: true)
    }
}
