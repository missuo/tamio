//
//  EditMachineView.swift
//  TamioMobile
//
//  Pure UIKit Server editor form.
//

import TamioDesign
import TamioModule
import UIKit

@MainActor
final class EditMachineViewController: UITableViewController {
    private let editingID: UUID?

    private let nameField = UITextField()
    private let commentField = UITextField()
    private let addressField = UITextField()
    private let portField = UITextField()
    private let groupField = UITextField()
    private let sftpPathField = UITextField()
    private var associatedIdentity: UUID?

    init(requestMachine: UUID? = nil) {
        editingID = requestMachine
        super.init(style: .insetGrouped)
        title = requestMachine == nil ? String(localized: "New Server") : String(localized: "Edit Server")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .rxWindow
        tableView.keyboardDismissMode = .interactive

        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .save, target: self, action: #selector(saveTapped))

        configureField(nameField, placeholder: String(localized: "Name"))
        configureField(commentField, placeholder: String(localized: "Comment"))
        configureField(addressField, placeholder: String(localized: "Host Address"), code: true)
        addressField.addAction(UIAction { [weak self] _ in
            guard let self, let t = self.addressField.text else { return }
            let fixed = t.replacingOccurrences(of: "。", with: ".")
            if fixed != t { self.addressField.text = fixed }
        }, for: .editingChanged)
        configureField(portField, placeholder: String(localized: "Host Port"), code: true, keyboard: .numberPad)
        configureField(groupField, placeholder: String(localized: "Default"), autocap: .none)
        configureField(sftpPathField, placeholder: "/", code: true)

        if let id = editingID {
            let m = TamioStore.shared.machineGroup[id]
            nameField.text = m.name
            commentField.text = m.comment
            addressField.text = m.remoteAddress
            portField.text = m.remotePort
            groupField.text = m.group
            sftpPathField.text = m.fileTransferLoginPath
            associatedIdentity = m.associatedIdentity.flatMap(UUID.init(uuidString:))
        } else {
            portField.text = "22"
            sftpPathField.text = "/"
            commentField.text = "Created at: " + Date().formatted()
        }
    }

    private func configureField(
        _ f: UITextField,
        placeholder: String,
        code: Bool = false,
        keyboard: UIKeyboardType = .default,
        autocap: UITextAutocapitalizationType = .sentences
    ) {
        f.placeholder = placeholder
        f.font = code ? .rxCode : .rxBody
        f.textColor = .rxInk
        f.clearButtonMode = .whileEditing
        f.keyboardType = keyboard
        f.autocorrectionType = code ? .no : .default
        f.autocapitalizationType = code ? .none : autocap
        f.translatesAutoresizingMaskIntoConstraints = false
    }

    @objc private func cancelTapped() { dismiss(animated: true) }

    @objc private func saveTapped() {
        let name = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let address = (addressField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let portStr = (portField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        guard !name.isEmpty else { return UIBridge.presentError(with: "Empty Name") }
        guard !address.isEmpty else { return UIBridge.presentError(with: "Empty Address") }
        guard let port = Int(portStr), (0 ... 65535).contains(port) else {
            return UIBridge.presentError(with: "Invalid Port")
        }

        let id = editingID ?? UUID()
        var machine = RDMachine(
            id: id,
            remoteAddress: address,
            remotePort: portStr,
            name: name,
            group: groupField.text ?? "",
            comment: commentField.text ?? "",
            associatedIdentity: associatedIdentity?.uuidString
        )
        machine.fileTransferLoginPath = (sftpPathField.text?.isEmpty == false) ? sftpPathField.text! : "/"
        TamioStore.shared.machineGroup.insert(machine)
        dismiss(animated: true)
    }

    override func numberOfSections(in _: UITableView) -> Int {
        editingID == nil ? 5 : 6
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 0, 1: return 2
        default: return 1
        }
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return String(localized: "Name")
        case 1: return String(localized: "Address")
        case 2: return String(localized: "Identity")
        case 3: return String(localized: "Group")
        case 4: return "SFTP"
        default: return nil
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 2 else { return nil }
        if let aid = associatedIdentity {
            return TamioStore.shared.identityGroup[aid].shortDescription()
        }
        return String(localized: "Automatic")
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .rxSurface
        switch (indexPath.section, indexPath.row) {
        case (0, 0): mountField(nameField, in: cell)
        case (0, 1): mountField(commentField, in: cell)
        case (1, 0): mountField(addressField, in: cell)
        case (1, 1): mountField(portField, in: cell)
        case (2, 0):
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Select Identity")
            cfg.textProperties.color = .rxAccent
            cfg.image = UIImage(systemName: "person")
            cfg.imageProperties.tintColor = .rxAccent
            cell.contentConfiguration = cfg
            cell.accessoryType = .disclosureIndicator
        case (3, 0): mountField(groupField, in: cell)
        case (4, 0): mountField(sftpPathField, in: cell, prefix: String(localized: "Start folder"))
        default:
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Delete Server")
            cfg.textProperties.color = .rxDanger
            cfg.image = UIImage(systemName: "trash")
            cfg.imageProperties.tintColor = .rxDanger
            cell.contentConfiguration = cfg
        }
        return cell
    }

    private func mountField(_ field: UITextField, in cell: UITableViewCell, prefix: String? = nil) {
        cell.selectionStyle = .none
        if let prefix {
            let lbl = UILabel.rxLabel(prefix, font: .rxBody, color: .rxInk)
            lbl.setContentHuggingPriority(.required, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [lbl, field])
            row.axis = .horizontal
            row.spacing = 12
            cell.contentView.addSubview(row)
            row.rxPinEdges(to: cell.contentView, insets: UIEdgeInsets(top: 11, left: 16, bottom: 11, right: 16))
        } else {
            cell.contentView.addSubview(field)
            field.rxPinEdges(to: cell.contentView, insets: UIEdgeInsets(top: 11, left: 16, bottom: 11, right: 16))
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 2 {
            Task { @MainActor [weak self] in
                let id = await TamioUtil.selectIdentity()
                self?.associatedIdentity = id
                self?.tableView.reloadSections(IndexSet(integer: 2), with: .none)
            }
        } else if indexPath.section == 5, let id = editingID {
            UIBridge.requiresConfirmation(message: String(localized: "Delete this server?")) { [weak self] confirmed in
                guard confirmed else { return }
                TamioStore.shared.machineGroup.delete(id)
                self?.dismiss(animated: true)
            }
        }
    }
}
