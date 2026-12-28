import Foundation

/// A name with an optional nickname: "Ravi Kumar (Chintu)", "Kiran (Kiran Office)".
///
/// The nickname is what's shown, and it tells two people with one name apart. It's part of the
/// stored name, so each Kiran gets their own `personKey` and ledger, and sync and backups need
/// nothing new.
nonisolated struct PersonName: Equatable {
    var base: String
    var nickname: String?

    init(base: String, nickname: String?) {
        self.base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = nickname?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.nickname = trimmed.isEmpty ? nil : trimmed
    }

    /// What the app calls them.
    var shown: String { nickname ?? base }

    /// The full name, when a nickname is shown in its place.
    var realName: String? { nickname == nil ? nil : base }

    init(_ stored: String) {
        let name = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.hasSuffix(")"), let open = name.lastIndex(of: "(") else {
            self.init(base: name, nickname: nil)
            return
        }
        let base = String(name[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
        let nickname = String(name[name.index(after: open)...].dropLast())
        if base.isEmpty {
            self.init(base: name, nickname: nil)
        } else {
            self.init(base: base, nickname: nickname)
        }
    }

    var stored: String {
        nickname.map { "\(base) (\($0))" } ?? base
    }

    /// The nickname, else "Ravi" from "Ravi Kumar", for tight spaces.
    var short: String { nickname ?? firstName }

    var firstName: String {
        base.split(separator: " ").first.map(String.init) ?? base
    }

    /// Which stored name "Kiran" means: that exact person, else whoever has it as a nickname, else
    /// the only one called that.
    enum Match: Equatable {
        case one(String)
        case none
        case several([String])
    }

    static func match(_ spoken: String, among stored: [String]) -> Match {
        let key = DebtMath.personKey(spoken)
        var seen = Set<String>()
        let people = stored.filter { seen.insert(DebtMath.personKey($0)).inserted }
        if let exact = people.first(where: { DebtMath.personKey($0) == key }) { return .one(exact) }
        let byNickname = people.filter { PersonName($0).nickname.map(DebtMath.personKey) == key }
        if byNickname.count == 1 { return .one(byNickname[0]) }
        let sameName = byNickname.isEmpty ? people.filter { DebtMath.personKey(PersonName($0).base) == key } : byNickname
        switch sameName.count {
        case 0: return .none
        case 1: return .one(sameName[0])
        default: return .several(sameName)
        }
    }
}

extension DebtMath {
    /// Where the current loan starts in entries sorted oldest first: the first one after the
    /// ledger was last at zero. Nil when nothing is owed.
    nonisolated static func openLoanStart(_ entries: [(kind: DebtEntryKind, amount: Double)]) -> Int? {
        var left = 0.0
        var start: Int?
        for (index, entry) in entries.enumerated() {
            switch entry.kind {
            case .principal:
                if start == nil { start = index }
                left += entry.amount
            case .repayment, .writeOff:
                left -= entry.amount
                if left < epsilon {
                    left = 0
                    start = nil
                }
            }
        }
        return start
    }
}

extension Debt {
    /// Oldest first.
    var chronological: [DebtEntry] {
        entries.sorted { ($0.date, $0.createdAt) < ($1.date, $1.createdAt) }
    }

    /// Entries of the loan still open, oldest first; empty when settled.
    var openEntries: [DebtEntry] {
        guard !isSettled else { return [] }
        let all = chronological
        let start = DebtMath.openLoanStart(all.map { ($0.kind, $0.amount) }) ?? 0
        return Array(all[start...])
    }

    var openSince: Date { openEntries.first?.date ?? createdAt }

    /// The account last used with this person, else the app's last-used one.
    func usualAccountID(among accounts: [Account]) -> UUID? {
        let known = Set(accounts.map(\.id))
        if let recent = chronological.reversed().compactMap({ $0.account?.id }).first(where: known.contains) { return recent }
        return Self.lastUsedAccountID(among: accounts)
    }

    static func lastUsedAccountID(among accounts: [Account]) -> UUID? {
        let stored = UserDefaults.standard.string(forKey: "lastUsedAccountID").flatMap { UUID(uuidString: $0) }
        return accounts.first { $0.id == stored }?.id ?? accounts.first?.id
    }
}
