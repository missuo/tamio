//
//  SettingsViewController.swift
//  Tamio (macOS)
//
//  Pure AppKit Settings page wrapping AppKitGhosttyConfigurationViewController
//  with native host sections (General, iCloud Sync, Connection, MCP, About),
//  AppearancePreference, LicenseSheetController, and AgreementSheetController.
//

import AppKit
import Combine
import MachineStatusView
import TamioDesign
import TamioModule
import TamioTerminal

@MainActor
final class SettingsViewController: NSViewController, TamioPageController {
    private var configVC: AppKitGhosttyConfigurationViewController!
    private var searchText = ""

    var toolbarSearchConfig: TamioSearchConfig? {
        TamioSearchConfig(placeholder: String(localized: "Search settings"), initialText: searchText) { [weak self] text in
            self?.searchText = text
            self?.configVC?.setSearchQuery(text)
        }
    }

    func pageDidBecomeInactive() {
        searchText = ""
        configVC?.setSearchQuery("")
    }

    override func loadView() {
        let root = NSView()
        self.view = root

        let hostSections: [AppKitConfigHostSection] = [
            AppKitConfigHostSection(id: "general.appearance", keywords: "appearance dark light mode theme system frosted glass translucent transparent blur wallpaper") {
                SettingsHostSections.makeAppearance()
            },
            AppKitConfigHostSection(id: "general.sessions", keywords: "open sessions automatically ask before closing confirmation quit") {
                SettingsHostSections.makeSessions()
            },
            AppKitConfigHostSection(id: "general.files", keywords: "files sftp hidden dot files show") {
                SettingsHostSections.makeFiles()
            },
            AppKitConfigHostSection(id: "general.sync", keywords: "icloud sync cloud encrypted passphrase servers identities credentials devices") {
                CloudSyncSettingsNSView()
            },
            AppKitConfigHostSection(id: "connection.ssh", keywords: "ssh timeout connect wait host key known hosts fingerprint") {
                SettingsHostSections.makeSSH()
            },
            AppKitConfigHostSection(id: "connection.monitor", keywords: "monitor refresh interval status") {
                SettingsHostSections.makeMonitor()
            },
            AppKitConfigHostSection(id: "mcp.server", keywords: "mcp agent ai claude codex server model context protocol") {
                AgentSettingsBuilder.makeServerSection()
            },
            AppKitConfigHostSection(id: "mcp.setup", keywords: "mcp agent skill install prompt claude codex command") {
                AgentSettingsBuilder.makeSetupSection()
            },
            AppKitConfigHostSection(id: "mcp.activity", keywords: "mcp agent activity log history") {
                AgentSettingsBuilder.makeActivitySection()
            },
            AppKitConfigHostSection(id: "about.tamio", keywords: "version build license source github agreement") {
                SettingsHostSections.makeAbout()
            },
            AppKitConfigHostSection(id: "about.updates", keywords: "update updates sparkle new version check automatically download") {
                SettingsHostSections.makeUpdates()
            },
            AppKitConfigHostSection(id: "about.acknowledgements", keywords: "acknowledgements credits libraries ghostty") {
                SettingsHostSections.makeAcknowledgements()
            },
        ]

        let vc = AppKitGhosttyConfigurationViewController(
            hostSections: hostSections,
            navigation: AppRouter.shared.settingsNavigation
        ) { size in
            if let size { TamioStore.shared.terminalFontSize = Int(size.rounded()) }
        }
        addChild(vc)
        vc.view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(vc.view)
        vc.view.rxPinEdges(to: root)
        configVC = vc
    }
}

// MARK: - Appearance Preference

enum AppearancePreference: String, CaseIterable {
    case system
    case light
    case dark

    static let key = "sb.moe.tamio.appearance"

    @MainActor
    func apply(crossFade: Bool = false) {
        var covers: [NSView] = []
        if crossFade {
            for window in Mac.ordinaryWindows where window.isVisible {
                guard let content = window.contentView,
                      let picture = content.bitmapImageRepForCachingDisplay(in: content.bounds)
                else { continue }
                content.cacheDisplay(in: content.bounds, to: picture)
                let image = NSImage(size: content.bounds.size)
                image.addRepresentation(picture)
                let cover = NSImageView(frame: content.bounds)
                cover.image = image
                cover.imageScaling = .scaleAxesIndependently
                cover.autoresizingMask = [.width, .height]
                content.addSubview(cover, positioned: .above, relativeTo: nil)
                covers.append(cover)
            }
        }
        Mac.setAppearance(self == .system ? nil : rawValue)
        guard !covers.isEmpty else { return }
        DispatchQueue.main.async {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                covers.forEach { $0.animator().alphaValue = 0 }
            } completionHandler: {
                MainActor.assumeIsolated { covers.forEach { $0.removeFromSuperview() } }
            }
        }
    }

    @MainActor
    static func applyStored() {
        let raw = UserDefaults.standard.string(forKey: key) ?? AppearancePreference.system.rawValue
        (AppearancePreference(rawValue: raw) ?? .system).apply()
    }
}

// MARK: - Native Host Sections

@MainActor
private enum SettingsHostSections {
    private static func divided(_ rows: [NSView]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        for (i, r) in rows.enumerated() {
            stack.addArrangedSubview(r)
            if i < rows.count - 1 { stack.addArrangedSubview(RXHairlineView()) }
        }
        return stack
    }

    private static func makeSwitch(_ isOn: Bool, enabled: Bool = true, onChange: @escaping (Bool) -> Void) -> NSSwitch {
        let sw = NSSwitch()
        sw.controlSize = .small
        sw.state = isOn ? .on : .off
        sw.isEnabled = enabled
        let box = HostSwitchBox(onChange)
        sw.target = box
        sw.action = #selector(HostSwitchBox.changed(_:))
        objc_setAssociatedObject(sw, &HostSwitchBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return sw
    }

    static func makeAppearance() -> NSView {
        let currentRaw = UserDefaults.standard.string(forKey: AppearancePreference.key) ?? AppearancePreference.system.rawValue
        let strip = RXTabStrip<String>(options: [
            .init(AppearancePreference.system.rawValue, String(localized: "System")),
            .init(AppearancePreference.light.rawValue, String(localized: "Light")),
            .init(AppearancePreference.dark.rawValue, String(localized: "Dark")),
        ], selection: currentRaw) { raw in
            UserDefaults.standard.set(raw, forKey: AppearancePreference.key)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                (AppearancePreference(rawValue: raw) ?? .system).apply(crossFade: true)
            }
        }

        let glassSwitch = makeSwitch(RXGlass.isOn) { on in
            RXGlass.setEnabled(on)
            TerminalGlass.refresh()
            let raw = UserDefaults.standard.string(forKey: AppearancePreference.key) ?? AppearancePreference.system.rawValue
            (AppearancePreference(rawValue: raw) ?? .system).apply(crossFade: true)
        }

        return divided([
            RXFormRowView(title: String(localized: "Light or dark"), description: String(localized: "Terminal colors are set under Colors."), control: strip),
            RXFormRowView(
                title: String(localized: "Frosted glass"),
                description: String(localized: "Your desktop shows through the window, its cards and the terminal, blurred. A background opacity set under Terminal stays as it is."),
                control: glassSwitch
            ),
        ])
    }

    static func makeSessions() -> NSView {
        let store = TamioStore.shared
        return divided([
            RXFormRowView(
                title: String(localized: "Show a session when it connects"),
                description: String(localized: "Switch to a terminal as soon as it opens."),
                control: makeSwitch(store.openInterfaceAutomatically) { store.openInterfaceAutomatically = $0 }
            ),
            RXFormRowView(
                title: String(localized: "Ask before closing a session"),
                description: String(localized: "Confirm before closing a connected terminal or quitting."),
                control: makeSwitch(!store.disableConformation) { store.disableConformation = !$0 }
            ),
        ])
    }

    static func makeFiles() -> NSView {
        let shows = UserDefaults.standard.bool(forKey: FilesPreference.showsHiddenKey)
        return divided([
            RXFormRowView(
                title: String(localized: "Show hidden files"),
                description: String(localized: "Files whose names start with a dot, on this Mac and on servers. Each pane's Actions menu turns them on and off too."),
                control: makeSwitch(shows) { UserDefaults.standard.set($0, forKey: FilesPreference.showsHiddenKey) }
            ),
        ])
    }

    static func makeSSH() -> NSView {
        let store = TamioStore.shared
        let timeoutField = RXStyledTextField(placeholder: "10", text: "\(store.timeout)", monospaced: true) { text in
            if let v = Int(text), (2 ... 30).contains(v) { store.timeout = v }
        }
        timeoutField.widthAnchor.constraint(equalToConstant: 70).isActive = true
        let unit = NSTextField.rxLabel("s", font: .rxHelp, color: .rxInkSecondary)
        let timeoutWrap = NSStackView(views: [timeoutField, unit])
        timeoutWrap.orientation = .horizontal
        timeoutWrap.alignment = .centerY
        timeoutWrap.spacing = 4

        let count = KnownHosts.shared.count
        let forgetBtn = RXButton(title: String(localized: "Forget All…"), kind: .bordered)
        forgetBtn.isEnabled = count > 0
        let hostKeysRow = RXFormRowView(
            title: String(localized: "Saved host keys"),
            description: String(localized: "A server's key is saved the first time you connect; a server that later presents another key is refused. \(count) saved."),
            control: forgetBtn
        )
        forgetBtn.onAction = { [weak forgetBtn, weak hostKeysRow] in
            Dialogs.requiresConfirmation(
                message: String(localized: "Forget all saved host keys?"),
                informative: String(localized: "The key each server presents on its next connection is saved as its key."),
                confirmTitle: String(localized: "Forget All")
            ) { confirmed in
                guard confirmed else { return }
                MainActor.assumeIsolated {
                    KnownHosts.shared.forgetAll()
                    forgetBtn?.isEnabled = false
                    hostKeysRow?.descriptionLabel?.stringValue = String(localized: "A server's key is saved the first time you connect; a server that later presents another key is refused. 0 saved.")
                }
            }
        }

        return divided([
            RXFormRowView(
                title: String(localized: "Connection timeout"),
                description: String(localized: "How long to wait for a server before giving up."),
                control: timeoutWrap
            ),
            hostKeysRow,
        ])
    }

    static func makeMonitor() -> NSView {
        let store = TamioStore.shared
        let live = LiveStatusCenter.shared
        let intervals = [3, 5, 10, 15, 30, 60]
        let pop = NSPopUpButton()
        for sec in intervals {
            pop.addItem(withTitle: String(localized: "Every \(sec) s"))
            pop.lastItem?.tag = sec
        }
        let cur = max(3, store.monitorInterval)
        if !intervals.contains(cur) {
            pop.addItem(withTitle: String(localized: "Every \(cur) s"))
            pop.lastItem?.tag = cur
        }
        pop.selectItem(withTag: cur)
        let box = HostPopUpBox { tag in store.monitorInterval = tag }
        pop.target = box
        pop.action = #selector(HostPopUpBox.changed(_:))
        objc_setAssociatedObject(pop, &HostPopUpBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        return divided([
            RXFormRowView(
                title: String(localized: "Live server status"),
                description: String(localized: "Every server with a password or key shows its load, CPU, memory, disk and traffic, over a connection of its own."),
                control: makeSwitch(live.isEnabled) { live.isEnabled = $0 }
            ),
            RXFormRowView(
                title: String(localized: "Refresh"),
                description: String(localized: "How often servers and open monitors are read."),
                control: pop
            ),
        ])
    }

    static func makeAbout() -> NSView {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"
        let base = (build == short || build.isEmpty) ? short : "\(short) (\(build))"
        #if DEBUG
            let versionStr = "\(base) · Debug"
        #else
            let versionStr = base
        #endif
        let verLabel = NSTextField.rxLabel(versionStr, font: .monospacedDigitSystemFont(ofSize: 13, weight: .regular), color: .rxInkSecondary)
        verLabel.isSelectable = true

        let notesBtn = RXButton(title: String(localized: "Release Notes"), systemImage: "arrow.up.right.square", kind: .bordered) {
            NSWorkspace.shared.open(UpdateCenter.releaseNotesURL)
        }
        let ghBtn = RXButton(title: "GitHub", systemImage: "arrow.up.right.square", kind: .bordered) {
            NSWorkspace.shared.open(URL(string: "https://github.com/missuo/tamio")!)
        }
        let issuesBtn = RXButton(title: String(localized: "Issues"), systemImage: "arrow.up.right.square", kind: .bordered) {
            NSWorkspace.shared.open(URL(string: "https://github.com/missuo/tamio/issues")!)
        }
        let licBtn = RXButton(title: String(localized: "License…"), kind: .bordered) {
            SheetPresenter.presentController(size: CGSize(width: 600, height: 430)) { dismiss in
                LicenseSheetController(document: .license, onClose: dismiss)
            }
        }
        let eulaBtn = RXButton(title: String(localized: "Agreement…"), kind: .bordered) {
            SheetPresenter.presentController(size: CGSize(width: 600, height: 430)) { dismiss in
                LicenseSheetController(document: .agreement, onClose: dismiss)
            }
        }
        let legalRow = NSStackView(views: [licBtn, eulaBtn])
        legalRow.orientation = .horizontal
        legalRow.spacing = RX.Space.s2

        return divided([
            RXFormRowView(title: String(localized: "Version"), control: verLabel),
            RXFormRowView(title: String(localized: "What's new"), description: String(localized: "This version's release notes. New versions show theirs before they install."), control: notesBtn),
            RXFormRowView(title: String(localized: "Source code"), description: "missuo/tamio on GitHub", control: ghBtn),
            RXFormRowView(title: String(localized: "Report a problem"), description: String(localized: "Bugs and ideas go to the project's issue tracker."), control: issuesBtn),
            RXFormRowView(title: String(localized: "Legal"), control: legalRow),
        ])
    }

    static func makeUpdates() -> NSView {
        let center = UpdateCenter.shared
        guard center.isSupported else {
            return divided([
                RXFormRowView(
                    title: String(localized: "Updates"),
                    description: String(localized: "This copy of Tamio does not update itself; the release from GitHub does."),
                    control: NSView()
                ),
            ])
        }
        let checks = Mac.automaticallyChecksForUpdates ?? false
        let downloads = Mac.automaticallyDownloadsUpdates ?? false
        let dlSwitch = makeSwitch(downloads, enabled: checks) { Mac.automaticallyDownloadsUpdates = $0 }
        let checkSwitch = makeSwitch(checks) { [weak dlSwitch] on in
            Mac.automaticallyChecksForUpdates = on
            dlSwitch?.isEnabled = on
        }
        let lastStr = Mac.lastUpdateCheck.map { String(localized: "Last checked \(RXFormat.relative($0)).") } ?? String(localized: "Not checked yet.")
        let checkBtn = RXButton(title: String(localized: "Check for Updates…"), kind: .bordered) {
            center.checkNow()
        }
        return divided([
            RXFormRowView(title: String(localized: "Check for updates automatically"), description: String(localized: "Once a day. A new version shows at the bottom of the sidebar."), control: checkSwitch),
            RXFormRowView(title: String(localized: "Download updates automatically"), description: String(localized: "Ready to install when you quit Tamio."), control: dlSwitch),
            RXFormRowView(title: String(localized: "Check now"), description: lastStr, control: checkBtn),
        ])
    }

    static func makeAcknowledgements() -> NSView {
        divided([
            RXFormRowView(title: String(localized: "Contributors"), description: "@mizorewww · @missuo · @Lakr233 · @sarkrui · @SukkaW · @thedavidweng · @delete-cloud · @FahimFBA · @pengpercy · @NyaMisty · @FaiChou", control: NSView()),
            RXFormRowView(title: String(localized: "Based on"), description: "mizorewww/catussh · Lakr233/Rayon", control: NSView()),
            RXFormRowView(title: String(localized: "Originally created by"), description: "Lakr Aream (@Lakr233) with @__oquery, @zlind0, @unixzii, @82flex and @xnth97. This version is not affiliated with or endorsed by them.", control: NSView()),
            RXFormRowView(title: String(localized: "Terminal"), description: String(localized: "Ghostty, its configuration catalog and app icon presets (MIT, Ghostty contributors)."), control: NSView()),
            RXFormRowView(title: String(localized: "Libraries"), description: "libssh2 · NSRemoteShell · XMLCoder · SymbolPicker · Keychain", control: NSView()),
            RXFormRowView(title: String(localized: "Icons"), description: String(localized: "The sidebar's icons are Lucide's (ISC, Lucide contributors; portions MIT, Cole Bemis, from Feather)."), control: NSView()),
        ])
    }
}

// MARK: - Native AppKit iCloud Sync Section

@MainActor
private final class CloudSyncSettingsNSView: RXFlippedView {
    private let stack = NSStackView()
    private var showingPassphrase = false
    private var cancellable: AnyCancellable?

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        stack.rxPinEdges(to: self)

        cancellable = CloudSync.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuild() }
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private func rebuild() {
        for sub in stack.arrangedSubviews { stack.removeArrangedSubview(sub); sub.removeFromSuperview() }
        let sync = CloudSync.shared

        let desc = (sync.isOn ? nil : sync.problem) ?? String(localized: "On unless you turn it off, so your servers and what agents did on them are never lost with a Mac. Everything is encrypted on this device before it goes to iCloud.")
        let mainSwitch = makeSwitch(sync.isOn, enabled: sync.problem == nil || sync.isOn) { [weak self] on in
            if on {
                self?.askPassphrase(creating: !sync.hasStoredData, replacing: false)
            } else {
                sync.turnOff()
            }
        }
        var rows: [NSView] = [RXFormRowView(title: String(localized: "Sync with iCloud"), description: desc, control: mainSwitch)]

        if sync.isOn {
            let statusDesc: String
            var statusButtons: [NSView] = []
            switch sync.status {
            case .off: statusDesc = ""
            case let .unavailable(reason): statusDesc = reason
            case .syncing:
                statusDesc = String(localized: "Syncing…")
                let btn = RXButton(title: String(localized: "Sync Now"), kind: .bordered, size: .small) { sync.sync() }
                btn.isEnabled = false
                statusButtons = [btn]
            case let .synced(date):
                statusDesc = String(localized: "Up to date. Last synced at \(date.formatted(date: .omitted, time: .shortened)).")
                statusButtons = [RXButton(title: String(localized: "Sync Now"), kind: .bordered, size: .small) { sync.sync() }]
            case .locked:
                statusDesc = String(localized: "The passphrase on this device does not open what is in iCloud.")
                statusButtons = [
                    RXButton(title: String(localized: "Enter Passphrase…"), kind: .bordered, size: .small) { [weak self] in self?.askPassphrase(creating: false, replacing: false) },
                    RXButton(title: String(localized: "Replace…"), kind: .bordered, size: .small) { [weak self] in self?.askPassphrase(creating: false, replacing: true) },
                ]
            case .unreadable:
                statusDesc = String(localized: "What is in iCloud cannot be read. Replace it with this device's data to go on.")
                statusButtons = [RXButton(title: String(localized: "Replace…"), kind: .bordered, size: .small) { [weak self] in self?.askPassphrase(creating: false, replacing: true) }]
            case let .failed(reason):
                statusDesc = reason
                statusButtons = [RXButton(title: String(localized: "Sync Now"), kind: .bordered, size: .small) { sync.sync() }]
            }
            let stCtrl = NSStackView(views: statusButtons)
            stCtrl.orientation = .horizontal
            stCtrl.spacing = RX.Space.s2
            rows.append(RXFormRowView(title: String(localized: "Status"), description: statusDesc, control: stCtrl))

            rows.append(RXFormRowView(title: String(localized: "Servers"), description: String(localized: "Addresses, names, groups and comments."), control: makeSwitch(sync.syncsServers) { sync.syncsServers = $0 }))
            rows.append(RXFormRowView(title: String(localized: "Identities"), description: String(localized: "User names, passwords and private keys."), control: makeSwitch(sync.syncsIdentities) { sync.syncsIdentities = $0 }))
            rows.append(RXFormRowView(title: String(localized: "Snippets"), description: String(localized: "Saved commands and their groups."), control: makeSwitch(sync.syncsSnippets) { sync.syncsSnippets = $0 }))
            rows.append(RXFormRowView(title: String(localized: "Port forwards"), description: String(localized: "Local and remote forwards, and the server each uses."), control: makeSwitch(sync.syncsPortForwards) { sync.syncsPortForwards = $0 }))
            rows.append(RXFormRowView(title: String(localized: "Known hosts"), description: String(localized: "The servers' keys: one trusted on a device is trusted on the others."), control: makeSwitch(sync.syncsKnownHosts) { sync.syncsKnownHosts = $0 }))
            rows.append(RXFormRowView(title: String(localized: "Settings"), description: String(localized: "Appearance, the terminal's configuration, sessions, hidden files, the connection timeout and live status."), control: makeSwitch(sync.syncsSettings) { sync.syncsSettings = $0 }))
            rows.append(RXFormRowView(title: String(localized: "Agent activity"), description: String(localized: "What agents did on each server, so agents on other devices know."), control: makeSwitch(sync.syncsActivity) { sync.syncsActivity = $0 }))

            let passDesc: String
            if showingPassphrase, let p = sync.currentPassphrase {
                passDesc = "\(p) — " + String(localized: "type it on a device without iCloud Keychain.")
            } else {
                passDesc = String(localized: "Your other devices take it from iCloud Keychain, or ask for it.")
            }
            var passBtns: [NSView] = []
            if sync.currentPassphrase != nil {
                passBtns.append(RXButton(title: showingPassphrase ? String(localized: "Hide") : String(localized: "Show"), kind: .bordered, size: .small) { [weak self] in
                    self?.showingPassphrase.toggle()
                    self?.rebuild()
                })
            }
            passBtns.append(RXButton(title: String(localized: "Change…"), kind: .bordered, size: .small) { [weak self] in
                self?.askPassphrase(creating: false, replacing: true)
            })
            let passStack = NSStackView(views: passBtns)
            passStack.orientation = .horizontal
            passStack.spacing = RX.Space.s2
            rows.append(RXFormRowView(title: String(localized: "Passphrase"), description: passDesc, control: passStack))

            let delBtn = RXButton(title: String(localized: "Delete…"), kind: .bordered, size: .small) {
                Dialogs.requiresConfirmation(
                    message: String(localized: "Delete what Tamio keeps in iCloud?"),
                    informative: String(localized: "Your servers and identities stay on this device. A device that still syncs will store its own again, so turn sync off there too."),
                    confirmTitle: String(localized: "Delete"),
                    destructive: true,
                    always: true
                ) { if $0 { sync.deleteStoredData() } }
            }
            rows.append(RXFormRowView(title: String(localized: "Data in iCloud"), description: String(localized: "Remove it and stop syncing on this device."), control: delBtn))
        }

        for (i, r) in rows.enumerated() {
            stack.addArrangedSubview(r)
            if i < rows.count - 1 { stack.addArrangedSubview(RXHairlineView()) }
        }
    }

    private func askPassphrase(creating: Bool, replacing: Bool) {
        let title = creating ? String(localized: "Create a Sync Passphrase") : (replacing ? String(localized: "Change Sync Passphrase") : String(localized: "Enter Sync Passphrase"))
        let info = creating
            ? String(localized: "Your data is encrypted under this passphrase before it goes to iCloud.")
            : String(localized: "Enter the passphrase used for Tamio iCloud Sync.")
        Mac.alert(message: title, informative: info, buttons: [String(localized: "Continue"), String(localized: "Cancel")], textField: "") { idx, text in
            guard idx == 0, let pass = text?.trimmingCharacters(in: .whitespacesAndNewlines), !pass.isEmpty else {
                MainActor.assumeIsolated { self.rebuild() }
                return
            }
            MainActor.assumeIsolated {
                if replacing { CloudSync.shared.replaceStoredData(passphrase: pass) }
                else { CloudSync.shared.turnOn(passphrase: pass) }
            }
        }
    }

    private func makeSwitch(_ isOn: Bool, enabled: Bool = true, onChange: @escaping (Bool) -> Void) -> NSSwitch {
        let sw = NSSwitch()
        sw.controlSize = .small
        sw.state = isOn ? .on : .off
        sw.isEnabled = enabled
        let box = HostSwitchBox(onChange)
        sw.target = box
        sw.action = #selector(HostSwitchBox.changed(_:))
        objc_setAssociatedObject(sw, &HostSwitchBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return sw
    }
}

private final class HostSwitchBox: NSObject {
    nonisolated(unsafe) static var key: UInt8 = 0
    private let handler: (Bool) -> Void
    init(_ handler: @escaping (Bool) -> Void) { self.handler = handler }
    @objc func changed(_ sender: NSSwitch) { handler(sender.state == .on) }
}

private final class HostPopUpBox: NSObject {
    nonisolated(unsafe) static var key: UInt8 = 0
    private let handler: (Int) -> Void
    init(_ handler: @escaping (Int) -> Void) { self.handler = handler }
    @objc func changed(_ sender: NSPopUpButton) { handler(sender.selectedTag()) }
}

// MARK: - Legal & Agreement Sheets (Pure AppKit)

enum AboutDocument: String, Identifiable {
    case license = "LICENSE"
    case agreement = "EULA"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .license: return String(localized: "License")
        case .agreement: return String(localized: "End User License Agreement")
        }
    }

    var text: String {
        guard let url = Bundle.main.url(forResource: rawValue, withExtension: nil),
              let string = try? String(contentsOf: url, encoding: .utf8)
        else { return String(localized: "The text could not be loaded.") }
        return string
    }
}

@MainActor
final class LicenseSheetController: NSViewController {
    private let document: AboutDocument
    private let onClose: () -> Void

    init(document: AboutDocument, onClose: @escaping () -> Void) {
        self.document = document
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.rxSurface.cgColor
        self.view = root

        let title = NSTextField.rxLabel(document.title, font: .rxSheetTitle, color: .rxInk)
        title.translatesAutoresizingMaskIntoConstraints = false

        let tv = NSTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: 12)
        tv.textColor = .rxInkSecondary
        tv.string = document.text
        tv.textContainerInset = NSSize(width: RX.Space.s4, height: RX.Space.s4)

        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = RX.Radius.lg
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.rxHairline.cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let done = RXButton(title: String(localized: "Done"), kind: .primary, action: onClose)
        let footer = NSStackView(views: [NSView(), done])
        footer.orientation = .horizontal
        footer.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXHairlineView()
        let botLine = RXHairlineView()
        root.addSubview(title); root.addSubview(topLine); root.addSubview(scroll); root.addSubview(botLine); root.addSubview(footer)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: RX.Space.s4),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            topLine.topAnchor.constraint(equalTo: title.bottomAnchor, constant: RX.Space.s3),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: RX.Space.s4),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
            scroll.bottomAnchor.constraint(equalTo: botLine.topAnchor, constant: -RX.Space.s4),
            botLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            botLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            botLine.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s3),
            footer.heightAnchor.constraint(equalToConstant: 44),
        ])
    }
}

@MainActor
final class AgreementSheetController: NSViewController {
    private let onDismiss: () -> Void
    private let continueBtn = RXButton(title: String(localized: "Continue"), kind: .primary)

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.rxSurface.cgColor
        self.view = root

        let title = NSTextField.rxLabel(String(localized: "Welcome to Tamio"), font: .rxSheetTitle, color: .rxInk)
        title.translatesAutoresizingMaskIntoConstraints = false

        let tv = NSTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.font = .systemFont(ofSize: 12)
        tv.textColor = .rxInkSecondary
        tv.string = AboutDocument.agreement.text
        tv.textContainerInset = NSSize(width: RX.Space.s4, height: RX.Space.s4)

        let scroll = NSScrollView()
        scroll.documentView = tv
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = RX.Radius.lg
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.rxHairline.cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let agreeCheck = NSButton(checkboxWithTitle: String(localized: "I have read and agree to the license"), target: self, action: #selector(agreeChanged(_:)))
        agreeCheck.font = .rxBody
        agreeCheck.translatesAutoresizingMaskIntoConstraints = false

        let quitBtn = RXButton(title: String(localized: "Quit"), kind: .bordered) { Mac.terminate() }
        continueBtn.isEnabled = false
        continueBtn.onAction = { [weak self] in
            TamioStore.shared.licenseAgreed = true
            self?.onDismiss()
        }
        let footer = NSStackView(views: [quitBtn, NSView(), continueBtn])
        footer.orientation = .horizontal
        footer.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXHairlineView()
        let botLine = RXHairlineView()
        root.addSubview(title); root.addSubview(topLine); root.addSubview(scroll); root.addSubview(agreeCheck); root.addSubview(botLine); root.addSubview(footer)
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: RX.Space.s4),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            topLine.topAnchor.constraint(equalTo: title.bottomAnchor, constant: RX.Space.s3),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: RX.Space.s4),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
            scroll.bottomAnchor.constraint(equalTo: agreeCheck.topAnchor, constant: -RX.Space.s3),
            agreeCheck.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            agreeCheck.bottomAnchor.constraint(equalTo: botLine.topAnchor, constant: -RX.Space.s3),
            botLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            botLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            botLine.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s3),
            footer.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    @objc private func agreeChanged(_ sender: NSButton) {
        continueBtn.isEnabled = (sender.state == .on)
    }
}
