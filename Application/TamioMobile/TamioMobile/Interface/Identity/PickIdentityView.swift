//
//  PickIdentityView.swift
//  TamioMobile
//
//  Pure UIKit identity picker sheet.
//

import TamioDesign
import TamioModule
import UIKit

@MainActor
final class PickIdentityViewController: UITableViewController {
    private let onSelect: (RDIdentity.ID?) -> Void
    private var identities: [RDIdentity] = []

    init(completion: @escaping (RDIdentity.ID?) -> Void) {
        onSelect = completion
        super.init(style: .insetGrouped)
        title = String(localized: "Select Identity")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .rxWindow
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "id")
        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
        identities = TamioStore.shared.identityGroup.shared.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }

    @objc private func cancelTapped() {
        dismiss(animated: true) { [onSelect] in onSelect(nil) }
    }

    override func numberOfSections(in _: UITableView) -> Int { 2 }
    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : identities.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "id", for: indexPath)
        cell.backgroundColor = .rxSurface
        if indexPath.section == 0 {
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Automatic")
            cfg.image = UIImage(systemName: "sparkles")
            cfg.imageProperties.tintColor = .rxAccent
            cell.contentConfiguration = cfg
        } else {
            let id = identities[indexPath.row]
            var cfg = UIListContentConfiguration.subtitleCell()
            cfg.text = id.displayName
            cfg.secondaryText = id.shortDescription()
            cfg.secondaryTextProperties.color = .rxInkSecondary
            cfg.image = UIImage(systemName: "key.fill")
            cfg.imageProperties.tintColor = .rxAccent
            cell.contentConfiguration = cfg
        }
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let chosen: RDIdentity.ID? = indexPath.section == 0 ? nil : identities[indexPath.row].id
        dismiss(animated: true) { [onSelect] in onSelect(chosen) }
    }
}
