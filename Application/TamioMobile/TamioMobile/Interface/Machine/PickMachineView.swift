//
//  PickMachineView.swift
//  TamioMobile
//
//  Pure UIKit server picker sheet (single or multi select).
//

import TamioDesign
import TamioModule
import UIKit

@MainActor
final class PickMachineViewController: UITableViewController, UISearchResultsUpdating {
    private let canSelectMany: Bool
    private let onComplete: ([RDMachine.ID]) -> Void
    private var selected: Set<RDMachine.ID> = []
    private var allMachines: [RDMachine] = []
    private var filtered: [RDMachine] = []
    private var searchText = ""

    init(canSelectMany: Bool = true, completion: @escaping ([RDMachine.ID]) -> Void) {
        self.canSelectMany = canSelectMany
        onComplete = completion
        super.init(style: .insetGrouped)
        title = canSelectMany ? String(localized: "Select Servers") : String(localized: "Select Server")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .rxWindow
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "m")

        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
        if canSelectMany {
            navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: self, action: #selector(doneTapped))
        }

        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        search.searchBar.placeholder = String(localized: "Search servers")
        navigationItem.searchController = search

        allMachines = TamioStore.shared.machineGroup.machines.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        applyFilter()
    }

    private func applyFilter() {
        filtered = searchText.isEmpty ? allMachines : allMachines.filter { $0.isQualifiedForSearch(text: searchText) }
        tableView.backgroundView = filtered.isEmpty
            ? RXUIEmptyStateView(icon: "server.rack", title: String(localized: "No servers"), message: "")
            : nil
        tableView.reloadData()
    }

    func updateSearchResults(for searchController: UISearchController) {
        searchText = searchController.searchBar.text ?? ""
        applyFilter()
    }

    @objc private func cancelTapped() {
        dismiss(animated: true) { [onComplete] in onComplete([]) }
    }

    @objc private func doneTapped() {
        let result = Array(selected)
        dismiss(animated: true) { [onComplete] in onComplete(result) }
    }

    override func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int { filtered.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "m", for: indexPath)
        let m = filtered[indexPath.row]
        var cfg = UIListContentConfiguration.subtitleCell()
        cfg.text = m.name
        cfg.secondaryText = "\(m.remoteAddress):\(m.remotePort)"
        cfg.secondaryTextProperties.color = .rxInkSecondary
        cfg.secondaryTextProperties.font = .rxCode
        cell.contentConfiguration = cfg
        cell.accessoryType = selected.contains(m.id) ? .checkmark : .none
        cell.backgroundColor = .rxSurface
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let m = filtered[indexPath.row]
        if canSelectMany {
            if selected.contains(m.id) { selected.remove(m.id) } else { selected.insert(m.id) }
            tableView.reloadRows(at: [indexPath], with: .none)
        } else {
            dismiss(animated: true) { [onComplete] in onComplete([m.id]) }
        }
    }
}
