//
//  RXUIKitTokens.swift
//  TamioDesign
//
//  Pure UIKit color, font, and layout helpers matching Tamio's design tokens
//  for iOS and iPadOS with zero SwiftUI bridging.
//

#if canImport(UIKit) && !os(macOS)
    import UIKit

    // MARK: - Dynamic UIColor Tokens

    public extension UIColor {
        private static func rxDynamic(light: UInt32, dark: UInt32) -> UIColor {
            UIColor { traits in
                UIColor(rxRGBA: traits.userInterfaceStyle == .dark ? dark : light)
            }
        }

        static let rxWindow = rxDynamic(light: 0xEEF0_F5FF, dark: 0x1B1C_1FFF)
        static let rxSidebarSelected = rxDynamic(light: 0xE1E3_EAFF, dark: 0x3436_3BFF)
        static let rxSurface = rxDynamic(light: 0xFFFF_FFFF, dark: 0x2627_2BFF)
        static let rxSurfaceSunken = rxDynamic(light: 0xF1F2_F5FF, dark: 0x1F20_23FF)
        static let rxPill = rxDynamic(light: 0xE3E5_EBFF, dark: 0x2F31_35FF)
        static let rxHairline = rxDynamic(light: 0xE3E5_EAFF, dark: 0x3A3B_40FF)
        static let rxControlBorder = rxDynamic(light: 0x8A8D_96FF, dark: 0x7678_7FFF)
        static let rxInk = rxDynamic(light: 0x1D1D_1FFF, dark: 0xF5F5_F7FF)
        static let rxInkSecondary = rxDynamic(light: 0x5F61_68FF, dark: 0xA1A3_AAFF)
        static let rxInkTertiary = rxDynamic(light: 0x7073_80FF, dark: 0x8A8D_96FF)
        static let rxAccent = rxDynamic(light: 0x4B49_C8FF, dark: 0x8583_FFFF)
        static let rxOnAccent = rxDynamic(light: 0xFFFF_FFFF, dark: 0xFFFF_FFFF)
        static let rxAccentSolid = rxDynamic(light: 0x4B49_C8FF, dark: 0x5E5C_E6FF)
        static let rxSeries2 = rxDynamic(light: 0x3B94_D6FF, dark: 0x6CBC_F2FF)
        static let rxSeries2Fill = rxDynamic(light: 0x3B94_D633, dark: 0x6CBC_F229)
        static let rxAccentFill = rxDynamic(light: 0x4B49_C826, dark: 0x8583_FF2E)
        static let rxSegmentSelected = rxDynamic(light: 0x6E70_79FF, dark: 0x5F61_69FF)
        static let rxOnSegment = rxDynamic(light: 0xFFFF_FFFF, dark: 0xFFFF_FFFF)
        static let rxSuccess = rxDynamic(light: 0x24A1_48FF, dark: 0x34D1_58FF)
        static let rxSuccessHalo = rxDynamic(light: 0x24A1_4826, dark: 0x34D1_5833)
        static let rxWarning = rxDynamic(light: 0xA864_00FF, dark: 0xFFB3_40FF)
        static let rxDanger = rxDynamic(light: 0xD930_25FF, dark: 0xFF69_61FF)
        static let rxRowSelected = rxDynamic(light: 0xE4E4_F7FF, dark: 0x3434_5AFF)
        static let rxRowHover = rxDynamic(light: 0xF4F5_F8FF, dark: 0x2C2D_32FF)
        static let rxScrim = rxDynamic(light: 0x1416_1E66, dark: 0x0000_008C)
        static let rxTerminalBackground = rxDynamic(light: 0x1617_1AFF, dark: 0x1213_16FF)
        static let rxTerminalForeground = rxDynamic(light: 0xE6E7_EAFF, dark: 0xE6E7_EAFF)
        static let rxTerminalMuted = rxDynamic(light: 0x8B8E_96FF, dark: 0x8B8E_96FF)
    }

    // MARK: - Typography

    public extension UIFont {
        static let rxPageTitle = UIFont.systemFont(ofSize: 28, weight: .bold)
        static let rxMetricXL = UIFont.monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
        static let rxMetricMD = UIFont.monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
        static let rxSheetTitle = UIFont.systemFont(ofSize: 18, weight: .bold)
        static let rxSectionTitle = UIFont.systemFont(ofSize: 15, weight: .semibold)
        static let rxBody = UIFont.systemFont(ofSize: 15, weight: .regular)
        static let rxBodyStrong = UIFont.systemFont(ofSize: 15, weight: .semibold)
        static let rxCaption = UIFont.systemFont(ofSize: 12, weight: .medium)
        static let rxHelp = UIFont.systemFont(ofSize: 12, weight: .regular)
        static let rxAxis = UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        static let rxCode = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    }

    // MARK: - Layout Helpers

    public extension UIView {
        func rxPinEdges(to parent: UIView, insets: UIEdgeInsets = .zero) {
            translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                topAnchor.constraint(equalTo: parent.topAnchor, constant: insets.top),
                leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: insets.left),
                trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -insets.right),
                bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -insets.bottom),
            ])
        }

        func rxPinSafeEdges(to parent: UIView, insets: UIEdgeInsets = .zero) {
            translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                topAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.topAnchor, constant: insets.top),
                leadingAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.leadingAnchor, constant: insets.left),
                trailingAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.trailingAnchor, constant: -insets.right),
                bottomAnchor.constraint(equalTo: parent.safeAreaLayoutGuide.bottomAnchor, constant: -insets.bottom),
            ])
        }
    }

    public extension UILabel {
        static func rxLabel(
            _ text: String = "",
            font: UIFont = .rxBody,
            color: UIColor = .rxInk,
            lines: Int = 1,
            alignment: NSTextAlignment = .natural
        ) -> UILabel {
            let label = UILabel()
            label.text = text
            label.font = font
            label.textColor = color
            label.numberOfLines = lines
            label.textAlignment = alignment
            label.translatesAutoresizingMaskIntoConstraints = false
            return label
        }

        static func rxCapsLabel(_ text: String, color: UIColor = .rxInkSecondary) -> UILabel {
            let label = UILabel()
            label.numberOfLines = 1
            label.translatesAutoresizingMaskIntoConstraints = false
            label.attributedText = NSAttributedString(
                string: text.uppercased(),
                attributes: [
                    .font: UIFont.rxCaption,
                    .foregroundColor: color,
                    .kern: rxCapsTracking,
                ]
            )
            return label
        }
    }
#endif
