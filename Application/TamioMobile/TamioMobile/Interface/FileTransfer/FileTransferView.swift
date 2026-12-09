//
//  FileTransferView.swift
//  TamioMobile
//
//  Pure UIKit SFTP file browser: recycled UITableView, native breadcrumb bar,
//  isolated transfer progress card, UIDocumentPickerViewController upload,
//  and Runestone RemoteFileEditorViewController integration.
//

import Combine
import SPIndicator
import TamioDesign
import TamioModule
import UIKit

@MainActor
final class FileTransferViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating {
    private let context: FileTransferContext
    private var cancellables = Set<AnyCancellable>()
    private var searchKey = ""
    private var filteredFiles: [FileTransferContext.RemoteFile] = []

    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let progressCard = RXUICardView(cornerRadius: RX.Radius.card)
    private let progressTitle = UILabel.rxLabel("", font: .rxBodyStrong, color: .rxInk)
    private let progressDetail = UILabel.rxLabel("", font: .rxHelp, color: .rxInkSecondary)
    private let progressBar = UIProgressView(progressViewStyle: .default)
    private let cancelProgressBtn = UIButton(type: .system)

    private let toolbarScroll = UIScrollView()
    private let toolbarStack = UIStackView()
    private let hintLabel = UILabel.rxLabel("", font: .rxHelp, color: .rxInkSecondary, lines: 2)

    init(context: FileTransferContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
        title = context.machine.name
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .rxWindow
        navigationItem.largeTitleDisplayMode = .never

        let search = UISearchController(searchResultsController: nil)
        search.obscuresBackgroundDuringPresentation = false
        search.searchResultsUpdater = self
        search.searchBar.placeholder = String(localized: "Filter")
        navigationItem.searchController = search

        tableView.backgroundColor = .clear
        tableView.dataSource = self
        tableView.delegate = self
        tableView.keyboardDismissMode = .onDrag
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "file")
        tableView.translatesAutoresizingMaskIntoConstraints = false

        // Transfer progress card (isolated from file table)
        progressBar.tintColor = .rxAccentSolid
        var cancelCfg = UIButton.Configuration.bordered()
        cancelCfg.title = String(localized: "Cancel")
        cancelCfg.baseForegroundColor = .rxDanger
        cancelCfg.buttonSize = .small
        cancelProgressBtn.configuration = cancelCfg
        cancelProgressBtn.addAction(UIAction { [weak self] _ in
            self?.context.continueCurrentProgress = false
        }, for: .touchUpInside)

        let pHead = UIStackView(arrangedSubviews: [progressTitle, UIView(), cancelProgressBtn])
        pHead.axis = .horizontal
        pHead.alignment = .center
        let pStack = UIStackView(arrangedSubviews: [UILabel.rxCapsLabel(String(localized: "Transfer")), pHead, progressBar, progressDetail])
        pStack.axis = .vertical
        pStack.spacing = 8
        progressCard.addSubview(pStack)
        pStack.rxPinEdges(to: progressCard, insets: UIEdgeInsets(top: 14, left: 14, bottom: 14, right: 14))
        progressCard.isHidden = true

        toolbarScroll.showsHorizontalScrollIndicator = false
        toolbarScroll.translatesAutoresizingMaskIntoConstraints = false
        toolbarStack.axis = .horizontal
        toolbarStack.alignment = .center
        toolbarStack.spacing = 6
        toolbarStack.translatesAutoresizingMaskIntoConstraints = false
        toolbarScroll.addSubview(toolbarStack)
        NSLayoutConstraint.activate([
            toolbarStack.topAnchor.constraint(equalTo: toolbarScroll.contentLayoutGuide.topAnchor, constant: 4),
            toolbarStack.bottomAnchor.constraint(equalTo: toolbarScroll.contentLayoutGuide.bottomAnchor, constant: -4),
            toolbarStack.leadingAnchor.constraint(equalTo: toolbarScroll.contentLayoutGuide.leadingAnchor, constant: 12),
            toolbarStack.trailingAnchor.constraint(equalTo: toolbarScroll.contentLayoutGuide.trailingAnchor, constant: -12),
            toolbarStack.heightAnchor.constraint(equalToConstant: 36),
        ])

        view.addSubview(tableView)
        view.addSubview(progressCard)
        view.addSubview(toolbarScroll)
        view.addSubview(hintLabel)

        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: toolbarScroll.topAnchor),

            progressCard.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            progressCard.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            progressCard.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),

            toolbarScroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            toolbarScroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            toolbarScroll.bottomAnchor.constraint(equalTo: hintLabel.topAnchor, constant: -4),
            toolbarScroll.heightAnchor.constraint(equalToConstant: 44),

            hintLabel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            hintLabel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            hintLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -8),
        ])

        bindContext()
        refreshAll()
    }

    private func bindContext() {
        context.$currentFileList
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reloadFileTable() }
            .store(in: &cancellables)

        Publishers.CombineLatest3(
            context.$connected,
            context.$processConnection,
            context.$isProgressRunning
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _, _ in self?.refreshAll() }
        .store(in: &cancellables)

        Publishers.CombineLatest3(
            context.$currentProcessingFile,
            context.$currentSpeed,
            context.$currentHint
        )
        .throttle(for: .milliseconds(100), scheduler: DispatchQueue.main, latest: true)
        .sink { [weak self] _, _, _ in self?.refreshProgressOnly() }
        .store(in: &cancellables)

        context.$currentDir
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.rebuildBottomToolbar() }
            .store(in: &cancellables)
    }

    private func refreshAll() {
        refreshProgressOnly()
        rebuildBottomToolbar()
        reloadFileTable()
    }

    private func refreshProgressOnly() {
        hintLabel.text = context.currentHint
        hintLabel.isHidden = context.currentHint.isEmpty

        let busy = context.isProgressRunning || context.processConnection
        progressCard.isHidden = !busy
        tableView.isHidden = busy

        if busy {
            let total = context.totalProgress
            let current = context.currentProgress
            let frac: Float = total.totalUnitCount > 0
                ? Float(total.fractionCompleted)
                : (current.totalUnitCount > 0 ? Float(current.fractionCompleted) : 0)
            progressBar.setProgress(frac, animated: false)
            progressTitle.text = context.currentProcessingFile.isEmpty
                ? (context.currentHint.isEmpty ? String(localized: "Working…") : context.currentHint)
                : URL(fileURLWithPath: context.currentProcessingFile).lastPathComponent
            progressDetail.text = context.currentSpeed > 0 ? RXFormat.rateString(Double(context.currentSpeed)) : ""
            cancelProgressBtn.isHidden = !(context.currentProgressCancelable && context.continueCurrentProgress)
        }
    }

    private func reloadFileTable() {
        if context.destroyedSession {
            filteredFiles = []
            tableView.backgroundView = RXUIEmptyStateView(icon: "bolt.horizontal", title: String(localized: "Connection closed"), message: "")
        } else if !context.connected && !context.processConnection {
            filteredFiles = []
            tableView.backgroundView = RXUIEmptyStateView(
                icon: "bolt.horizontal",
                title: String(localized: "Connection closed"),
                message: context.connectionPhase == .closed ? "" : context.currentHint,
                primaryTitle: String(localized: "Reconnect")
            ) { [weak self] in self?.context.processBootstrap() }
        } else {
            let all = context.currentFileList
            if searchKey.isEmpty {
                filteredFiles = all
            } else {
                let needle = searchKey.lowercased()
                filteredFiles = all.filter { $0.name.lowercased().contains(needle) }
            }
            if all.isEmpty {
                tableView.backgroundView = RXUIEmptyStateView(icon: "folder", title: String(localized: "Empty folder"), message: "")
            } else if filteredFiles.isEmpty {
                tableView.backgroundView = RXUIEmptyStateView(icon: "magnifyingglass", title: String(localized: "No matches"), message: "")
            } else {
                tableView.backgroundView = nil
            }
        }
        tableView.reloadData()
    }

    private func rebuildBottomToolbar() {
        for v in toolbarStack.arrangedSubviews {
            toolbarStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let busy = context.processConnection || context.isProgressRunning
        let connected = context.connected

        func iconBtn(_ symbol: String, enabled: Bool = true, action: @escaping () -> Void) -> UIButton {
            var cfg = UIButton.Configuration.tinted()
            cfg.image = UIImage(systemName: symbol)
            cfg.baseForegroundColor = .rxInk
            cfg.baseBackgroundColor = .rxSurface
            cfg.buttonSize = .small
            let b = UIButton(configuration: cfg, primaryAction: UIAction { _ in action() })
            b.isEnabled = enabled
            return b
        }

        if !connected {
            toolbarStack.addArrangedSubview(iconBtn("arrow.counterclockwise", enabled: !busy) { [weak self] in
                self?.context.processBootstrap()
            })
        }
        toolbarStack.addArrangedSubview(iconBtn("xmark", enabled: true) { [weak self] in
            guard let self else { return }
            if self.context.connected {
                self.context.processShutdown()
            } else {
                FileTransferManager.shared.end(for: self.context.id)
                if self.presentingViewController != nil {
                    self.dismiss(animated: true)
                } else {
                    self.navigationController?.popViewController(animated: true)
                }
            }
        })
        toolbarStack.addArrangedSubview(iconBtn("doc.viewfinder", enabled: !busy) { UIBridge.openFileContainer() })
        toolbarStack.addArrangedSubview(iconBtn("folder.badge.plus", enabled: connected && !busy) { [weak self] in
            UIBridge.askForInputText(title: String(localized: "New Folder"), message: "", placeholder: String(localized: "Folder Name"), payload: "", canCancel: true) { name in
                guard name.isValidAsFilename else { return UIBridge.presentError(with: "Invalid Filename") }
                self?.context.createFolder(with: name)
            }
        })
        toolbarStack.addArrangedSubview(iconBtn("arrow.up.doc", enabled: connected && !busy) { [weak self] in
            guard let self else { return }
            UIKitDocumentPicker.present(from: self, types: [.item], allowMultiple: true) { urls in
                self.context.upload(urls: urls)
            }
        })
        toolbarStack.addArrangedSubview(iconBtn("arrow.clockwise", enabled: connected && !busy) { [weak self] in
            self?.context.loadCurrentFileList()
        })
        toolbarStack.addArrangedSubview(iconBtn("arrow.right", enabled: connected && !busy) { [weak self] in
            guard let self else { return }
            UIBridge.askForInputText(title: String(localized: "Navigator"), message: "", placeholder: String(localized: "Remote Path"), payload: self.context.currentDir, canCancel: true) { path in
                guard !path.isEmpty, path.hasPrefix("/") else { return UIBridge.presentError(with: "Invalid Path") }
                self.context.navigate(path: path)
            }
        })

        // Breadcrumbs
        let parts = context.currentUrl.pathComponents
        for (idx, part) in parts.enumerated() {
            let isLast = idx == parts.count - 1
            var cfg = UIButton.Configuration.plain()
            cfg.title = part
            cfg.baseForegroundColor = isLast ? .rxInk : .rxInkSecondary
            cfg.buttonSize = .small
            let b = UIButton(configuration: cfg, primaryAction: UIAction { [weak self] _ in
                self?.rollToPath(index: idx)
            })
            b.isEnabled = connected && !busy
            toolbarStack.addArrangedSubview(b)
            if !isLast {
                let sep = UIImageView(image: UIImage(systemName: "chevron.right"))
                sep.tintColor = .rxInkTertiary
                sep.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
                toolbarStack.addArrangedSubview(sep)
            }
        }
    }

    private func rollToPath(index: Int) {
        var url = context.currentUrl
        let cnt = index + 1
        while url.pathComponents.count > cnt, !url.pathComponents.isEmpty {
            url.deleteLastPathComponent()
        }
        context.currentDir = url.path
        context.loadCurrentFileList()
    }

    func updateSearchResults(for searchController: UISearchController) {
        searchKey = searchController.searchBar.text ?? ""
        reloadFileTable()
    }

    // MARK: - UITableViewDataSource & Delegate

    func tableView(_: UITableView, numberOfRowsInSection _: Int) -> Int { filteredFiles.count }

    func tableView(_: UITableView, titleForHeaderInSection _: Int) -> String? {
        guard !filteredFiles.isEmpty else { return nil }
        return "\(filteredFiles.count) item\(filteredFiles.count == 1 ? "" : "s")"
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "file", for: indexPath)
        let file = filteredFiles[indexPath.row]
        var cfg = UIListContentConfiguration.subtitleCell()
        cfg.text = file.name
        cfg.textProperties.lineBreakMode = .byTruncatingMiddle
        let size = RXFormat.bytesString(Double(truncating: file.fstat.size ?? 0))
        cfg.secondaryText = file.fstat.isDirectory ? file.fstat.permissionDescription : "\(size) · \(file.fstat.permissionDescription)"
        cfg.secondaryTextProperties.font = .rxCode
        cfg.secondaryTextProperties.color = .rxInkSecondary
        let icon = file.fstat.isDirectory ? "folder" : (file.fstat.isLink ? "link" : "doc")
        cfg.image = UIImage(systemName: icon)
        cfg.imageProperties.tintColor = file.fstat.isDirectory ? .rxAccent : .rxInkSecondary
        cell.contentConfiguration = cfg
        cell.accessoryType = file.fstat.isDirectory ? .disclosureIndicator : .none
        cell.backgroundColor = .rxSurface
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let file = filteredFiles[indexPath.row]
        let fullPath = context.currentUrl.appendingPathComponent(file.name).path
        if file.fstat.isDirectory {
            context.navigate(path: fullPath)
        } else {
            presentActionSheet(for: file, sourceView: tableView.cellForRow(at: indexPath))
        }
    }

    func tableView(
        _: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point _: CGPoint
    ) -> UIContextMenuConfiguration? {
        let file = filteredFiles[indexPath.row]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.buildMenu(for: file)
        }
    }

    private func buildMenu(for file: FileTransferContext.RemoteFile) -> UIMenu {
        let fullURL = context.currentUrl.appendingPathComponent(file.name)
        let tooLarge = (file.fstat.size?.int64Value ?? 0) > FileTransferContext.editableSizeLimit
        var actions: [UIAction] = []

        if file.fstat.isDirectory {
            actions.append(UIAction(title: String(localized: "Open"), image: UIImage(systemName: "arrow.right")) { [weak self] _ in
                self?.context.navigate(path: fullURL.path)
            })
        } else {
            actions.append(UIAction(
                title: tooLarge ? String(localized: "Too Large to Edit") : String(localized: "Edit"),
                image: UIImage(systemName: "square.and.pencil"),
                attributes: tooLarge ? .disabled : []
            ) { [weak self] _ in
                guard let self else { return }
                let editor = RemoteFileEditorViewController(context: self.context, remotePath: fullURL.path)
                TamioUtil.presentModalSheet(editor, wrapInNav: true, fullScreenOnPhone: true)
            })
        }

        actions.append(UIAction(title: String(localized: "Copy Name"), image: UIImage(systemName: "doc.on.doc")) { _ in
            UIBridge.sendPasteboard(str: file.name)
        })
        actions.append(UIAction(title: String(localized: "Copy Path"), image: UIImage(systemName: "doc.on.doc")) { _ in
            UIBridge.sendPasteboard(str: fullURL.path)
        })
        actions.append(UIAction(title: String(localized: "Rename"), image: UIImage(systemName: "pencil")) { [weak self] _ in
            UIBridge.askForInputText(title: String(localized: "Rename"), message: "", placeholder: String(localized: "New File Name"), payload: file.name, canCancel: true) { newName in
                guard newName.isValidAsFilename, let self else { return UIBridge.presentError(with: "Invalid Filename") }
                let base = self.context.currentUrl
                self.context.rename(from: base.appendingPathComponent(file.name), to: base.appendingPathComponent(newName))
            }
        })
        actions.append(UIAction(title: String(localized: "Download"), image: UIImage(systemName: "arrow.down")) { [weak self] _ in
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            self?.context.download(from: fullURL, toDir: docs)
        })
        actions.append(UIAction(title: String(localized: "Delete"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
            UIBridge.requiresConfirmation(message: String(localized: "Are you sure you want to delete \(fullURL.path)?")) { ok in
                if ok { self?.context.delete(item: fullURL) }
            }
        })
        return UIMenu(children: actions)
    }

    private func presentActionSheet(for file: FileTransferContext.RemoteFile, sourceView: UIView?) {
        let fullURL = context.currentUrl.appendingPathComponent(file.name)
        let tooLarge = (file.fstat.size?.int64Value ?? 0) > FileTransferContext.editableSizeLimit
        let sheet = UIAlertController(title: file.name, message: nil, preferredStyle: .actionSheet)
        if !tooLarge {
            sheet.addAction(UIAlertAction(title: String(localized: "Edit"), style: .default) { [weak self] _ in
                guard let self else { return }
                let editor = RemoteFileEditorViewController(context: self.context, remotePath: fullURL.path)
                TamioUtil.presentModalSheet(editor, wrapInNav: true, fullScreenOnPhone: true)
            })
        }
        sheet.addAction(UIAlertAction(title: String(localized: "Download"), style: .default) { [weak self] _ in
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            self?.context.download(from: fullURL, toDir: docs)
        })
        sheet.addAction(UIAlertAction(title: String(localized: "Rename"), style: .default) { [weak self] _ in
            UIBridge.askForInputText(title: String(localized: "Rename"), message: "", placeholder: String(localized: "New File Name"), payload: file.name, canCancel: true) { newName in
                guard newName.isValidAsFilename, let self else { return UIBridge.presentError(with: "Invalid Filename") }
                let base = self.context.currentUrl
                self.context.rename(from: base.appendingPathComponent(file.name), to: base.appendingPathComponent(newName))
            }
        })
        sheet.addAction(UIAlertAction(title: String(localized: "Copy Path"), style: .default) { _ in
            UIBridge.sendPasteboard(str: fullURL.path)
        })
        sheet.addAction(UIAlertAction(title: String(localized: "Delete"), style: .destructive) { [weak self] _ in
            UIBridge.requiresConfirmation(message: String(localized: "Are you sure you want to delete \(fullURL.path)?")) { ok in
                if ok { self?.context.delete(item: fullURL) }
            }
        })
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.sourceView = sourceView ?? view
        present(sheet, animated: true)
    }
}

final class IOSFileTransferUIHandler: FileTransferUIHandler {
    func presentError(_ message: String) {
        MainActor.assumeIsolated { UIBridge.presentError(with: message) }
    }

    func requiresConfirmation(_ message: String, completion: @escaping (Bool) -> Void) {
        nonisolated(unsafe) let completion = completion
        MainActor.assumeIsolated { UIBridge.requiresConfirmation(message: message, confirmation: completion) }
    }

    func autoOpenInterface(_ context: FileTransferContext) {
        nonisolated(unsafe) let context = context
        MainActor.assumeIsolated { present(context) }
    }

    @MainActor private func present(_ context: FileTransferContext) {
        let vc = FileTransferViewController(context: context)
        TamioUtil.presentModalSheet(vc, wrapInNav: true, addsDoneButton: true)
    }

    func downloadCompleted() {
        let indicator = SPIndicatorView(title: "Download Completed", message: "Saved to Files", preset: .done)
        indicator.presentWindow = UIWindow.shutUpKeyWindow
        indicator.present(haptic: .success, completion: nil)
    }
}
