import SwiftUI

// MARK: - Shared Appearance
//
// Minimal Color helpers shared between the main app target (Tula) and the
// widget extension target (TulaWidget). Kept self-contained — no SwiftData,
// no Haptics, no UI helpers — so the widget can include this file without
// dragging in main-app dependencies.
//
// XCODE TARGET MEMBERSHIP (critical):
//   ☑ Tula
//   ☑ TulaWidget
//
// Both boxes MUST be checked. If either is missing, the corresponding
// target won't be able to find Color(hex:) or Color.tulaBrandFallback and
// the build will fail (or icons render blank if Xcode silently uses a
// stale build).

// MARK: - Theme Presets

struct ThemePreset: Identifiable, Equatable {
    let id: String
    let name: String
    let lightHex: String
    let darkHex: String
    /// Alternate app icon name registered in Info.plist. `nil` = primary icon.
    let iconName: String?

    var lightColor: Color { Color(hex: lightHex) }
    var darkColor: Color { Color(hex: darkHex) }
    var color: Color { Color(light: Color(hex: lightHex), dark: Color(hex: darkHex)) }
}

enum TulaTheme {
    static let themeKey = "themePresetID"

    /// Light-mode hexes are tuned so **white text on the brand fill** meets
    /// WCAG AA (≥ 4.5:1) and the brand used *as text* on white also passes:
    /// Saffron #B45309 5.0:1, Ocean #2563EB 5.2:1, Emerald #047857 5.5:1,
    /// Rose #E11D48 4.7:1, Violet #7C3AED 5.7:1, Teal #0F766E 5.5:1,
    /// Coral #C2410C 5.2:1, Slate #475569 7.6:1.
    ///
    /// Dark-mode hexes stay bright so they read on black; pair them with
    /// `Color.onBrand` (near-black in dark mode) for text on brand fills.
    static let presets: [ThemePreset] = [
        ThemePreset(id: "saffron", name: "Saffron",  lightHex: "B45309", darkHex: "F59E0B", iconName: nil),
        ThemePreset(id: "ocean",   name: "Ocean",    lightHex: "2563EB", darkHex: "3B82F6", iconName: "AppIcon-Ocean"),
        ThemePreset(id: "emerald", name: "Emerald",  lightHex: "047857", darkHex: "10B981", iconName: "AppIcon-Emerald"),
        ThemePreset(id: "rose",    name: "Rose",     lightHex: "E11D48", darkHex: "FB7185", iconName: "AppIcon-Rose"),
        ThemePreset(id: "violet",  name: "Violet",   lightHex: "7C3AED", darkHex: "8B5CF6", iconName: "AppIcon-Violet"),
        ThemePreset(id: "teal",    name: "Teal",     lightHex: "0F766E", darkHex: "14B8A6", iconName: "AppIcon-Teal"),
        ThemePreset(id: "coral",   name: "Coral",    lightHex: "C2410C", darkHex: "FB923C", iconName: "AppIcon-Coral"),
        ThemePreset(id: "slate",   name: "Slate",    lightHex: "475569", darkHex: "94A3B8", iconName: "AppIcon-Slate"),
    ]

    /// Cached suite handle. `UserDefaults(suiteName:)` allocates on every
    /// call and `current` is read dozens of times per render, so hold one.
    private static let groupDefaults = UserDefaults(suiteName: WidgetStorage.appGroupID)

    static var current: ThemePreset {
        let id = groupDefaults?.string(forKey: themeKey)
            ?? UserDefaults.standard.string(forKey: themeKey)
            ?? "saffron"
        return presets.first { $0.id == id } ?? presets[0]
    }

    static func select(_ preset: ThemePreset) {
        UserDefaults.standard.set(preset.id, forKey: themeKey)
        groupDefaults?.set(preset.id, forKey: themeKey)
    }
}

extension Color {

    /// Tula's primary accent — reads from the user's selected theme.
    static var tulaBrandFallback: Color {
        TulaTheme.current.color
    }

    /// Foreground to use for text and glyphs drawn **on top of** a brand
    /// fill (`tulaBrandFallback`). White on the darkened light-mode hexes
    /// and near-black on the bright dark-mode hexes; both sides are ≥ 4.5:1
    /// for every preset. Prefer this over a hard-coded `.white`.
    static let onBrand = Color(light: .white, dark: Color(hex: "0B0B0F"))

    /// Returns `true` when `self` is light enough that dark text should be
    /// drawn on it (relative luminance > 0.5). Used for user-chosen category
    /// and account colours where the hex is not known in advance.
    var prefersDarkForeground: Bool {
        let ui = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return false }
        func lin(_ c: CGFloat) -> CGFloat {
            c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        return luminance > 0.45
    }

    /// Text/glyph colour that stays legible on an arbitrary fill colour.
    var contrastingForeground: Color {
        prefersDarkForeground ? Color(hex: "0B0B0F") : .white
    }

    /// Fullscreen color for the launch animation, derived from the theme.
    static var tulaLaunchBackground: Color {
        let preset = TulaTheme.current
        let darkLaunch = Color(uiColor: {
            let ui = UIColor(Color(hex: preset.lightHex))
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            ui.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            return UIColor(hue: h, saturation: min(s * 1.1, 1), brightness: b * 0.5, alpha: a)
        }())
        return Color(light: Color(hex: preset.lightHex), dark: darkLaunch)
    }

    /// Adaptive color that swaps between light and dark mode variants.
    /// Used by `tulaBrandFallback` above and available for any future
    /// themed color that needs the same treatment.
    init(light: Color, dark: Color) {
        self.init(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }

    func toHex() -> String {
        let uiColor = UIColor(self)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        uiColor.getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02X%02X%02X",
                      Int((r * 255).rounded()),
                      Int((g * 255).rounded()),
                      Int((b * 255).rounded()))
    }

    /// Initialize from a hex string like "#FF6B6B" or "FF6B6B".
    /// Returns gray for any malformed input — never crashes on
    /// user-provided color strings stored in SwiftData records.
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "#", with: "")
        var rgb: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&rgb), cleaned.count == 6 else {
            self = .gray
            return
        }
        let r = Double((rgb & 0xFF0000) >> 16) / 255
        let g = Double((rgb & 0x00FF00) >> 8) / 255
        let b = Double(rgb & 0x0000FF) / 255
        self = Color(red: r, green: g, blue: b)
    }
}
