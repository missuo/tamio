//
//  SnippetView.swift
//  TamioMobile
//
//  Pure UIKit Snippets grid with group filter menu and quick Run / Edit actions.
//

import Combine
import TamioDesign
import TamioModule
import UIKit

@MainActor
final class SnippetViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UISearchResultsUpdating {
    private var collectionView: UICollectionView!
    private let flowLayout = UICollectionViewFlowLayout()
    private var snippets: [RDSnippet] = []
    private var searchText = ""
    private var groupFilter: String?
    private var cancellables = Set<AnyCancellable>()
    private var groupBtn: UIBarButtonItem?
    private var lastLayoutWidth: CGFloat = 0

    private static let cellID = "SnippetCell"

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Snippets")
        view.backgroundColor = .rxWindow

        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        search.searchBar.placeholder = String(localized: "Search snippets")
        navigationItem.searchController = search

        flowLayout.minimumInteritemSpacing = RX.Space.s3
        flowLayout.minimumLineSpacing = RX.Space.s3
        flowLayout.sectionInset = UIEdgeInsets(top: RX.Space.s2, left: RX.Space.s4, bottom: RX.Space.s6, right: RX.Space.s4)

        collectionView = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.keyboardDismissMode = .onDrag
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.register(MobileSnippetCell.self, forCellWithReuseIdentifier: Self.cellID)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        TamioStore.shared.objectWillChange
            .throttle(for: .milliseconds(80), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.reloadData() }
            .store(in: &cancellables)

        reloadData()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let w = collectionView.bounds.width
        if abs(w - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = w
            flowLayout.invalidateLayout()
        }
    }

    private func reloadData() {
        let all = TamioStore.shared.snippetGroup.snippets
        let groups = Set(all.map(\.group)).filter { !$0.isEmpty }.sorted()
        if let g = groupFilter, !groups.contains(g) { groupFilter = nil }

        let addBtn = UIBarButtonItem(image: UIImage(systemName: "plus"), style: .plain, target: self, action: #selector(newSnippetTapped))
        if !groups.isEmpty {
            var actions: [UIAction] = [
                UIAction(title: String(localized: "All Groups"), state: groupFilter == nil ? .on : .off) { [weak self] _ in
                    self?.groupFilter = nil
                    self?.reloadData()
                },
            ]
            for g in groups {
                actions.append(UIAction(title: g, state: groupFilter == g ? .on : .off) { [weak self] _ in
                    self?.groupFilter = g
                    self?.reloadData()
                })
            }
            let filterItem = UIBarButtonItem(image: UIImage(systemName: "folder"), menu: UIMenu(children: actions))
            groupBtn = filterItem
            navigationItem.rightBarButtonItems = [addBtn, filterItem]
        } else {
            navigationItem.rightBarButtonItems = [addBtn]
        }

        var result = all
        if let g = groupFilter { result = result.filter { $0.group == g } }
        if !searchText.isEmpty { result = result.filter { $0.isQualifiedForSearch(text: searchText) } }
        snippets = result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        if all.isEmpty {
            collectionView.backgroundView = RXUIEmptyStateView(
                icon: "chevron.left.forwardslash.chevron.right",
                title: String(localized: "No snippets yet"),
                message: "",
                primaryTitle: String(localized: "New Snippet")
            ) { [weak self] in self?.newSnippetTapped() }
        } else if snippets.isEmpty {
            collectionView.backgroundView = RXUIEmptyStateView(icon: "magnifyingglass", title: String(localized: "No matches"), message: "")
        } else {
            collectionView.backgroundView = nil
        }
        collectionView.reloadData()
    }

    @objc private func newSnippetTapped() {
        TamioUtil.presentModalSheet(EditSnippetViewController(), wrapInNav: true)
    }

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != searchText else { return }
        searchText = text
        reloadData()
    }

    func collectionView(_: UICollectionView, numberOfItemsInSection _: Int) -> Int { snippets.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: Self.cellID, for: indexPath) as! MobileSnippetCell
        let s = snippets[indexPath.item]
        cell.configure(snippet: s, onRun: { SnippetActions.run(s.id) }, onEdit: {
            TamioUtil.presentModalSheet(EditSnippetViewController(requestSnippet: s.id), wrapInNav: true)
        })
        return cell
    }

    func collectionView(_: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        let s = snippets[indexPath.item]
        TamioUtil.presentModalSheet(EditSnippetViewController(requestSnippet: s.id), wrapInNav: true)
    }

    func collectionView(
        _: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath,
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        let s = snippets[indexPath.item]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(children: [
                UIAction(title: String(localized: "Run…"), image: UIImage(systemName: "play")) { _ in SnippetActions.run(s.id) },
                UIAction(title: String(localized: "Edit…"), image: UIImage(systemName: "pencil")) { _ in
                    TamioUtil.presentModalSheet(EditSnippetViewController(requestSnippet: s.id), wrapInNav: true)
                },
                UIAction(title: String(localized: "Duplicate"), image: UIImage(systemName: "plus.square.on.square")) { _ in
                    SnippetActions.duplicate(s.id)
                },
                UIAction(title: String(localized: "Copy Command"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIBridge.sendPasteboard(str: s.code)
                },
                UIAction(title: String(localized: "Delete…"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    SnippetActions.delete(s.id)
                },
            ])
        }
    }

    func collectionView(_ collectionView: UICollectionView, layout _: UICollectionViewLayout, sizeForItemAt _: IndexPath) -> CGSize {
        let inset = flowLayout.sectionInset.left + flowLayout.sectionInset.right
        let available = max(260, collectionView.bounds.width - inset)
        let cols = max(1, Int(((available + RX.Space.s3) / (280 + RX.Space.s3)).rounded(.down)))
        let w = floor((available - CGFloat(cols - 1) * RX.Space.s3) / CGFloat(cols))
        return CGSize(width: w, height: 152)
    }
}

@MainActor
private final class MobileSnippetCell: UICollectionViewCell {
    private let card = RXUICardView(cornerRadius: RX.Radius.card)
    private let iconView = UIImageView()
    private let nameLabel = UILabel.rxLabel("", font: .rxBodyStrong, color: .rxInk)
    private let groupTag = RXUITagView()
    private let commentLabel = UILabel.rxLabel("", font: .rxHelp, color: .rxInkSecondary)
    private let codeBox = UIView()
    private let codeLabel = UILabel.rxLabel("", font: .rxCode, color: .rxTerminalForeground, lines: 3)
    private let runBtn = UIButton(type: .system)
    private var onRun: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(card)
        card.rxPinEdges(to: contentView)

        iconView.tintColor = .rxAccent
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 18),
            iconView.heightAnchor.constraint(equalToConstant: 18),
        ])

        var runCfg = UIButton.Configuration.tinted()
        runCfg.title = String(localized: "Run")
        runCfg.image = UIImage(systemName: "play.fill")
        runCfg.imagePadding = 4
        runCfg.baseForegroundColor = .rxAccent
        runCfg.baseBackgroundColor = .rxAccent.withAlphaComponent(0.12)
        runCfg.buttonSize = .mini
        runBtn.configuration = runCfg
        runBtn.setContentHuggingPriority(.required, for: .horizontal)
        runBtn.addAction(UIAction { [weak self] _ in self?.onRun?() }, for: .touchUpInside)

        codeBox.backgroundColor = .rxTerminalBackground
        codeBox.layer.cornerRadius = RX.Radius.md
        codeBox.layer.cornerCurve = .continuous
        codeBox.translatesAutoresizingMaskIntoConstraints = false
        codeBox.addSubview(codeLabel)
        codeLabel.rxPinEdges(to: codeBox, insets: UIEdgeInsets(top: 8, left: 10, bottom: 8, right: 10))

        let topRow = UIStackView(arrangedSubviews: [iconView, nameLabel, groupTag, UIView(), runBtn])
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 6

        let stack = UIStackView(arrangedSubviews: [topRow, commentLabel, codeBox])
        stack.axis = .vertical
        stack.spacing = 6
        card.addSubview(stack)
        stack.rxPinEdges(to: card, insets: UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    func configure(snippet: RDSnippet, onRun: @escaping () -> Void, onEdit _: @escaping () -> Void) {
        self.onRun = onRun
        let sym = snippet.getSFAvatar()
        iconView.image = UIImage(systemName: sym.isEmpty ? "chevron.left.forwardslash.chevron.right" : sym)
        nameLabel.text = snippet.name
        groupTag.text = snippet.group
        groupTag.isHidden = snippet.group.isEmpty
        commentLabel.text = snippet.comment
        commentLabel.isHidden = snippet.comment.isEmpty
        codeLabel.text = snippet.code.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
enum SnippetActions {
    static func run(_ id: RDSnippet.ID) {
        let snippet = TamioStore.shared.snippetGroup[id]
        guard !snippet.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            UIBridge.presentError(with: String(localized: "This snippet has no command to run."))
            return
        }
        TamioUtil.createExecuteFor(snippet: snippet)
    }

    static func duplicate(_ id: RDSnippet.ID) {
        var copy = TamioStore.shared.snippetGroup[id]
        copy.id = UUID()
        copy.name += " copy"
        TamioStore.shared.snippetGroup.insert(copy)
    }

    static func delete(_ id: RDSnippet.ID) {
        let snippet = TamioStore.shared.snippetGroup[id]
        UIBridge.requiresConfirmation(
            message: snippet.name.isEmpty ? String(localized: "Delete this snippet?") : String(localized: "Delete \(snippet.name)?"),
            confirmTitle: String(localized: "Delete"),
            destructive: true
        ) { confirmed in
            if confirmed { TamioStore.shared.snippetGroup.delete(id) }
        }
    }
}
