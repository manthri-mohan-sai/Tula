//
//  PrivacyDisplay.swift
//  Tula
//
//  "Hide numbers": the one switch every money string in Tula goes through.
//  `Currency.format` / `Currency.compact` ask `PrivacyDisplay.shared` before
//  rendering, so screens, charts, widgets, the watch and notifications all
//  mask from a single place.
//
//  The flag lives in the App Group so the widget, the share extension and
//  (on watchOS) the complication read the same value. Reading `hideNumbers`
//  inside a SwiftUI body registers an Observation dependency, so every view
//  that formatted an amount re-renders when the flag flips.
//
//  XCODE TARGET MEMBERSHIP: Tula, TulaShare, Tula WidgetExtension,
//  TulaWatch Watch App, TulaWatchComplicationExtension (everything that
//  compiles Currency.swift).
//

import Foundation
import Observation

nonisolated final class PrivacyDisplay: Observable, @unchecked Sendable {
    static let shared = PrivacyDisplay()

    static let hideNumbersKey = "privacy.hideNumbers"
    /// Glyphs shown in place of digits.
    static let maskGlyphs = "••••"

    #if os(watchOS)
    private static let appGroupID = WatchSharedStorage.appGroupID
    #else
    private static let appGroupID = WidgetStorage.appGroupID
    #endif

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupID) ?? .standard
    }

    private let registrar = ObservationRegistrar()

    /// Read from the App Group on every access (not cached) so a widget or
    /// complication process that outlives a toggle never shows stale state.
    var hideNumbers: Bool {
        get {
            registrar.access(self, keyPath: \.hideNumbers)
            return Self.defaults.bool(forKey: Self.hideNumbersKey)
        }
        set {
            registrar.withMutation(of: self, keyPath: \.hideNumbers) {
                Self.defaults.set(newValue, forKey: Self.hideNumbersKey)
            }
        }
    }

    // MARK: Masking

    /// "₹ ••••" for the given currency.
    static func masked(code: String) -> String {
        "\(Currency.symbol(for: code)) \(maskGlyphs)"
    }

    /// Replaces every "<symbol><number>[K|L|Cr|M|B]" in pre-built text
    /// (report story lines, notification bodies) with the mask. Used only at
    /// display time; stored and transmitted text keeps real values.
    static func redactAmounts(in text: String, code: String) -> String {
        let symbol = NSRegularExpression.escapedPattern(for: Currency.symbol(for: code))
        let pattern = "\(symbol)\\s?-?[0-9][0-9,]*(?:\\.[0-9]+)?(?:\\s?(?:Cr|K|L|M|B)\\b)?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        let template = NSRegularExpression.escapedTemplate(for: masked(code: code))
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    /// `redactAmounts` when Hide numbers is on, the text unchanged otherwise.
    func display(_ text: String, code: String) -> String {
        hideNumbers ? Self.redactAmounts(in: text, code: code) : text
    }
}
