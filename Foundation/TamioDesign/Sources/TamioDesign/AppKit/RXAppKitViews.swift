//
//  RXAppKitViews.swift
//  TamioDesign
//
//  Core native AppKit controls: glass backdrop, cards, buttons, search field,
//  tab strip, tags, status dot, empty state, and progress HUD.
//

#if os(macOS)
    import AppKit
    import QuartzCore

    // MARK: - Window Backdrop

    /// Native AppKit frosted-glass window backdrop that listens to `RXGlass.didChangeNotification`.
    public final class RXAppKitBackdropView: NSVisualEffectView {
        private let tintView = NSView()
        private var observer: NSObjectProtocol?

        public var usesGlass: Bool = RXGlass.isOn {
            didSet { if oldValue != usesGlass { applyAppearance() } }
        }

        override public init(frame: NSRect) {
            super.init(frame: frame)
            blendingMode = .behindWindow
            state = .followsWindowActiveState
            tintView.wantsLayer = true
            tintView.frame = bounds
            tintView.autoresizingMask = [.width, .height]
            addSubview(tintView)
            applyAppearance()
            observer = NotificationCenter.default.addObserver(
                forName: RXGlass.didChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.usesGlass = RXGlass.isOn
                }
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyAppearance()
        }

        private func applyAppearance() {
            material = usesGlass ? RXGlass.material : .underWindowBackground
            tintView.isHidden = !usesGlass
            effectiveAppearance.performAsCurrentDrawingAppearance {
                tintView.layer?.backgroundColor = RXGlass.tint.cgColor
            }
        }
    }

    // MARK: - Card container

    /// Native card surface matching `RXCardBackground`: frosted tint over the
    /// window blur when glass is on, or solid `rxSurface` with subtle elevation shadow.
    open class RXCardView: RXFlippedView {
        public var cornerRadius: CGFloat {
            didSet { updateChrome() }
        }

        public var glassy: Bool {
            didSet { updateChrome() }
        }

        public var isSelectedCard: Bool = false {
            didSet { if oldValue != isSelectedCard { updateChrome() } }
        }

        public var isHoveredCard: Bool = false {
            didSet { if oldValue != isHoveredCard { updateChrome() } }
        }

        private var glassObserver: NSObjectProtocol?

        public init(cornerRadius: CGFloat = RX.Radius.card, glassy: Bool = true) {
            self.cornerRadius = cornerRadius
            self.glassy = glassy
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
            glassObserver = NotificationCenter.default.addObserver(
                forName: RXGlass.didChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateChrome() }
            }
            updateChrome()
        }

        @available(*, unavailable)
        public required init?(coder _: NSCoder) { nil }

        deinit {
            if let glassObserver { NotificationCenter.default.removeObserver(glassObserver) }
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateChrome()
        }

        public func updateChrome() {
            guard let layer else { return }
            let useGlass = glassy && RXGlass.isOn
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                if useGlass {
                    if isSelectedCard {
                        layer.backgroundColor = NSColor.rxAccent.withAlphaComponent(isDark ? 0.16 : 0.10).cgColor
                        layer.borderColor = NSColor.rxAccent.withAlphaComponent(0.7).cgColor
                        layer.borderWidth = 1.5
                    } else if isHoveredCard {
                        layer.backgroundColor = NSColor.rxGlassSurface.blended(withFraction: 0.08, of: .labelColor)?.cgColor ?? NSColor.rxGlassSurface.cgColor
                        layer.borderColor = NSColor.rxGlassEdge.cgColor
                        layer.borderWidth = 0.5
                    } else {
                        layer.backgroundColor = NSColor.rxGlassSurface.cgColor
                        layer.borderColor = NSColor.rxGlassEdge.cgColor
                        layer.borderWidth = 0.5
                    }
                    layer.shadowOpacity = 0
                } else {
                    layer.backgroundColor = (isHoveredCard && !isSelectedCard ? NSColor.rxRowHover : NSColor.rxSurface).cgColor
                    layer.borderColor = (isSelectedCard ? NSColor.rxAccent : NSColor.rxHairline).cgColor
                    layer.borderWidth = isSelectedCard ? 1.5 : 0.5
                    layer.shadowColor = NSColor.black.cgColor
                    layer.shadowOpacity = isDark ? 0.2 : 0.05
                    layer.shadowRadius = 8
                    layer.shadowOffset = CGSize(width: 0, height: -3)
                }
            }
        }
    }

    // MARK: - Hairline

    public final class RXHairlineView: NSView {
        public let vertical: Bool
        private var observer: NSObjectProtocol?

        public init(vertical: Bool = false) {
            self.vertical = vertical
            super.init(frame: .zero)
            wantsLayer = true
            translatesAutoresizingMaskIntoConstraints = false
            if vertical {
                widthAnchor.constraint(equalToConstant: 1).isActive = true
            } else {
                heightAnchor.constraint(equalToConstant: 1).isActive = true
            }
            updateColor()
            observer = NotificationCenter.default.addObserver(
                forName: RXGlass.didChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateColor() }
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColor()
        }

        private func updateColor() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = NSColor.rxHairline.cgColor
            }
        }
    }

    // MARK: - Capsule Button

    /// Native AppKit button matching `RXButtonStyle` without SwiftUI hover overhead.
    public final class RXButton: NSControl {
        public enum Kind {
            case bordered
            case primary
            case danger
            case plain
        }

        public enum Size {
            case regular
            case small
        }

        public var kind: Kind {
            didSet { updateAppearance() }
        }

        public var size: Size {
            didSet { updateLayoutMetrics(); updateAppearance() }
        }

        public var titleText: String {
            didSet { label.stringValue = titleText; invalidateIntrinsicContentSize(); needsLayout = true }
        }

        public var systemImage: String? {
            didSet { updateIcon(); invalidateIntrinsicContentSize(); needsLayout = true }
        }

        public var iconOnly: Bool {
            didSet { label.isHidden = iconOnly; invalidateIntrinsicContentSize(); needsLayout = true }
        }

        public var iconPointSize: CGFloat? {
            didSet { updateIcon(); invalidateIntrinsicContentSize(); needsLayout = true }
        }

        public var tracksHover: Bool = true {
            didSet { updateTrackingAreas() }
        }

        public var onAction: (() -> Void)?

        private let iconView = NSImageView()
        private let label = NSTextField.rxLabel("")
        private var isHovered = false
        private var isPressed = false
        private var tracking: NSTrackingArea?

        public var buttonHeight: CGFloat {
            size == .small ? RX.smallControlHeight : RX.controlHeight
        }

        public init(
            title: String = "",
            systemImage: String? = nil,
            kind: Kind = .bordered,
            size: Size = .regular,
            iconOnly: Bool = false,
            tracksHover: Bool = true,
            action: (() -> Void)? = nil
        ) {
            self.titleText = title
            self.systemImage = systemImage
            self.kind = kind
            self.size = size
            self.iconOnly = iconOnly
            self.tracksHover = tracksHover
            self.onAction = action
            super.init(frame: .zero)
            wantsLayer = true
            setAccessibilityRole(.button)
            setAccessibilityLabel(title)
            iconView.imageScaling = .scaleProportionallyDown
            label.stringValue = title
            label.isHidden = iconOnly
            addSubview(iconView)
            addSubview(label)
            updateLayoutMetrics()
            updateIcon()
            updateAppearance()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public var isEnabled: Bool {
            didSet { updateAppearance() }
        }

        override public var intrinsicContentSize: NSSize {
            let h = buttonHeight
            if iconOnly {
                let w = iconPointSize.map { max(h, ceil($0 + 16)) } ?? h
                return NSSize(width: w, height: h)
            }
            let pad: CGFloat = kind == .plain ? 8 : (size == .small ? 10 : 14)
            let labelW = ceil(label.intrinsicContentSize.width) + 4
            let iconW: CGFloat = systemImage != nil ? (size == .small ? 13 : 14) : 0
            let gap: CGFloat = (systemImage != nil && !titleText.isEmpty) ? 6 : 0
            return NSSize(width: ceil(pad * 2 + iconW + gap + labelW), height: h)
        }

        override public func layout() {
            super.layout()
            layer?.cornerRadius = bounds.height / 2
            let h = bounds.height
            if iconOnly {
                let s: CGFloat = iconPointSize.map { ceil($0 + 4) } ?? (size == .small ? 13 : 14)
                iconView.frame = NSRect(x: floor((bounds.width - s) / 2), y: floor((h - s) / 2), width: s, height: s)
                return
            }
            let iconS: CGFloat = systemImage != nil ? (size == .small ? 12 : 13) : 0
            let gap: CGFloat = (systemImage != nil && !titleText.isEmpty) ? 6 : 0
            let labelSize = label.intrinsicContentSize
            let labelW = ceil(labelSize.width) + 4
            let totalW = iconS + gap + labelW
            var x = max(0, (bounds.width - totalW) / 2)
            if systemImage != nil {
                iconView.frame = NSRect(x: x, y: (h - iconS) / 2, width: iconS, height: iconS)
                x += iconS + gap
            } else {
                iconView.frame = .zero
            }
            label.frame = NSRect(x: x, y: (h - labelSize.height) / 2, width: labelW, height: ceil(labelSize.height))
        }

        override public func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking); self.tracking = nil }
            guard tracksHover else { isHovered = false; return }
            let area = NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            tracking = area
        }

        override public func mouseEntered(with _: NSEvent) {
            guard tracksHover, isEnabled else { return }
            isHovered = true
            updateAppearance()
        }

        override public func mouseExited(with _: NSEvent) {
            guard isHovered else { return }
            isHovered = false
            updateAppearance()
        }

        override public func mouseDown(with event: NSEvent) {
            guard isEnabled else { return }
            isPressed = true
            updateAppearance()
            // Track until mouseUp inside bounds.
            var keepGoing = true
            while keepGoing {
                guard let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) else { break }
                let local = convert(next.locationInWindow, from: nil)
                let inside = bounds.contains(local)
                switch next.type {
                case .leftMouseDragged:
                    if isPressed != inside {
                        isPressed = inside
                        updateAppearance()
                    }
                case .leftMouseUp:
                    isPressed = false
                    updateAppearance()
                    if inside {
                        if let onAction {
                            onAction()
                        } else if let action {
                            sendAction(action, to: target)
                        }
                    }
                    keepGoing = false
                default:
                    break
                }
            }
        }

        override public func accessibilityPerformPress() -> Bool {
            guard isEnabled else { return false }
            if let onAction { onAction() } else if let action { sendAction(action, to: target) }
            return true
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateAppearance()
        }

        private func updateLayoutMetrics() {
            let weight: NSFont.Weight = (kind == .primary || kind == .danger) ? .semibold : .medium
            label.font = NSFont.systemFont(ofSize: size == .small ? 12 : 13, weight: weight)
            invalidateIntrinsicContentSize()
        }

        private func updateIcon() {
            guard let systemImage else {
                iconView.image = nil
                iconView.isHidden = true
                return
            }
            iconView.isHidden = false
            let pt: CGFloat = iconPointSize ?? (iconOnly ? 14 : (size == .small ? 12 : 13))
            iconView.image = RXIcon.nsImage(systemImage, pointSize: pt, weight: .regular)
        }

        private func updateAppearance() {
            alphaValue = isEnabled ? 1 : 0.4
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let fg: NSColor
                let bg: NSColor
                switch kind {
                case .bordered:
                    fg = .rxInk
                    let a: CGFloat = isPressed ? 0.16 : (isHovered && isEnabled ? 0.11 : 0.07)
                    bg = NSColor.labelColor.withAlphaComponent(a)
                case .primary:
                    fg = .rxOnAccent
                    bg = NSColor.rxAccentSolid.withAlphaComponent(isPressed ? 0.85 : 1)
                case .danger:
                    fg = .white
                    bg = NSColor.rxDanger.withAlphaComponent(isPressed ? 0.85 : 1)
                case .plain:
                    fg = (isHovered && isEnabled) ? .rxInk : .rxInkSecondary
                    let a: CGFloat = isPressed ? 0.12 : (isHovered && isEnabled ? 0.07 : 0)
                    bg = NSColor.labelColor.withAlphaComponent(a)
                }
                label.textColor = fg
                iconView.contentTintColor = fg
                layer?.backgroundColor = bg.cgColor
                if kind == .primary {
                    layer?.shadowColor = NSColor.rxAccentSolid.cgColor
                    layer?.shadowOpacity = 0.25
                    layer?.shadowRadius = 6
                    layer?.shadowOffset = CGSize(width: 0, height: -2)
                } else {
                    layer?.shadowOpacity = 0
                }
            }
        }
    }

    // MARK: - Toolbar Primary Capsule ("+ New")

    /// The single solid accent capsule in a page toolbar (24pt tall).
    public final class RXToolbarPrimaryButton: NSControl {
        public var onAction: (() -> Void)?
        private let iconView = NSImageView()
        private let label = NSTextField.rxLabel("", font: .systemFont(ofSize: 12.5, weight: .semibold), color: .rxOnAccent)
        private var isPressed = false

        public init(title: String, systemImage: String, tooltip: String? = nil, action: @escaping () -> Void) {
            self.onAction = action
            super.init(frame: .zero)
            wantsLayer = true
            toolTip = tooltip ?? title
            setAccessibilityRole(.button)
            setAccessibilityLabel(tooltip ?? title)

            iconView.image = RXIcon.nsImage(systemImage, pointSize: 11, weight: .bold)
            iconView.contentTintColor = .rxOnAccent
            iconView.imageScaling = .scaleProportionallyDown
            label.stringValue = title
            addSubview(iconView)
            addSubview(label)
            updateAppearance()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public var isEnabled: Bool { didSet { updateAppearance() } }

        // As in RXButton, allow for NSTextField's two-point inset on each side.
        // At the intrinsic width alone, the last stroke of “New” is clipped.
        private var titleWidth: CGFloat {
            ceil(label.intrinsicContentSize.width) + 4
        }

        override public var intrinsicContentSize: NSSize {
            NSSize(width: 9 + 11 + 3 + titleWidth + 9, height: 24)
        }

        override public func layout() {
            super.layout()
            layer?.cornerRadius = bounds.height / 2
            let iconS: CGFloat = 11
            iconView.frame = NSRect(x: 9, y: (bounds.height - iconS) / 2, width: iconS, height: iconS)
            let ls = label.intrinsicContentSize
            label.frame = NSRect(x: 9 + iconS + 3, y: (bounds.height - ls.height) / 2, width: titleWidth, height: ceil(ls.height))
        }

        override public func mouseDown(with _: NSEvent) {
            guard isEnabled else { return }
            isPressed = true
            updateAppearance()
            while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
                let inside = bounds.contains(convert(next.locationInWindow, from: nil))
                if next.type == .leftMouseDragged {
                    if isPressed != inside { isPressed = inside; updateAppearance() }
                } else {
                    isPressed = false
                    updateAppearance()
                    if inside { onAction?() }
                    break
                }
            }
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateAppearance()
        }

        private func updateAppearance() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let alpha: CGFloat = !isEnabled ? 0.4 : (isPressed ? 0.85 : 1)
                layer?.backgroundColor = NSColor.rxAccentSolid.withAlphaComponent(alpha).cgColor
                label.textColor = .rxOnAccent
                iconView.contentTintColor = .rxOnAccent
            }
        }
    }

    // MARK: - Search Field

    /// Native 28pt toolbar/page search field matching `RXSearchField`.
    public final class RXAppKitSearchField: NSView, NSTextFieldDelegate {
        public var onTextChange: ((String) -> Void)?
        public var text: String {
            get { field.stringValue }
            set {
                if field.stringValue != newValue {
                    field.stringValue = newValue
                    clearButton.isHidden = newValue.isEmpty
                }
            }
        }

        public var placeholder: String {
            get { field.placeholderString ?? "" }
            set { field.placeholderString = newValue }
        }

        private let iconView = NSImageView()
        private let field = NSTextField()
        private let clearButton = NSButton()
        private let preferredWidth: CGFloat?

        public init(placeholder: String = "Search", width: CGFloat? = 200, onChange: ((String) -> Void)? = nil) {
            self.preferredWidth = width
            self.onTextChange = onChange
            super.init(frame: NSRect(x: 0, y: 0, width: width ?? 200, height: RX.controlHeight))
            wantsLayer = true
            layer?.cornerRadius = RX.Radius.md
            layer?.cornerCurve = .continuous

            iconView.image = RXIcon.nsImage("magnifyingglass", pointSize: 12, weight: .regular)
            iconView.contentTintColor = .rxInkSecondary
            iconView.imageScaling = .scaleProportionallyDown

            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.font = .rxBody
            field.textColor = .rxInk
            field.placeholderString = placeholder
            field.usesSingleLineMode = true
            field.lineBreakMode = .byTruncatingTail
            field.delegate = self

            clearButton.isBordered = false
            clearButton.bezelStyle = .inline
            clearButton.image = RXIcon.nsImage("xmark.circle.fill", pointSize: 12, weight: .regular)
            clearButton.contentTintColor = .rxInkSecondary
            clearButton.target = self
            clearButton.action = #selector(clearPressed)
            clearButton.isHidden = true
            clearButton.setAccessibilityLabel("Clear search")

            addSubview(iconView)
            addSubview(field)
            addSubview(clearButton)
            updateAppearance()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public var intrinsicContentSize: NSSize {
            NSSize(width: preferredWidth ?? NSView.noIntrinsicMetric, height: RX.controlHeight)
        }

        override public func layout() {
            super.layout()
            let h = bounds.height
            iconView.frame = NSRect(x: 10, y: (h - 13) / 2, width: 13, height: 13)
            let clearW: CGFloat = clearButton.isHidden ? 0 : 18
            clearButton.frame = NSRect(x: bounds.width - 24, y: (h - 16) / 2, width: 16, height: 16)
            let fieldX: CGFloat = 29
            let fieldH: CGFloat = 17
            field.frame = NSRect(x: fieldX, y: (h - fieldH) / 2, width: max(10, bounds.width - fieldX - 10 - clearW), height: fieldH)
        }

        public func focus() {
            window?.makeFirstResponder(field)
        }

        public func controlTextDidChange(_: Notification) {
            clearButton.isHidden = field.stringValue.isEmpty
            needsLayout = true
            onTextChange?(field.stringValue)
        }

        @objc private func clearPressed() {
            field.stringValue = ""
            clearButton.isHidden = true
            needsLayout = true
            onTextChange?("")
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateAppearance()
        }

        private func updateAppearance() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
                iconView.contentTintColor = .rxInkSecondary
                clearButton.contentTintColor = .rxInkSecondary
                field.textColor = .rxInk
            }
        }
    }

    // MARK: - Tab Strip (RXTabs replacement)

    /// Native AppKit tab strip with a CoreAnimation sliding selection pill.
    /// Zero SwiftUI layout passes; stays crisp inside toolbars and pages.
    public final class RXTabStrip<Value: Hashable>: NSView {
        public struct Option {
            public let value: Value
            public let title: String
            public let tooltip: String?

            public init(_ value: Value, _ title: String, tooltip: String? = nil) {
                self.value = value
                self.title = title
                self.tooltip = tooltip
            }
        }

        public var onSelect: ((Value) -> Void)?
        private var options: [Option] = []
        private var buttons: [TabButton] = []
        private var selectedValue: Value?
        private let selectionLayer = CALayer()

        public init(options: [Option] = [], selection: Value? = nil, onSelect: ((Value) -> Void)? = nil) {
            self.onSelect = onSelect
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 8
            layer?.cornerCurve = .continuous

            selectionLayer.cornerRadius = 6
            selectionLayer.cornerCurve = .continuous
            selectionLayer.shadowColor = NSColor.black.cgColor
            selectionLayer.shadowOpacity = 0.1
            selectionLayer.shadowRadius = 1
            selectionLayer.shadowOffset = CGSize(width: 0, height: -0.5)
            layer?.addSublayer(selectionLayer)

            setOptions(options, selection: selection, animated: false)
            updateColors()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        public func setOptions(_ newOptions: [Option], selection: Value?, animated: Bool = false) {
            options = newOptions
            selectedValue = selection
            buttons.forEach { $0.removeFromSuperview() }
            buttons = newOptions.enumerated().map { index, option in
                let btn = TabButton(title: option.title, tooltip: option.tooltip)
                btn.isSelectedTab = (option.value == selection)
                btn.onClick = { [weak self] in
                    guard let self, self.options.indices.contains(index) else { return }
                    let val = self.options[index].value
                    if self.selectedValue != val {
                        self.setSelection(val, animated: true)
                        self.onSelect?(val)
                    }
                }
                addSubview(btn)
                return btn
            }
            invalidateIntrinsicContentSize()
            needsLayout = true
            if bounds.height > 4 {
                layoutSubtreeIfNeeded()
                positionSelection(animated: animated)
            }
        }

        public func setSelection(_ value: Value?, animated: Bool = true) {
            selectedValue = value
            for (i, btn) in buttons.enumerated() where options.indices.contains(i) {
                btn.isSelectedTab = (options[i].value == value)
            }
            positionSelection(animated: animated)
        }

        override public var intrinsicContentSize: NSSize {
            let totalW = buttons.reduce(CGFloat(0)) { $0 + $1.intrinsicContentSize.width }
            return NSSize(width: totalW + 4, height: 28)
        }

        override public func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            needsLayout = true
        }

        override public func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            needsLayout = true
        }

        override public func layout() {
            super.layout()
            guard bounds.height > 4 else { return }
            var x: CGFloat = 2
            for btn in buttons {
                let w = btn.intrinsicContentSize.width
                btn.frame = NSRect(x: x, y: 2, width: w, height: bounds.height - 4)
                btn.needsLayout = true
                x += w
            }
            positionSelection(animated: false)
        }

        private func positionSelection(animated: Bool) {
            guard let idx = options.firstIndex(where: { $0.value == selectedValue }),
                  buttons.indices.contains(idx)
            else {
                selectionLayer.isHidden = true
                return
            }
            selectionLayer.isHidden = false
            let targetFrame = buttons[idx].frame
            CATransaction.begin()
            if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                CATransaction.setAnimationDuration(0.22)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1))
            } else {
                CATransaction.setDisableActions(true)
            }
            selectionLayer.frame = targetFrame
            CATransaction.commit()
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = NSColor.rxTabTrack.cgColor
                selectionLayer.backgroundColor = NSColor.rxTabSelected.cgColor
            }
        }

        private final class TabButton: NSControl {
            var onClick: (() -> Void)?
            var isSelectedTab: Bool = false {
                didSet { updateStyle() }
            }

            private let label = NSTextField.rxLabel("")
            private var hovered = false
            private var area: NSTrackingArea?

            init(title: String, tooltip: String?) {
                super.init(frame: .zero)
                wantsLayer = true
                layer?.cornerRadius = 6
                layer?.cornerCurve = .continuous
                label.stringValue = title
                toolTip = tooltip
                setAccessibilityRole(.radioButton)
                setAccessibilityLabel(title)
                addSubview(label)
                updateStyle()
            }

            @available(*, unavailable)
            required init?(coder _: NSCoder) { nil }

            override var intrinsicContentSize: NSSize {
                let measured = (label.stringValue as NSString).size(withAttributes: [
                    .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
                ])
                let w = max(52, ceil(measured.width) + 26)
                return NSSize(width: w, height: 24)
            }

            override func layout() {
                super.layout()
                label.alignment = .center
                let lh = ceil(label.intrinsicContentSize.height)
                label.frame = NSRect(
                    x: 4,
                    y: floor((bounds.height - lh) / 2),
                    width: max(0, bounds.width - 8),
                    height: lh
                )
            }

            override func updateTrackingAreas() {
                super.updateTrackingAreas()
                if let area { removeTrackingArea(area) }
                let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
                addTrackingArea(next)
                area = next
            }

            override func mouseEntered(with _: NSEvent) { hovered = true; updateStyle() }
            override func mouseExited(with _: NSEvent) { hovered = false; updateStyle() }
            override func mouseDown(with _: NSEvent) { onClick?() }

            override func viewDidChangeEffectiveAppearance() {
                super.viewDidChangeEffectiveAppearance()
                updateStyle()
            }

            private func updateStyle() {
                label.font = NSFont.systemFont(ofSize: 12.5, weight: isSelectedTab ? .medium : .regular)
                effectiveAppearance.performAsCurrentDrawingAppearance {
                    label.textColor = isSelectedTab ? .rxInk : .rxInkSecondary
                    layer?.backgroundColor = (hovered && !isSelectedTab)
                        ? NSColor.labelColor.withAlphaComponent(0.05).cgColor
                        : NSColor.clear.cgColor
                }
            }
        }
    }

    // MARK: - Tag, StatusDot, SymbolTile, RedactableLabel

    public final class RXTagView: NSView {
        public enum Style { case neutral, accent, warning }

        private let iconView = NSImageView()
        private let label = NSTextField.rxLabel("", font: .rxCaption, color: .rxInkSecondary)
        private var style: Style
        private var hasIcon: Bool

        public init(_ text: String, systemImage: String? = nil, style: Style = .neutral) {
            self.style = style
            self.hasIcon = systemImage != nil
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = RX.Radius.sm
            layer?.cornerCurve = .continuous

            if let systemImage {
                iconView.image = RXIcon.nsImage(systemImage, pointSize: 10, weight: .semibold)
                iconView.imageScaling = .scaleProportionallyDown
                addSubview(iconView)
            }
            label.stringValue = text
            addSubview(label)
            updateColors()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        public func configure(_ text: String, systemImage: String? = nil, style: Style = .neutral) {
            self.style = style
            label.stringValue = text
            if let systemImage {
                iconView.image = RXIcon.nsImage(systemImage, pointSize: 10, weight: .semibold)
                if iconView.superview == nil { addSubview(iconView) }
                iconView.isHidden = false
                hasIcon = true
            } else {
                iconView.isHidden = true
                hasIcon = false
            }
            updateColors()
            invalidateIntrinsicContentSize()
            needsLayout = true
        }

        override public var intrinsicContentSize: NSSize {
            let iconW: CGFloat = hasIcon ? 14 : 0
            return NSSize(width: ceil(14 + iconW + label.intrinsicContentSize.width) + 4, height: 20)
        }

        override public func layout() {
            super.layout()
            var x: CGFloat = 7
            if hasIcon {
                iconView.frame = NSRect(x: x, y: (bounds.height - 10) / 2, width: 10, height: 10)
                x += 14
            }
            let ls = label.intrinsicContentSize
            label.frame = NSRect(x: x, y: (bounds.height - ls.height) / 2, width: ceil(ls.width) + 4, height: ceil(ls.height))
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let fg: NSColor
                switch style {
                case .neutral: fg = .rxInkSecondary
                case .accent: fg = .rxAccent
                case .warning: fg = .rxWarning
                }
                label.textColor = fg
                iconView.contentTintColor = fg
                layer?.backgroundColor = (style == .accent ? NSColor.rxAccentFill : NSColor.rxSurfaceSunken).cgColor
            }
        }
    }

    public final class RXStatusDotView: NSView {
        public enum Size { case small, regular, large }

        public var status: RXStatus { didSet { needsDisplay = true } }
        public var dotSize: Size { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }

        public init(_ status: RXStatus = .off, size: Size = .regular) {
            self.status = status
            self.dotSize = size
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        private var diameter: CGFloat {
            switch dotSize {
            case .small: return 6
            case .regular: return 8
            case .large: return 14
            }
        }

        override public var intrinsicContentSize: NSSize {
            let d = dotSize == .large ? diameter + 12 : diameter
            return NSSize(width: d, height: d)
        }

        override public func draw(_: NSRect) {
            let d = diameter
            if dotSize == .large, status == .success {
                let haloD = d + 12
                NSColor.rxSuccessHalo.setFill()
                NSBezierPath(ovalIn: NSRect(x: (bounds.width - haloD) / 2, y: (bounds.height - haloD) / 2, width: haloD, height: haloD)).fill()
            }
            status.nsColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)).fill()
        }
    }

    public final class RXSymbolTileView: NSView {
        private let iconView = NSImageView()
        private let tileSize: CGFloat
        private var tinted: Bool

        public init(systemImage: String, size: CGFloat = 28, tinted: Bool = true) {
            self.tileSize = size
            self.tinted = tinted
            super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
            wantsLayer = true
            layer?.cornerRadius = size >= 28 ? RX.Radius.lg : 6
            layer?.cornerCurve = .continuous
            iconView.imageScaling = .scaleProportionallyDown
            addSubview(iconView)
            configure(systemImage: systemImage, tinted: tinted)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        public func configure(systemImage: String, tinted: Bool = true) {
            self.tinted = tinted
            iconView.image = RXIcon.nsImage(systemImage, pointSize: tileSize * 0.5, weight: .regular)
            updateColors()
        }

        override public var intrinsicContentSize: NSSize { NSSize(width: tileSize, height: tileSize) }

        override public func layout() {
            super.layout()
            let s = tileSize * 0.58
            iconView.frame = NSRect(x: (bounds.width - s) / 2, y: (bounds.height - s) / 2, width: s, height: s)
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = (tinted ? NSColor.rxAccentFill : NSColor.rxSurfaceSunken).cgColor
                iconView.contentTintColor = tinted ? .rxAccent : .rxInkSecondary
            }
        }
    }

    /// Text label that turns into a subtle redacted bar when screen-sharing redaction is active.
    public final class RXRedactableLabel: NSView {
        public let label: NSTextField
        private let bar = NSView()

        public var isRedacted: Bool = false {
            didSet {
                if oldValue != isRedacted { updateState() }
            }
        }

        public var stringValue: String {
            get { label.stringValue }
            set {
                if label.stringValue != newValue {
                    label.stringValue = newValue
                    invalidateIntrinsicContentSize()
                    needsLayout = true
                }
            }
        }

        public init(_ text: String = "", font: NSFont = .rxBody, color: NSColor = .rxInk, lineBreak: NSLineBreakMode = .byTruncatingMiddle) {
            label = NSTextField.rxLabel(text, font: font, color: color)
            label.lineBreakMode = lineBreak
            super.init(frame: .zero)
            bar.wantsLayer = true
            bar.layer?.cornerRadius = 3
            bar.layer?.cornerCurve = .continuous
            bar.layer?.borderWidth = 1
            bar.isHidden = true
            addSubview(label)
            addSubview(bar)
            updateColors()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public var intrinsicContentSize: NSSize {
            let s = label.intrinsicContentSize
            return NSSize(width: ceil(s.width) + 6, height: ceil(s.height))
        }

        override public func layout() {
            super.layout()
            label.frame = bounds
            let barW = min(bounds.width, max(28, label.intrinsicContentSize.width))
            bar.frame = NSRect(x: 0, y: (bounds.height - 10) / 2, width: barW, height: 10)
        }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        private func updateState() {
            label.isHidden = isRedacted
            bar.isHidden = !isRedacted
            needsLayout = true
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                bar.layer?.backgroundColor = NSColor.rxSurfaceSunken.cgColor
                bar.layer?.borderColor = NSColor.rxHairline.cgColor
            }
        }
    }

    // MARK: - Empty State & Progress HUD

    public final class RXEmptyStateView: RXFlippedView {
        private let stack = NSStackView()
        private let iconView = NSImageView()
        private let titleLabel = NSTextField.rxLabel("", font: .systemFont(ofSize: 15, weight: .semibold), color: .rxInk, wraps: true, alignment: .center)
        private let messageLabel = NSTextField.rxLabel("", font: .rxBody, color: .rxInkSecondary, wraps: true, alignment: .center)
        private let actionsStack = NSStackView()

        public init(
            icon: String,
            title: String,
            message: String,
            primaryTitle: String? = nil,
            primaryAction: (() -> Void)? = nil,
            secondaryTitle: String? = nil,
            secondaryAction: (() -> Void)? = nil
        ) {
            super.init(frame: .zero)
            iconView.image = RXIcon.nsImage(icon, pointSize: 32, weight: .light)
            iconView.contentTintColor = .rxInkTertiary

            titleLabel.stringValue = title
            messageLabel.stringValue = message

            stack.orientation = .vertical
            stack.alignment = .centerX
            stack.spacing = RX.Space.s2
            stack.translatesAutoresizingMaskIntoConstraints = false
            stack.addArrangedSubview(iconView)
            stack.addArrangedSubview(titleLabel)
            stack.addArrangedSubview(messageLabel)

            actionsStack.orientation = .horizontal
            actionsStack.spacing = RX.Space.s2
            if let secondaryTitle, let secondaryAction {
                actionsStack.addArrangedSubview(RXButton(title: secondaryTitle, kind: .bordered, action: secondaryAction))
            }
            if let primaryTitle, let primaryAction {
                actionsStack.addArrangedSubview(RXButton(title: primaryTitle, kind: .primary, action: primaryAction))
            }
            if !actionsStack.arrangedSubviews.isEmpty {
                stack.addArrangedSubview(actionsStack)
                stack.setCustomSpacing(RX.Space.s4, after: messageLabel)
            }

            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
                stack.widthAnchor.constraint(lessThanOrEqualToConstant: 360),
                stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }
    }

    public final class RXProgressHUDView: NSView {
        private let card = RXCardView(cornerRadius: RX.Radius.card, glassy: false)
        private let spinner = NSProgressIndicator()

        override public init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            spinner.style = .spinning
            spinner.controlSize = .regular
            spinner.startAnimation(nil)
            spinner.translatesAutoresizingMaskIntoConstraints = false

            card.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(spinner)
            addSubview(card)
            NSLayoutConstraint.activate([
                card.centerXAnchor.constraint(equalTo: centerXAnchor),
                card.centerYAnchor.constraint(equalTo: centerYAnchor),
                card.widthAnchor.constraint(equalToConstant: 64),
                card.heightAnchor.constraint(equalToConstant: 64),
                spinner.centerXAnchor.constraint(equalTo: card.centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            ])
            updateColors()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColors()
        }

        private func updateColors() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.backgroundColor = NSColor.rxScrim.cgColor
            }
        }
    }

    /// Rounded, translucent accent selection highlight that keeps row text/icons
    /// crisp and high-contrast in both Light and Dark mode (never solid dark accent
    /// behind dark label text).
    public final class RXTableRowView: NSTableRowView {
        private let insetX: CGFloat
        private let insetY: CGFloat
        private let cornerRadius: CGFloat

        public init(insetX: CGFloat = 4, insetY: CGFloat = 1, cornerRadius: CGFloat = RX.Radius.md) {
            self.insetX = insetX
            self.insetY = insetY
            self.cornerRadius = cornerRadius
            super.init(frame: .zero)
            selectionHighlightStyle = .regular
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        override public var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }

        override public func drawSelection(in _: NSRect) {
            guard selectionHighlightStyle != .none else { return }
            let rect = bounds.insetBy(dx: insetX, dy: insetY)
            guard rect.width > 0, rect.height > 0 else { return }
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let alpha: CGFloat = isEmphasized ? (isDark ? 0.24 : 0.14) : (isDark ? 0.14 : 0.08)
            NSColor.rxAccent.withAlphaComponent(alpha).setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
    }

    /// Synchronous single-pass responsive grid flow layout for `NSCollectionView`.
    /// Computes `itemSize` directly inside `prepare()` during bounds changes so
    /// sidebar slides and window resizes never suffer 1-frame-lagged `viewDidLayout`
    /// invalidation jitter.
    /// `NSScrollView` that gently fades scrolled content along its top edge so
    /// scrolling cards never end in a harsh razor line under the toolbar.
    /// When unscrolled (`origin.y <= 0.5`), no layer mask is installed.
    public final class RXTopFadeScrollView: NSScrollView {
        public var topFadeHeight: CGFloat = 10 {
            didSet { updateFadeMask() }
        }

        private let fadeMaskLayer = CAGradientLayer()
        private var boundsObserver: NSObjectProtocol?

        override public init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            fadeMaskLayer.colors = [
                NSColor.clear.cgColor,
                NSColor.black.cgColor,
                NSColor.black.cgColor,
            ]
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        deinit {
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        }

        override public var contentView: NSClipView {
            didSet { attachBoundsObserver() }
        }

        override public func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attachBoundsObserver()
            updateFadeMask()
        }

        override public func layout() {
            super.layout()
            updateFadeMask()
        }

        private func attachBoundsObserver() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
                self.boundsObserver = nil
            }
            contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateFadeMask() }
            }
        }

        private func updateFadeMask() {
            guard let layer else { return }
            let h = bounds.height
            let scrolled = contentView.bounds.origin.y > 0.5
            guard scrolled, h > topFadeHeight, topFadeHeight > 0 else {
                if layer.mask != nil { layer.mask = nil }
                return
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fadeMaskLayer.frame = bounds
            let flipped = layer.isGeometryFlipped
            fadeMaskLayer.startPoint = flipped ? CGPoint(x: 0.5, y: 0) : CGPoint(x: 0.5, y: 1)
            fadeMaskLayer.endPoint = flipped ? CGPoint(x: 0.5, y: 1) : CGPoint(x: 0.5, y: 0)
            let stop = min(0.5, topFadeHeight / h) as NSNumber
            fadeMaskLayer.locations = [0, stop, 1]
            if layer.mask !== fadeMaskLayer {
                layer.mask = fadeMaskLayer
            }
            CATransaction.commit()
        }
    }

    /// Deterministic responsive grid layout for `NSCollectionView` that divides
    /// the visible clip view width evenly across as many columns of at least
    /// `minItemWidth` as fit, keeping exact `minimumInteritemSpacing` gaps on
    /// every window resize without `NSCollectionViewFlowLayout`'s stale-width
    /// justification glitches.
    public final class RXResponsiveGridFlowLayout: NSCollectionViewLayout {
        public let minItemWidth: CGFloat
        public let itemHeight: CGFloat
        public var minimumInteritemSpacing: CGFloat = 12
        public var minimumLineSpacing: CGFloat = 12
        public var sectionInset: NSEdgeInsets = .init()

        private var cachedAttributes: [NSCollectionViewLayoutAttributes] = []
        private var cachedContentSize: NSSize = .zero
        private var cachedWidth: CGFloat = 0
        private var cachedColumns: Int = 1
        private weak var observedClipView: NSClipView?
        private var clipObserver: NSObjectProtocol?

        public init(minItemWidth: CGFloat, itemHeight: CGFloat) {
            self.minItemWidth = minItemWidth
            self.itemHeight = itemHeight
            super.init()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { nil }

        deinit {
            if let clipObserver { NotificationCenter.default.removeObserver(clipObserver) }
        }

        private var effectiveWidth: CGFloat {
            guard let cv = collectionView else { return 0 }
            if let clip = cv.enclosingScrollView?.contentView, clip.bounds.width > 1 {
                return clip.bounds.width
            }
            return cv.bounds.width
        }

        private func attachClipObserverIfNeeded() {
            guard let clip = collectionView?.enclosingScrollView?.contentView else { return }
            guard observedClipView !== clip else { return }
            if let clipObserver {
                NotificationCenter.default.removeObserver(clipObserver)
                self.clipObserver = nil
            }
            observedClipView = clip
            clip.postsFrameChangedNotifications = true
            clipObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: clip,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let nextWidth = self.effectiveWidth
                    if abs(nextWidth - self.cachedWidth) > 0.5 {
                        self.invalidateLayout()
                    }
                }
            }
        }

        override public func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
            let targetWidth = effectiveWidth > 1 ? effectiveWidth : newBounds.width
            return abs(targetWidth - cachedWidth) > 0.5
        }

        override public func prepare() {
            super.prepare()
            attachClipObserverIfNeeded()
            guard let cv = collectionView else {
                cachedAttributes = []
                cachedContentSize = .zero
                return
            }

            let width = effectiveWidth
            cachedWidth = width
            let itemCount = cv.numberOfSections > 0 ? cv.numberOfItems(inSection: 0) : 0
            guard width > 1, itemCount > 0 else {
                cachedAttributes = []
                cachedContentSize = NSSize(width: max(0, width), height: sectionInset.top + sectionInset.bottom)
                return
            }

            let available = max(minItemWidth, width - sectionInset.left - sectionInset.right)
            let hSpacing = minimumInteritemSpacing
            let vSpacing = minimumLineSpacing
            let cols = max(1, Int(((available + hSpacing) / (minItemWidth + hSpacing)).rounded(.down)))
            cachedColumns = cols

            let exactCardWidth = (available - CGFloat(cols - 1) * hSpacing) / CGFloat(cols)
            var attrs: [NSCollectionViewLayoutAttributes] = []
            attrs.reserveCapacity(itemCount)

            for index in 0 ..< itemCount {
                let col = index % cols
                let row = index / cols
                let rawX = sectionInset.left + CGFloat(col) * (exactCardWidth + hSpacing)
                let x = rawX.rounded()
                let rightEdge = col == cols - 1
                    ? (width - sectionInset.right).rounded()
                    : (rawX + exactCardWidth).rounded()
                let y = sectionInset.top + CGFloat(row) * (itemHeight + vSpacing)
                let attr = NSCollectionViewLayoutAttributes(forItemWith: IndexPath(item: index, section: 0))
                attr.frame = NSRect(x: x, y: y, width: max(1, rightEdge - x), height: itemHeight)
                attrs.append(attr)
            }

            cachedAttributes = attrs
            let rows = (itemCount + cols - 1) / cols
            let contentHeight = sectionInset.top
                + CGFloat(rows) * itemHeight
                + CGFloat(max(0, rows - 1)) * vSpacing
                + sectionInset.bottom
            cachedContentSize = NSSize(width: width, height: contentHeight)
        }

        override public var collectionViewContentSize: NSSize {
            cachedContentSize
        }

        override public func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
            guard indexPath.section == 0, indexPath.item >= 0, indexPath.item < cachedAttributes.count else {
                return nil
            }
            return cachedAttributes[indexPath.item]
        }

        override public func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
            guard !cachedAttributes.isEmpty, cachedColumns > 0 else { return [] }
            let rowStride = itemHeight + minimumLineSpacing
            let firstRow = max(0, Int(floor((rect.minY - sectionInset.top) / rowStride)))
            let lastRow = max(firstRow, Int(ceil((rect.maxY - sectionInset.top) / rowStride)))
            let start = min(cachedAttributes.count, firstRow * cachedColumns)
            let end = min(cachedAttributes.count, (lastRow + 1) * cachedColumns)
            guard start < end else { return [] }
            return Array(cachedAttributes[start ..< end])
        }
    }
#endif
