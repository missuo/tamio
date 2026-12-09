//
//  PortForwardView.swift
//  TamioMobile
//
//  Pure UIKit Port Forwards list with live UISwitch toggles.
//

import Combine
import TamioDesign
import TamioModule
import UIKit

@MainActor
final class PortForwardViewController: UITableViewController, UISearchResultsUpdating {
    private var forwards: [RDPortForward] = []
    private var searchText = ""
    private var cancellables = Set<AnyCancellable>()
    private var stopAllBtn: UIBarButtonItem!

    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "Port Forward")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .rxWindow
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "pf")

        let addBtn = UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: self, action: #selector(newForwardTapped))
        stopAllBtn = UIBarButtonItem(image: UIImage(systemName: "stop.circle"), style: .plain, target: self, action: #selector(stopAllTapped))
        navigationItem.rightBarButtonItems = [addBtn, stopAllBtn]

        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        search.searchBar.placeholder = String(localized: "Search forwards")
        navigationItem.searchController = search

        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(80), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)

        PortForwardBackend.shared.objectWillChange
            .throttle(for: .milliseconds(80), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)

        reloadData()
    }

    private func reloadData() {
        let all = TamioStore.shared.portForwardGroup.forwards
        if searchText.isEmpty {
            forwards = all
        } else {
            let key = searchText.lowercased()
            forwards = all.filter {
                $0.targetHost.lowercased().contains(key)
                    || String($0.targetPort).contains(key)
                    || String($0.bindPort).contains(key)
                    || ($0.getMachineName() ?? "").lowercased().contains(key)
            }
        }
        stopAllBtn.isEnabled = !PortForwardBackend.shared.container.isEmpty

        if all.isEmpty {
            tableView.backgroundView = RXUIEmptyStateView(
                icon: "arrow.right",
                title: String(localized: "No port forwards"),
                message: "",
                primaryTitle: String(localized: "New Port Forward")
            ) { [weak self] in self?.newForwardTapped() }
        } else if forwards.isEmpty {
            tableView.backgroundView = RXUIEmptyStateView(icon: "magnifyingglass", title: String(localized: "No matches"), message: "")
        } else {
            tableView.backgroundView = nil
        }
        tableView.reloadData()
    }

    @objc private func newForwardTapped() {
        TamioUtil.presentModalSheet(EditPortForwardViewController(), wrapInNav: true)
    }

    @objc private func stopAllTapped() {
        for ctx in PortForwardBackend.shared.container {
            PortForwardBackend.shared.endSession(withPortForwardID: ctx.info.id)
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != searchText else { return }
        searchText = text
        reloadData()
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int { forwards.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "pf", for: indexPath)
        let fwd = forwards[indexPath.row]
        let running = PortForwardBackend.shared.sessionExists(withPortForwardID: fwd.id)

        var cfg = UIListContentConfiguration.subtitleCell()
        cfg.text = fwd.shortDescription()
        cfg.textProperties.font = .rxCode
        cfg.secondaryText = fwd.getMachineName() ?? String(localized: "No server")
        cfg.secondaryTextProperties.color = running ? .rxSuccess : .rxInkSecondary
        cell.contentConfiguration = cfg
        cell.backgroundColor = .rxSurface

        let sw = UISwitch()
        sw.onTintColor = .rxAccentSolid
        sw.isOn = running
        sw.addAction(UIAction { [weak sw] _ in
            guard let sw else { return }
            if sw.isOn {
                PortForwardBackend.shared.createSession(withPortForwardID: fwd.id)
            } else {
                PortForwardBackend.shared.endSession(withPortForwardID: fwd.id)
            }
        }, for: .valueChanged)
        cell.accessoryView = sw
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let fwd = forwards[indexPath.row]
        guard !PortForwardBackend.shared.sessionExists(withPortForwardID: fwd.id) else { return }
        TamioUtil.presentModalSheet(EditPortForwardViewController(requestPortForward: fwd.id), wrapInNav: true)
    }

    override func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        let fwd = forwards[indexPath.row]
        let running = PortForwardBackend.shared.sessionExists(withPortForwardID: fwd.id)
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            var actions: [UIAction] = []
            let edit = UIAction(title: String(localized: "Edit…"), image: UIImage(systemName: "pencil"), attributes: running ? .disabled : []) { _ in
                TamioUtil.presentModalSheet(EditPortForwardViewController(requestPortForward: fwd.id), wrapInNav: true)
            }
            actions.append(edit)
            actions.append(UIAction(title: String(localized: "Duplicate"), image: UIImage(systemName: "plus.square.on.square")) { _ in
                PortForwardActions.duplicate(fwd.id)
            })
            if let cmd = fwd.getCommand() {
                actions.append(UIAction(title: String(localized: "Copy SSH Command"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIBridge.sendPasteboard(str: cmd)
                })
            }
            actions.append(UIAction(title: String(localized: "Delete…"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                PortForwardActions.delete(fwd.id)
            })
            return UIMenu(children: actions)
        }
    }
}

@MainActor
enum PortForwardActions {
    static func duplicate(_ id: RDPortForward.ID) {
        var copy = TamioStore.shared.portForwardGroup[id]
        copy.id = UUID()
        TamioStore.shared.portForwardGroup.insert(copy)
    }

    static func delete(_ id: RDPortForward.ID) {
        let forward = TamioStore.shared.portForwardGroup[id]
        UIBridge.requiresConfirmation(
            message: String(localized: "Delete the forward on port \(forward.bindPort)?"),
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            guard confirmed else { return }
            PortForwardBackend.shared.endSession(withPortForwardID: id)
            TamioStore.shared.portForwardGroup.delete(id)
        }
    }
}
