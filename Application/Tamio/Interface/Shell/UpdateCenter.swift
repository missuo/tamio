//
//  UpdateCenter.swift
//  Tamio (macOS)
//
//  The app's side of Sparkle (see MacUpdates.swift): starts the updater in
//  release builds, and publishes when a new version is available.
//

import Combine
import Foundation

@MainActor
final class UpdateCenter: ObservableObject {
    static let shared = UpdateCenter()

    /// The version a background check found, until it is dealt with.
    @Published private(set) var available: String?
    /// Whether this copy updates itself: the release build only, so a debug
    /// or test copy is never replaced by a release.
    let isSupported = Bundle.main.bundleIdentifier == "sb.moe.tamio" || UpdateCenter.debugFeed != nil

    static var debugFeed: String? {
        #if DEBUG
            return ProcessInfo.processInfo.environment["TAMIO_UPDATE_FEED"]
        #else
            return nil
        #endif
    }

    func start() {
        #if DEBUG
            available = UserDefaults.standard.string(forKey: "TamioPreviewUpdate")
        #endif
        guard isSupported else { return }
        Mac.startUpdater()
        Mac.setUpdateNotice { [weak self] version in
            Task { @MainActor in
                self?.available = version
            }
        }
    }

    static var releaseNotesURL: URL {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        return URL(string: "https://github.com/missuo/tamio/releases/tag/v\(version)")!
    }

    func checkNow() {
        Mac.checkForUpdates()
    }
}
