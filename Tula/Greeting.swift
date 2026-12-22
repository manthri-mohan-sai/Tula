import SwiftUI

/// The user's name. Home greets them by the first name; Settings shows the
/// full name on the Account row. Edited in Settings › Account, or taken from
/// the first sign-in that offers one (Apple shares the name only once).
enum UserName {
    static let key = "profile.firstName"
    static let lastKey = "profile.lastName"

    /// Keeps the name from a sign-in ("Mohan Manthri") unless one is already
    /// set: the first word as the first name, the rest as the last name.
    static func adopt(_ name: String?) {
        let defaults = UserDefaults.standard
        if (defaults.string(forKey: key) ?? "").isEmpty, let first = firstName(from: name) {
            defaults.set(first, forKey: key)
        }
        adoptLast(name?.split(whereSeparator: \.isWhitespace).dropFirst().joined(separator: " "))
    }

    /// Keeps a last name from a sign-in unless one is already set.
    static func adoptLast(_ name: String?) {
        let defaults = UserDefaults.standard
        guard (defaults.string(forKey: lastKey) ?? "").isEmpty, let last = cleaned(name) else { return }
        defaults.set(last, forKey: lastKey)
    }

    /// "First Last", whichever parts are set; nil when neither is.
    static func fullName(first: String, last: String) -> String? {
        let parts = [cleaned(first), cleaned(last)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private static func cleaned(_ name: String?) -> String? {
        let trimmed = (name ?? "").replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(TextLimits.name))
    }

    static func firstName(from name: String?) -> String? {
        let first = name?.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let cleaned = first.replacingOccurrences(of: "*", with: "")
        return cleaned.isEmpty ? nil : String(cleaned.prefix(TextLimits.name))
    }

    static func salutation(at date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 4..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
    }
}

/// "Good afternoon, *Mohan*." in the display serif, with the name in italic
/// saffron; just "Good afternoon." until Tula has a name. Replaces Home's title.
struct HomeGreeting: View {
    @AppStorage(UserName.key) private var name: String = ""

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 4) {
                headline(at: context.date)
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Text(context.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func headline(at date: Date) -> Text {
        let salutation = UserName.salutation(at: date)
        guard let first = UserName.firstName(from: name) else {
            return AccentHeadline.render("\(salutation).", size: 34)
        }
        return AccentHeadline.render("\(salutation), *\(first).*", size: 34)
    }
}
