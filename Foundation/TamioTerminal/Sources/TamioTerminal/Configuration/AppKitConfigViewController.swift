//
//  AppKitConfigViewController.swift
//  TamioTerminal
//
//  Pure AppKit Settings & Ghostty Configuration controller for macOS:
//  - NSTableView category sidebar
//  - Fast data-driven AppKit settings cards (zero SwiftUI diffing)
//  - Native live Ghostty AppTerminalView preview beside previewing categories
//  - Instant cross-category search, Undo/Redo, Import/Export, Reset
//

#if os(macOS)
    import AppKit
    import Combine
    import TamioDesign

    /// A native AppKit settings section supplied by the host app (General, Connection, MCP, About).
    @MainActor
    public struct AppKitConfigHostSection {
        public let id: String
        public let keywords: String
        public let makeView: @MainActor () -> NSView

        public init(id: String, keywords: String, makeView: @escaping @MainActor () -> NSView) {
            self.id = id
            self.keywords = keywords
            self.makeView = makeView
        }
    }

    @MainActor
    public final class AppKitGhosttyConfigurationViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
        private enum SidebarRow {
            case sectionHeader(String)
            case category(ConfigLayout.Category)
        }

        private let model = ConfigEditorModel.shared
        private let navigation: ConfigNavigation
        private let hostSections: [String: AppKitConfigHostSection]
        private let onApplied: ((Double?) -> Void)?

        private let categoryScroll = NSScrollView()
        private let categoryTable = NSTableView()
        private let detailScroll = NSScrollView()
        private let detailStack = NSStackView()
        private let previewContainer = RXCardView(cornerRadius: RX.Radius.card, glassy: true)
        private var previewWidthConstraint: NSLayoutConstraint!
        private let previewTerminal = TamioTerminalView()
        private var previewMounted = false
        private let errorBanner = NSTextField.rxLabel("", font: .rxHelp, color: .rxDanger, wraps: true)

        private struct CachedCategory {
            let container: NSStackView
            let undoBtn: RXButton?
            let redoBtn: RXButton?
        }

        private var categories: [ConfigLayout.Category] = []
        private var sidebarRows: [SidebarRow] = []
        private var searchQuery = ""
        private var cancellables = Set<AnyCancellable>()
        private var categoryCache: [String: CachedCategory] = [:]
        private var searchResultContainer: NSStackView?
        private var activeCategoryID: String?
        private var undoBtn: RXButton?
        private var redoBtn: RXButton?

        public init(
            hostSections: [AppKitConfigHostSection],
            navigation: ConfigNavigation,
            onApplied: ((Double?) -> Void)? = nil
        ) {
            var all = hostSections
            all.append(Self.makeRemoteClipboardSection())
            self.hostSections = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            self.navigation = navigation
            self.onApplied = onApplied
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        public func setSearchQuery(_ query: String) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != searchQuery else { return }
            searchQuery = trimmed
            rebuildDetail()
        }

        override public func loadView() {
            let root = NSView()
            self.view = root

            model.onApplied = onApplied
            rebuildCategories()

            // Left category list
            categoryTable.backgroundColor = .clear
            categoryTable.headerView = nil
            categoryTable.style = .plain
            categoryTable.usesAlternatingRowBackgroundColors = false
            categoryTable.selectionHighlightStyle = .regular
            categoryTable.dataSource = self
            categoryTable.delegate = self
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cat"))
            col.resizingMask = .autoresizingMask
            categoryTable.addTableColumn(col)
            categoryTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

            categoryScroll.documentView = categoryTable
            categoryScroll.drawsBackground = false
            categoryScroll.hasVerticalScroller = true
            categoryScroll.autohidesScrollers = true
            categoryScroll.borderType = .noBorder
            categoryScroll.translatesAutoresizingMaskIntoConstraints = false

            let vDivider = RXHairlineView(vertical: true)

            // Middle scrolling settings column
            let clip = RXFlippedClipView()
            clip.drawsBackground = false
            detailScroll.contentView = clip
            detailScroll.drawsBackground = false
            detailScroll.hasVerticalScroller = true
            detailScroll.autohidesScrollers = true
            detailScroll.scrollerStyle = .overlay
            detailScroll.borderType = .noBorder
            detailScroll.translatesAutoresizingMaskIntoConstraints = false

            let doc = RXFlippedView()
            doc.translatesAutoresizingMaskIntoConstraints = false
            detailStack.orientation = .vertical
            detailStack.alignment = .leading
            detailStack.spacing = RX.Space.s5
            detailStack.translatesAutoresizingMaskIntoConstraints = false
            doc.addSubview(detailStack)
            detailScroll.documentView = doc

            // Right live terminal preview
            previewContainer.translatesAutoresizingMaskIntoConstraints = false
            previewWidthConstraint = previewContainer.widthAnchor.constraint(equalToConstant: 0)
            previewContainer.isHidden = true

            errorBanner.translatesAutoresizingMaskIntoConstraints = false
            errorBanner.isHidden = true

            root.addSubview(categoryScroll)
            root.addSubview(vDivider)
            root.addSubview(detailScroll)
            root.addSubview(previewContainer)
            root.addSubview(errorBanner)

            NSLayoutConstraint.activate([
                categoryScroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 56),
                categoryScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: RX.Space.s2),
                categoryScroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s4),
                categoryScroll.widthAnchor.constraint(equalToConstant: 204),

                vDivider.topAnchor.constraint(equalTo: root.topAnchor, constant: 52),
                vDivider.leadingAnchor.constraint(equalTo: categoryScroll.trailingAnchor, constant: RX.Space.s2),
                vDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),

                detailScroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 52),
                detailScroll.leadingAnchor.constraint(equalTo: vDivider.trailingAnchor),
                detailScroll.trailingAnchor.constraint(equalTo: previewContainer.leadingAnchor),
                detailScroll.bottomAnchor.constraint(equalTo: errorBanner.topAnchor),

                previewContainer.topAnchor.constraint(equalTo: root.topAnchor, constant: 64),
                previewContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
                previewContainer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s5),
                previewWidthConstraint,

                errorBanner.leadingAnchor.constraint(equalTo: vDivider.trailingAnchor, constant: RX.Space.s5),
                errorBanner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -RX.Space.s5),
                errorBanner.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -RX.Space.s2),

                doc.topAnchor.constraint(equalTo: clip.topAnchor),
                doc.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
                doc.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
                doc.widthAnchor.constraint(equalTo: clip.widthAnchor),
                detailStack.topAnchor.constraint(equalTo: doc.topAnchor, constant: RX.Space.s3),
                detailStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: RX.Space.s6),
                detailStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -RX.Space.s6),
                detailStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -RX.Space.s6),
            ])

            bindState()
            if !categories.contains(where: { $0.id == navigation.selection }), let first = categories.first {
                navigation.go(first.id)
            }
            selectCategoryRow(navigation.selection)
            rebuildDetail()
        }

        override public func viewDidLayout() {
            super.viewDidLayout()
            updatePreviewVisibility()
        }

        private func bindState() {
            navigation.$selection
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] id in
                    self?.selectCategoryRow(id)
                    self?.rebuildDetail()
                }
                .store(in: &cancellables)

            model.$message
                .receive(on: DispatchQueue.main)
                .sink { [weak self] msg in
                    self?.errorBanner.stringValue = msg
                    self?.errorBanner.isHidden = msg.isEmpty
                }
                .store(in: &cancellables)

            model.history.$canUndo
                .receive(on: DispatchQueue.main)
                .sink { [weak self] can in self?.undoBtn?.isEnabled = can }
                .store(in: &cancellables)

            model.history.$canRedo
                .receive(on: DispatchQueue.main)
                .sink { [weak self] can in self?.redoBtn?.isEnabled = can }
                .store(in: &cancellables)
        }

        private func rebuildCategories() {
            categories = ConfigLayout.categories.filter { cat in
                cat.groups.contains { group in
                    group.items.contains { item in
                        switch item {
                        case let .setting(key): return ConfigCatalog.shared.setting(key: key) != nil
                        case let .host(id): return hostSections[id] != nil
                        }
                    }
                }
            }
            var rows: [SidebarRow] = []
            var lastSection: ConfigLayout.Category.Section?
            for cat in categories {
                if cat.section != lastSection {
                    lastSection = cat.section
                    let title = cat.section.localizedTitle
                    if !title.isEmpty { rows.append(.sectionHeader(title)) }
                }
                rows.append(.category(cat))
            }
            sidebarRows = rows
            categoryTable.reloadData()
        }

        private func selectCategoryRow(_ id: String) {
            if let idx = sidebarRows.firstIndex(where: { if case let .category(c) = $0 { return c.id == id }; return false }) {
                if categoryTable.selectedRow != idx {
                    categoryTable.selectRowIndexes(IndexSet(integer: idx), byExtendingSelection: false)
                }
            }
        }

        private func updatePreviewVisibility() {
            let current = categories.first { $0.id == navigation.selection }
            let wantsPreview = (current?.previews == true) && searchQuery.isEmpty && (view.bounds.width >= 980)
            if wantsPreview {
                if !previewMounted {
                    previewMounted = true
                    let termView = previewTerminal.makeNativeContainerView()
                    termView.translatesAutoresizingMaskIntoConstraints = false
                    previewContainer.addSubview(termView)
                    termView.rxPinEdges(to: previewContainer, insets: NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10))
                    previewTerminal.write("\u{1B}[1;34m~/tamio\u{1B}[0m \u{1B}[32mmain\u{1B}[0m $ ls -la\r\n")
                    previewTerminal.write("\u{1B}[36mdrwxr-xr-x\u{1B}[0m  Application\r\n")
                    previewTerminal.write("\u{1B}[33m-rw-r--r--\u{1B}[0m  README.md\r\n")
                    previewTerminal.write("\u{1B}[31merror:\u{1B}[0m sample warning & \u{1B}[35maccent\u{1B}[0m\r\n")
                }
                previewContainer.isHidden = false
                previewWidthConstraint.constant = 320
            } else {
                previewContainer.isHidden = true
                previewWidthConstraint.constant = 0
            }
        }

        // MARK: - Detail Building

        private func clearDetailStack() {
            for sub in detailStack.arrangedSubviews {
                detailStack.removeArrangedSubview(sub)
                sub.removeFromSuperview()
            }
        }

        private func invalidateCategoryCache() {
            clearDetailStack()
            categoryCache.removeAll()
            searchResultContainer = nil
            activeCategoryID = nil
        }

        private func rebuildDetail() {
            updatePreviewVisibility()

            clearDetailStack()
            searchResultContainer = nil

            if !searchQuery.isEmpty {
                undoBtn = nil
                redoBtn = nil
                buildSearchResults()
                detailScroll.contentView.scroll(to: .zero)
                detailScroll.reflectScrolledClipView(detailScroll.contentView)
                return
            }

            guard let category = categories.first(where: { $0.id == navigation.selection }) else { return }

            if let cached = categoryCache[category.id] {
                detailStack.addArrangedSubview(cached.container)
                cached.container.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true
                undoBtn = cached.undoBtn
                redoBtn = cached.redoBtn
                undoBtn?.isEnabled = model.history.canUndo
                redoBtn?.isEnabled = model.history.canRedo
                activeCategoryID = category.id
                detailScroll.contentView.scroll(to: .zero)
                detailScroll.reflectScrolledClipView(detailScroll.contentView)
                return
            }

            let container = NSStackView()
            container.orientation = .vertical
            container.alignment = .leading
            container.spacing = RX.Space.s5
            container.translatesAutoresizingMaskIntoConstraints = false

            // Page header row
            let title = NSTextField.rxLabel(category.title, font: .rxPageTitle, color: .rxInk)
            var headViews: [NSView] = [title, NSView()]
            var catUndo: RXButton?
            var catRedo: RXButton?
            if category.section == .terminal {
                let undo = RXButton(title: ConfigLayout.tr("action.undo", default: "Undo"), systemImage: "arrow.uturn.backward", kind: .plain, size: .small, iconOnly: true) { [weak self] in
                    self?.model.undo()
                    self?.invalidateCategoryCache()
                    self?.rebuildDetail()
                }
                undo.isEnabled = model.history.canUndo
                let redo = RXButton(title: ConfigLayout.tr("action.redo", default: "Redo"), systemImage: "arrow.uturn.forward", kind: .plain, size: .small, iconOnly: true) { [weak self] in
                    self?.model.redo()
                    self?.invalidateCategoryCache()
                    self?.rebuildDetail()
                }
                redo.isEnabled = model.history.canRedo
                let reset = RXButton(title: ConfigLayout.tr("action.reset", default: "Reset"), kind: .bordered, size: .small) { [weak self] in
                    self?.confirmResetTerminal()
                }
                catUndo = undo
                catRedo = redo
                headViews.append(contentsOf: [undo, redo, reset])
            }
            let headRow = NSStackView(views: headViews)
            headRow.orientation = .horizontal
            headRow.alignment = .centerY
            headRow.spacing = RX.Space.s2
            container.addArrangedSubview(headRow)
            headRow.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true

            for group in category.groups {
                var sectionViews: [NSView] = []
                for item in group.items {
                    switch item {
                    case let .host(id):
                        if let host = hostSections[id] {
                            sectionViews.append(host.makeView())
                        }
                    case let .setting(key):
                        if let setting = ConfigCatalog.shared.setting(key: key) {
                            sectionViews.append(makeSettingRow(setting))
                        }
                    }
                }
                guard !sectionViews.isEmpty else { continue }
                let card = RXFormSectionView(title: group.title, rows: sectionViews)
                container.addArrangedSubview(card)
                card.widthAnchor.constraint(equalTo: container.widthAnchor).isActive = true
            }

            detailStack.addArrangedSubview(container)
            container.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true
            categoryCache[category.id] = CachedCategory(container: container, undoBtn: catUndo, redoBtn: catRedo)
            undoBtn = catUndo
            redoBtn = catRedo
            activeCategoryID = category.id
            detailScroll.contentView.scroll(to: .zero)
            detailScroll.reflectScrolledClipView(detailScroll.contentView)
        }

        private func buildSearchResults() {
            let sr = NSStackView()
            sr.orientation = .vertical
            sr.alignment = .leading
            sr.spacing = RX.Space.s5
            sr.translatesAutoresizingMaskIntoConstraints = false

            let needle = searchQuery.lowercased()
            let header = NSTextField.rxLabel(String(localized: "Search “\(searchQuery)”"), font: .rxPageTitle, color: .rxInk)
            sr.addArrangedSubview(header)
            header.widthAnchor.constraint(equalTo: sr.widthAnchor).isActive = true

            var foundAny = false
            for cat in categories {
                for group in cat.groups {
                    var matched: [NSView] = []
                    for item in group.items {
                        switch item {
                        case let .host(id):
                            if let host = hostSections[id],
                               host.keywords.lowercased().contains(needle) || group.title.lowercased().contains(needle) || cat.title.lowercased().contains(needle)
                            {
                                matched.append(host.makeView())
                            }
                        case let .setting(key):
                            if let setting = ConfigCatalog.shared.setting(key: key),
                               setting.key.lowercased().contains(needle)
                               || setting.name.lowercased().contains(needle)
                               || setting.description.lowercased().contains(needle)
                            {
                                matched.append(makeSettingRow(setting))
                            }
                        }
                    }
                    if !matched.isEmpty {
                        foundAny = true
                        let card = RXFormSectionView(title: "\(cat.title) · \(group.title)", rows: matched)
                        sr.addArrangedSubview(card)
                        card.widthAnchor.constraint(equalTo: sr.widthAnchor).isActive = true
                    }
                }
            }

            if !foundAny {
                let empty = RXEmptyStateView(icon: "magnifyingglass", title: String(localized: "No settings match “\(searchQuery)”"), message: "")
                empty.translatesAutoresizingMaskIntoConstraints = false
                empty.heightAnchor.constraint(equalToConstant: 180).isActive = true
                sr.addArrangedSubview(empty)
                empty.widthAnchor.constraint(equalTo: sr.widthAnchor).isActive = true
            }

            detailStack.addArrangedSubview(sr)
            sr.widthAnchor.constraint(equalTo: detailStack.widthAnchor).isActive = true
            searchResultContainer = sr
        }

        private func confirmResetTerminal() {
            let alert = NSAlert()
            alert.messageText = ConfigLayout.tr("dialog.reset_terminal.title", default: "Reset every terminal setting to its default?")
            alert.informativeText = ConfigLayout.tr("dialog.reset_terminal.message", default: "Tamio's General and Connection preferences are kept.")
            let resetBtn = alert.addButton(withTitle: ConfigLayout.tr("action.reset", default: "Reset"))
            resetBtn.hasDestructiveAction = true
            alert.addButton(withTitle: String(localized: "Cancel"))
            if let window = view.window {
                alert.beginSheetModal(for: window) { [weak self] resp in
                    if resp == .alertFirstButtonReturn {
                        MainActor.assumeIsolated {
                            self?.model.edit { $0 = ConfigDocument() }
                            self?.invalidateCategoryCache()
                            self?.rebuildDetail()
                        }
                    }
                }
            }
        }

        // MARK: - Data-Driven Native Ghostty Setting Rows

        private func makeSettingRow(_ setting: ConfigSetting) -> NSView {
            let currentText = model.document.text(setting.key)
            let defaultText = setting.defaultValue.text
            let effective = currentText.isEmpty ? defaultText : currentText
            let widgetType = setting.widget?.type ?? "text"

            let control: NSView
            switch widgetType {
            case "boolean", "toggle":
                let sw = NSSwitch()
                sw.controlSize = .small
                sw.state = (effective.lowercased() == "true") ? .on : .off
                let box = SettingSwitchBox { [weak self] on in
                    self?.model.edit { $0.set(setting.key, [on ? "true" : "false"]) }
                }
                sw.target = box
                sw.action = #selector(SettingSwitchBox.changed(_:))
                objc_setAssociatedObject(sw, &SettingSwitchBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                control = sw

            case "select", "enum", "radio":
                let pop = NSPopUpButton()
                let opts = setting.widget?.options ?? []
                for opt in opts {
                    pop.addItem(withTitle: opt.name)
                    pop.lastItem?.representedObject = opt.value
                }
                if let idx = opts.firstIndex(where: { $0.value == effective }) {
                    pop.selectItem(at: idx)
                }
                let box = SettingPopUpBox { [weak self] val in
                    self?.model.edit { $0.set(setting.key, [val]) }
                }
                pop.target = box
                pop.action = #selector(SettingPopUpBox.changed(_:))
                objc_setAssociatedObject(pop, &SettingPopUpBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                control = pop

            case "theme":
                let pop = NSPopUpButton()
                pop.addItem(withTitle: String(localized: "Default"))
                pop.lastItem?.representedObject = ""
                for name in ConfigCatalog.shared.themeNames {
                    pop.addItem(withTitle: name)
                    pop.lastItem?.representedObject = name
                }
                if let idx = pop.itemArray.firstIndex(where: { ($0.representedObject as? String) == currentText }) {
                    pop.selectItem(at: idx)
                }
                let box = SettingPopUpBox { [weak self] val in
                    self?.model.setOrRemove(setting.key, val.isEmpty ? [] : [val])
                }
                pop.target = box
                pop.action = #selector(SettingPopUpBox.changed(_:))
                objc_setAssociatedObject(pop, &SettingPopUpBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                control = pop

            case "color":
                let hexField = RXStyledTextField(placeholder: defaultText.isEmpty ? "#000000" : defaultText, text: currentText, monospaced: true)
                hexField.widthAnchor.constraint(equalToConstant: 100).isActive = true
                let well = NSColorWell()
                well.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    well.widthAnchor.constraint(equalToConstant: 36),
                    well.heightAnchor.constraint(equalToConstant: 24),
                ])
                if let c = Self.parseHexColor(effective) { well.color = c }
                let box = SettingColorBox { [weak self, weak hexField] color in
                    let hex = Self.hexString(from: color)
                    hexField?.text = hex
                    self?.model.edit { $0.set(setting.key, [hex]) }
                }
                well.target = box
                well.action = #selector(SettingColorBox.changed(_:))
                objc_setAssociatedObject(well, &SettingColorBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                hexField.onChange = { [weak self, weak well] txt in
                    let t = txt.trimmingCharacters(in: .whitespaces)
                    if let c = Self.parseHexColor(t) { well?.color = c }
                    self?.model.setOrRemove(setting.key, t.isEmpty ? [] : [t])
                }
                let row = NSStackView(views: [well, hexField])
                row.orientation = .horizontal
                row.alignment = .centerY
                row.spacing = RX.Space.s2
                control = row

            case "number", "slider", "range":
                let field = RXStyledTextField(placeholder: defaultText, text: currentText, monospaced: true)
                field.widthAnchor.constraint(equalToConstant: 90).isActive = true
                field.onChange = { [weak self] txt in
                    let t = txt.trimmingCharacters(in: .whitespaces)
                    self?.model.setOrRemove(setting.key, t.isEmpty ? [] : [t])
                }
                if let minV = setting.widget?.min, let maxV = setting.widget?.max, maxV > minV, maxV <= 100 {
                    let slider = NSSlider(value: Double(effective) ?? minV, minValue: minV, maxValue: maxV, target: nil, action: nil)
                    slider.widthAnchor.constraint(equalToConstant: 110).isActive = true
                    let isInt = setting.widget?.integer == true
                    let box = SettingSliderBox { [weak self, weak field] val in
                        let formatted = isInt ? "\(Int(val.rounded()))" : String(format: "%.2f", val)
                        field?.text = formatted
                        self?.model.edit { $0.set(setting.key, [formatted]) }
                    }
                    slider.target = box
                    slider.action = #selector(SettingSliderBox.changed(_:))
                    objc_setAssociatedObject(slider, &SettingSliderBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                    let row = NSStackView(views: [slider, field])
                    row.orientation = .horizontal
                    row.alignment = .centerY
                    row.spacing = RX.Space.s2
                    control = row
                } else {
                    control = field
                }

            default:
                let field = RXStyledTextField(placeholder: setting.widget?.placeholder ?? defaultText, text: currentText, monospaced: true)
                field.widthAnchor.constraint(equalToConstant: 210).isActive = true
                field.onChange = { [weak self] txt in
                    let t = txt.trimmingCharacters(in: .whitespaces)
                    if setting.repeatable == true {
                        let lines = t.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
                        self?.model.setOrRemove(setting.key, lines)
                    } else {
                        self?.model.setOrRemove(setting.key, t.isEmpty ? [] : [t])
                    }
                }
                control = field
            }

            let desc = setting.description.isEmpty ? nil : setting.description
            return RXFormRowView(title: setting.name, description: desc, control: control)
        }

        private static func parseHexColor(_ raw: String) -> NSColor? {
            let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
            guard s.count == 6, let val = UInt32(s, radix: 16) else { return nil }
            let r = CGFloat((val >> 16) & 0xFF) / 255
            let g = CGFloat((val >> 8) & 0xFF) / 255
            let b = CGFloat(val & 0xFF) / 255
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        }

        private static func hexString(from color: NSColor) -> String {
            guard let rgb = color.usingColorSpace(.sRGB) else { return "#000000" }
            let r = Int((rgb.redComponent * 255).rounded())
            let g = Int((rgb.greenComponent * 255).rounded())
            let b = Int((rgb.blueComponent * 255).rounded())
            return String(format: "#%02x%02x%02x", r, g, b)
        }

        private static func makeRemoteClipboardSection() -> AppKitConfigHostSection {
            AppKitConfigHostSection(
                id: "input.programs",
                keywords: "osc 52 osc52 clipboard copy program remote server tmux neovim vim allow block"
            ) {
                let sw = NSSwitch()
                sw.controlSize = .small
                sw.state = UserDefaults.standard.bool(forKey: RemoteClipboardPreference.allowsWriteKey) ? .on : .off
                let box = SettingSwitchBox { on in
                    UserDefaults.standard.set(on, forKey: RemoteClipboardPreference.allowsWriteKey)
                }
                sw.target = box
                sw.action = #selector(SettingSwitchBox.changed(_:))
                objc_setAssociatedObject(sw, &SettingSwitchBox.key, box, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                return RXFormRowView(
                    title: ConfigLayout.tr("terminal.clipboard.setting.title", default: "Let programs copy to the clipboard"),
                    description: ConfigLayout.tr(
                        "terminal.clipboard.setting.description",
                        default: "Programs in the terminal, such as tmux and Neovim on a server, can put text on the clipboard with OSC 52. When this is off, each copy is blocked and Tamio offers to allow it once. Programs can never read the clipboard."
                    ),
                    control: sw
                )
            }
        }

        // MARK: - NSTableViewDataSource & Delegate

        public func numberOfRows(in _: NSTableView) -> Int { sidebarRows.count }

        public func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
            if case .sectionHeader = sidebarRows[row] { return 26 }
            return 30
        }

        public func tableView(_: NSTableView, shouldSelectRow row: Int) -> Bool {
            if case .category = sidebarRows[row] { return true }
            return false
        }

        public func tableViewSelectionDidChange(_: Notification) {
            let idx = categoryTable.selectedRow
            guard sidebarRows.indices.contains(idx), case let .category(cat) = sidebarRows[idx] else { return }
            if navigation.selection != cat.id {
                navigation.go(cat.id)
            }
        }

        public func tableView(_: NSTableView, rowViewForRow _: Int) -> NSTableRowView? {
            RXTableRowView(insetX: 4, insetY: 1, cornerRadius: RX.Radius.md)
        }

        public func tableView(_: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
            switch sidebarRows[row] {
            case let .sectionHeader(title):
                let lbl = NSTextField.rxCapsLabel(title)
                let wrap = NSView()
                lbl.translatesAutoresizingMaskIntoConstraints = false
                wrap.addSubview(lbl)
                NSLayoutConstraint.activate([
                    lbl.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 10),
                    lbl.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: -2),
                ])
                return wrap

            case let .category(cat):
                let icon = NSImageView()
                icon.image = RXIcon.nsImage(cat.icon, pointSize: 13)
                icon.contentTintColor = .rxInkSecondary
                icon.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    icon.widthAnchor.constraint(equalToConstant: 16),
                    icon.heightAnchor.constraint(equalToConstant: 16),
                ])
                let lbl = NSTextField.rxLabel(cat.title, font: .rxBody, color: .rxInk)
                let stack = NSStackView(views: [icon, lbl, NSView()])
                stack.orientation = .horizontal
                stack.alignment = .centerY
                stack.spacing = 8
                stack.translatesAutoresizingMaskIntoConstraints = false
                let wrap = NSView()
                wrap.addSubview(stack)
                stack.rxPinEdges(to: wrap, insets: NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 8))
                return wrap
            }
        }
    }

    private final class SettingSwitchBox: NSObject {
        nonisolated(unsafe) static var key: UInt8 = 0
        private let handler: (Bool) -> Void
        init(_ handler: @escaping (Bool) -> Void) { self.handler = handler }
        @objc func changed(_ sender: NSSwitch) { handler(sender.state == .on) }
    }

    private final class SettingPopUpBox: NSObject {
        nonisolated(unsafe) static var key: UInt8 = 0
        private let handler: (String) -> Void
        init(_ handler: @escaping (String) -> Void) { self.handler = handler }
        @objc func changed(_ sender: NSPopUpButton) {
            handler((sender.selectedItem?.representedObject as? String) ?? sender.titleOfSelectedItem ?? "")
        }
    }

    private final class SettingColorBox: NSObject {
        nonisolated(unsafe) static var key: UInt8 = 0
        private let handler: (NSColor) -> Void
        init(_ handler: @escaping (NSColor) -> Void) { self.handler = handler }
        @objc func changed(_ sender: NSColorWell) { handler(sender.color) }
    }

    private final class SettingSliderBox: NSObject {
        nonisolated(unsafe) static var key: UInt8 = 0
        private let handler: (Double) -> Void
        init(_ handler: @escaping (Double) -> Void) { self.handler = handler }
        @objc func changed(_ sender: NSSlider) { handler(sender.doubleValue) }
    }
#endif
