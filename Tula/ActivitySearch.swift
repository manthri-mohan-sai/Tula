import Foundation
import SwiftData

/// Activity search as a pure function over value snapshots, so it can run off the main actor.
/// Docs are built once per data change on main; each settled query scans them in the background.
nonisolated enum ActivitySearch {
    /// One item on a bill, ready to search.
    struct Item: Sendable, Equatable {
        let name: String
        let quantity: Int
        let price: Double?
        /// Its name, own category and subcategory, lowercased.
        let terms: [String]
    }

    /// The searchable text of one expense, lowercased up front.
    struct Doc: Sendable {
        let id: PersistentIdentifier
        let merchant: String?
        let note: String?
        let category: String?
        let account: String?
        let amount: Double
        let items: [Item]
    }

    struct Result: Sendable {
        /// Bills that match on their own fields or through an item.
        var matched: Set<PersistentIdentifier> = []
        /// Bills found only through their items.
        var itemOnly: Set<PersistentIdentifier> = []
        var items: [PersistentIdentifier: [Item]] = [:]
    }

    /// Changes whenever a category or account is added, removed or renamed. Part of the docs key, so a
    /// rename shows up in search at once instead of after the next expense change.
    static func namesToken(categories: [(id: UUID, name: String)], accounts: [(id: UUID, name: String)]) -> Int {
        var hasher = Hasher()
        hasher.combine(categories.count)
        for c in categories { hasher.combine(c.id); hasher.combine(c.name) }
        hasher.combine(accounts.count)
        for a in accounts { hasher.combine(a.id); hasher.combine(a.name) }
        return hasher.finalize()
    }

    /// How the search field's text is compared: trimmed and lowercased.
    static func normalize(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// `query` must already be normalized. Stops early (returning a partial result) when the
    /// calling task is cancelled; callers discard results from cancelled tasks.
    static func run(docs: [Doc], query: String) -> Result {
        var result = Result()
        guard !query.isEmpty else { return result }
        let amount = Double(query)
        for (offset, doc) in docs.enumerated() {
            if offset & 255 == 0, Task.isCancelled { break }
            let items = doc.items.filter { item in
                item.terms.contains { FuzzyMatcher.searchContains($0, query: query) }
            }
            let matchesBill = matchesBill(doc, query: query, amount: amount)
            guard matchesBill || !items.isEmpty else { continue }
            result.matched.insert(doc.id)
            if !matchesBill { result.itemOnly.insert(doc.id) }
            if !items.isEmpty { result.items[doc.id] = items }
        }
        return result
    }

    /// The bill itself, leaving its items aside.
    static func matchesBill(_ doc: Doc, query: String, amount: Double?) -> Bool {
        if let m = doc.merchant, FuzzyMatcher.searchContains(m, query: query) { return true }
        if let n = doc.note, FuzzyMatcher.searchContains(n, query: query) { return true }
        if let c = doc.category, FuzzyMatcher.searchContains(c, query: query) { return true }
        if let a = doc.account, FuzzyMatcher.searchContains(a, query: query) { return true }
        if let amount, abs(doc.amount - amount) < 0.01 { return true }
        return false
    }
}
