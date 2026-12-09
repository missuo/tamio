//
//  UIKitConfigViewController.swift
//  TamioTerminal
//
//  Pure UIKit Ghostty configuration browser and editor for iOS / iPadOS.
//  Uses native inset-grouped UITableView, UIMenu pickers, UISwitch, UISlider,
//  UIColorWell, and UITextField with zero SwiftUI.
//

#if canImport(UIKit) && !os(macOS)
    import Combine
    import TamioDesign
    import UIKit

    @MainActor
    final class UIKitConfigCategoryViewController: UITableViewController, UISearchResultsUpdating {
        private let model = ConfigEditorModel.shared
        private let category: ConfigLayout.Category?
        private let allCategories: [ConfigLayout.Category]
        private let hostSections: [String: UIKitConfigHostSection]
        private let onApplied: ((Double?) -> Void)?

        private struct RenderedGroup {
            let title: String
            let rows: [RenderedRow]
        }

        private enum RenderedRow {
            case setting(ConfigSetting)
            case host(UIKitConfigHostSection)
        }

        private var groups: [RenderedGroup] = []
        private var searchQuery = ""
        private var cancellables = Set<AnyCancellable>()

        init(
            category: ConfigLayout.Category,
            allCategories: [ConfigLayout.Category] = [],
            hostSections: [String: UIKitConfigHostSection] = [:],
            onApplied: ((Double?) -> Void)? = nil
        ) {
            self.category = category
            self.allCategories = allCategories.isEmpty ? [category] : allCategories
            self.hostSections = hostSections
            self.onApplied = onApplied
            super.init(style: .insetGrouped)
            title = category.title
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override public func viewDidLoad() {
            super.viewDidLoad()
            model.onApplied = onApplied
            tableView.backgroundColor = .rxWindow
            tableView.keyboardDismissMode = .onDrag
            tableView.rowHeight = UITableView.automaticDimension
            tableView.estimatedRowHeight = 56

            if category?.section == .terminal {
                updateRightBarItems()
                model.history.$canUndo
                    .combineLatest(model.history.$canRedo)
                    .receive(on: DispatchQueue.main)
                    .sink { [weak self] _, _ in self?.updateRightBarItems() }
                    .store(in: &cancellables)
            }

            let search = UISearchController(searchResultsController: nil)
            search.obscuresBackgroundDuringPresentation = false
            search.searchResultsUpdater = self
            search.searchBar.placeholder = String(localized: "Search settings")
            navigationItem.searchController = search

            rebuildGroups()
        }

        private func updateRightBarItems() {
            let undo = UIBarButtonItem(
                image: UIImage(systemName: "arrow.uturn.backward"),
                style: .plain,
                target: self,
                action: #selector(doUndo)
            )
            undo.isEnabled = model.history.canUndo

            let redo = UIBarButtonItem(
                image: UIImage(systemName: "arrow.uturn.forward"),
                style: .plain,
                target: self,
                action: #selector(doRedo)
            )
            redo.isEnabled = model.history.canRedo

            let reset = UIBarButtonItem(
                title: ConfigLayout.tr("action.reset", default: "Reset"),
                style: .plain,
                target: self,
                action: #selector(doReset)
            )
            navigationItem.rightBarButtonItems = [reset, redo, undo]
        }

        @objc private func doUndo() {
            model.undo()
            tableView.reloadData()
        }

        @objc private func doRedo() {
            model.redo()
            tableView.reloadData()
        }

        @objc private func doReset() {
            let alert = UIAlertController(
                title: ConfigLayout.tr("dialog.reset_terminal.title", default: "Reset every terminal setting to its default?"),
                message: ConfigLayout.tr("dialog.reset_terminal.message", default: "Tamio's General and Connection preferences are kept."),
                preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
            alert.addAction(UIAlertAction(title: ConfigLayout.tr("action.reset", default: "Reset"), style: .destructive) { [weak self] _ in
                self?.model.edit { $0 = ConfigDocument() }
                self?.tableView.reloadData()
            })
            present(alert, animated: true)
        }

        public func updateSearchResults(for searchController: UISearchController) {
            let q = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard q != searchQuery else { return }
            searchQuery = q
            rebuildGroups()
        }

        private func rebuildGroups() {
            groups = []
            if searchQuery.isEmpty, let category {
                for g in category.groups {
                    var rows: [RenderedRow] = []
                    for item in g.items {
                        switch item {
                        case let .host(id):
                            if let h = hostSections[id] { rows.append(.host(h)) }
                        case let .setting(key):
                            if let s = ConfigCatalog.shared.setting(key: key) { rows.append(.setting(s)) }
                        }
                    }
                    if !rows.isEmpty { groups.append(RenderedGroup(title: g.title, rows: rows)) }
                }
            } else {
                let needle = searchQuery.lowercased()
                for cat in allCategories {
                    for g in cat.groups {
                        var rows: [RenderedRow] = []
                        for item in g.items {
                            switch item {
                            case let .host(id):
                                if let h = hostSections[id],
                                   h.keywords.lowercased().contains(needle) || g.title.lowercased().contains(needle) || cat.title.lowercased().contains(needle)
                                {
                                    rows.append(.host(h))
                                }
                            case let .setting(key):
                                if let s = ConfigCatalog.shared.setting(key: key),
                                   s.key.lowercased().contains(needle) || s.name.lowercased().contains(needle) || s.description.lowercased().contains(needle)
                                {
                                    rows.append(.setting(s))
                                }
                            }
                        }
                        if !rows.isEmpty {
                            groups.append(RenderedGroup(title: "\(cat.title) · \(g.title)", rows: rows))
                        }
                    }
                }
            }
            tableView.reloadData()
        }

        override public func numberOfSections(in _: UITableView) -> Int { groups.count }

        override public func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
            groups[section].rows.count
        }

        override public func tableView(_: UITableView, titleForHeaderInSection section: Int) -> String? {
            groups[section].title
        }

        override public func tableView(_: UITableView, shouldHighlightRowAt _: IndexPath) -> Bool { false }

        override public func tableView(_: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            cell.selectionStyle = .none
            cell.backgroundColor = .rxSurface

            switch groups[indexPath.section].rows[indexPath.row] {
            case let .host(section):
                let v = section.makeView()
                cell.contentView.addSubview(v)
                v.rxPinEdges(to: cell.contentView, insets: UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 16))

            case let .setting(setting):
                let rowView = makeSettingRowView(setting)
                cell.contentView.addSubview(rowView)
                rowView.rxPinEdges(to: cell.contentView, insets: UIEdgeInsets(top: 10, left: 16, bottom: 10, right: 16))
            }
            return cell
        }

        private func makeSettingRowView(_ setting: ConfigSetting) -> UIView {
            let currentText = model.document.text(setting.key)
            let defaultText = setting.defaultValue.text
            let effective = currentText.isEmpty ? defaultText : currentText
            let widgetType = setting.widget?.type ?? "text"

            let titleLabel = UILabel.rxLabel(setting.name, font: .rxBodyStrong, color: .rxInk, lines: 0)
            let descLabel: UILabel? = setting.description.isEmpty ? nil : UILabel.rxLabel(setting.description, font: .rxHelp, color: .rxInkSecondary, lines: 0)

            let control: UIView
            var stackUnder = false

            switch widgetType {
            case "boolean", "toggle":
                let sw = UISwitch()
                sw.onTintColor = .rxAccentSolid
                sw.isOn = effective.lowercased() == "true"
                sw.addAction(UIAction { [weak self, weak sw] _ in
                    guard let sw else { return }
                    self?.model.edit { $0.set(setting.key, [sw.isOn ? "true" : "false"]) }
                }, for: .valueChanged)
                control = sw

            case "select", "enum", "radio":
                let opts = setting.widget?.options ?? []
                let btn = makeMenuButton(
                    currentTitle: opts.first(where: { $0.value == effective })?.name ?? effective,
                    items: opts.map { ($0.name, $0.value) },
                    selected: effective
                ) { [weak self] value in
                    self?.model.edit { $0.set(setting.key, [value]) }
                }
                control = btn

            case "theme":
                let items: [(String, String)] = [(String(localized: "Default"), "")] + ConfigCatalog.shared.themeNames.map { ($0, $0) }
                let btn = makeMenuButton(
                    currentTitle: currentText.isEmpty ? String(localized: "Default") : currentText,
                    items: items,
                    selected: currentText
                ) { [weak self] value in
                    self?.model.setOrRemove(setting.key, value.isEmpty ? [] : [value])
                }
                control = btn

            case "color":
                let well = UIColorWell()
                well.supportsAlpha = false
                if let c = Self.parseHexColor(effective) { well.selectedColor = c }
                let field = makeTextField(placeholder: defaultText.isEmpty ? "#000000" : defaultText, text: currentText) { [weak self, weak well] text in
                    let t = text.trimmingCharacters(in: .whitespaces)
                    if let c = Self.parseHexColor(t) { well?.selectedColor = c }
                    self?.model.setOrRemove(setting.key, t.isEmpty ? [] : [t])
                }
                field.widthAnchor.constraint(equalToConstant: 98).isActive = true
                well.addAction(UIAction { [weak self, weak well, weak field] _ in
                    guard let color = well?.selectedColor else { return }
                    let hex = Self.hexString(from: color)
                    field?.text = hex
                    self?.model.edit { $0.set(setting.key, [hex]) }
                }, for: .valueChanged)
                let row = UIStackView(arrangedSubviews: [well, field])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = 8
                control = row

            case "number", "slider", "range":
                let field = makeTextField(placeholder: defaultText, text: currentText) { [weak self] text in
                    let t = text.trimmingCharacters(in: .whitespaces)
                    self?.model.setOrRemove(setting.key, t.isEmpty ? [] : [t])
                }
                field.keyboardType = .decimalPad
                field.widthAnchor.constraint(equalToConstant: 80).isActive = true
                if let minV = setting.widget?.min, let maxV = setting.widget?.max, maxV > minV, maxV <= 100 {
                    let slider = UISlider()
                    slider.minimumValue = Float(minV)
                    slider.maximumValue = Float(maxV)
                    slider.value = Float(Double(effective) ?? minV)
                    slider.minimumTrackTintColor = .rxAccentSolid
                    let isInt = setting.widget?.integer == true
                    slider.addAction(UIAction { [weak self, weak slider, weak field] _ in
                        guard let slider else { return }
                        let val = Double(slider.value)
                        let formatted = isInt ? "\(Int(val.rounded()))" : String(format: "%.2f", val)
                        field?.text = formatted
                        self?.model.edit { $0.set(setting.key, [formatted]) }
                    }, for: .valueChanged)
                    let row = UIStackView(arrangedSubviews: [slider, field])
                    row.axis = .horizontal
                    row.alignment = .center
                    row.spacing = 10
                    control = row
                    stackUnder = true
                } else {
                    control = field
                }

            default:
                let field = makeTextField(placeholder: setting.widget?.placeholder ?? defaultText, text: currentText) { [weak self] text in
                    let t = text.trimmingCharacters(in: .whitespaces)
                    if setting.repeatable == true {
                        let lines = t.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
                        self?.model.setOrRemove(setting.key, lines)
                    } else {
                        self?.model.setOrRemove(setting.key, t.isEmpty ? [] : [t])
                    }
                }
                control = field
                stackUnder = true
            }

            let textStack = UIStackView(arrangedSubviews: descLabel.map { [titleLabel, $0] } ?? [titleLabel])
            textStack.axis = .vertical
            textStack.spacing = 3

            if stackUnder {
                let col = UIStackView(arrangedSubviews: [textStack, control])
                col.axis = .vertical
                col.spacing = 8
                return col
            } else {
                control.setContentHuggingPriority(.required, for: .horizontal)
                control.setContentCompressionResistancePriority(.required, for: .horizontal)
                let row = UIStackView(arrangedSubviews: [textStack, control])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = 12
                return row
            }
        }

        private func makeTextField(placeholder: String, text: String, onCommit: @escaping (String) -> Void) -> UITextField {
            let field = UITextField()
            field.text = text
            field.placeholder = placeholder
            field.font = .rxCode
            field.textColor = .rxInk
            field.borderStyle = .roundedRect
            field.backgroundColor = .rxSurfaceSunken
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.translatesAutoresizingMaskIntoConstraints = false
            field.addAction(UIAction { [weak field] _ in
                onCommit(field?.text ?? "")
            }, for: .editingDidEnd)
            field.addAction(UIAction { [weak field] _ in
                field?.resignFirstResponder()
            }, for: .editingDidEndOnExit)
            return field
        }

        private func makeMenuButton(
            currentTitle: String,
            items: [(String, String)],
            selected: String,
            onSelect: @escaping (String) -> Void
        ) -> UIButton {
            var cfg = UIButton.Configuration.tinted()
            cfg.title = currentTitle
            cfg.baseForegroundColor = .rxAccent
            cfg.baseBackgroundColor = .rxAccent.withAlphaComponent(0.12)
            cfg.buttonSize = .small
            cfg.indicator = .popup
            let btn = UIButton(configuration: cfg)
            btn.showsMenuAsPrimaryAction = true
            btn.changesSelectionAsPrimaryAction = true
            btn.menu = UIMenu(children: items.map { title, value in
                UIAction(title: title, state: value == selected ? .on : .off) { _ in
                    onSelect(value)
                }
            })
            return btn
        }

        private static func parseHexColor(_ raw: String) -> UIColor? {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
            guard s.count == 6, let val = UInt32(s, radix: 16) else { return nil }
            return UIColor(
                red: CGFloat((val >> 16) & 0xFF) / 255,
                green: CGFloat((val >> 8) & 0xFF) / 255,
                blue: CGFloat(val & 0xFF) / 255,
                alpha: 1
            )
        }

        private static func hexString(from color: UIColor) -> String {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.getRed(&r, green: &g, blue: &b, alpha: &a)
            return String(format: "#%02x%02x%02x", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        }
    }

    public struct UIKitConfigHostSection {
        public let id: String
        public let keywords: String
        public let makeView: @MainActor () -> UIView

        public init(id: String, keywords: String = "", makeView: @escaping @MainActor () -> UIView) {
            self.id = id
            self.keywords = keywords
            self.makeView = makeView
        }

        public static func remoteClipboard() -> UIKitConfigHostSection {
            UIKitConfigHostSection(
                id: "input.programs",
                keywords: "osc 52 osc52 clipboard copy program remote server tmux neovim vim allow block"
            ) {
                let sw = UISwitch()
                sw.onTintColor = .rxAccentSolid
                sw.isOn = UserDefaults.standard.bool(forKey: RemoteClipboardPreference.allowsWriteKey)
                sw.addAction(UIAction { [weak sw] _ in
                    guard let sw else { return }
                    UserDefaults.standard.set(sw.isOn, forKey: RemoteClipboardPreference.allowsWriteKey)
                }, for: .valueChanged)

                let title = UILabel.rxLabel(
                    ConfigLayout.tr("terminal.clipboard.setting.title", default: "Let programs copy to the clipboard"),
                    font: .rxBodyStrong,
                    color: .rxInk,
                    lines: 0
                )
                let desc = UILabel.rxLabel(
                    ConfigLayout.tr(
                        "terminal.clipboard.setting.description",
                        default: "Programs in the terminal, such as tmux and Neovim on a server, can put text on the clipboard with OSC 52. When this is off, each copy is blocked and Tamio offers to allow it once. Programs can never read the clipboard."
                    ),
                    font: .rxHelp,
                    color: .rxInkSecondary,
                    lines: 0
                )
                let left = UIStackView(arrangedSubviews: [title, desc])
                left.axis = .vertical
                left.spacing = 3

                let row = UIStackView(arrangedSubviews: [left, sw])
                row.axis = .horizontal
                row.alignment = .center
                row.spacing = 12
                return row
            }
        }
    }

    /// Root pure-UIKit Ghostty Terminal Settings list for iOS / iPadOS.
    @MainActor
    public final class UIKitGhosttySettingsListViewController: UITableViewController {
        private let categories: [ConfigLayout.Category]
        private let hostSections: [String: UIKitConfigHostSection]
        private let onApplied: ((Double?) -> Void)?

        public init(
            hostSections: [UIKitConfigHostSection] = [],
            onApplied: ((Double?) -> Void)? = nil
        ) {
            var all = hostSections
            all.append(.remoteClipboard())
            let map = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            self.hostSections = map
            self.onApplied = onApplied
            self.categories = ConfigLayout.categories.filter { cat in
                cat.section == .terminal && cat.groups.contains { g in
                    g.items.contains { item in
                        switch item {
                        case let .setting(k): return ConfigCatalog.shared.setting(key: k) != nil
                        case let .host(id): return map[id] != nil
                        }
                    }
                }
            }
            super.init(style: .insetGrouped)
            title = String(localized: "Terminal")
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        override public func viewDidLoad() {
            super.viewDidLoad()
            tableView.backgroundColor = .rxWindow
            tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cat")
        }

        override public func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int {
            categories.count
        }

        override public func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = tableView.dequeueReusableCell(withIdentifier: "cat", for: indexPath)
            let cat = categories[indexPath.row]
            var cfg = cell.defaultContentConfiguration()
            cfg.text = cat.title
            cfg.image = UIImage(systemName: cat.icon)
            cfg.imageProperties.tintColor = .rxAccent
            cell.contentConfiguration = cfg
            cell.accessoryType = .disclosureIndicator
            cell.backgroundColor = .rxSurface
            return cell
        }

        override public func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            let cat = categories[indexPath.row]
            let vc = UIKitConfigCategoryViewController(
                category: cat,
                allCategories: categories,
                hostSections: hostSections,
                onApplied: onApplied
            )
            navigationController?.pushViewController(vc, animated: true)
        }
    }
#endif
