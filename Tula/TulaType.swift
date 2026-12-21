import CoreText
import SwiftUI
import UIKit

/// Tula's type: Instrument Serif for display (large titles, onboarding
/// headlines), Inter for everything else. Both ship in the app (OFL; licences
/// in Resources/Fonts) and are registered at launch, so nothing is downloaded.
///
/// Text styles keep Dynamic Type: each custom font scales relative to the
/// system style it replaces. Instrument Serif has no ₹, so amounts stay in
/// Inter.
nonisolated enum TulaType {
    static let serif = "InstrumentSerif-Regular"
    static let serifItalic = "InstrumentSerif-Italic"
    /// Inter's family name; `.weight(…)` picks the bundled face.
    static let sans = "Inter"

    private static let files = [
        "InstrumentSerif-Regular", "InstrumentSerif-Italic",
        "Inter-Regular", "Inter-Medium", "Inter-SemiBold", "Inter-Bold",
    ]

    /// Registers the bundled fonts for this process. Call once at launch.
    static func register() {
        for name in files {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// iOS's default (Large) sizes, and the weight each style reads as.
    static func metrics(_ style: Font.TextStyle) -> (size: CGFloat, weight: Font.Weight) {
        switch style {
        case .largeTitle: (40, .regular)     // serif runs small; sized up from 34
        case .title: (32, .regular)          // serif; from 28
        case .title2: (22, .semibold)
        case .title3: (20, .semibold)
        case .headline: (17, .semibold)
        case .subheadline: (15, .regular)
        case .callout: (16, .regular)
        case .footnote: (13, .regular)
        case .caption: (12, .regular)
        case .caption2: (11, .regular)
        default: (17, .regular)              // body
        }
    }

    /// UIKit faces for navigation and tab bars.
    static func uiFont(_ weight: UIFont.Weight, size: CGFloat) -> UIFont {
        let name = switch weight {
        case .bold, .heavy, .black: "Inter-Bold"
        case .semibold: "Inter-SemiBold"
        case .medium: "Inter-Medium"
        default: "Inter-Regular"
        }
        return UIFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }

    /// Navigation titles in Tula's type: large titles in the serif, inline ones in Inter.
    @MainActor static func applyAppearance() {
        let nav = UINavigationBar.appearance()
        if let serifFont = UIFont(name: serif, size: 38) {
            nav.largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: serifFont)]
        }
        nav.titleTextAttributes = [.font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: uiFont(.semibold, size: 17))]
        UITabBarItem.appearance().setTitleTextAttributes([.font: uiFont(.medium, size: 10)], for: .normal)
    }
}

extension Font {
    /// A system text style in Tula's type, scaling with Dynamic Type.
    static func tula(_ style: TextStyle) -> Font {
        let m = TulaType.metrics(style)
        switch style {
        case .largeTitle, .title:
            return .custom(TulaType.serif, size: m.size, relativeTo: style)
        default:
            return .custom(TulaType.sans, size: m.size, relativeTo: style).weight(m.weight)
        }
    }

    /// The display serif at a size, scaling like `style`.
    static func tulaDisplay(size: CGFloat, relativeTo style: TextStyle = .largeTitle, italic: Bool = false) -> Font {
        .custom(italic ? TulaType.serifItalic : TulaType.serif, size: size, relativeTo: style)
    }

    /// `Font.system(size:weight:design:)` in Tula's type: rounded and default
    /// become Inter, serif the display serif, monospaced stays the system's.
    static func tulaSystem(size: CGFloat, weight: Weight = .regular, design: Design = .default) -> Font {
        switch design {
        case .serif: .custom(TulaType.serif, fixedSize: size)
        case .monospaced: .system(size: size, weight: weight, design: .monospaced)
        default: .custom(TulaType.sans, fixedSize: size).weight(weight)
        }
    }

    /// `Font.system(_:design:weight:)` in Tula's type, scaling with Dynamic Type.
    static func tulaSystem(_ style: TextStyle, design: Design = .default, weight: Weight? = nil) -> Font {
        switch design {
        case .serif: return .custom(TulaType.serif, size: TulaType.metrics(.largeTitle).size, relativeTo: style)
        case .monospaced: return .system(style, design: .monospaced, weight: weight)
        default:
            let m = TulaType.metrics(style)
            let size = (style == .largeTitle || style == .title) ? (style == .largeTitle ? 34 : 28) : m.size
            return .custom(TulaType.sans, size: size, relativeTo: style).weight(weight ?? m.weight)
        }
    }
}
