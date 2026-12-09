//
//  EditIdentityView.swift
//  TamioMobile
//
//  Pure UIKit Identity editor form with Face ID password reveal and key import.
//

import TamioDesign
import TamioModule
import UIKit

@MainActor
final class EditIdentityViewController: UITableViewController {
    private let editingID: UUID?

    private let usernameField = UITextField()
    private let passwordField = UITextField()
    private let commentField = UITextField()
    private let groupField = UITextField()
    private let autoAuthSwitch = UISwitch()

    private var privateKey = ""
    private var publicKey = ""
    private var showPassword = false

    init(requestIdentity: UUID? = nil) {
        editingID = requestIdentity
        super.init(style: .insetGrouped)
        title = requestIdentity == nil ? String(localized: "New Identity") : String(localized: "Edit Identity")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .rxWindow
        tableView.keyboardDismissMode = .interactive

        if presentingViewController != nil {
            navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(closeTapped))
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .save, target: self, action: #selector(saveTapped))

        configureField(usernameField, placeholder: String(localized: "Username"), code: true)
        configureField(passwordField, placeholder: String(localized: "Password"), code: true)
        passwordField.isSecureTextEntry = true
        configureField(commentField, placeholder: String(localized: "Comment"))
        configureField(groupField, placeholder: String(localized: "Default"), autocap: .none)
        autoAuthSwitch.onTintColor = .rxAccentSolid
        autoAuthSwitch.isOn = true

        if let id = editingID {
            let read = TamioStore.shared.identityGroup[id]
            usernameField.text = read.username
            passwordField.text = read.password
            privateKey = read.privateKey
            publicKey = read.publicKey
            commentField.text = read.comment
            groupField.text = read.group
            autoAuthSwitch.isOn = read.authenticAutomatically
        } else {
            commentField.text = "Created at: " + Date().formatted()
        }
    }

    private func configureField(_ f: UITextField, placeholder: String, code: Bool = false, autocap: UITextAutocapitalizationType = .sentences) {
        f.placeholder = placeholder
        f.font = code ? .rxCode : .rxBody
        f.textColor = .rxInk
        f.autocorrectionType = code ? .no : .default
        f.autocapitalizationType = code ? .none : autocap
        f.clearButtonMode = .whileEditing
        f.translatesAutoresizingMaskIntoConstraints = false
    }

    @objc private func closeTapped() { dismiss(animated: true) }

    private func finish() {
        if presentingViewController != nil {
            dismiss(animated: true)
        } else {
            navigationController?.popViewController(animated: true)
        }
    }

    @objc private func saveTapped() {
        let username = (usernameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty else { return UIBridge.presentError(with: "Empty Username") }
        let id = editingID ?? UUID()
        let identity = RDIdentity(
            id: id,
            username: username,
            password: passwordField.text ?? "",
            privateKey: privateKey,
            publicKey: publicKey,
            lastRecentUsed: Date(timeIntervalSince1970: 0),
            comment: commentField.text ?? "",
            group: groupField.text ?? "",
            authenticAutomatically: autoAuthSwitch.isOn,
            attachment: [:]
        )
        TamioStore.shared.identityGroup.insert(identity)
        finish()
    }

    private func dataDesc(_ str: String) -> String {
        if let d = str.data(using: .utf8), !d.isEmpty { return "<\(d.count)> bytes" }
        return String(localized: "No Data (Optional)")
    }

    override func numberOfSections(in _: UITableView) -> Int { editingID == nil ? 7 : 8 }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch section {
        case 1: return 2
        case 2, 3: return 3
        default: return 1
        }
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return String(localized: "Username")
        case 1: return String(localized: "Password")
        case 2: return String(localized: "Private Key")
        case 3: return String(localized: "Public Key")
        case 5: return String(localized: "Comment")
        case 6: return String(localized: "Group")
        default: return nil
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        switch section {
        case 1: return String(localized: "Optional. Also unlocks the private key.")
        case 2: return dataDesc(privateKey)
        case 3: return dataDesc(publicKey)
        case 4: return String(localized: "Required for Quick Connect.")
        default: return nil
        }
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .rxSurface
        switch (indexPath.section, indexPath.row) {
        case (0, 0): mountField(usernameField, in: cell)
        case (1, 0): mountField(passwordField, in: cell)
        case (1, 1):
            var cfg = cell.defaultContentConfiguration()
            cfg.text = showPassword ? String(localized: "Hide Password") : String(localized: "Show Password")
            cfg.image = UIImage(systemName: showPassword ? "eye.slash" : "eye")
            cfg.textProperties.color = .rxAccent
            cfg.imageProperties.tintColor = .rxAccent
            cell.contentConfiguration = cfg
        case (2, 0), (3, 0):
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Import from file")
            cfg.image = UIImage(systemName: "square.and.arrow.down.fill")
            cfg.textProperties.color = .rxAccent
            cfg.imageProperties.tintColor = .rxAccent
            cell.contentConfiguration = cfg
        case (2, 1), (3, 1):
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Import from Pasteboard")
            cfg.image = UIImage(systemName: "doc.on.clipboard.fill")
            cfg.textProperties.color = .rxAccent
            cfg.imageProperties.tintColor = .rxAccent
            cell.contentConfiguration = cfg
        case (2, 2), (3, 2):
            let empty = (indexPath.section == 2 ? privateKey : publicKey).isEmpty
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Clear Key Data")
            cfg.image = UIImage(systemName: "trash.fill")
            cfg.textProperties.color = empty ? .rxInkTertiary : .rxDanger
            cfg.imageProperties.tintColor = empty ? .rxInkTertiary : .rxDanger
            cell.contentConfiguration = cfg
            cell.selectionStyle = empty ? .none : .default
        case (4, 0):
            cell.selectionStyle = .none
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Authenticate automatically")
            cell.contentConfiguration = cfg
            cell.accessoryView = autoAuthSwitch
        case (5, 0): mountField(commentField, in: cell)
        case (6, 0): mountField(groupField, in: cell)
        default:
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Delete Identity")
            cfg.textProperties.color = .rxDanger
            cfg.image = UIImage(systemName: "trash")
            cfg.imageProperties.tintColor = .rxDanger
            cell.contentConfiguration = cfg
        }
        return cell
    }

    private func mountField(_ f: UITextField, in cell: UITableViewCell) {
        cell.selectionStyle = .none
        cell.contentView.addSubview(f)
        f.rxPinEdges(to: cell.contentView, insets: UIEdgeInsets(top: 11, left: 16, bottom: 11, right: 16))
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch (indexPath.section, indexPath.row) {
        case (1, 1):
            if showPassword {
                showPassword = false
                passwordField.isSecureTextEntry = true
                tableView.reloadRows(at: [indexPath], with: .none)
            } else {
                TamioUtil.deviceOwnershipAuthenticate { [weak self] ok in
                    guard let self, ok else { return }
                    self.showPassword = true
                    self.passwordField.isSecureTextEntry = false
                    self.tableView.reloadRows(at: [indexPath], with: .none)
                }
            }
        case (2, 0):
            UIKitDocumentPicker.present(from: self) { [weak self] urls in
                guard let url = urls.first, let data = try? String(contentsOfFile: url.path) else {
                    return UIBridge.presentError(with: "Unable to read")
                }
                self?.loadKey(data, isPrivate: true)
            }
        case (2, 1): loadKey(UIPasteboard.general.string, isPrivate: true)
        case (2, 2):
            privateKey = ""
            tableView.reloadSections(IndexSet(integer: 2), with: .none)
        case (3, 0):
            UIKitDocumentPicker.present(from: self) { [weak self] urls in
                guard let url = urls.first, let data = try? String(contentsOfFile: url.path) else {
                    return UIBridge.presentError(with: "Unable to read")
                }
                self?.loadKey(data, isPrivate: false)
            }
        case (3, 1): loadKey(UIPasteboard.general.string, isPrivate: false)
        case (3, 2):
            publicKey = ""
            tableView.reloadSections(IndexSet(integer: 3), with: .none)
        case (7, 0):
            guard let id = editingID else { return }
            UIBridge.requiresConfirmation(message: String(localized: "Delete this identity?")) { [weak self] confirmed in
                guard confirmed else { return }
                TamioStore.shared.identityGroup.delete(id)
                self?.finish()
            }
        default: break
        }
    }

    private func loadKey(_ raw: String?, isPrivate: Bool) {
        guard let str = raw else { return UIBridge.presentError(with: "Unable to read") }
        let expected = isPrivate ? "PRIVATE KEY" : "ssh-"
        let apply: () -> Void = { [weak self] in
            if isPrivate {
                self?.privateKey = str
                self?.tableView.reloadSections(IndexSet(integer: 2), with: .none)
            } else {
                self?.publicKey = str
                self?.tableView.reloadSections(IndexSet(integer: 3), with: .none)
            }
        }
        if str.contains(expected) {
            apply()
        } else {
            let msg = isPrivate
                ? String(localized: "File does not look like a private key, still load the key?")
                : String(localized: "File does not look like a public key, still load the key?")
            UIBridge.requiresConfirmation(message: msg) { ok in if ok { apply() } }
        }
    }
}
