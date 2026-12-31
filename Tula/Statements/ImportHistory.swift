import Foundation

/// What earlier imports did, kept on this phone only: to undo one, and so that a payment that was left out, or deleted
/// afterwards, isn't offered again by the next statement that has it.
nonisolated struct ImportHistory: Codable, Sendable {
    struct Record: Codable, Identifiable, Sendable {
        struct Entry: Codable, Sendable {
            let key: String
            /// Nil when it was left out.
            let expense: UUID?
        }
        /// The balance the person had given last, and what the import changed about it.
        struct Correction: Codable, Sendable { let check: UUID, amount: Double }

        var id = UUID()
        var date = Date()
        var entries: [Entry]
        var correction: Correction?

        var added: [UUID] { entries.compactMap(\.expense) }
    }

    enum Past: Equatable, Sendable { case added(UUID), leftOut }

    /// The newest last.
    private(set) var records: [Record] = []

    /// Two years of a few accounts.
    private static let most = 100

    mutating func add(_ record: Record) { records = (records + [record]).suffix(Self.most) }
    mutating func remove(_ id: Record.ID) { records.removeAll { $0.id == id } }

    /// The same payment in any file of the same account.
    static func key(_ row: Statement.Row, reference: String?, account: String?) -> String {
        let day = Calendar.current.dateComponents([.year, .month, .day], from: row.date)
        let what = reference ?? String(row.text.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(60))
        return "\(account ?? "")|\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)|\(StatementMatcher.paise(row.amount))|\(what)"
    }

    /// What became of each payment the last time, each entry standing for one of them.
    /// - Parameter existing: the expenses that are still in Tula.
    func past(_ keys: [String], existing: Set<UUID>) -> [Past?] {
        var entries: [String: [Record.Entry]] = [:]
        for entry in records.reversed().flatMap(\.entries) where !entry.key.isEmpty { entries[entry.key, default: []].append(entry) }
        var next: [String: Int] = [:]
        return keys.map { key in
            let at = next[key, default: 0]
            guard let all = entries[key], at < all.count else { return nil }
            next[key] = at + 1
            guard let expense = all[at].expense, existing.contains(expense) else { return .leftOut }
            return .added(expense)
        }
    }

    // MARK: File

    private static var url: URL { URL.applicationSupportDirectory.appending(path: "import-history.json") }

    static func load() -> ImportHistory {
        (try? JSONDecoder().decode(ImportHistory.self, from: Data(contentsOf: url))) ?? ImportHistory()
    }

    func save() {
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.url, options: [.atomic, .completeFileProtection])
    }

    /// When everything in Tula is erased or replaced, what was imported before says nothing any more.
    static func erase() { try? FileManager.default.removeItem(at: url) }
}
