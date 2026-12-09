//
//  IdentityView.swift
//  TamioMobile
//
//  Pure UIKit grouped Identities list.
//

import Combine
import TamioDesign
import TamioModule
import UIKit

@MainActor
final class IdentityViewController: UITableViewController, UISearchResultsUpdating {
    private var groups: [(name: String, identities: [RDIdentity])] = []
    private var searchText = ""
    private var cancellables = Set<AnyCancellable>()

    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "Identities")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .rxWindow
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "id")

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "plus"),
            style: .plain,
            target: self,
            action: #selector(newIdentityTapped)
        )

        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        search.searchBar.placeholder = String(localized: "Search identities")
        navigationItem.searchController = search

        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(80), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)

        reloadData()
    }

    private func reloadData() {
        let all = TamioStore.shared.identityGroup.shared
        let filtered: [RDIdentity]
        if searchText.isEmpty {
            filtered = all
        } else {
            let key = searchText.lowercased()
            filtered = all.filter {
                $0.name.lowercased().contains(key)
                    || $0.group.lowercased().contains(key)
                    || $0.comment.lowercased().contains(key)
                    || $0.username.lowercased().contains(key)
            }
        }
        let names = Set(filtered.map(\.group)).sorted { lhs, rhs in
            if lhs.isEmpty { return false }
            if rhs.isEmpty { return true }
            return lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
        groups = names.map { name in
            (name, filtered.filter { $0.group == name }.sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            })
        }

        if all.isEmpty {
            tableView.backgroundView = RXUIEmptyStateView(
                icon: "person",
                title: String(localized: "No identities yet"),
                message: String(localized: "SSH keys you can use on any server, as any user."),
                primaryTitle: String(localized: "New Key")
            ) { [weak self] in self?.newIdentityTapped() }
        } else if filtered.isEmpty {
            tableView.backgroundView = RXUIEmptyStateView(icon: "magnifyingglass", title: String(localized: "No matches"), message: "")
        } else {
            tableView.backgroundView = nil
        }
        tableView.reloadData()
    }

    @objc private func newIdentityTapped() {
        TamioUtil.presentModalSheet(EditIdentityViewController(), wrapInNav: true)
    }

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != searchText else { return }
        searchText = text
        reloadData()
    }

    override func numberOfSections(in _: UITableView) -> Int { groups.count }
    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int { groups[section].identities.count }
    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        let n = groups[section].name
        return n.isEmpty ? String(localized: "Ungrouped") : n
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "id", for: indexPath)
        let id = groups[indexPath.section].identities[indexPath.row]
        var cfg = UIListContentConfiguration.subtitleCell()
        cfg.text = id.displayName
        cfg.secondaryText = id.shortDescription()
        cfg.secondaryTextProperties.color = .rxInkSecondary
        cfg.image = UIImage(systemName: id.privateKey.isEmpty ? "person.badge.key" : "key.fill")
        cfg.imageProperties.tintColor = .rxAccent
        cell.contentConfiguration = cfg
        cell.accessoryType = .disclosureIndicator
        cell.backgroundColor = .rxSurface
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let id = groups[indexPath.section].identities[indexPath.row]
        navigationController?.pushViewController(EditIdentityViewController(requestIdentity: id.id), animated: true)
    }

    override func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        let identity = groups[indexPath.section].identities[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            var actions: [UIAction] = [
                UIAction(title: String(localized: "Duplicate"), image: UIImage(systemName: "plus.square.on.square")) { _ in
                    IdentityActions.duplicate(identity.id)
                },
            ]
            if !identity.publicKey.isEmpty {
                actions.append(UIAction(title: String(localized: "Copy Public Key"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIBridge.sendPasteboard(str: identity.publicKey)
                })
            }
            actions.append(UIAction(title: String(localized: "Delete…"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                IdentityActions.delete(identity.id)
            })
            return UIMenu(children: actions)
        }
    }
}

@MainActor
enum IdentityActions {
    static func duplicate(_ id: RDIdentity.ID) {
        var copy = TamioStore.shared.identityGroup[id]
        guard copy.hasCredentials else { return }
        copy.id = UUID()
        copy.name = copy.displayName + " copy"
        TamioStore.shared.identityGroup.insert(copy)
    }

    static func delete(_ id: RDIdentity.ID) {
        let store = TamioStore.shared
        let identity = store.identityGroup[id]
        let users = store.machineGroup.machines.filter { $0.associatedIdentity == id.uuidString }.count
        UIBridge.requiresConfirmation(
            message: String(localized: "Delete identity \(identity.displayName)?"),
            informative: users > 0
                ? (users == 1 ? String(localized: "1 server uses it and will try automatic identities instead.") : String(localized: "\(users) servers use it and will try automatic identities instead."))
                : String(localized: "Its password and keys are removed from Tamio."),
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            guard confirmed else { return }
            store.identityGroup.delete(id)
        }
    }
}
