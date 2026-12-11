import Foundation

extension String {
    /// Localized string with automatic grammar agreement applied.
    ///
    /// `String(localized:)` returns `^[…](inflect: true)` markup verbatim —
    /// only `AttributedString(localized:)` (and `Text` with a literal) runs
    /// the inflection engine. Use this wherever a plural phrase must end up
    /// in a plain `String`:
    ///
    ///     String(inflecting: "^[\(count) expense](inflect: true) to review")
    ///     // "1 expense to review" / "23 expenses to review"
    init(inflecting value: String.LocalizationValue) {
        self = String(AttributedString(localized: value).characters)
    }
}
