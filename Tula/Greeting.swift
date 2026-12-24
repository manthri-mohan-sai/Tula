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

    // MARK: Account sync

    /// UserDefaults key prefix (plus the uid) for the name this phone and
    /// the account last agreed on.
    static let syncedKeyPrefix = "profile.nameSynced."

    nonisolated enum SyncAction: Equatable, Sendable {
        case inSync
        /// Take the account's name: set on another phone, or none here.
        case adopt(String)
        /// Save this phone's name to the account: set or edited here.
        case push(String)
    }

    /// Two-way sync of the profile name. `lastSynced` is the name this phone
    /// and the account last agreed on (nil before the first sync); it tells
    /// an edit made here from one made on another phone. When both changed,
    /// the edit made on this phone wins. No name here always takes the account's.
    nonisolated static func reconcile(local: String?, account: String?, lastSynced: String?) -> SyncAction {
        if local == account { return .inSync }
        guard let local else { return account.map(SyncAction.adopt) ?? .inSync }
        guard let account, local == lastSynced else { return .push(local) }
        return .adopt(account)
    }

    /// Replaces the name on this phone: the first word as the first name,
    /// the rest as the last name.
    static func replace(with name: String) {
        let defaults = UserDefaults.standard
        let rest = name.split(whereSeparator: \.isWhitespace).dropFirst().joined(separator: " ")
        defaults.set(firstName(from: name) ?? "", forKey: key)
        defaults.set(cleaned(rest) ?? "", forKey: lastKey)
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
    /// Width kept clear beside the headline for Home's round buttons, which share its row.
    var reservedTrailing: CGFloat = 0

    var body: some View {
        TimelineView(.everyMinute) { context in
            VStack(alignment: .leading, spacing: 4) {
                headline(at: context.date)
                    .foregroundStyle(.primary)
                    .padding(.trailing, reservedTrailing)
                    .accessibilityAddTraits(.isHeader)
                Text(context.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One line when it fits, a little smaller if that is what it takes; a
    /// longer name wraps under the salutation at nearly full size.
    private func headline(at date: Date) -> some View {
        let text = headlineText(at: date)
        return ViewThatFits(in: .horizontal) {
            AccentHeadline.render(text, size: 34).lineLimit(1)
            AccentHeadline.render(text, size: 31).lineLimit(1)
            AccentHeadline.render(text, size: 28).lineLimit(1)
            AccentHeadline.render(text, size: 32)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func headlineText(at date: Date) -> String {
        let salutation = UserName.salutation(at: date)
        guard let first = UserName.firstName(from: name) else { return "\(salutation)." }
        return "\(salutation), *\(first).*"
    }
}
