//
//  RXAppKitTokens.swift
//  TamioDesign
//
//  Native AppKit color, font, icon and layout helpers mirroring the Tamio
//  design tokens so macOS views run directly on AppKit with zero SwiftUI bridge.
//

#if os(macOS)
    import AppKit

    public extension RXGlass {
        /// Posted whenever the frosted glass preference changes so native
        /// AppKit backdrops and cards update immediately.
        static let didChangeNotification = Notification.Name("sb.moe.tamio.glass.didChange")

        @MainActor static func setEnabled(_ enabled: Bool) {
            UserDefaults.standard.set(enabled, forKey: key)
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    // MARK: - Dynamic NSColor tokens

    private extension NSColor {
        static func rxDynamic(light: UInt32, dark: UInt32) -> NSColor {
            NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                return NSColor(rxRGBA: isDark ? dark : light)
            }
        }

        static func rxDynamic(light: UInt32, dark: UInt32, glassLight: UInt32, glassDark: UInt32) -> NSColor {
            NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let glass = RXGlass.isOn
                return NSColor(rxRGBA: isDark ? (glass ? glassDark : dark) : (glass ? glassLight : light))
            }
        }
    }

    public extension NSColor {
        static let rxWindow = NSColor.rxDynamic(light: 0xEEF0_F5FF, dark: 0x1B1C_1FFF)
        static let rxSidebarSelected = NSColor.rxDynamic(light: 0xE1E3_EAFF, dark: 0x3436_3BFF)
        static let rxSurface = NSColor.rxDynamic(light: 0xFFFF_FFFF, dark: 0x2627_2BFF)
        static let rxSurfaceSunken = NSColor.rxDynamic(light: 0xF1F2_F5FF, dark: 0x1F20_23FF)
        static let rxPill = NSColor.rxDynamic(light: 0xE3E5_EBFF, dark: 0x2F31_35FF)
        static let rxHairline = NSColor.rxDynamic(light: 0xE3E5_EAFF, dark: 0x3A3B_40FF, glassLight: 0x0000_0014, glassDark: 0xFFFF_FF1A)
        static let rxControlBorder = NSColor.rxDynamic(light: 0x8A8D_96FF, dark: 0x7678_7FFF)
        static let rxInk = NSColor.rxDynamic(light: 0x1D1D_1FFF, dark: 0xF5F5_F7FF)
        static let rxInkSecondary = NSColor.rxDynamic(light: 0x5F61_68FF, dark: 0xA1A3_AAFF, glassLight: 0x4447_4EFF, glassDark: 0xC6C8_CEFF)
        static let rxInkTertiary = NSColor.rxDynamic(light: 0x7073_80FF, dark: 0x8A8D_96FF, glassLight: 0x585B_64FF, glassDark: 0xA9AC_B3FF)
        static let rxAccent = NSColor.rxDynamic(light: 0x4B49_C8FF, dark: 0x8583_FFFF)
        static let rxOnAccent = NSColor.rxDynamic(light: 0xFFFF_FFFF, dark: 0xFFFF_FFFF)
        static let rxAccentSolid = NSColor.rxDynamic(light: 0x4B49_C8FF, dark: 0x5E5C_E6FF)
        static let rxSeries2 = NSColor.rxDynamic(light: 0x3B94_D6FF, dark: 0x6CBC_F2FF)
        static let rxSeries2Fill = NSColor.rxDynamic(light: 0x3B94_D633, dark: 0x6CBC_F229)
        static let rxAccentFill = NSColor.rxDynamic(light: 0x4B49_C826, dark: 0x8583_FF2E)
        static let rxSegmentSelected = NSColor.rxDynamic(light: 0x6E70_79FF, dark: 0x5F61_69FF)
        static let rxOnSegment = NSColor.rxDynamic(light: 0xFFFF_FFFF, dark: 0xFFFF_FFFF)
        static let rxSuccess = NSColor.rxDynamic(light: 0x24A1_48FF, dark: 0x34D1_58FF)
        static let rxSuccessHalo = NSColor.rxDynamic(light: 0x24A1_4826, dark: 0x34D1_5833)
        static let rxWarning = NSColor.rxDynamic(light: 0xA864_00FF, dark: 0xFFB3_40FF)
        static let rxDanger = NSColor.rxDynamic(light: 0xD930_25FF, dark: 0xFF69_61FF)
        static let rxRowSelected = NSColor.rxDynamic(light: 0xE4E4_F7FF, dark: 0x3434_5AFF)
        static let rxRowHover = NSColor.rxDynamic(light: 0xF4F5_F8FF, dark: 0x2C2D_32FF)
        static let rxScrim = NSColor.rxDynamic(light: 0x1416_1E66, dark: 0x0000_008C)
        static let rxTerminalBackground = NSColor.rxDynamic(light: 0x1617_1AFF, dark: 0x1213_16FF)
        static let rxTerminalForeground = NSColor.rxDynamic(light: 0xE6E7_EAFF, dark: 0xE6E7_EAFF)
        static let rxTerminalMuted = NSColor.rxDynamic(light: 0x8B8E_96FF, dark: 0x8B8E_96FF)
        static let rxTerminalGreen = NSColor.rxDynamic(light: 0x5FD3_83FF, dark: 0x5FD3_83FF)
        static let rxTerminalBlue = NSColor.rxDynamic(light: 0x7CB7_FFFF, dark: 0x7CB7_FFFF)
        static let rxTerminalYellow = NSColor.rxDynamic(light: 0xE8C2_6AFF, dark: 0xE8C2_6AFF)
        static let rxTerminalRed = NSColor.rxDynamic(light: 0xFF7B_72FF, dark: 0xFF7B_72FF)
        static let rxTerminalCursor = NSColor.rxDynamic(light: 0xA9A7_FFFF, dark: 0xA9A7_FFFF)

        static let rxGlassSurface = NSColor.rxDynamic(light: 0xFFFF_FF8C, dark: 0xFFFF_FF12)
        static let rxGlassEdge = NSColor.rxDynamic(light: 0xFFFF_FFCC, dark: 0xFFFF_FF1C)
        static let rxTabTrack = NSColor.rxDynamic(light: 0x0000_000F, dark: 0xFFFF_FF12)
        static let rxTabSelected = NSColor.rxDynamic(light: 0xFFFF_FFFF, dark: 0xFFFF_FF2E)
    }

    public extension RXStatus {
        var nsColor: NSColor {
            switch self {
            case .success: return .rxSuccess
            case .running: return .rxAccent
            case .warning: return .rxWarning
            case .danger: return .rxDanger
            case .off: return .rxInkTertiary
            }
        }
    }

    public func rxUsageNSColor(_ percent: Double, base: NSColor = .rxAccent) -> NSColor {
        if percent >= 90 { return .rxDanger }
        if percent >= 75 { return .rxWarning }
        return base
    }

    // MARK: - NSFont tokens

    public extension NSFont {
        static let rxPageTitle = NSFont.systemFont(ofSize: 26, weight: .bold)
        static let rxMetricXL = NSFont.monospacedDigitSystemFont(ofSize: 32, weight: .semibold)
        static let rxMetricMD = NSFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        static let rxSheetTitle = NSFont.systemFont(ofSize: 18, weight: .bold)
        static let rxSectionTitle = NSFont.systemFont(ofSize: 13, weight: .semibold)
        static let rxBody = NSFont.systemFont(ofSize: 13, weight: .regular)
        static let rxBodyStrong = NSFont.systemFont(ofSize: 13, weight: .semibold)
        static let rxCaption = NSFont.systemFont(ofSize: 11, weight: .medium)
        static let rxSectionLabel = NSFont.systemFont(ofSize: 11, weight: .medium)
        static let rxHelp = NSFont.systemFont(ofSize: 11, weight: .regular)
        static let rxUnit = NSFont.systemFont(ofSize: 13, weight: .medium)
        static let rxAxis = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        static let rxCode = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    }

    // MARK: - Icons

    public extension RXIcon {
        private struct CacheKey: Hashable {
            let name: String
            let size: Int
            let weightRaw: Int
        }

        @MainActor private static var sizedCache: [CacheKey: NSImage] = [:]

        /// Returns Tamio's Lucide symbol (falling back to SF Symbols) configured
        /// at `pointSize` and `weight` as a template image ready for AppKit controls.
        @MainActor static func nsImage(
            _ systemName: String,
            pointSize: CGFloat = 14,
            weight: NSFont.Weight = .regular
        ) -> NSImage? {
            let key = CacheKey(name: systemName, size: Int((pointSize * 10).rounded()), weightRaw: Int((weight.rawValue * 1000).rounded()))
            if let cached = sizedCache[key] { return cached }
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            let base: NSImage?
            if let lucideName = lucide[systemName], inMainBundle {
                base = NSImage(symbolName: "lucide.\(lucideName)", bundle: .main, variableValue: 1)
            } else {
                base = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)
            }
            guard let configured = base?.withSymbolConfiguration(config) else { return base }
            configured.isTemplate = true
            sizedCache[key] = configured
            return configured
        }

        /// Toolbar/menu-sized AppKit template image (medium scale).
        @MainActor static func toolbarImage(_ systemName: String) -> NSImage? {
            if let custom = appKitImage(systemName) {
                custom.isTemplate = true
                return custom
            }
            let image = NSImage(systemSymbolName: systemName, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(scale: .medium))
            image?.isTemplate = true
            return image
        }
    }

    // MARK: - View & Label helpers

    /// An `NSView` with top-left coordinates, matching standard UI layout math.
    open class RXFlippedView: NSView {
        override public var isFlipped: Bool { true }
    }

    /// An `NSClipView` that keeps scrolled documents pinned at top-left.
    public final class RXFlippedClipView: NSClipView {
        override public var isFlipped: Bool { true }
    }

    public extension NSView {
        @discardableResult
        func rxPinEdges(to parent: NSView, insets: NSEdgeInsets = NSEdgeInsets()) -> [NSLayoutConstraint] {
            translatesAutoresizingMaskIntoConstraints = false
            let list = [
                topAnchor.constraint(equalTo: parent.topAnchor, constant: insets.top),
                leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: insets.left),
                trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -insets.right),
                bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -insets.bottom),
            ]
            NSLayoutConstraint.activate(list)
            return list
        }
    }

    public extension NSTextField {
        /// A non-editable, non-bordered label configured for crisp AppKit layout.
        /// Wraps cleanly when `wraps` is true (never truncates with ellipsis unless requested).
        static func rxLabel(
            _ text: String = "",
            font: NSFont = .rxBody,
            color: NSColor = .rxInk,
            wraps: Bool = false,
            alignment: NSTextAlignment = .natural
        ) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.font = font
            label.textColor = color
            label.alignment = alignment
            label.drawsBackground = false
            label.isBordered = false
            label.isEditable = false
            label.isSelectable = false
            if wraps {
                label.usesSingleLineMode = false
                label.lineBreakMode = .byWordWrapping
                label.maximumNumberOfLines = 0
                label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            } else {
                label.usesSingleLineMode = true
                label.lineBreakMode = .byClipping
                label.maximumNumberOfLines = 1
            }
            return label
        }

        /// Uppercase `caption-caps` label with 0.04em tracking.
        static func rxCapsLabel(_ text: String, color: NSColor = .rxInkSecondary) -> NSTextField {
            let label = rxLabel("", font: .rxCaption, color: color)
            label.rxSetCapsText(text, color: color)
            return label
        }

        func rxSetCapsText(_ text: String, color: NSColor = .rxInkSecondary) {
            attributedStringValue = NSAttributedString(
                string: text.localizedUppercase,
                attributes: [
                    .font: NSFont.rxCaption,
                    .foregroundColor: color,
                    .kern: rxCapsTracking,
                ]
            )
        }
    }
#endif
