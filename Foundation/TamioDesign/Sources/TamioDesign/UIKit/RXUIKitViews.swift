//
//  RXUIKitViews.swift
//  TamioDesign
//
//  Core UIKit primitives (cards, hairlines, tags, status dots, empty states,
//  progress HUD, redactable labels) for iOS and iPadOS.
//

#if canImport(UIKit) && !os(macOS)
    import UIKit

    public class RXUICardView: UIView {
        public var cornerRadius: CGFloat {
            didSet { layer.cornerRadius = cornerRadius }
        }

        public var isSelectedCard: Bool = false {
            didSet { if oldValue != isSelectedCard { updateChrome() } }
        }

        public init(cornerRadius: CGFloat = RX.Radius.card) {
            self.cornerRadius = cornerRadius
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            layer.cornerRadius = cornerRadius
            layer.cornerCurve = .continuous
            layer.borderWidth = 0.5
            updateChrome()
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.updateChrome()
            }
        }

        @available(*, unavailable)
        public required init?(coder _: NSCoder) { fatalError() }

        public func updateChrome() {
            if isSelectedCard {
                let isDark = traitCollection.userInterfaceStyle == .dark
                backgroundColor = UIColor.rxAccent.withAlphaComponent(isDark ? 0.16 : 0.08)
                layer.borderColor = UIColor.rxAccent.withAlphaComponent(0.7).cgColor
                layer.borderWidth = 1.5
            } else {
                backgroundColor = .rxSurface
                layer.borderColor = UIColor.rxHairline.cgColor
                layer.borderWidth = 0.5
            }
        }
    }

    public final class RXUIHairlineView: UIView {
        public init(vertical: Bool = false) {
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            backgroundColor = .rxHairline
            let thickness = 1.0 / max(1.0, UIScreen.main.scale)
            if vertical {
                widthAnchor.constraint(equalToConstant: thickness).isActive = true
            } else {
                heightAnchor.constraint(equalToConstant: thickness).isActive = true
            }
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }
    }

    public final class RXUIStatusDotView: UIView {
        public var dotColor: UIColor = .rxInkTertiary {
            didSet { backgroundColor = dotColor }
        }

        public init(size: CGFloat = 8, color: UIColor = .rxInkTertiary) {
            dotColor = color
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            backgroundColor = color
            layer.cornerRadius = size / 2
            NSLayoutConstraint.activate([
                widthAnchor.constraint(equalToConstant: size),
                heightAnchor.constraint(equalToConstant: size),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }
    }

    public final class RXUITagView: UIView {
        private let label = UILabel.rxLabel("", font: .rxCaption, color: .rxInkSecondary)

        public var text: String {
            get { label.text ?? "" }
            set { label.text = newValue }
        }

        public var tint: UIColor = .rxInkSecondary {
            didSet {
                label.textColor = tint
                backgroundColor = tint.withAlphaComponent(0.12)
            }
        }

        public init(_ text: String = "", tint: UIColor = .rxInkSecondary) {
            self.tint = tint
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false
            layer.cornerRadius = 6
            layer.cornerCurve = .continuous
            backgroundColor = tint.withAlphaComponent(0.12)
            label.text = text
            label.textColor = tint
            addSubview(label)
            label.rxPinEdges(to: self, insets: UIEdgeInsets(top: 2, left: 7, bottom: 2, right: 7))
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }
    }

    public final class RXUIRedactableLabel: UILabel {
        public var rawText: String = "" {
            didSet { refresh() }
        }

        public var isRedacted: Bool = false {
            didSet { refresh() }
        }

        public init(font: UIFont = .rxBody, color: UIColor = .rxInk, lines: Int = 1) {
            super.init(frame: .zero)
            self.font = font
            textColor = color
            numberOfLines = lines
            translatesAutoresizingMaskIntoConstraints = false
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }

        private func refresh() {
            text = isRedacted ? String(repeating: "•", count: max(4, min(rawText.count, 10))) : rawText
        }
    }

    public final class RXUIEmptyStateView: UIView {
        public init(
            icon: String,
            title: String,
            message: String,
            primaryTitle: String? = nil,
            primaryAction: (() -> Void)? = nil
        ) {
            super.init(frame: .zero)
            autoresizingMask = [.flexibleWidth, .flexibleHeight]

            let imageView = UIImageView(image: UIImage(systemName: icon))
            imageView.tintColor = .rxInkTertiary
            imageView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 34, weight: .light)
            imageView.contentMode = .scaleAspectFit
            imageView.translatesAutoresizingMaskIntoConstraints = false

            let titleLabel = UILabel.rxLabel(title, font: .rxSectionTitle, color: .rxInk, lines: 0, alignment: .center)
            let msgLabel = UILabel.rxLabel(message, font: .rxHelp, color: .rxInkSecondary, lines: 0, alignment: .center)

            var views: [UIView] = [imageView, titleLabel]
            if !message.isEmpty { views.append(msgLabel) }

            if let primaryTitle, let primaryAction {
                var cfg = UIButton.Configuration.filled()
                cfg.title = primaryTitle
                cfg.baseBackgroundColor = .rxAccentSolid
                cfg.baseForegroundColor = .rxOnAccent
                cfg.cornerStyle = .capsule
                cfg.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 20, bottom: 10, trailing: 20)
                let btn = UIButton(configuration: cfg, primaryAction: UIAction { _ in primaryAction() })
                btn.translatesAutoresizingMaskIntoConstraints = false
                views.append(btn)
            }

            let stack = UIStackView(arrangedSubviews: views)
            stack.axis = .vertical
            stack.alignment = .center
            stack.spacing = RX.Space.s3
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: safeAreaLayoutGuide.centerYAnchor),
                stack.leadingAnchor.constraint(greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: RX.Space.s6),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -RX.Space.s6),
                stack.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }
    }

    public final class RXUIProgressHUDView: UIView {
        override public init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .rxScrim
            let card = RXUICardView(cornerRadius: RX.Radius.card)
            let spinner = UIActivityIndicatorView(style: .large)
            spinner.color = .rxInk
            spinner.startAnimating()
            spinner.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(spinner)
            addSubview(card)
            NSLayoutConstraint.activate([
                card.centerXAnchor.constraint(equalTo: centerXAnchor),
                card.centerYAnchor.constraint(equalTo: centerYAnchor),
                card.widthAnchor.constraint(equalToConstant: 76),
                card.heightAnchor.constraint(equalToConstant: 76),
                spinner.centerXAnchor.constraint(equalTo: card.centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError() }
    }
#endif
