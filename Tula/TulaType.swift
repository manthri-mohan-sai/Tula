import CoreText
import SwiftUI
import UIKit

/// Tula's type: Satoshi for text, Instrument Serif for display (large titles,
/// onboarding headlines, the greeting).
///
/// Satoshi has no ₹, so every Satoshi font cascades to General Sans for the
/// glyphs it lacks; both are variable fonts, so any weight is exact. They're
/// under ITF's Free Font License and kept out of git (see FONTS.md); without
/// them the bundled Inter is used, so a fresh clone still builds and runs.
///
/// Text styles keep Apple's default sizes and weights and scale with Dynamic
/// Type through `UIFontMetrics`.
nonisolated enum TulaType {
    static let serif = "InstrumentSerif-Regular"
    static let serifItalic = "InstrumentSerif-Italic"

    private static let satoshi = "SatoshiVariable-Bold"
    private static let rupeeFallback = "GeneralSansVariable-Bold"
    private static let files = [
        "InstrumentSerif-Regular", "InstrumentSerif-Italic",
        "Satoshi-Variable", "GeneralSans-Variable",
        "Inter-Regular", "Inter-Medium", "Inter-SemiBold", "Inter-Bold",
    ]
    private static let wghtAxis = 0x7767_6874 // 'wght'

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

    /// Satoshi at an exact weight, falling back to General Sans for ₹ and to
    /// Inter when the Fontshare files aren't bundled.
    static func uiSans(size: CGFloat, weight: Font.Weight) -> UIFont {
        let key = "\(size)-\(wght(weight))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let font = satoshiFont(size: size, wght: wght(weight)) ?? interFont(size: size, weight: weight)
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
        case .ultraLight, .thin, .light: 300
        case .medium: 500
        case .semibold: 600
        case .bold: 700
        case .heavy: 800
        case .black: 900
        default: 400
        }
    }

    private static func variable(_ name: String, wght: CGFloat) -> UIFontDescriptor {
        UIFontDescriptor(fontAttributes: [
            .name: name,
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [wghtAxis: wght],
        ])
    }

    private static func satoshiFont(size: CGFloat, wght: CGFloat) -> UIFont? {
        guard UIFont(name: satoshi, size: size) != nil else { return nil }
        var descriptor = variable(satoshi, wght: wght)
        if UIFont(name: rupeeFallback, size: size) != nil {
            // General Sans stops at 700.
            descriptor = descriptor.addingAttributes([.cascadeList: [variable(rupeeFallback, wght: min(wght, 700))]])
        }
        return UIFont(descriptor: descriptor, size: size)
    }

    private static func interFont(size: CGFloat, weight: Font.Weight) -> UIFont {
        let name = switch weight {
        case .bold, .heavy, .black: "Inter-Bold"
        case .semibold: "Inter-SemiBold"
        case .medium: "Inter-Medium"
        default: "Inter-Regular"
        }
        return UIFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: weight.uiWeight)
    }

    /// Navigation titles: large titles in the serif, inline ones in Satoshi.
    @MainActor static func applyAppearance() {
        let nav = UINavigationBar.appearance()
        if let serifFont = UIFont(name: serif, size: 36) {
            nav.largeTitleTextAttributes = [.font: UIFontMetrics(forTextStyle: .largeTitle).scaledFont(for: serifFont)]
        }
        nav.titleTextAttributes = [.font: UIFontMetrics(forTextStyle: .headline).scaledFont(for: uiSans(size: 17, weight: .semibold))]
        UITabBarItem.appearance().setTitleTextAttributes([.font: uiSans(size: 10, weight: .medium)], for: .normal)
    }
}

extension Font {
    /// A system text style in Tula's type, at Apple's size and (unless given) weight.
    static func tula(_ style: TextStyle, weight: Weight? = nil) -> Font {
        let m = TulaType.metrics(style)
        return Font(TulaType.scaledSans(size: m.size, weight: weight ?? m.weight, relativeTo: style))
    }

    /// Satoshi at a design size, scaling like `style`.
    static func tulaSans(size: CGFloat, weight: Weight = .regular, relativeTo style: TextStyle = .body) -> Font {
        Font(TulaType.scaledSans(size: size, weight: weight, relativeTo: style))
    }

    /// The display serif at a size, scaling like `style`.
    static func tulaDisplay(size: CGFloat, relativeTo style: TextStyle = .largeTitle, italic: Bool = false) -> Font {
        .custom(italic ? TulaType.serifItalic : TulaType.serif, size: size, relativeTo: style)
    }

    /// `Font.system(size:weight:design:)` in Tula's type: rounded and default
    /// become Satoshi, serif the display serif, monospaced stays the system's.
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
