//
//  PickerSheets.swift
//  Tamio (macOS)
//
//  Pure AppKit ServerPickerViewController and IdentityPickerViewController
//  (NSTableView-backed, zero SwiftUI).
//

import AppKit
import TamioDesign
import TamioModule

@MainActor
final class ServerPickerViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let titleText: String
    private let leadText: String?
    private let confirmTitle: String
    private let allowsMany: Bool
    private let onComplete: ([RDMachine.ID]?) -> Void

    private var selection: Set<RDMachine.ID>
    private var searchText = ""
    private var machines: [RDMachine] = []

    private let searchField = RXAppKitSearchField(placeholder: String(localized: "Search servers"), width: nil)
    private let selectAllBtn = RXButton(title: String(localized: "Select All"), kind: .bordered)
    private let tableView = NSTableView()
    private let countLabel = NSTextField.rxLabel("", font: .monospacedDigitSystemFont(ofSize: 13, weight: .regular), color: .rxInkSecondary)
    private let confirmBtn = RXButton(title: "", kind: .primary)

    init(
        title: String,
        lead: String?,
        confirmTitle: String,
        allowsMany: Bool,
        initialSelection: Set<RDMachine.ID> = [],
        onComplete: @escaping ([RDMachine.ID]?) -> Void
    ) {
        self.titleText = title
        self.leadText = lead
        self.confirmTitle = confirmTitle
        self.allowsMany = allowsMany
        self.selection = initialSelection
        self.onComplete = onComplete
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    private var allSelected: Bool {
        !machines.isEmpty && machines.allSatisfy { selection.contains($0.id) }
    }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.rxSurface.cgColor
        self.view = root

        let titleLbl = NSTextField.rxLabel(titleText, font: .rxSheetTitle, color: .rxInk)
        let headerStack = NSStackView(views: [titleLbl])
        headerStack.orientation = .vertical
        headerStack.alignment = .leading
        headerStack.spacing = 2
        if let leadText, !leadText.isEmpty {
            headerStack.addArrangedSubview(NSTextField.rxLabel(leadText, font: .rxHelp, color: .rxInkSecondary, wraps: true))
        }
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        searchField.onTextChange = { [weak self] text in
            self?.searchText = text
            self?.reload()
        }
        selectAllBtn.isHidden = !allowsMany
        selectAllBtn.onAction = { [weak self] in
            guard let self else { return }
            if self.allSelected {
                self.selection.subtract(self.machines.map(\.id))
            } else {
                self.selection.formUnion(self.machines.map(\.id))
            }
            self.tableView.reloadData()
            self.updateFooter()
        }

        let searchRow = NSStackView(views: [searchField, selectAllBtn])
        searchRow.orientation = .horizontal
        searchRow.alignment = .centerY
        searchRow.spacing = RX.Space.s2
        searchRow.translatesAutoresizingMaskIntoConstraints = false

        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.rowHeight = RX.tableRowHeight
        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("server"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = RX.Radius.lg
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.rxHairline.cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let cancelBtn = RXButton(title: String(localized: "Cancel"), kind: .bordered) { [weak self] in
            self?.onComplete(nil)
        }
        confirmBtn.titleText = confirmTitle
        confirmBtn.onAction = { [weak self] in
            guard let self else { return }
            let ordered = TamioStore.shared.machineGroup.machines.map(\.id).filter { self.selection.contains($0) }
            self.onComplete(ordered)
        }
        countLabel.isHidden = !allowsMany
        let footer = NSStackView(views: [countLabel, NSView(), cancelBtn, confirmBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = RX.Space.s2
        footer.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXHairlineView()
        let botLine = RXHairlineView()
        root.addSubview(headerStack)
        root.addSubview(topLine)
        root.addSubview(searchRow)
        root.addSubview(scroll)
        root.addSubview(botLine)
        root.addSubview(footer)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: root.topAnchor, constant: RX.Space.s4),
            headerStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            headerStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),

            topLine.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: RX.Space.s3),
            topLine.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            searchRow.topAnchor.constraint(equalTo: topLine.bottomAnchor, constant: RX.Space.s4),
            searchRow.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s5),
            searchRow.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),

            scroll.topAnchor.constraint(equalTo: searchRow.bottomAnchor, constant: RX.Space.s3),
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

        reload()
    }

    private func reload() {
        let all = TamioStore.shared.machineGroup.machines.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        machines = searchText.isEmpty ? all : all.filter { $0.isQualifiedForSearch(text: searchText) }
        tableView.reloadData()
        updateFooter()
    }

    private func updateFooter() {
        selectAllBtn.isEnabled = !machines.isEmpty
        selectAllBtn.titleText = allSelected ? String(localized: "Deselect All") : String(localized: "Select All")
        countLabel.stringValue = selection.count == 1 ? String(localized: "1 selected") : String(localized: "\(selection.count) selected")
        confirmBtn.isEnabled = !selection.isEmpty
    }

    @objc private func rowClicked() {
        let row = tableView.clickedRow
        guard machines.indices.contains(row) else { return }
        let id = machines[row].id
        if allowsMany {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else {
            selection = [id]
        }
        tableView.reloadData()
        updateFooter()
    }

    func numberOfRows(in _: NSTableView) -> Int { machines.count }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard machines.indices.contains(row) else { return nil }
        let m = machines[row]
        let selected = selection.contains(m.id)
        let store = TamioStore.shared

        let check = NSImageView()
        let sym = allowsMany ? (selected ? "checkmark.square.fill" : "square") : (selected ? "largecircle.fill.circle" : "circle")
        check.image = RXIcon.nsImage(sym, pointSize: 15)
        check.contentTintColor = selected ? .rxAccent : .rxControlBorder

        let name = RXRedactableLabel(m.name, font: .rxBody, color: .rxInk)
        name.isRedacted = (store.machineRedacted == .all)
        let addr = RXRedactableLabel("\(m.remoteAddress):\(m.remotePort)", font: .rxCode, color: .rxInkSecondary)
        addr.isRedacted = (store.machineRedacted != .none)
        let col = NSStackView(views: [name, addr])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 1

        var views: [NSView] = [check, col, NSView()]
        if !m.group.isEmpty { views.append(RXTagView(m.group)) }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = RX.Space.s3
        stack.translatesAutoresizingMaskIntoConstraints = false

        let wrap = NSView()
        wrap.wantsLayer = true
        wrap.layer?.cornerRadius = 6
        wrap.layer?.backgroundColor = selected ? NSColor.rxRowSelected.cgColor : NSColor.clear.cgColor
        wrap.addSubview(stack)
        stack.rxPinEdges(to: wrap, insets: NSEdgeInsets(top: 0, left: RX.Space.s2, bottom: 0, right: RX.Space.s2))
        return wrap
    }
}

@MainActor
final class IdentityPickerViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let onComplete: (RDIdentity.ID?) -> Void
    private var selection: RDIdentity.ID?
    private var identities: [RDIdentity] = []
    private let tableView = NSTableView()
    private let chooseBtn = RXButton(title: String(localized: "Choose"), kind: .primary)

    init(onComplete: @escaping (RDIdentity.ID?) -> Void) {
        self.onComplete = onComplete
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.rxSurface.cgColor
        self.view = root

        let title = NSTextField.rxLabel(String(localized: "Choose Identity"), font: .rxSheetTitle, color: .rxInk)
        title.translatesAutoresizingMaskIntoConstraints = false

        tableView.backgroundColor = .clear
        tableView.headerView = nil
        tableView.rowHeight = RX.tableRowHeight
        tableView.style = .plain
        tableView.selectionHighlightStyle = .none
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(rowClicked)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ident"))
        col.resizingMask = .autoresizingMask
        tableView.addTableColumn(col)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = RX.Radius.lg
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.rxHairline.cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let newBtn = RXButton(title: String(localized: "New Identity"), systemImage: "plus", kind: .bordered) { [weak self] in
            SheetPresenter.presentController(size: CGSize(width: 540, height: 600)) { dismiss in
                IdentityEditorSheetController { created in
                    dismiss()
                    if let created {
                        self?.selection = created
                        self?.reload()
                    }
                }
            }
        }
        let cancelBtn = RXButton(title: String(localized: "Cancel"), kind: .bordered) { [weak self] in self?.onComplete(nil) }
        chooseBtn.isEnabled = false
        chooseBtn.onAction = { [weak self] in self?.onComplete(self?.selection) }

        let footer = NSStackView(views: [newBtn, NSView(), cancelBtn, chooseBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = RX.Space.s2
        footer.translatesAutoresizingMaskIntoConstraints = false

        let topLine = RXHairlineView()
        let botLine = RXHairlineView()
        root.addSubview(title)
        root.addSubview(topLine)
        root.addSubview(scroll)
        root.addSubview(botLine)
        root.addSubview(footer)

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

        reload()
    }

    private func reload() {
        identities = TamioStore.shared.identityGroup.shared
        chooseBtn.isEnabled = (selection != nil)
        tableView.reloadData()
    }

    @objc private func rowClicked() {
        let row = tableView.clickedRow
        guard identities.indices.contains(row) else { return }
        selection = identities[row].id
        chooseBtn.isEnabled = true
        tableView.reloadData()
    }

    func numberOfRows(in _: NSTableView) -> Int { identities.count }

    func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
        guard identities.indices.contains(row) else { return nil }
        let ident = identities[row]
        let selected = (selection == ident.id)
        let check = NSImageView()
        check.image = RXIcon.nsImage(selected ? "largecircle.fill.circle" : "circle", pointSize: 15)
        check.contentTintColor = selected ? .rxAccent : .rxControlBorder

        let name = NSTextField.rxLabel(ident.displayName, font: .rxBody, color: .rxInk)
        let desc = NSTextField.rxLabel(ident.authDescription, font: .rxHelp, color: .rxInkSecondary)
        let col = NSStackView(views: [name, desc])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 1

        var views: [NSView] = [check, col, NSView()]
        if !ident.group.isEmpty { views.append(RXTagView(ident.group)) }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = RX.Space.s3
        stack.translatesAutoresizingMaskIntoConstraints = false

        let wrap = NSView()
        wrap.wantsLayer = true
        wrap.layer?.cornerRadius = 6
        wrap.layer?.backgroundColor = selected ? NSColor.rxRowSelected.cgColor : NSColor.clear.cgColor
        wrap.addSubview(stack)
        stack.rxPinEdges(to: wrap, insets: NSEdgeInsets(top: 0, left: RX.Space.s2, bottom: 0, right: RX.Space.s2))
        return wrap
    }
}
