//
//  RXAppKitForm.swift
//  TamioDesign
//
//  Native AppKit settings & editor form building blocks:
//  - RXFormRowView: adaptive side-by-side / stacked layout (same contract as RXRowLayout,
//    guaranteeing text is never truncated or squeezed).
//  - RXFormSectionView: caps title + RXCardView with hairline dividers.
//  - RXFormFieldView: caps label + control + help/error line.
//  - RXStyledTextField / RXStyledSecureField / RXValueFieldView / RXChipFlowView.
//

#if os(macOS)
    import AppKit

    // MARK: - Adaptive Settings Row (AppKit equivalent of RXRowLayout)

    public final class RXFormRowView: RXFlippedView {
        public let titleLabel: NSTextField
        public let descriptionLabel: NSTextField?
        public let controlView: NSView
        public let alignTop: Bool
        public let horizontalSpacing: CGFloat = RX.Space.s6
        public let minLabelWidth: CGFloat = RX.rowMinLabelWidth

        private var lastMeasuredWidth: CGFloat = 0

        public init(
            title: String,
            description: String? = nil,
            alignTop: Bool = false,
            control: NSView
        ) {
            self.titleLabel = NSTextField.rxLabel(title, font: .rxBody, color: .rxInk, wraps: true)
            self.descriptionLabel = description.map { NSTextField.rxLabel($0, font: .rxHelp, color: .rxInkSecondary, wraps: true) }
            self.controlView = control
            self.alignTop = alignTop
            super.init(frame: .zero)
            addSubview(titleLabel)
            if let descriptionLabel { addSubview(descriptionLabel) }
            addSubview(controlView)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        private func labelHeight(for width: CGFloat) -> CGFloat {
            let w = max(40, width)
            let th = titleLabel.sizeThatFits(NSSize(width: w, height: .greatestFiniteMagnitude)).height
            if let d = descriptionLabel {
                let dh = d.sizeThatFits(NSSize(width: w, height: .greatestFiniteMagnitude)).height
                return ceil(th) + 2 + ceil(dh)
            }
            return ceil(th)
        }

        private func controlSize(maxWidth: CGFloat) -> NSSize {
            let intrinsic = controlView.intrinsicContentSize
            let fitting = controlView.fittingSize
            let w: CGFloat
            if intrinsic.width != NSView.noIntrinsicMetric, intrinsic.width > 0 {
                w = min(maxWidth, intrinsic.width)
            } else if fitting.width > 0 {
                w = min(maxWidth, fitting.width)
            } else {
                w = min(maxWidth, 200)
            }
            let h: CGFloat
            if intrinsic.height != NSView.noIntrinsicMetric, intrinsic.height > 0 {
                h = intrinsic.height
            } else if fitting.height > 0 {
                h = fitting.height
            } else {
                h = RX.controlHeight
            }
            return NSSize(width: ceil(w), height: ceil(h))
        }

        private func stacksVertically(for totalWidth: CGFloat, controlW: CGFloat) -> Bool {
            let besideW = totalWidth - horizontalSpacing - controlW
            if besideW < minLabelWidth { return true }
            let fullH = labelHeight(for: totalWidth)
            let besideH = labelHeight(for: besideW)
            return besideH > fullH + 20
        }

        public func preferredHeight(for width: CGFloat) -> CGFloat {
            let w = max(200, width)
            let cSize = controlSize(maxWidth: w)
            let vPad: CGFloat = 10
            if stacksVertically(for: w, controlW: cSize.width) {
                let lh = labelHeight(for: w)
                return max(RX.formRowMinHeight, vPad * 2 + lh + RX.Space.s2 + cSize.height)
            } else {
                let besideW = w - horizontalSpacing - cSize.width
                let lh = labelHeight(for: besideW)
                return max(RX.formRowMinHeight, vPad * 2 + max(lh, cSize.height))
            }
        }

        override public var intrinsicContentSize: NSSize {
            let w = bounds.width > 10 ? bounds.width : (lastMeasuredWidth > 10 ? lastMeasuredWidth : 480)
            return NSSize(width: NSView.noIntrinsicMetric, height: preferredHeight(for: w))
        }

        override public func layout() {
            super.layout()
            let w = bounds.width
            guard w > 10 else { return }
            if abs(w - lastMeasuredWidth) > 0.5 {
                lastMeasuredWidth = w
                invalidateIntrinsicContentSize()
            }
            let vPad: CGFloat = 10
            let cSize = controlSize(maxWidth: w)
            let stacked = stacksVertically(for: w, controlW: cSize.width)

            if stacked {
                let th = ceil(titleLabel.sizeThatFits(NSSize(width: w, height: .greatestFiniteMagnitude)).height)
                titleLabel.frame = NSRect(x: 0, y: vPad, width: w, height: th)
                var y = vPad + th
                if let d = descriptionLabel {
                    let dh = ceil(d.sizeThatFits(NSSize(width: w, height: .greatestFiniteMagnitude)).height)
                    y += 2
                    d.frame = NSRect(x: 0, y: y, width: w, height: dh)
                    y += dh
                }
                y += RX.Space.s2
                let cw = min(w, cSize.width)
                controlView.frame = NSRect(x: 0, y: y, width: cw, height: cSize.height)
            } else {
                let besideW = max(minLabelWidth, w - horizontalSpacing - cSize.width)
                let th = ceil(titleLabel.sizeThatFits(NSSize(width: besideW, height: .greatestFiniteMagnitude)).height)
                let dh = descriptionLabel.map { ceil($0.sizeThatFits(NSSize(width: besideW, height: .greatestFiniteMagnitude)).height) } ?? 0
                let totalLabelH = descriptionLabel != nil ? th + 2 + dh : th
                let innerH = max(bounds.height - vPad * 2, max(totalLabelH, cSize.height))

                let labelY = alignTop ? vPad : vPad + (innerH - totalLabelH) / 2
                titleLabel.frame = NSRect(x: 0, y: labelY, width: besideW, height: th)
                if let d = descriptionLabel {
                    d.frame = NSRect(x: 0, y: labelY + th + 2, width: besideW, height: dh)
                }

                let controlY = alignTop ? vPad : vPad + (innerH - cSize.height) / 2
                controlView.frame = NSRect(x: w - cSize.width, y: controlY, width: cSize.width, height: cSize.height)
            }
        }
    }

    // MARK: - Form Section (Caps title + RXCardView with dividers)

    public final class RXFormSectionView: RXFlippedView {
        private let stack = NSStackView()
        public let card = RXCardView(cornerRadius: RX.Radius.card, glassy: true)
        private let rowsStack = NSStackView()

        public init(title: String? = nil, rows: [NSView]) {
            super.init(frame: .zero)
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = RX.Space.s2
            stack.translatesAutoresizingMaskIntoConstraints = false

            if let title, !title.isEmpty {
                let header = NSTextField.rxCapsLabel(title)
                let wrapper = NSView()
                wrapper.translatesAutoresizingMaskIntoConstraints = false
                header.translatesAutoresizingMaskIntoConstraints = false
                wrapper.addSubview(header)
                NSLayoutConstraint.activate([
                    header.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 4),
                    header.trailingAnchor.constraint(lessThanOrEqualTo: wrapper.trailingAnchor),
                    header.topAnchor.constraint(equalTo: wrapper.topAnchor),
                    header.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor),
                ])
                stack.addArrangedSubview(wrapper)
            }

            rowsStack.orientation = .vertical
            rowsStack.alignment = .width
            rowsStack.spacing = 0
            rowsStack.translatesAutoresizingMaskIntoConstraints = false

            for (index, row) in rows.enumerated() {
                row.translatesAutoresizingMaskIntoConstraints = false
                rowsStack.addArrangedSubview(row)
                if index < rows.count - 1 {
                    let line = RXHairlineView()
                    rowsStack.addArrangedSubview(line)
                }
            }

            card.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(rowsStack)
            NSLayoutConstraint.activate([
                rowsStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 4),
                rowsStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -4),
                rowsStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: RX.Space.s4),
                rowsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -RX.Space.s4),
            ])

            stack.addArrangedSubview(card)
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                card.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }
    }

    // MARK: - Form Field (Caps label + field + help/error)

    public final class RXFormFieldView: RXFlippedView {
        public let captionLabel: NSTextField
        public let helpLabel: NSTextField
        private let stack = NSStackView()
        private let baseHelp: String?

        public init(label: String, help: String? = nil, control: NSView) {
            self.captionLabel = NSTextField.rxCapsLabel(label)
            self.baseHelp = help
            self.helpLabel = NSTextField.rxLabel(help ?? "", font: .rxHelp, color: .rxInkSecondary, wraps: true)
            super.init(frame: .zero)

            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false

            control.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(captionLabel)
            stack.addArrangedSubview(control)
            stack.addArrangedSubview(helpLabel)
            helpLabel.isHidden = (help == nil || help?.isEmpty == true)

            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                control.widthAnchor.constraint(equalTo: stack.widthAnchor),
                helpLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        public func setError(_ error: String?) {
            if let error, !error.isEmpty {
                helpLabel.stringValue = error
                helpLabel.textColor = .rxDanger
                helpLabel.isHidden = false
            } else if let baseHelp, !baseHelp.isEmpty {
                helpLabel.stringValue = baseHelp
                helpLabel.textColor = .rxInkSecondary
                helpLabel.isHidden = false
            } else {
                helpLabel.isHidden = true
            }
        }
    }

    // MARK: - Styled Text & Secure Fields

    /// 28pt rounded text field matching `RXTextFieldStyle`.
    public final class RXStyledTextField: NSView, NSTextFieldDelegate {
        public let field: NSTextField
        public var onChange: ((String) -> Void)?
        public var onSubmit: (() -> Void)?

        public var text: String {
            get { field.stringValue }
            set { if field.stringValue != newValue { field.stringValue = newValue } }
        }

        public init(placeholder: String = "", text: String = "", monospaced: Bool = false, secure: Bool = false, onChange: ((String) -> Void)? = nil) {
            self.field = secure ? NSSecureTextField() : NSTextField()
            self.onChange = onChange
            super.init(frame: NSRect(x: 0, y: 0, width: 200, height: RX.controlHeight))
            wantsLayer = true
            layer?.cornerRadius = RX.Radius.lg
            layer?.cornerCurve = .continuous
            layer?.borderWidth = 0.5

            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.font = monospaced ? .rxCode : .rxBody
            field.textColor = .rxInk
            field.placeholderString = placeholder
            field.stringValue = text
            field.usesSingleLineMode = true
            field.lineBreakMode = .byTruncatingTail
            field.delegate = self
            addSubview(field)
            updateAppearance()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: RX.controlHeight)
        }

        override public func layout() {
            super.layout()
            let fh: CGFloat = 17
            field.frame = NSRect(x: 8, y: (bounds.height - fh) / 2, width: max(10, bounds.width - 16), height: fh)
        }

        public func controlTextDidChange(_: Notification) {
            onChange?(field.stringValue)
        }

        public func control(_: NSControl, textView _: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)), let onSubmit {
                onSubmit()
                return true
            }
            return false
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateAppearance()
        }

        private func updateAppearance() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
                layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
                field.textColor = .rxInk
            }
        }
    }

    // MARK: - Read-only Value Field

    public final class RXValueFieldView: NSView {
        private let label: NSTextField
        private let placeholder: String

        public init(_ text: String = "", placeholder: String = "", monospaced: Bool = false) {
            self.placeholder = placeholder
            self.label = NSTextField.rxLabel(text.isEmpty ? placeholder : text, font: monospaced ? .rxCode : .rxBody, color: text.isEmpty ? .rxInkSecondary : .rxInk)
            self.label.isSelectable = true
            self.label.lineBreakMode = .byTruncatingMiddle
            super.init(frame: NSRect(x: 0, y: 0, width: 200, height: RX.controlHeight))
            wantsLayer = true
            layer?.cornerRadius = RX.Radius.lg
            layer?.cornerCurve = .continuous
            addSubview(label)
            updateAppearance()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        public func setText(_ text: String) {
            label.stringValue = text.isEmpty ? placeholder : text
            label.textColor = text.isEmpty ? .rxInkSecondary : .rxInk
        }

        override public var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric, height: RX.controlHeight)
        }

        override public func layout() {
            super.layout()
            let fh = label.intrinsicContentSize.height
            label.frame = NSRect(x: 8, y: (bounds.height - fh) / 2, width: max(10, bounds.width - 16), height: fh)
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateAppearance()
        }

        private func updateAppearance() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.04).cgColor
            }
        }
    }

    // MARK: - Chip Flow Layout

    public final class RXChipButton: NSControl {
        public var isOn: Bool { didSet { updateAppearance() } }
        public var onToggle: (() -> Void)?
        private let iconView = NSImageView()
        private let label = NSTextField.rxLabel("", font: .systemFont(ofSize: 12), color: .rxInk)

        public init(title: String, isOn: Bool, onToggle: @escaping () -> Void) {
            self.isOn = isOn
            self.onToggle = onToggle
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 12
            iconView.imageScaling = .scaleProportionallyDown
            label.stringValue = title
            addSubview(iconView)
            addSubview(label)
            updateAppearance()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public var intrinsicContentSize: NSSize {
            NSSize(width: ceil(7 + 10 + 4 + label.intrinsicContentSize.width + 9), height: 24)
        }

        override public func layout() {
            super.layout()
            layer?.cornerRadius = bounds.height / 2
            iconView.frame = NSRect(x: 7, y: (bounds.height - 10) / 2, width: 10, height: 10)
            let ls = label.intrinsicContentSize
            label.frame = NSRect(x: 21, y: (bounds.height - ls.height) / 2, width: ceil(ls.width), height: ceil(ls.height))
        }

        override public func mouseDown(with _: NSEvent) {
            onToggle?()
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateAppearance()
        }

        private func updateAppearance() {
            iconView.image = RXIcon.nsImage(isOn ? "checkmark" : "plus", pointSize: 9, weight: .bold)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let fg: NSColor = isOn ? .rxAccent : .rxInk
                label.textColor = fg
                iconView.contentTintColor = fg
                layer?.backgroundColor = (isOn ? NSColor.rxAccentFill : NSColor.labelColor.withAlphaComponent(0.06)).cgColor
            }
        }
    }

    public final class RXFlowView: RXFlippedView {
        public var spacing: CGFloat = 6
        private var lastWidth: CGFloat = 0

        public func setItems(_ views: [NSView]) {
            subviews.forEach { $0.removeFromSuperview() }
            views.forEach { addSubview($0) }
            invalidateIntrinsicContentSize()
            needsLayout = true
        }

        private func layoutHeight(for width: CGFloat, apply: Bool) -> CGFloat {
            let maxW = max(100, width)
            var x: CGFloat = 0
            var y: CGFloat = 0
            var rowH: CGFloat = 0
            for view in subviews {
                let sz = view.intrinsicContentSize
                let w = sz.width > 0 ? sz.width : 60
                let h = sz.height > 0 ? sz.height : 24
                if x > 0, x + w > maxW {
                    x = 0
                    y += rowH + spacing
                    rowH = 0
                }
                if apply {
                    view.frame = NSRect(x: x, y: y, width: w, height: h)
                }
                x += w + spacing
                rowH = max(rowH, h)
            }
            return y + rowH
        }

        override public var intrinsicContentSize: NSSize {
            let w = bounds.width > 10 ? bounds.width : (lastWidth > 10 ? lastWidth : 360)
            return NSSize(width: NSView.noIntrinsicMetric, height: layoutHeight(for: w, apply: false))
        }

        override public func layout() {
            super.layout()
            guard bounds.width > 10 else { return }
            if abs(bounds.width - lastWidth) > 0.5 {
                lastWidth = bounds.width
                invalidateIntrinsicContentSize()
            }
            _ = layoutHeight(for: bounds.width, apply: true)
        }
    }
#endif
