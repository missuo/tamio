//
//  RemoteFileEditorView.swift
//  TamioMobile
//
//  Pure UIKit Runestone remote file editor (zero SwiftUI).
//

import TamioDesign
import TamioEditor
import TamioModule
import UIKit

@MainActor
final class RemoteFileEditorViewController: UIViewController {
    private let context: FileTransferContext
    private let remotePath: String

    private let editor = NativeCodeEditorView(language: .plain, wrapsLines: false)
    private let loadingIndicator = UIActivityIndicatorView(style: .large)
    private var errorView: UIView?

    private let statusBar = UIView()
    private let languageBtn = UIButton(type: .system)
    private let caretLabel = UILabel.rxLabel("Ln 1, Col 1", font: .rxHelp, color: .rxInkSecondary)
    private let editedLabel = UILabel.rxLabel(String(localized: "Edited"), font: .rxHelp, color: .rxWarning)

    private var text = ""
    private var savedText = ""
    private var isEditingLoaded = false
    private var saving = false

    private var saveItem: UIBarButtonItem!
    private var wrapItem: UIBarButtonItem!

    private var fileName: String { (remotePath as NSString).lastPathComponent }
    private var isEdited: Bool { isEditingLoaded && text != savedText }

    init(context: FileTransferContext, remotePath: String) {
        self.context = context
        self.remotePath = remotePath
        super.init(nibName: nil, bundle: nil)
        title = fileName
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .rxWindow
        navigationItem.largeTitleDisplayMode = .never

        navigationItem.leftBarButtonItem = UIBarButtonItem(title: String(localized: "Close"), style: .plain, target: self, action: #selector(closeTapped))
        saveItem = UIBarButtonItem(title: String(localized: "Save"), style: .done, target: self, action: #selector(saveTapped))
        saveItem.isEnabled = false
        wrapItem = UIBarButtonItem(image: UIImage(systemName: "text.word.spacing"), style: .plain, target: self, action: #selector(toggleWrap))
        wrapItem.isEnabled = false
        navigationItem.rightBarButtonItems = [saveItem, wrapItem]

        editor.isHidden = true
        editor.translatesAutoresizingMaskIntoConstraints = false
        editor.onTextChange = { [weak self] newText in
            self?.text = newText
            self?.refreshDirtyState()
        }
        editor.onCaretChange = { [weak self] caret in
            self?.caretLabel.text = "Ln \(caret.line), Col \(caret.column)"
        }

        loadingIndicator.translatesAutoresizingMaskIntoConstraints = false
        loadingIndicator.startAnimating()

        statusBar.backgroundColor = .rxSurface
        statusBar.translatesAutoresizingMaskIntoConstraints = false
        var langCfg = UIButton.Configuration.plain()
        langCfg.title = EditorLanguage.plain.title
        langCfg.baseForegroundColor = .rxInkSecondary
        langCfg.buttonSize = .mini
        languageBtn.configuration = langCfg
        languageBtn.showsMenuAsPrimaryAction = true
        rebuildLanguageMenu()

        editedLabel.isHidden = true
        let barRow = UIStackView(arrangedSubviews: [languageBtn, caretLabel, UIView(), editedLabel])
        barRow.axis = .horizontal
        barRow.alignment = .center
        barRow.spacing = 12
        statusBar.addSubview(barRow)
        barRow.rxPinEdges(to: statusBar, insets: UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 16))
        let topLine = RXUIHairlineView()
        statusBar.addSubview(topLine)
        NSLayoutConstraint.activate([
            topLine.topAnchor.constraint(equalTo: statusBar.topAnchor),
            topLine.leadingAnchor.constraint(equalTo: statusBar.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: statusBar.trailingAnchor),
        ])

        view.addSubview(editor)
        view.addSubview(statusBar)
        view.addSubview(loadingIndicator)

        NSLayoutConstraint.activate([
            editor.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            editor.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            editor.bottomAnchor.constraint(equalTo: statusBar.topAnchor),

            statusBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            statusBar.heightAnchor.constraint(equalToConstant: 32),

            loadingIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])

        Task { [weak self] in await self?.loadFile() }
    }

    private func rebuildLanguageMenu() {
        languageBtn.configuration?.title = editor.language.title
        languageBtn.menu = UIMenu(children: EditorLanguage.allCases.map { lang in
            UIAction(title: lang.title, state: lang == editor.language ? .on : .off) { [weak self] _ in
                self?.editor.setLanguage(lang)
                self?.rebuildLanguageMenu()
            }
        })
    }

    private func refreshDirtyState() {
        editedLabel.isHidden = !isEdited
        saveItem.isEnabled = isEdited && !saving
        isModalInPresentation = isEdited
    }

    private func loadFile() async {
        errorView?.removeFromSuperview()
        errorView = nil
        editor.isHidden = true
        loadingIndicator.startAnimating()
        nonisolated(unsafe) let ctx = context
        do {
            let loaded = try await ctx.readText(at: remotePath)
            text = loaded
            savedText = loaded
            let firstLine = String(loaded.prefix { $0 != "\n" })
            let detected = EditorLanguage.detect(fileName: fileName, firstLine: firstLine)
            editor.load(text: loaded, language: detected)
            isEditingLoaded = true
            loadingIndicator.stopAnimating()
            editor.isHidden = false
            wrapItem.isEnabled = true
            rebuildLanguageMenu()
            refreshDirtyState()
        } catch {
            loadingIndicator.stopAnimating()
            let empty = RXUIEmptyStateView(
                icon: "doc.badge.ellipsis",
                title: String(localized: "Can't open \(fileName)"),
                message: error.localizedDescription,
                primaryTitle: String(localized: "Try Again")
            ) { [weak self] in
                Task { await self?.loadFile() }
            }
            view.addSubview(empty)
            empty.rxPinSafeEdges(to: view)
            errorView = empty
        }
    }

    @objc private func toggleWrap() {
        editor.wrapsLines.toggle()
        wrapItem.tintColor = editor.wrapsLines ? .rxAccent : nil
    }

    @objc private func saveTapped() {
        Task { [weak self] in _ = await self?.saveFile() }
    }

    @discardableResult
    private func saveFile() async -> Bool {
        let snapshot = text
        saving = true
        refreshDirtyState()
        defer {
            saving = false
            refreshDirtyState()
        }
        nonisolated(unsafe) let ctx = context
        do {
            try await ctx.writeText(snapshot, to: remotePath)
            savedText = snapshot
            ctx.loadCurrentFileList()
            return true
        } catch {
            let alert = UIAlertController(title: String(localized: "Couldn't Save"), message: error.localizedDescription, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .cancel))
            present(alert, animated: true)
            return false
        }
    }

    @objc private func closeTapped() {
        guard isEdited else {
            dismiss(animated: true)
            return
        }
        let sheet = UIAlertController(
            title: String(localized: "Save changes to \(fileName)?"),
            message: String(localized: "Your changes are lost if you don't save them."),
            preferredStyle: .actionSheet
        )
        sheet.addAction(UIAlertAction(title: String(localized: "Save"), style: .default) { [weak self] _ in
            Task { if await self?.saveFile() == true { self?.dismiss(animated: true) } }
        })
        sheet.addAction(UIAlertAction(title: String(localized: "Don't Save"), style: .destructive) { [weak self] _ in
            self?.dismiss(animated: true)
        })
        sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        sheet.popoverPresentationController?.barButtonItem = navigationItem.leftBarButtonItem
        present(sheet, animated: true)
    }
}

#if DEBUG
    @MainActor
    final class EditorPreviewViewController: UIViewController {
        private let editor = NativeCodeEditorView(language: .bash, wrapsLines: false)

        override func viewDidLoad() {
            super.viewDidLoad()
            title = "rotate-logs.sh"
            view.backgroundColor = .rxWindow
            view.addSubview(editor)
            editor.rxPinSafeEdges(to: view)
            editor.load(text: """
            #!/usr/bin/env bash
            set -euo pipefail
            LOG_DIR="/var/log/web"
            for log in "$LOG_DIR"/*.log; do
                mv "$log" "$log.$(date +%Y%m%d)"
            done
            systemctl restart web.service
            """, language: .bash)
        }
    }
#endif
