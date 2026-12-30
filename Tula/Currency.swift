import Foundation
import SwiftUI

// MARK: - Amount limits

/// The range of amounts Tula accepts anywhere: typed, parsed from text or a
/// bank alert, read by AI, or imported. One place, so the amount field, the
/// parsers and the save checks never disagree.
///
/// The cap (just under 1,000 crore / 10 billion) is far above any personal
/// expense or balance, keeps every value exact to the paisa in a `Double`,
/// and stops a stray account number or a held-down key becoming "spend".
enum AmountLimits {
    /// Digits allowed before the decimal separator.
    nonisolated static let maxWholeDigits = 10
    nonisolated static let maximum: Double = 9_999_999_999.99

    /// A positive, finite amount within the cap.
    nonisolated static func isAcceptable(_ amount: Double) -> Bool {
        amount.isFinite && amount > 0 && amount <= maximum
    }
}

// MARK: - Hero sizing

/// Font size for a big centred amount so the whole number always fits on one
/// line: the design size for everyday amounts, shrinking as digits are added.
/// A `TextField` can't shrink its own text to fit, so hosts size the font.
enum AmountHeroSize {
    /// - Parameters:
    ///   - base: the design size for short amounts.
    ///   - width: room for the number (the screen minus the sheet's margins).
    nonisolated static func fontSize(for amount: Double, currencyCode: String, base: CGFloat, width: CGFloat = 330) -> CGFloat {
        let shown = Currency.plainFormat(amount, code: currencyCode, showDecimals: amount.rounded() != amount)
        // Rounded-design digits are about 0.6 em wide; separators are narrower,
        // so this slightly overestimates and leaves a margin.
        let fitting = width / (CGFloat(max(shown.count, 1)) * 0.6)
        return max(min(base, fitting), base * 0.45)
    }
}

// MARK: - Currency

/// Lightweight currency descriptor. v1 of Tula is single-currency (the user
/// picks one at first launch via @AppStorage("primaryCurrencyCode") and all
/// money displays use it), but this helper centralizes formatting so any
/// future move to per-account currencies (v2) requires no changes at call sites.
enum Currency {

    /// Currencies offered in the picker. Indian first since this is an
    /// India-focused product, then common international currencies.
    static let supported: [String] = [
        "INR", "USD", "EUR", "GBP", "AED", "SGD", "AUD", "CAD", "JPY"
    ]

    /// User-visible name for the picker. Format: "₹ Indian Rupee (INR)".
    static func displayName(for code: String) -> String {
        "\(symbol(for: code)) \(longName(for: code)) (\(code))"
    }

    /// The SF Symbol for the currency's sign, for icons such as the Settings Currency row.
    nonisolated static func signSymbol(for code: String) -> String {
        switch code {
        case "INR": return "indianrupeesign"
        case "USD", "SGD", "AUD", "CAD": return "dollarsign"
        case "EUR": return "eurosign"
        case "GBP": return "sterlingsign"
        case "JPY": return "yensign"
        default: return "banknote.fill"
        }
    }

    nonisolated static func symbol(for code: String) -> String {
        switch code {
        case "INR": return "₹"
        case "USD": return "$"
        case "EUR": return "€"
        case "GBP": return "£"
        case "AED": return "د.إ"
        case "SGD": return "S$"
        case "AUD": return "A$"
        case "CAD": return "C$"
        case "JPY": return "¥"
        default:    return code
        }
    }

    static func longName(for code: String) -> String {
        switch code {
        case "INR": return "Indian Rupee"
        case "USD": return "US Dollar"
        case "EUR": return "Euro"
        case "GBP": return "British Pound"
        case "AED": return "UAE Dirham"
        case "SGD": return "Singapore Dollar"
        case "AUD": return "Australian Dollar"
        case "CAD": return "Canadian Dollar"
        case "JPY": return "Japanese Yen"
        default:    return code
        }
    }

    /// Locale chosen per currency so grouping looks native:
    /// - INR → en_IN (Indian grouping: 1,25,000)
    /// - Others → en_US (Western grouping: 125,000)
    /// Using English variants keeps the rest of the UI in English while only
    /// the number grouping/symbol adapts.
    /// Digits after the decimal separator the currency uses (yen has none).
    nonisolated static func fractionDigits(for code: String) -> Int {
        code == "JPY" ? 0 : 2
    }

    nonisolated static func locale(for code: String) -> Locale {
        switch code {
        case "INR": return Locale(identifier: "en_IN")
        case "JPY": return Locale(identifier: "ja_JP")
        default:    return Locale(identifier: "en_US")
        }
    }

    /// Format a money amount with full grouping for the given currency.
    /// e.g. format(125000, code: "INR") → "₹1,25,000"
    ///      format(125000, code: "USD") → "$125,000"
    ///      format(250.50, code: "INR") → "₹250.50"   (auto-shows decimals)
    ///      format(250.00, code: "INR") → "₹250"      (no trailing .00)
    ///
    /// **Decimal behavior**: decimals are auto-shown when the amount has
    /// a non-zero fractional component. Whole-rupee amounts stay clean
    /// (no noisy ".00"). Explicit `showDecimals: true` forces decimals
    /// for fields where alignment matters (e.g. ledger columns). Passing
    /// `false` is no longer common — kept for backward-compat with
    /// callers that explicitly want integer display regardless.
    ///
    /// **Hide numbers**: returns the mask ("₹ ••••") while
    /// `PrivacyDisplay.hideNumbers` is on. Anything that leaves the screen
    /// as data (exports, stored notes, prompts, report payloads) must use
    /// `plainFormat` instead.
    nonisolated static func format(_ amount: Double, code: String, showDecimals: Bool = false) -> String {
        if PrivacyDisplay.shared.hideNumbers { return PrivacyDisplay.masked(code: code) }
        return plainFormat(amount, code: code, showDecimals: showDecimals)
    }

    /// `format` without the Hide numbers mask, for data rather than display.
    nonisolated static func plainFormat(_ amount: Double, code: String, showDecimals: Bool = false) -> String {
        // A floating-point amount carries fractional precision when the
        // remainder isn't (effectively) zero. We use a small epsilon
        // because `Double` arithmetic on user-entered "250.50" can yield
        // 250.4999999... — comparing strictly against zero would miss it.
        let fractional = amount.truncatingRemainder(dividingBy: 1)
        let hasFraction = Swift.abs(fractional) > 0.005

        let useDecimals = showDecimals || hasFraction
        return formatter(code: code, decimals: useDecimals).string(from: NSNumber(value: amount))
            ?? "\(symbol(for: code))\(amount)"
    }

    /// One configured formatter per currency and decimal setting. Building a NumberFormatter loads locale data,
    /// which cost more than the formatting itself when every visible row did it on every render. A configured
    /// formatter is safe to share across threads as long as nothing changes it afterwards; NSCache is thread-safe.
    nonisolated(unsafe) private static let formatters = NSCache<NSString, NumberFormatter>()

    nonisolated private static func formatter(code: String, decimals: Bool) -> NumberFormatter {
        let key = "\(code)|\(decimals ? 2 : 0)" as NSString
        if let cached = formatters.object(forKey: key) { return cached }
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencyCode = code
        f.locale = locale(for: code)
        f.maximumFractionDigits = decimals ? 2 : 0
        f.minimumFractionDigits = decimals ? 2 : 0
        formatters.setObject(f, forKey: key)
        return f
    }

    /// Compact format for tight spaces. Uses Indian Lakh/Crore for INR,
    /// Western K/M/B for everything else.
    /// e.g. compact(125000, code: "INR") → "₹1.3L"
    ///      compact(125000, code: "USD") → "$125K"
    /// One decimal place, dropping a trailing ".0" ("1L", not "1.0L").
    private static func oneDecimal(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded()
            ? String(Int(rounded))
            : String(format: "%.1f", rounded)
    }

    static func compact(_ amount: Double, code: String) -> String {
        if PrivacyDisplay.shared.hideNumbers { return PrivacyDisplay.masked(code: code) }
        return plainCompact(amount, code: code)
    }

    /// `compact` without the Hide numbers mask (PDF export).
    static func plainCompact(_ amount: Double, code: String) -> String {
        let sym = symbol(for: code)
        let abs = Swift.abs(amount)

        // Round, don't truncate: ₹12,999 is "₹13K", not "₹12K". Each tier's
        // threshold sits where the tier below would round up into it
        // (₹99,600 → "₹1.0L", not "₹100K").
        if code == "INR" {
            if abs >= 9_950_000 { return "\(sym)\(oneDecimal(amount / 10_000_000))Cr" }
            if abs >= 99_500    { return "\(sym)\(oneDecimal(amount / 100_000))L" }
            if abs >= 1_000     { return "\(sym)\(Int((amount / 1_000).rounded()))K" }
            return "\(sym)\(Int(amount.rounded()))"
        } else {
            if abs >= 999_500_000 { return "\(sym)\(oneDecimal(amount / 1_000_000_000))B" }
            if abs >= 999_500     { return "\(sym)\(oneDecimal(amount / 1_000_000))M" }
            if abs >= 1_000       { return "\(sym)\(Int((amount / 1_000).rounded()))K" }
            return "\(sym)\(Int(amount.rounded()))"
        }
    }
}

// MARK: - View Helper

/// The active primary currency, sourced from @AppStorage.
/// Use as `@PrimaryCurrency var currencyCode` in any view that needs to format money.
@propertyWrapper
struct PrimaryCurrency: DynamicProperty {
    @AppStorage("primaryCurrencyCode") private var stored: String = "INR"

    var wrappedValue: String {
        get { stored }
        nonmutating set { stored = newValue }
    }
}
