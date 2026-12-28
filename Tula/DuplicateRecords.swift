import Foundation
import SwiftData

/// Removes extra copies of an expense or transfer that share one id. Two copies came from two
/// recurring passes racing before either saved (fixed in RecurringEngine.generateMissing), and they
/// crash any code that keys a dictionary by id.
///
/// The removal runs under sync's author, whose writes are never pushed (CloudSyncCenter.ingestHistory
/// skips them), so it can't send a delete for the id the kept copy still uses.
enum DuplicateRecords {
    /// How many copies were removed.
    @discardableResult
    nonisolated static func removeSharedIDs(in container: ModelContainer) -> Int {
        let context = ModelContext(container)
        context.author = CloudSyncCenter.author
        context.autosaveEnabled = false
        let removed = removeCopies(Expense.self, id: \.id, in: context, keepFirst: expenseOrder)
            + removeCopies(Transfer.self, id: \.id, in: context, keepFirst: { $0.createdAt < $1.createdAt })
        if removed > 0 { context.safeSave() }
        return removed
    }

    /// The copy the person did more with comes first: a receipt, items, a review; else the older one.
    nonisolated private static func expenseOrder(_ a: Expense, _ b: Expense) -> Bool {
        func score(_ e: Expense) -> Int {
            (e.receiptImageData != nil ? 4 : 0) + (e.items.isEmpty ? 0 : 2) + (e.reviewedAt != nil ? 1 : 0)
        }
        let (sa, sb) = (score(a), score(b))
        return sa != sb ? sa > sb : a.createdAt < b.createdAt
    }

    nonisolated private static func removeCopies<T: PersistentModel>(_ type: T.Type, id: KeyPath<T, UUID>, in context: ModelContext,
                                                                    keepFirst: (T, T) -> Bool) -> Int {
        var descriptor = FetchDescriptor<T>()
        descriptor.propertiesToFetch = [id]
        guard let all = try? context.fetch(descriptor) else { return 0 }
        var byID: [UUID: [T]] = [:]
        for model in all { byID[model[keyPath: id], default: []].append(model) }
        var removed = 0
        for copies in byID.values where copies.count > 1 {
            for extra in copies.sorted(by: keepFirst).dropFirst() {
                context.delete(extra)
                removed += 1
            }
        }
        return removed
    }
}
