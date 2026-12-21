import SwiftUI

/// The first name Tula greets you by. Set in Settings, or taken from the
/// first sign-in that offers one (Apple shares the name only once).
enum UserName {
    static let key = "profile.firstName"

    /// Keeps a first name from a sign-in unless one is already set.
    static func adopt(_ name: String?) {
        let defaults = UserDefaults.standard
        guard (defaults.string(forKey: key) ?? "").isEmpty, let first = firstName(from: name) else { return }
        defaults.set(first, forKey: key)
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
