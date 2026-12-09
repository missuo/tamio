import Runestone
import SwiftUI
import TreeSitterBashRunestone
import TreeSitterCPPRunestone
import TreeSitterCRunestone
import TreeSitterCSSRunestone
import TreeSitterGoRunestone
import TreeSitterHTMLRunestone
import TreeSitterJavaRunestone
import TreeSitterJavaScriptRunestone
import TreeSitterJSONRunestone
import TreeSitterLuaRunestone
import TreeSitterMarkdownRunestone
import TreeSitterPerlRunestone
import TreeSitterPHPRunestone
import TreeSitterPythonRunestone
import TreeSitterRubyRunestone
import TreeSitterRustRunestone
import TreeSitterSQLRunestone
import TreeSitterSwiftRunestone
import TreeSitterTOMLRunestone
import TreeSitterTypeScriptRunestone
import TreeSitterYAMLRunestone
import UIKit

extension EditorLanguage {
    var treeSitter: TreeSitterLanguage? {
        switch self {
        case .plain: return nil
        case .bash: return .bash
        case .c: return .c
        case .cpp: return .cpp
        case .css: return .css
        case .go: return .go
        case .html: return .html
        case .java: return .java
        case .javaScript: return .javaScript
        case .json: return .json
        case .lua: return .lua
        case .markdown: return .markdown
        case .perl: return .perl
        case .php: return .php
        case .python: return .python
        case .ruby: return .ruby
        case .rust: return .rust
        case .sql: return .sql
        case .swift: return .swift
        case .toml: return .toml
        case .typeScript: return .typeScript
        case .yaml: return .yaml
        }
    }
}

/// Where the caret is, for a status line.
public struct EditorCaret: Equatable, Sendable {
    public let line: Int
    public let column: Int

    public init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }
}

/// A code editor for one file: line numbers, syntax highlighting, matching
/// brackets and quotes, indentation that follows the file, and find (⌘F).
public struct CodeEditor: UIViewRepresentable {
    @Binding var text: String
    let language: EditorLanguage
    let wrapsLines: Bool
    let fontSize: CGFloat
    let onCaretChange: (EditorCaret) -> Void

    public init(
        text: Binding<String>,
        language: EditorLanguage,
        wrapsLines: Bool = false,
        fontSize: CGFloat = 13,
        onCaretChange: @escaping (EditorCaret) -> Void = { _ in }
    ) {
        _text = text
        self.language = language
        self.wrapsLines = wrapsLines
        self.fontSize = fontSize
        self.onCaretChange = onCaretChange
    }

    public func makeCoordinator() -> Coordinator { Coordinator(self) }

    public func makeUIView(context: Context) -> TextView {
        let view = TextView()
        view.backgroundColor = .clear
        view.editorDelegate = context.coordinator
        view.showLineNumbers = true
        view.lineSelectionDisplayType = .line
        view.gutterLeadingPadding = 12
        view.gutterTrailingPadding = 8
        view.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 8)
        view.lineHeightMultiplier = 1.2
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.spellCheckingType = .no
        view.characterPairs = [Pair("(", ")"), Pair("[", "]"), Pair("{", "}"), Pair("\"", "\""), Pair("'", "'")]
        view.isFindInteractionEnabled = true
        view.verticalOverscrollFactor = 0.4
        view.isLineWrappingEnabled = wrapsLines
        switch EditorIndentation.detect(in: text) {
        case .tabs: view.indentStrategy = .tab(length: 4)
        case let .spaces(width): view.indentStrategy = .space(length: width)
        }
        context.coordinator.load(text, into: view)
        return view
    }

    public func updateUIView(_ view: TextView, context: Context) {
        context.coordinator.parent = self
        if view.isLineWrappingEnabled != wrapsLines { view.isLineWrappingEnabled = wrapsLines }
        // Only text set from outside (a reload) replaces the document; typing
        // already put the view's own text in the binding.
        if text != context.coordinator.lastText {
            context.coordinator.load(text, into: view)
        } else if language != context.coordinator.lastLanguage {
            // Another syntax for the same text: the text, the caret and undo stay.
            context.coordinator.lastLanguage = language
            view.setLanguageMode(language.treeSitter.map { TreeSitterLanguageMode(language: $0) } ?? PlainTextLanguageMode())
        }
    }

    public final class Coordinator: NSObject, TextViewDelegate {
        var parent: CodeEditor
        var lastText = ""
        var lastLanguage = EditorLanguage.plain
        /// Counts loads, so one that was overtaken is dropped.
        private var loads = 0

        init(_ parent: CodeEditor) {
            self.parent = parent
        }

        /// Parses on a background queue so a large file doesn't stall the UI.
        func load(_ text: String, into view: TextView) {
            lastText = text
            lastLanguage = parent.language
            let theme = EditorTheme(size: parent.fontSize)
            let loaded = parent.language
            let language = loaded.treeSitter
            nonisolated(unsafe) let weakView = WeakBox(view)
            // Nothing can be typed into the view until its text is in it: a
            // keystroke before then would stand for the whole file.
            view.isEditable = false
            loads += 1
            let load = loads
            DispatchQueue.global(qos: .userInitiated).async {
                let state: TextViewState = language.map { TextViewState(text: text, theme: theme, language: $0) }
                    ?? TextViewState(text: text, theme: theme)
                nonisolated(unsafe) let ready = state
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.loads == load, let view = weakView.value else { return }
                    view.setState(ready)
                    view.isEditable = true
                    // The syntax was changed while this one was being parsed.
                    if self.lastLanguage != loaded {
                        view.setLanguageMode(self.lastLanguage.treeSitter.map { TreeSitterLanguageMode(language: $0) } ?? PlainTextLanguageMode())
                    }
                }
            }
        }

        public func textViewDidChange(_ textView: TextView) {
            lastText = textView.text
            parent.text = textView.text
        }

        public func textViewDidChangeSelection(_ textView: TextView) {
            if let location = textView.textLocation(at: textView.selectedRange.location) {
                parent.onCaretChange(EditorCaret(line: location.lineNumber + 1, column: location.column + 1))
            }
        }
    }
}

private struct Pair: CharacterPair {
    let leading: String
    let trailing: String
    init(_ leading: String, _ trailing: String) {
        self.leading = leading
        self.trailing = trailing
    }
}

private final class WeakBox<Value: AnyObject> {
    weak var value: Value?
    init(_ value: Value) { self.value = value }
}

/// Pure UIKit Runestone code editor view (zero SwiftUI).
@MainActor
public final class NativeCodeEditorView: UIView, TextViewDelegate {
    public let textView = TextView()
    public var onTextChange: ((String) -> Void)?
    public var onCaretChange: ((EditorCaret) -> Void)?

    public private(set) var language: EditorLanguage = .plain
    public var fontSize: CGFloat = 13

    public var wrapsLines: Bool {
        get { textView.isLineWrappingEnabled }
        set { textView.isLineWrappingEnabled = newValue }
    }

    public var text: String {
        textView.text
    }

    private var loads = 0

    public init(language: EditorLanguage = .plain, wrapsLines: Bool = false, fontSize: CGFloat = 13) {
        self.language = language
        self.fontSize = fontSize
        super.init(frame: .zero)

        textView.backgroundColor = .clear
        textView.editorDelegate = self
        textView.showLineNumbers = true
        textView.lineSelectionDisplayType = .line
        textView.gutterLeadingPadding = 12
        textView.gutterTrailingPadding = 8
        textView.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 8)
        textView.lineHeightMultiplier = 1.2
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.spellCheckingType = .no
        textView.characterPairs = [Pair("(", ")"), Pair("[", "]"), Pair("{", "}"), Pair("\"", "\""), Pair("'", "'")]
        textView.isFindInteractionEnabled = true
        textView.verticalOverscrollFactor = 0.4
        textView.isLineWrappingEnabled = wrapsLines
        textView.translatesAutoresizingMaskIntoConstraints = false

        addSubview(textView)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: topAnchor),
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    public func load(text: String, language: EditorLanguage) {
        self.language = language
        switch EditorIndentation.detect(in: text) {
        case .tabs: textView.indentStrategy = .tab(length: 4)
        case let .spaces(width): textView.indentStrategy = .space(length: width)
        }
        let theme = EditorTheme(size: fontSize)
        let ts = language.treeSitter
        let loadedLanguage = language
        nonisolated(unsafe) let weakView = WeakBox(textView)
        textView.isEditable = false
        loads += 1
        let loadToken = loads
        DispatchQueue.global(qos: .userInitiated).async {
            let state: TextViewState = ts.map { TextViewState(text: text, theme: theme, language: $0) }
                ?? TextViewState(text: text, theme: theme)
            nonisolated(unsafe) let ready = state
            DispatchQueue.main.async { [weak self] in
                guard let self, self.loads == loadToken, let view = weakView.value else { return }
                view.setState(ready)
                view.isEditable = true
                if self.language != loadedLanguage {
                    view.setLanguageMode(self.language.treeSitter.map { TreeSitterLanguageMode(language: $0) } ?? PlainTextLanguageMode())
                }
            }
        }
    }

    public func setLanguage(_ newLanguage: EditorLanguage) {
        guard newLanguage != language else { return }
        language = newLanguage
        textView.setLanguageMode(newLanguage.treeSitter.map { TreeSitterLanguageMode(language: $0) } ?? PlainTextLanguageMode())
    }

    public func textViewDidChange(_ textView: TextView) {
        onTextChange?(textView.text)
    }

    public func textViewDidChangeSelection(_ textView: TextView) {
        if let location = textView.textLocation(at: textView.selectedRange.location) {
            onCaretChange?(EditorCaret(line: location.lineNumber + 1, column: location.column + 1))
        }
    }
}
