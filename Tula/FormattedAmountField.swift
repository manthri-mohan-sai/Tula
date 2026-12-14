import SwiftUI

/// Text field for monetary input — shows empty when value is 0, inserts
/// grouping separators live as the user types, and respects the active
/// currency's locale (Indian grouping for INR, Western for USD/EUR/etc.).
///
/// Only well-formed amounts get through: digits and one decimal separator,
/// the currency's fraction digits, and at most `AmountLimits`. A keystroke
/// or paste that breaks a rule is undone, so the field never shows text
/// that disagrees with `value`.
///
/// Ported from Loan Tracker's pattern, generalized to read the currency code
/// rather than hardcoding INR.
struct FormattedAmountField: View {
    @Binding var value: Double
    let currencyCode: String

    /// Optional: visible placeholder shown when the field is empty.
    var placeholder: String = ""

    /// Optional: text style for the field. Defaults to body weight.
    var font: Font = .body
    var alignment: TextAlignment = .trailing

    /// VoiceOver label. Defaults to "Amount"; pass something more specific
    /// when several amount fields share a screen (e.g. "Split 2 amount").
    var accessibilityLabel: String = "Amount"

    /// Adds a "Done" button above the decimal pad so focus can be resigned.
    /// Off by default — hosts that already provide a keyboard toolbar for
    /// the whole form (AddExpenseView) should leave it off to avoid two
    /// Done buttons.
    var showsKeyboardDone: Bool = false

    @State private var text: String = ""

    var body: some View {
        TextField(placeholder, text: $text)
            .keyboardType(.decimalPad)
            .font(font)
            .multilineTextAlignment(alignment)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(value > 0 ? formatted(value) : "empty")
            .onAppear { text = formatted(value) }
            .onChange(of: text) { oldValue, newValue in handleTextChange(newValue, previous: oldValue) }
            .onChange(of: value) { _, newValue in
                let external = formatted(newValue)
                if external != text { text = external }
            }
            .onChange(of: currencyCode) { _, _ in
                // Currency switched mid-edit — rebuild display with new grouping
                text = formatted(value)
            }
            .toolbar {
                if showsKeyboardDone {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") {
                            UIApplication.shared.sendAction(
                                #selector(UIResponder.resignFirstResponder),
                                to: nil, from: nil, for: nil
                            )
                        }
                    }
                }
            }
    }

    private func formatter() -> NumberFormatter {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Currency.locale(for: currencyCode)
        f.usesGroupingSeparator = true
        f.maximumFractionDigits = 2
        return f
    }

    private func formatted(_ v: Double) -> String {
        v == 0 ? "" : (formatter().string(from: NSNumber(value: v)) ?? "")
    }

    private func handleTextChange(_ rawInput: String, previous: String) {
        // Text written from `value` (on appear or an outside change) is already
        // consistent; validating it could wipe an amount saved before the limits.
        if rawInput == formatted(value) { return }
        let f = formatter()
        // Separators come from the *currency* locale (what we display),
        // but the decimal pad shows the *device* locale's decimal key. On a
        // comma-decimal device (de_DE, fr_FR…) paired with an en_IN/en_US
        // currency the two collide: "," is our grouping separator and the
        // user's decimal key.
        let grouping = f.groupingSeparator ?? ","
        let decimal = f.decimalSeparator ?? "."
        let deviceDecimal = Locale.current.decimalSeparator ?? "."

        var input = rawInput
        if deviceDecimal != decimal {
            if deviceDecimal == grouping {
                // Ambiguous case: the user just appended the device's decimal
                // key to our formatted text. That single keystroke can only
                // mean "start the fraction", so rewrite it to our decimal.
                if input.count == text.count + 1,
                   input.hasPrefix(text),
                   input.hasSuffix(deviceDecimal),
                   !text.contains(decimal) {
                    input = text + decimal
                }
            } else {
                input = input.replacingOccurrences(of: deviceDecimal, with: decimal)
            }
        }

        let cleaned = input.replacingOccurrences(of: grouping, with: "")

        guard !cleaned.isEmpty else {
            value = 0
            return
        }
        // Double(_:) only understands "." — normalise the locale decimal.
        let parsable = decimal == "." ? cleaned : cleaned.replacingOccurrences(of: decimal, with: ".")
        guard isWellFormed(parsable), let parsed = Double(parsable), parsed <= AmountLimits.maximum else {
            text = previous
            return
        }
        value = parsed

        if cleaned.contains(decimal) {
            // Decimal mid-edit: format the whole-number part with grouping,
            // preserve everything after the separator exactly as typed.
            let parts = cleaned.components(separatedBy: decimal)
            guard parts.count == 2,
                  let whole = Double(parts[0].isEmpty ? "0" : parts[0]) else { return }
            let formattedWhole = f.string(from: NSNumber(value: whole)) ?? parts[0]
            let display = "\(formattedWhole)\(decimal)\(parts[1])"
            if display != rawInput { text = display }
        } else {
            let display = f.string(from: NSNumber(value: parsed)) ?? cleaned
            if display != rawInput { text = display }
        }
    }

    /// Digits with at most one ".", within the whole-digit and fraction limits.
    /// Rejects pasted letters, signs, a second separator and a third decimal.
    private func isWellFormed(_ plain: String) -> Bool {
        let parts = plain.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2, parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return false }
        let wholeDigits = parts[0].drop(while: { $0 == "0" }).count
        let fraction = parts.count == 2 ? parts[1].count : 0
        let allowedFraction = Currency.fractionDigits(for: currencyCode)
        if parts.count == 2 && allowedFraction == 0 { return false }
        return wholeDigits <= AmountLimits.maxWholeDigits && fraction <= allowedFraction
    }
}
