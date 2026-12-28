//
//  Subcategories.swift
//  Tula
//
//  A category's subcategories: the fixed ones from `ItemTaxonomy`, plus the
//  person's own, minus the ones they removed (their own deleted, or a
//  fixed one hidden). Both lists live on the category, so they sync and back
//  up with it. Android's `Subcategories.kt` follows the same rules.
//

import Foundation

nonisolated enum Subcategories {
    /// Longest name a person can give a subcategory.
    static let maxLength = 30
    /// How long a merge from two phones waits for review before it's kept as is.
    static let reviewWindow: TimeInterval = 30 * 24 * 3600

    struct Lists: Equatable, Sendable {
        var custom: [String]
        var removed: [String]
    }

    /// The fixed ones and the person's own together, in alphabetical order, without the
    /// removed ones. Sorted here, the one place every list reads from, so pickers, groups and
    /// editors all agree; matching doesn't depend on this order.
    static func effective(categoryName: String?, custom: [String], removed: [String]) -> [String] {
        let gone = Set(removed.map { $0.lowercased() })
        var seen = Set<String>()
        return sortedForDisplay((ItemTaxonomy.subcategories(of: categoryName) + custom).filter {
            let key = $0.lowercased()
            return !gone.contains(key) && seen.insert(key).inserted
        })
    }

    /// Alphabetical, ignoring case and accents, with "Other…" names last.
    static func sortedForDisplay(_ names: [String]) -> [String] {
        names.sorted { a, b in
            let (oa, ob) = (isOther(a), isOther(b))
            if oa != ob { return ob }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    private static func isOther(_ name: String) -> Bool {
        let n = name.lowercased()
        return n == "other" || n == "others" || n.hasPrefix("other ")
    }

    /// A typed name tidied: trimmed, single spaces, at most `maxLength`; nil when empty.
    static func clean(_ name: String) -> String? {
        let words = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let trimmed = String(words.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Two phones' lists combined: every name either added, less every name
    /// either removed (a removal wins). `conflict` names what each phone added
    /// that the other didn't have, when both did, for the person to review.
    static func merge(local: Lists, incoming: Lists) -> (merged: Lists, conflict: [String]) {
        func union(_ a: [String], _ b: [String]) -> [String] {
            var seen = Set<String>()
            return (a + b).filter { seen.insert($0.lowercased()).inserted }
        }
        let removed = union(local.removed, incoming.removed)
        let gone = Set(removed.map { $0.lowercased() })
        let custom = union(local.custom, incoming.custom).filter { !gone.contains($0.lowercased()) }
        func lower(_ list: [String]) -> Set<String> { Set(list.map { $0.lowercased() }) }
        let localOnly = local.custom.filter { !lower(incoming.custom).contains($0.lowercased()) && !lower(incoming.removed).contains($0.lowercased()) }
        let incomingOnly = incoming.custom.filter { !lower(local.custom).contains($0.lowercased()) && !lower(local.removed).contains($0.lowercased()) }
        let conflict = !localOnly.isEmpty && !incomingOnly.isEmpty ? localOnly + incomingOnly : []
        return (Lists(custom: custom, removed: removed), conflict)
    }
}

/// Subcategories that arrived from two phones at once, waiting for the person
/// to keep or remove them. Kept on this phone only; after `reviewWindow` the
/// merge stands without asking.
extension Category {
    /// Adds the person's own subcategory (bringing it back if it was removed).
    func addSubcategory(_ name: String) {
        guard let clean = Subcategories.clean(name) else { return }
        removedSubcategories.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        guard !subcategoryNames.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) else { return }
        customSubcategories.append(clean)
    }
}

nonisolated enum SubcategoryReview {
    private struct Entry: Codable { var names: [String]; var since: Date }
    private static let key = "subcategories.review"

    static func flag(_ categoryID: UUID, names: [String], now: Date = .now) {
        var all = load()
        var entry = all[categoryID.uuidString] ?? Entry(names: [], since: now)
        var seen = Set(entry.names.map { $0.lowercased() })
        entry.names += names.filter { seen.insert($0.lowercased()).inserted }
        all[categoryID.uuidString] = entry
        save(all)
    }

    /// Names to review for the category; nil when none, or the window has passed.
    static func pending(_ categoryID: UUID, now: Date = .now) -> [String]? {
        var all = load()
        guard let entry = all[categoryID.uuidString] else { return nil }
        if now.timeIntervalSince(entry.since) > Subcategories.reviewWindow {
            all[categoryID.uuidString] = nil
            save(all)
            return nil
        }
        return entry.names.isEmpty ? nil : entry.names
    }

    /// Categories with something to review, for a badge on the list.
    static func pendingIDs(now: Date = .now) -> Set<UUID> {
        Set(load().compactMap { key, entry in
            now.timeIntervalSince(entry.since) <= Subcategories.reviewWindow ? UUID(uuidString: key) : nil
        })
    }

    static func resolve(_ categoryID: UUID) {
        var all = load()
        all[categoryID.uuidString] = nil
        save(all)
    }

    private static func load() -> [String: Entry] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    private static func save(_ all: [String: Entry]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(all), forKey: key)
    }
}
