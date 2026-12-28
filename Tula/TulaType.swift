import CoreText
import SwiftUI
import UIKit

/// Tula's type: Manrope for text, Instrument Serif for display (large titles,
/// onboarding headlines, the greeting). Both ship in the app (OFL).
///
/// Manrope is a variable font, so every weight is exact. Its scale runs light,
/// so each weight is set a step heavier than its name; and it's wider than SF,
/// so it's drawn at `sansScale` of each nominal size to sit at SF's size.
///
/// Text styles keep Apple's default sizes and weights and scale with Dynamic
/// Type through `UIFontMetrics`.
nonisolated enum TulaType {
    static let serif = "InstrumentSerif-Regular"
    static let serifItalic = "InstrumentSerif-Italic"

    private static let manrope = "Manrope-ExtraLight" // the variable font's default instance
    private static let files = ["InstrumentSerif-Regular", "InstrumentSerif-Italic", "Manrope-Variable"]
    private static let wghtAxis = 0x7767_6874 // 'wght'
    /// Manrope next to SF Pro at the same point size: x-height +3%, width +12%.
    static let sansScale: CGFloat = 0.94

    /// Registers the bundled fonts for this process. Call once at launch.
    static func register() {
        for name in files {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// Apple's default (Large) size and weight for each style.
    static func metrics(_ style: Font.TextStyle) -> (size: CGFloat, weight: Font.Weight) {
        switch style {
        case .largeTitle: (34, .regular)
        case .title: (28, .regular)
        case .title2: (22, .regular)
        case .title3: (20, .regular)
        case .headline: (17, .semibold)
        case .subheadline: (15, .regular)
        case .callout: (16, .regular)
        case .footnote: (13, .regular)
        case .caption: (12, .regular)
        case .caption2: (11, .regular)
        default: (17, .regular)
        }
    }

    /// Manrope at an exact weight.
    static func uiSans(size: CGFloat, weight: Font.Weight) -> UIFont {
        let key = "\(size)-\(wght(weight))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let font = manropeFont(size: size, wght: wght(weight)) ?? .systemFont(ofSize: size, weight: weight.uiWeight)
        cache.setObject(font, forKey: key)
        return font
    }

    /// `uiSans` scaled for the user's text size, relative to `style`.
    static func scaledSans(size: CGFloat, weight: Font.Weight, relativeTo style: Font.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style.uiTextStyle).scaledFont(for: uiSans(size: size, weight: weight))
    }

    nonisolated(unsafe) private static let cache = NSCache<NSString, UIFont>()

    private static func wght(_ weight: Font.Weight) -> CGFloat {
        switch weight {
        case .ultraLight, .thin, .light: 350
        case .medium: 550
        case .semibold: 650
        case .bold: 750
        case .heavy, .black: 800
        default: 450
        }
    }

    private static func variable(_ name: String, wght: CGFloat) -> UIFontDescriptor {
        UIFontDescriptor(fontAttributes: [
            .name: name,
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wghtAxis: wght],
        ])
    }

    private static func manropeFont(size: CGFloat, wght: CGFloat) -> UIFont? {
        guard UIFont(name: manrope, size: size) != nil else { return nil }
        return UIFont(descriptor: variable(manrope, wght: wght), size: (size * sansScale).rounded(toPlaces: 1))
    }

    /// Navigation titles: large titles in the serif, inline ones in Manrope.
    @MainActor static func applyAppearance() {
        let nav = UINavigationBar.appearance()
        if let serifFont = UIFont(name: serif, size: 36) {
            nav.largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: serifFont)]
        }
        nav.titleTextAttributes = [.font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: uiSans(size: 17, weight: .semibold))]
        UITabBarItem.appearance().setTitleTextAttributes([.font: uiSans(size: 10, weight: .medium)], for: .normal)
        // TulaSegmented is the system segmented control; give it Tula's type.
        let segmented = UISegmentedControl.appearance()
        let segmentFont = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: uiSans(size: 14, weight: .semibold))
        segmented.setTitleTextAttributes([.font: segmentFont], for: .normal)
        segmented.setTitleTextAttributes([.font: segmentFont], for: .selected)
    }
}

extension Font {
    /// A system text style in Tula's type, at Apple's size and (unless given)
    /// weight. Large titles are the display serif, which has one weight.
    static func tula(_ style: TextStyle, weight: Weight? = nil) -> Font {
        if style == .largeTitle { return .tulaDisplay(size: 38, relativeTo: .largeTitle) }
        let m = TulaType.metrics(style)
        return Font(TulaType.scaledSans(size: m.size, weight: weight ?? m.weight, relativeTo: style))
    }

    /// The one size for a screen's main amount (balance, month total, budget spent).
    static var tulaHeroAmount: Font {
        Font(TulaType.scaledSans(size: 40, weight: .bold, relativeTo: .largeTitle))
    }

    /// The one size for an amount or figure inside a card.
    static var tulaCardAmount: Font {
        Font(TulaType.scaledSans(size: 28, weight: .bold, relativeTo: .title))
    }

    /// Manrope at a design size, scaling like `style`.
    static func tulaSans(size: CGFloat, weight: Weight = .regular, relativeTo style: TextStyle = .body) -> Font {
        Font(TulaType.scaledSans(size: size, weight: weight, relativeTo: style))
    }

    /// The display serif at a size, scaling like `style`.
    static func tulaDisplay(size: CGFloat, relativeTo style: TextStyle = .largeTitle, italic: Bool = false) -> Font {
        .custom(italic ? TulaType.serifItalic : TulaType.serif, size: size, relativeTo: style)
    }

    /// `Font.system(size:weight:design:)` in Tula's type: rounded and default
    /// become Manrope, serif the display serif, monospaced stays the system's.
    static func tulaSystem(size: CGFloat, weight: Weight = .regular, design: Design = .default) -> Font {
        switch design {
        case .serif: .custom(TulaType.serif, fixedSize: size)
        case .monospaced: .system(size: size, weight: weight, design: .monospaced)
        default: Font(TulaType.uiSans(size: size, weight: weight))
        }
    }

    /// `Font.system(_:design:weight:)` in Tula's type, scaling with Dynamic Type.
    static func tulaSystem(_ style: TextStyle, design: Design = .default, weight: Weight? = nil) -> Font {
        switch design {
        case .serif: .tulaDisplay(size: TulaType.metrics(style).size, relativeTo: style)
        case .monospaced: .system(style, design: .monospaced, weight: weight)
        default: .tula(style, weight: weight)
        }
    }
}

private extension Font.TextStyle {
    var uiTextStyle: UIFont.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
}

private extension Font.Weight {
    var uiWeight: UIFont.Weight {
        switch self {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
    }
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let factor = pow(10, CGFloat(places))
        return (self * factor).rounded() / factor
    }
}
