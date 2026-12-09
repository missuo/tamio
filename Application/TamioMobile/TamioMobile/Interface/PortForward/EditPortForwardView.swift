//
//  EditPortForwardView.swift
//  TamioMobile
//
//  Pure UIKit Port Forward editor form.
//

import TamioDesign
import TamioModule
import UIKit

@MainActor
final class EditPortForwardViewController: UITableViewController {
    private let editingID: UUID?

    private var orientation: RDPortForward.ForwardOrientation = .listenLocal
    private let bindPortField = UITextField()
    private let targetHostField = UITextField()
    private let targetPortField = UITextField()
    private var usingMachine: RDMachine.ID?

    init(requestPortForward: UUID? = nil) {
        editingID = requestPortForward
        super.init(style: .insetGrouped)
        title = String(localized: "Edit Forward")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.backgroundColor = .rxWindow
        tableView.keyboardDismissMode = .interactive

        navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .save, target: self, action: #selector(saveTapped))

        configureField(bindPortField, placeholder: String(localized: "Bind Port"), keyboard: .numberPad)
        configureField(targetHostField, placeholder: String(localized: "Target Address"))
        configureField(targetPortField, placeholder: String(localized: "Target Port"), keyboard: .numberPad)

        if let id = editingID {
            let r = TamioStore.shared.portForwardGroup[id]
            orientation = r.forwardOrientation
            bindPortField.text = String(r.bindPort)
            targetHostField.text = r.targetHost
            targetPortField.text = String(r.targetPort)
            usingMachine = r.usingMachine
        } else {
            bindPortField.text = "3000"
            targetHostField.text = "127.0.0.1"
            targetPortField.text = "3000"
        }
    }

    private func configureField(_ f: UITextField, placeholder: String, keyboard: UIKeyboardType = .default) {
        f.placeholder = placeholder
        f.font = .rxCode
        f.textColor = .rxInk
        f.autocorrectionType = .no
        f.autocapitalizationType = .none
        f.keyboardType = keyboard
        f.clearButtonMode = .whileEditing
        f.translatesAutoresizingMaskIntoConstraints = false
    }

    @objc private func cancelTapped() { dismiss(animated: true) }

    @objc private func saveTapped() {
        guard let bp = Int(bindPortField.text ?? ""), (0 ... 65535).contains(bp),
              let tp = Int(targetPortField.text ?? ""), (0 ... 65535).contains(tp)
        else {
            return UIBridge.presentError(with: "Invalid Port")
        }
        var obj = RDPortForward(
            forwardOrientation: orientation,
            bindPort: bp,
            targetHost: targetHostField.text ?? "127.0.0.1",
            targetPort: tp,
            usingMachine: usingMachine
        )
        if let id = editingID { obj.id = id }
        TamioStore.shared.portForwardGroup.insert(obj)
        dismiss(animated: true)
    }

    override func numberOfSections(in _: UITableView) -> Int { 4 }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 2 ? 2 : 1
    }

    override func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch section {
        case 0: return String(localized: "Orientation")
        case 1: return String(localized: "Bind Port")
        case 2: return String(localized: "Target Host")
        case 3: return String(localized: "Machine")
        default: return nil
        }
    }

    override func tableView(_: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 3, let mid = usingMachine else { return nil }
        return TamioStore.shared.machineGroup[mid].name
    }

    override func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.backgroundColor = .rxSurface
        switch (indexPath.section, indexPath.row) {
        case (0, 0):
            cell.selectionStyle = .none
            let seg = UISegmentedControl(items: RDPortForward.ForwardOrientation.allCases.map(\.rawValue))
            seg.selectedSegmentIndex = RDPortForward.ForwardOrientation.allCases.firstIndex(of: orientation) ?? 0
            seg.addAction(UIAction { [weak self, weak seg] _ in
                guard let seg else { return }
                let cases = RDPortForward.ForwardOrientation.allCases
                if cases.indices.contains(seg.selectedSegmentIndex) {
                    self?.orientation = cases[seg.selectedSegmentIndex]
                }
            }, for: .valueChanged)
            cell.contentView.addSubview(seg)
            seg.rxPinEdges(to: cell.contentView, insets: UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12))
        case (1, 0): mountField(bindPortField, in: cell)
        case (2, 0): mountField(targetHostField, in: cell)
        case (2, 1): mountField(targetPortField, in: cell)
        default:
            var cfg = cell.defaultContentConfiguration()
            cfg.text = String(localized: "Select Machine")
            cfg.textProperties.color = .rxAccent
            cfg.image = UIImage(systemName: "server.rack")
            cfg.imageProperties.tintColor = .rxAccent
            cell.contentConfiguration = cfg
            cell.accessoryType = .disclosureIndicator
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
        if indexPath.section == 3 {
            Task { @MainActor [weak self] in
                let picked = await TamioUtil.selectOneMachine()
                self?.usingMachine = picked.first
                self?.tableView.reloadSections(IndexSet(integer: 3), with: .none)
            }
        }
    }
}
