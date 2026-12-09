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
        NSLog("static main completed")
        return true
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
        let win = UIWindow(windowScene: windowScene)
        win.tintColor = .rxAccent
        win.rootViewController = RootContainerViewController()
        win.makeKeyAndVisible()
        window = win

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

    func sceneDidBecomeActive(_: UIScene) {
        LiveStatusCenter.shared.setWindowVisible(true)
    }

    func sceneWillResignActive(_: UIScene) {
        LiveStatusCenter.shared.setWindowVisible(false)
    }

    func sceneDidEnterBackground(_: UIScene) {
        LiveStatusCenter.shared.setWindowVisible(false)
    }

    private func checkAgreement() {
        guard !TamioStore.shared.licenseAgreed else { return }
        let vc = AgreementViewController()
        TamioUtil.presentModalSheet(vc, wrapInNav: true, modalInPresentation: true)
    }
}
