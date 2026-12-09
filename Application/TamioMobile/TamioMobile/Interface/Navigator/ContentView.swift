//
//  ContentView.swift
//  TamioMobile
//
//  Pure UIKit adaptive root shell:
//  - Compact (iPhone): UITabBarController (Home · Servers · Sessions · Snippets · More)
//  - Regular (iPad): UISplitViewController with native sidebar & cached detail pages.
//

import Combine
import MachineStatusView
import TamioDesign
import TamioModule
import UIKit

@MainActor
final class RootContainerViewController: UIViewController {
    private var currentChild: UIViewController?
    private var isCompactLayout: Bool?

    private var shouldUseCompact: Bool {
        switch traitCollection.horizontalSizeClass {
        case .compact: return true
        case .regular: return false
        case .unspecified: return UIDevice.current.userInterfaceIdiom == .phone
        @unknown default: return UIDevice.current.userInterfaceIdiom == .phone
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .rxWindow
        view.tintColor = .rxAccent
        applyLayout(compact: shouldUseCompact)
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in
            self.applyLayout(compact: self.shouldUseCompact)
        }
    }

    private func applyLayout(compact: Bool) {
        guard isCompactLayout != compact else { return }
        isCompactLayout = compact

        if let existing = currentChild {
            existing.willMove(toParent: nil)
            existing.view.removeFromSuperview()
            existing.removeFromParent()
        }

        let next: UIViewController = compact ? CompactTabBarController() : PadSplitViewController()
        addChild(next)
        view.addSubview(next.view)
        next.view.rxPinEdges(to: view)
        next.didMove(toParent: self)
        currentChild = next
    }
}

// MARK: - iPhone Tab Bar

@MainActor
final class CompactTabBarController: UITabBarController {
    private var cancellables = Set<AnyCancellable>()
    private var sessionsNav: UINavigationController!

    override func viewDidLoad() {
        super.viewDidLoad()
        view.tintColor = .rxAccent

        let home = UINavigationController(rootViewController: HomeViewController())
        home.tabBarItem = UITabBarItem(title: String(localized: "Home"), image: UIImage(systemName: "house"), tag: 0)

        let servers = UINavigationController(rootViewController: ServersViewController())
        servers.tabBarItem = UITabBarItem(title: String(localized: "Servers"), image: UIImage(systemName: "server.rack"), tag: 1)

        let sessions = UINavigationController(rootViewController: SessionsViewController())
        sessions.tabBarItem = UITabBarItem(title: String(localized: "Sessions"), image: UIImage(systemName: "terminal"), tag: 2)
        sessionsNav = sessions

        let snippets = UINavigationController(rootViewController: SnippetViewController())
        snippets.tabBarItem = UITabBarItem(title: String(localized: "Snippets"), image: UIImage(systemName: "chevron.left.forwardslash.chevron.right"), tag: 3)

        let more = UINavigationController(rootViewController: MoreViewController())
        more.tabBarItem = UITabBarItem(title: String(localized: "More"), image: UIImage(systemName: "ellipsis"), tag: 4)

        viewControllers = [home, servers, sessions, snippets, more]

        #if DEBUG
            switch ProcessInfo.processInfo.environment["TAMIO_PREVIEW_TAB"] {
            case "servers": selectedIndex = 1
            case "sessions": selectedIndex = 2
            case "snippets": selectedIndex = 3
            case "more": selectedIndex = 4
            default: break
            }
        #endif

        Publishers.CombineLatest3(
            TerminalManager.shared.$terminals,
            MonitorCenter.shared.$sessions,
            FileTransferManager.shared.$transfers
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] t, m, f in
            let count = t.count + m.count + f.count
            self?.sessionsNav.tabBarItem.badgeValue = count > 0 ? "\(count)" : nil
        }
        .store(in: &cancellables)
    }
}

// MARK: - iPad Split View

@MainActor
final class PadSplitViewController: UISplitViewController {
    enum Route: Hashable {
        case home
        case servers
        case identities
        case snippets
        case portForward
        case settings
        case terminal(UUID)
        case monitor(UUID)
        case transfer(UUID)
    }

    private let sidebarVC = PadSidebarViewController()
    private let detailNav = UINavigationController()
    private var cachedPlaces: [Route: UIViewController] = [:]
    private var terminalControllers: [UUID: UIViewController] = [:]
    private var monitorControllers: [UUID: UIViewController] = [:]
    private var transferControllers: [UUID: UIViewController] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var currentRoute: Route = .home

    init() {
        super.init(style: .doubleColumn)
        preferredDisplayMode = .oneBesideSecondary
        preferredSplitBehavior = .tile
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.tintColor = .rxAccent
        sidebarVC.onSelectRoute = { [weak self] route in
            self?.navigate(to: route)
        }
        let sidebarNav = UINavigationController(rootViewController: sidebarVC)
        setViewController(sidebarNav, for: .primary)
        setViewController(detailNav, for: .secondary)

        var initial: Route = .home
        #if DEBUG
            switch ProcessInfo.processInfo.environment["TAMIO_PREVIEW_ROUTE"] {
            case "servers": initial = .servers
            case "identities": initial = .identities
            case "snippets": initial = .snippets
            case "portforward": initial = .portForward
            case "settings": initial = .settings
            default: break
            }
        #endif
        navigate(to: initial)
        sidebarVC.select(route: initial)

        TerminalManager.shared.$terminals
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                guard let self else { return }
                let alive = Set(list.map(\.id))
                self.prune(&self.terminalControllers, keeping: alive)
                if case let .terminal(id) = self.currentRoute, !alive.contains(id) {
                    self.navigate(to: .home)
                    self.sidebarVC.select(route: .home)
                }
            }
            .store(in: &cancellables)

        MonitorCenter.shared.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                guard let self else { return }
                let alive = Set(list.map(\.id))
                self.prune(&self.monitorControllers, keeping: alive)
                if case let .monitor(id) = self.currentRoute, !alive.contains(id) {
                    self.navigate(to: .home)
                    self.sidebarVC.select(route: .home)
                }
            }
            .store(in: &cancellables)

        FileTransferManager.shared.$transfers
            .receive(on: DispatchQueue.main)
            .sink { [weak self] list in
                guard let self else { return }
                let alive = Set(list.map(\.id))
                self.prune(&self.transferControllers, keeping: alive)
                if case let .transfer(id) = self.currentRoute, !alive.contains(id) {
                    self.navigate(to: .home)
                    self.sidebarVC.select(route: .home)
                }
            }
            .store(in: &cancellables)
    }

    private func prune(_ dict: inout [UUID: UIViewController], keeping alive: Set<UUID>) {
        for key in Array(dict.keys) where !alive.contains(key) {
            dict.removeValue(forKey: key)
        }
    }

    private func navigate(to route: Route) {
        currentRoute = route
        let vc = resolveViewController(for: route)
        detailNav.setViewControllers([vc], animated: false)
    }

    private func resolveViewController(for route: Route) -> UIViewController {
        switch route {
        case .home, .servers, .identities, .snippets, .portForward, .settings:
            if let cached = cachedPlaces[route] { return cached }
            let vc: UIViewController
            switch route {
            case .home: vc = HomeViewController()
            case .servers: vc = ServersViewController()
            case .identities: vc = IdentityViewController()
            case .snippets: vc = SnippetViewController()
            case .portForward: vc = PortForwardViewController()
            case .settings: vc = SettingsViewController()
            default: vc = HomeViewController()
            }
            cachedPlaces[route] = vc
            return vc

        case let .terminal(id):
            if let cached = terminalControllers[id] { return cached }
            if let ctx = TerminalManager.shared.terminals.first(where: { $0.id == id }) {
                let vc = TerminalViewController(context: ctx)
                terminalControllers[id] = vc
                return vc
            }
            return resolveViewController(for: .home)

        case let .monitor(id):
            if let cached = monitorControllers[id] { return cached }
            if let session = MonitorCenter.shared.session(withID: id) {
                let vc = MonitorViewController(session: session)
                monitorControllers[id] = vc
                return vc
            }
            return resolveViewController(for: .home)

        case let .transfer(id):
            if let cached = transferControllers[id] { return cached }
            if let ctx = FileTransferManager.shared.transfers.first(where: { $0.id == id }) {
                let vc = FileTransferViewController(context: ctx)
                transferControllers[id] = vc
                return vc
            }
            return resolveViewController(for: .home)
        }
    }
}

@MainActor
private final class PadSidebarViewController: UITableViewController {
    typealias Route = PadSplitViewController.Route

    var onSelectRoute: ((Route) -> Void)?

    private struct SectionModel {
        let title: String?
        let items: [RowItem]
    }

    private struct RowItem {
        let title: String
        let icon: String
        let route: Route
        let badge: Int?
        let closeAction: (() -> Void)?
    }

    private var sections: [SectionModel] = []
    private var selectedRoute: Route = .home
    private var cancellables = Set<AnyCancellable>()

    init() {
        super.init(style: .insetGrouped)
        title = "Tamio"
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .rxWindow
        tableView.selectionFollowsFocus = false
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        bindState()
        rebuild()
    }

    func select(route: Route) {
        selectedRoute = route
        highlightSelection()
    }

    private func bindState() {
        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(100), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &cancellables)

        Publishers.CombineLatest3(
            TerminalManager.shared.$terminals,
            MonitorCenter.shared.$sessions,
            FileTransferManager.shared.$transfers
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _, _ in self?.rebuild() }
        .store(in: &cancellables)
    }

    private func rebuild() {
        let store = TamioStore.shared
        var out: [SectionModel] = [
            SectionModel(title: nil, items: [
                RowItem(title: String(localized: "Home"), icon: "house", route: .home, badge: nil, closeAction: nil),
            ]),
            SectionModel(title: String(localized: "Manage"), items: [
                RowItem(title: String(localized: "Servers"), icon: "server.rack", route: .servers, badge: store.machineGroup.count, closeAction: nil),
                RowItem(title: String(localized: "Identities"), icon: "person", route: .identities, badge: store.identityGroup.count, closeAction: nil),
                RowItem(title: String(localized: "Snippets"), icon: "chevron.left.forwardslash.chevron.right", route: .snippets, badge: store.snippetGroup.count, closeAction: nil),
                RowItem(title: String(localized: "Port Forward"), icon: "arrow.right", route: .portForward, badge: store.portForwardGroup.count, closeAction: nil),
            ]),
        ]

        var sessionItems: [RowItem] = []
        for ctx in TerminalManager.shared.terminals {
            sessionItems.append(RowItem(title: ctx.navigationTitle, icon: "terminal", route: .terminal(ctx.id), badge: nil) {
                TerminalManager.shared.end(for: ctx.id)
            })
        }
        for s in MonitorCenter.shared.sessions {
            sessionItems.append(RowItem(title: s.machine.name, icon: "waveform.path.ecg", route: .monitor(s.id), badge: nil) {
                MonitorCenter.shared.end(s.id)
            })
        }
        if !sessionItems.isEmpty {
            out.append(SectionModel(title: String(localized: "Sessions"), items: sessionItems))
        }

        let transferItems = FileTransferManager.shared.transfers.map { ctx in
            RowItem(title: ctx.machine.name, icon: "arrow.up.arrow.down", route: .transfer(ctx.id), badge: nil) {
                FileTransferManager.shared.end(for: ctx.id)
            }
        }
        if !transferItems.isEmpty {
            out.append(SectionModel(title: String(localized: "File Transfer"), items: transferItems))
        }

        out.append(SectionModel(title: nil, items: [
            RowItem(title: String(localized: "Settings"), icon: "gearshape", route: .settings, badge: nil, closeAction: nil),
        ]))

        sections = out
        tableView.reloadData()
        highlightSelection()
    }

    private func highlightSelection() {
        for (sIdx, sec) in sections.enumerated() {
            if let rIdx = sec.items.firstIndex(where: { $0.route == selectedRoute }) {
                tableView.selectRow(at: IndexPath(row: rIdx, section: sIdx), animated: false, scrollPosition: .none)
                return
            }
        }
    }

    override func numberOfSections(in _: UITableView) -> Int { sections.count }
    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].items.count }
    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        let item = sections[indexPath.section].items[indexPath.row]
        cell.focusEffect = nil
        cell.configurationUpdateHandler = { cell, state in
            var cfg = UIListContentConfiguration.valueCell()
            cfg.text = item.title
            cfg.image = UIImage(systemName: item.icon)
            let active = state.isSelected || state.isHighlighted
            cfg.textProperties.color = active ? .rxAccent : .rxInk
            cfg.textProperties.font = active ? .rxBodyStrong : .rxBody
            cfg.imageProperties.tintColor = .rxAccent
            if let badge = item.badge, badge > 0 {
                cfg.secondaryText = "\(badge)"
                cfg.secondaryTextProperties.color = active ? .rxAccent : .rxInkSecondary
            }
            cell.contentConfiguration = cfg

            var bg = UIBackgroundConfiguration.listGroupedCell()
            bg.backgroundColor = active ? .rxAccentFill : .rxSurface
            cell.backgroundConfiguration = bg
        }
        cell.setNeedsUpdateConfiguration()
        if let close = item.closeAction {
            var btnCfg = UIButton.Configuration.plain()
            btnCfg.image = UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .regular))
            btnCfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 0)
            let btn = UIButton(configuration: btnCfg, primaryAction: UIAction { _ in close() })
            btn.tintColor = .rxInkTertiary
            btn.sizeToFit()
            btn.accessibilityLabel = String(localized: "Close Session")
            cell.accessoryView = btn
        } else {
            cell.accessoryView = nil
        }
        return cell
    }

    override func tableView(_: UITableView, didSelectRowAt indexPath: IndexPath) {
        let item = sections[indexPath.section].items[indexPath.row]
        selectedRoute = item.route
        onSelectRoute?(item.route)
    }

    override func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard let close = sections[indexPath.section].items[indexPath.row].closeAction else { return nil }
        let action = UIContextualAction(style: .destructive, title: String(localized: "Close")) { _, _, done in
            close()
            done(true)
        }
        action.image = UIImage(systemName: "xmark")
        return UISwipeActionsConfiguration(actions: [action])
    }
}

// MARK: - Sessions Tab (iPhone)

@MainActor
final class SessionsViewController: UITableViewController {
    private var cancellables = Set<AnyCancellable>()
    private var emptyView: UIView?

    private enum SessionEntry {
        case terminal(TerminalContext)
        case monitor(MonitorSession)
        case transfer(FileTransferContext)
    }

    private struct Section {
        let title: String
        let items: [SessionEntry]
    }

    private var sections: [Section] = []

    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "Sessions")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .rxWindow
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")

        Publishers.CombineLatest3(
            TerminalManager.shared.$terminals,
            MonitorCenter.shared.$sessions,
            FileTransferManager.shared.$transfers
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _, _ in self?.rebuild() }
        .store(in: &cancellables)

        rebuild()
    }

    private func rebuild() {
        var out: [Section] = []
        let terms = TerminalManager.shared.terminals
        if !terms.isEmpty {
            out.append(Section(title: String(localized: "Terminals"), items: terms.map { .terminal($0) }))
        }
        let mons = MonitorCenter.shared.sessions
        if !mons.isEmpty {
            out.append(Section(title: String(localized: "Monitors"), items: mons.map { .monitor($0) }))
        }
        let xfers = FileTransferManager.shared.transfers
        if !xfers.isEmpty {
            out.append(Section(title: String(localized: "File Transfers"), items: xfers.map { .transfer($0) }))
        }
        sections = out
        let totalCount = terms.count + mons.count + xfers.count
        if totalCount > 0 {
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                title: String(localized: "Close All"),
                style: .plain,
                target: self,
                action: #selector(closeAllTapped)
            )
            navigationItem.rightBarButtonItem?.tintColor = .rxDanger
        } else {
            navigationItem.rightBarButtonItem = nil
        }
        if out.isEmpty {
            tableView.backgroundView = RXUIEmptyStateView(icon: "terminal", title: String(localized: "No sessions"), message: "")
        } else {
            tableView.backgroundView = nil
        }
        tableView.reloadData()
    }

    @objc private func closeAllTapped() {
        let terms = TerminalManager.shared.terminals
        let mons = MonitorCenter.shared.sessions
        let xfers = FileTransferManager.shared.transfers
        let total = terms.count + mons.count + xfers.count
        guard total > 0 else { return }
        let performClose: () -> Void = {
            for t in terms { TerminalManager.shared.end(for: t.id) }
            for m in mons { MonitorCenter.shared.end(m.id) }
            for x in xfers { FileTransferManager.shared.end(for: x.id) }
        }
        if !terms.isEmpty, !TamioStore.shared.disableConformation {
            UIBridge.requiresConfirmation(
                message: String(localized: "Close all \(total) sessions?"),
                confirmTitle: String(localized: "Close All"),
                destructive: true
            ) { confirmed in
                if confirmed { performClose() }
            }
        } else {
            performClose()
        }
    }

    override func numberOfSections(in _: UITableView) -> Int { sections.count }
    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].items.count }
    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? { sections[section].title }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var cfg = cell.defaultContentConfiguration()
        switch sections[indexPath.section].items[indexPath.row] {
        case let .terminal(ctx):
            cfg.text = ctx.navigationTitle
            cfg.image = UIImage(systemName: "terminal")
        case let .monitor(session):
            cfg.text = session.machine.name
            cfg.image = UIImage(systemName: "waveform.path.ecg")
        case let .transfer(ctx):
            cfg.text = ctx.machine.name
            cfg.image = UIImage(systemName: "arrow.up.arrow.down")
        }
        cfg.imageProperties.tintColor = .rxInkSecondary
        cell.contentConfiguration = cfg
        cell.accessoryType = .disclosureIndicator
        cell.backgroundColor = .rxSurface
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch sections[indexPath.section].items[indexPath.row] {
        case let .terminal(ctx):
            navigationController?.pushViewController(TerminalViewController(context: ctx), animated: true)
        case let .monitor(session):
            navigationController?.pushViewController(MonitorViewController(session: session), animated: true)
        case let .transfer(ctx):
            navigationController?.pushViewController(FileTransferViewController(context: ctx), animated: true)
        }
    }

    override func tableView(
        _: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        let item = sections[indexPath.section].items[indexPath.row]
        let action = UIContextualAction(style: .destructive, title: String(localized: "Close")) { _, _, done in
            switch item {
            case let .terminal(ctx): TerminalManager.shared.end(for: ctx.id)
            case let .monitor(s): MonitorCenter.shared.end(s.id)
            case let .transfer(ctx): FileTransferManager.shared.end(for: ctx.id)
            }
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [action])
    }
}

// MARK: - More Tab (iPhone)

@MainActor
final class MoreViewController: UITableViewController {
    private var cancellables = Set<AnyCancellable>()
    private var didPreviewPush = false

    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "More")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .rxWindow
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "more")
        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(150), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.tableView.reloadData() }
            .store(in: &cancellables)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        #if DEBUG
            guard !didPreviewPush else { return }
            didPreviewPush = true
            switch ProcessInfo.processInfo.environment["TAMIO_PREVIEW_MORE"] {
            case "identities": navigationController?.pushViewController(IdentityViewController(), animated: false)
            case "portforward": navigationController?.pushViewController(PortForwardViewController(), animated: false)
            case "settings": navigationController?.pushViewController(SettingsViewController(), animated: false)
            default: break
            }
        #endif
    }

    override func numberOfSections(in _: UITableView) -> Int { 2 }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 2 : 4
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? String(localized: "Manage") : String(localized: "App")
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? appVersion : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "more", for: indexPath)
        var cfg = UIListContentConfiguration.valueCell()
        cfg.imageProperties.tintColor = .rxAccent
        let store = TamioStore.shared
        if indexPath.section == 0 {
            if indexPath.row == 0 {
                cfg.text = String(localized: "Identities")
                cfg.image = UIImage(systemName: "person")
                cfg.secondaryText = "\(store.identityGroup.count)"
            } else {
                cfg.text = String(localized: "Port Forward")
                cfg.image = UIImage(systemName: "arrow.right")
                cfg.secondaryText = "\(store.portForwardGroup.count)"
            }
        } else {
            switch indexPath.row {
            case 0:
                cfg.text = String(localized: "Settings")
                cfg.image = UIImage(systemName: "gearshape")
            case 1:
                cfg.text = String(localized: "Logs")
                cfg.image = UIImage(systemName: "doc.text.magnifyingglass")
            case 2:
                cfg.text = String(localized: "License")
                cfg.image = UIImage(systemName: "doc.text")
            default:
                cfg.text = String(localized: "Source Code")
                cfg.image = UIImage(systemName: "chevron.left.forwardslash.chevron.right")
            }
        }
        cell.contentConfiguration = cfg
        cell.accessoryType = .disclosureIndicator
        cell.backgroundColor = .rxSurface
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            if indexPath.row == 0 {
                navigationController?.pushViewController(IdentityViewController(), animated: true)
            } else {
                navigationController?.pushViewController(PortForwardViewController(), animated: true)
            }
        } else {
            switch indexPath.row {
            case 0: navigationController?.pushViewController(SettingsViewController(), animated: true)
            case 1: navigationController?.pushViewController(LogViewController(), animated: true)
            case 2: navigationController?.pushViewController(LicenseViewController(), animated: true)
            default:
                if let url = URL(string: "https://github.com/missuo/tamio") {
                    UIBridge.open(url: url)
                }
            }
        }
    }
}

var appVersion: String {
    let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"
    #if DEBUG
        return "Tamio \(short) (\(build)) · Debug"
    #else
        return "Tamio \(short) (\(build))"
    #endif
}
