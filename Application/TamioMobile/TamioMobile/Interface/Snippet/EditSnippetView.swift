//
//  EditSnippetView.swift
//  TamioMobile
//
//  Pure UIKit Snippet editor using native Runestone NativeCodeEditorView
//  (instant startup, zero WKWebView CodeMirror, zero SwiftUI).
//

import TamioDesign
import TamioEditor
import TamioModule
import UIKit

@MainActor
final class EditSnippetViewController: UITableViewController {
    private let editingID: UUID?

    private let nameField = UITextField()
    private let groupField = UITextField()
    private let commentField = UITextField()
    private let codeEditor = NativeCodeEditorView(language: .bash, wrapsLines: true, fontSize: 13)
    private var avatar = ""
    private var code = ""

    private static let quickSymbols = [
        "terminal", "chevron.left.forwardslash.chevron.right", "bolt.fill", "gearshape",
        "server.rack", "externaldrive", "network", "doc.text",
        "arrow.clockwise", "shield.lefthalf.filled", "flame", "wrench.and.screwdriver",
    ]

    init(requestSnippet: UUID? = nil) {
        editingID = requestSnippet
        super.init(style: .insetGrouped)
        title = requestSnippet == nil ? String(localized: "New Snippet") : String(localized: "Edit Snippet")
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
        configureField(groupField, placeholder: String(localized: "Group"))
        configureField(commentField, placeholder: String(localized: "Comment"))

        codeEditor.translatesAutoresizingMaskIntoConstraints = false
        codeEditor.onTextChange = { [weak self] text in self?.code = text }

        if let id = editingID {
            let read = TamioStore.shared.snippetGroup[id]
            nameField.text = read.name
            groupField.text = read.group
            commentField.text = read.comment
            avatar = read.getSFAvatar()
            code = read.code
        } else {
            commentField.text = "Created at: " + Date().formatted()
            code = "#!/bin/bash\n\n"
        }
        codeEditor.load(text: code.isEmpty ? "#!/bin/bash\n\n" : code, language: .bash)
    }

    private func configureField(_ f: UITextField, placeholder: String) {
        f.placeholder = placeholder
        f.font = .rxBody
        f.textColor = .rxInk
        f.clearButtonMode = .whileEditing
        f.translatesAutoresizingMaskIntoConstraints = false
    }

    @objc private func cancelTapped() { dismiss(animated: true) }

    @objc private func saveTapped() {
        let name = (nameField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return UIBridge.presentError(with: "Empty Name") }
        let id = editingID ?? UUID()
        var snippet = RDSnippet(
            id: id,
            name: name,
            group: groupField.text ?? "",
            code: codeEditor.text.isEmpty ? code : codeEditor.text,
            comment: commentField.text ?? "",
            attachment: [:]
        )
        if avatar.isEmpty { snippet.clearSFAvatar() } else { snippet.setSFAvatar(sfSymbol: avatar) }
        TamioStore.shared.snippetGroup.insert(snippet)
        dismiss(animated: true)
    }

    override func numberOfSections(in _: UITableView) -> Int { editingID == nil ? 2 : 3 }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 4 : 1
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return String(localized: "Name")
        case 1: return String(localized: "Code")
        default: return nil
        }
    }

    override func tableView(_: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        indexPath.section == 1 ? 260 : UITableView.automaticDimension
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .rxSurface
        switch (indexPath.section, indexPath.row) {
        case (0, 0): mountField(nameField, in: cell)
        case (0, 1):
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Select SF Symbol")
            cfg.image = UIImage(systemName: avatar.isEmpty ? "square.dashed" : avatar)
            cfg.imageProperties.tintColor = .rxAccent
            cfg.textProperties.color = .rxAccent
            cell.contentConfiguration = cfg
            cell.accessoryType = .disclosureIndicator
        case (0, 2): mountField(groupField, in: cell)
        case (0, 3): mountField(commentField, in: cell)
        case (1, 0):
            cell.selectionStyle = .none
            cell.contentView.addSubview(codeEditor)
            codeEditor.rxPinEdges(to: cell.contentView)
        default:
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Delete Snippet")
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
        if indexPath == IndexPath(row: 1, section: 0) {
            let sheet = UIAlertController(title: String(localized: "Select SF Symbol"), message: nil, preferredStyle: .actionSheet)
            for sym in Self.quickSymbols {
                let action = UIAlertAction(title: sym, style: .default) { [weak self] _ in
                    self?.avatar = sym
                    self?.tableView.reloadRows(at: [indexPath], with: .none)
                }
                action.setValue(UIImage(systemName: sym), forKey: "image")
                sheet.addAction(action)
            }
            sheet.addAction(UIAlertAction(title: String(localized: "Custom…"), style: .default) { [weak self] _ in
                UIBridge.askForInputText(
                    title: String(localized: "SF Symbol Name"),
                    message: "",
                    placeholder: "terminal",
                    payload: self?.avatar ?? "",
                    canCancel: true
                ) { text in
                    self?.avatar = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self?.tableView.reloadRows(at: [indexPath], with: .none)
                }
            })
            sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            sheet.popoverPresentationController?.sourceView = tableView.cellForRow(at: indexPath)
            present(sheet, animated: true)
        } else if indexPath.section == 2, let id = editingID {
            UIBridge.requiresConfirmation(message: String(localized: "Delete this snippet?")) { [weak self] confirmed in
                guard confirmed else { return }
                TamioStore.shared.snippetGroup.delete(id)
                self?.dismiss(animated: true)
            }
        }
    }
}
