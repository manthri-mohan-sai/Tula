//
//  SpendingIndex.swift
//  Tula
//
//  Value copy of every expense for aggregation off the main thread.
//
//  Why: screens used to recompute totals inside `body`, re-filtering every
//  expense several times per render. Now screens derive their numbers from
//  these Sendable records in background tasks (see `SnapshotRunner`).
//
//  Keeping the copy current without walking the table on the main thread:
//  - Full loads (launch, saves from other contexts or the share extension,
//    large batches) run on a background ModelContext. They read saved data,
//    which at those moments is all the data there is.
//  - Saves from the main context update only the expenses the save lists
//    (`ModelContext.didSave`), on the main actor: microseconds, not a scan.
//  - Private/vault rule changes recompute the privacy flags from the
//    records themselves, without touching the store.
//
//  Correctness ("never show wrong numbers"): `version` moves the moment a
//  change is seen; `builtVersion` catches up when `records` reflect it.
//  Screens treat a snapshot built for an older version as absent
//  (placeholders, not old totals). Every screen that edits expenses saves
//  explicitly, so the index never waits on autosave.
//

import Foundation
import os
import Observation
import SwiftData
import SwiftUI

/// A part of an expense counted under one category and subcategory. A bill's
/// items each count where they were sorted, sharing the paid amount in
/// proportion to their prices, so tax, discount and rounding spread with them.
nonisolated struct CategoryShare: Sendable, Hashable {
    var categoryID: UUID?
    var subcategory: String?
    var amount: Double

    /// The expense's parts: by item when every item has a price, else all of
    /// it under the expense's category. Items not yet sorted are sorted by
    /// keyword within the bill's category.
    static func split(_ expense: Expense) -> [CategoryShare] {
        let spend = expense.spendAmount
        let parts = rawSplit(expense)
        // Money coming back shrinks every part alike.
        guard spend != expense.amount, expense.amount > 0 else { return parts }
        let scale = spend / expense.amount
        return parts.map { CategoryShare(categoryID: $0.categoryID, subcategory: $0.subcategory, amount: $0.amount * scale) }
    }

    private static func rawSplit(_ expense: Expense) -> [CategoryShare] {
        let bill = expense.category
        let items = expense.items
        let prices = items.map { $0.price ?? 0 }
        let sum = prices.reduce(0, +)
        guard !items.isEmpty, sum > 0, prices.allSatisfy({ $0 > 0 }) else {
            return [CategoryShare(categoryID: bill?.id, subcategory: nil, amount: expense.amount)]
        }
        var merged: [String: CategoryShare] = [:]
        var order: [String] = []
        for (item, price) in zip(items, prices) {
            let category = item.categoryID ?? bill?.id
            let subcategory = item.subcategory ?? (item.categoryID == nil
                ? ItemTaxonomy.classify(item.name, billCategory: bill?.name, available: [])?.subcategory
                : nil)
            let key = "\(category?.uuidString ?? "")|\(subcategory ?? "")"
            if merged[key] == nil { order.append(key) }
            merged[key, default: CategoryShare(categoryID: category, subcategory: subcategory, amount: 0)].amount += expense.amount * price / sum
        }
        return order.compactMap { merged[$0] }
    }
}

nonisolated struct ExpenseRecord: Sendable, Hashable {
    let id: UUID
    let amount: Double
    let date: Date
    let categoryID: UUID?
    let accountID: UUID?
    let merchant: String?
    /// When it was entered, as opposed to the day it's for.
    var createdAt: Date? = nil
    /// Private by any rule: the expense, its category, its merchant.
    var isPrivate: Bool
    /// In a vault account: never itemised in main screens.
    var inVault: Bool
    var note: String? = nil
    /// The expense's own private flag, so `isPrivate` can be recomputed
    /// when the rules change.
    var isFlagged: Bool = false
    /// `createdAt` while uncategorised and not yet accepted from review,
    /// else nil. The review window is applied when counting, against the
    /// snapshot's clock, so an item ages out without being re-indexed.
    var reviewPendingSince: Date? = nil
    /// Where the amount counts, by category and subcategory; empty means all
    /// of it under `categoryID`.
    var shares: [CategoryShare] = []
    /// `amount` is what counts as spending (the bill less money coming back);
    /// this is what left the account, when different.
    var paidAmount: Double? = nil
    /// Money that came back into an account for this bill.
    var refundAccountID: UUID? = nil
    var refundIn: Double = 0
    /// Marked as coming back and not back yet: the amount waiting.
    var awaiting: Double = 0

    var paid: Double { paidAmount ?? amount }

    /// Itemised in main screens? Mirrors `PrivacySession.isHiddenFromMainViews`.
    func isHidden(revealed: Bool) -> Bool {
        inVault || (!revealed && isPrivate)
    }

    init(id: UUID, amount: Double, date: Date, categoryID: UUID?, accountID: UUID?,
         merchant: String?, isPrivate: Bool, inVault: Bool, note: String? = nil,
         isFlagged: Bool = false, reviewPendingSince: Date? = nil) {
        self.id = id
        self.amount = amount
        self.date = date
        self.categoryID = categoryID
        self.accountID = accountID
        self.merchant = merchant
        self.isPrivate = isPrivate
        self.inVault = inVault
        self.note = note
        self.isFlagged = isFlagged
        self.reviewPendingSince = reviewPendingSince
    }

    init(_ expense: Expense, scope: PrivacyScope) {
        let categoryID = expense.category?.id
        let accountID = expense.account?.id
        self.init(
            id: expense.id,
            amount: expense.spendAmount,
            date: expense.date,
            categoryID: categoryID,
            accountID: accountID,
            merchant: expense.merchant,
            isPrivate: scope.isPrivate(flagged: expense.isPrivate, categoryID: categoryID,
                                       accountID: accountID, merchant: expense.merchant),
            inVault: expense.account?.isVault ?? false,
            note: expense.note,
            isFlagged: expense.isPrivate,
            reviewPendingSince: categoryID == nil && expense.reviewedAt == nil
                ? expense.createdAt : nil
        )
        createdAt = expense.createdAt
        shares = CategoryShare.split(expense)
        if expense.reimburseKind != nil {
            paidAmount = expense.amount
            if let inflow = expense.refundInflow { refundAccountID = inflow.accountID; refundIn = inflow.amount }
            if expense.isAwaitingReimbursement { awaiting = expense.reimburseExpectedAmount }
        }
    }

    /// Where the amount counts: `shares`, or all of it under the expense's category.
    var categoryShares: [CategoryShare] {
        shares.isEmpty ? [CategoryShare(categoryID: categoryID, subcategory: nil, amount: amount)] : shares
    }

    /// Same record under new private/vault rules.
    func applying(_ scope: PrivacyScope) -> ExpenseRecord {
        var copy = self
        copy.isPrivate = scope.isPrivate(flagged: isFlagged, categoryID: categoryID,
                                         accountID: accountID, merchant: merchant)
        copy.inVault = accountID.map(scope.vaultAccountIDs.contains) ?? false
        return copy
    }
}

/// Instruments › Points of Interest shows each load, update and snapshot as
/// an interval, so their cost can be read at any data size.
nonisolated let aggregatesSignposter = OSSignposter(subsystem: "com.app.Tula", category: .pointsOfInterest)

@MainActor
@Observable
final class SpendingIndex {
    static let shared = SpendingIndex()

    /// Newest first.
    private(set) var records: [ExpenseRecord] = []
    /// Bumped as soon as a change is seen; `builtVersion` catches up when
    /// `records` reflect it.
    private(set) var version = 0
    private(set) var builtVersion = -1

    var isCurrent: Bool { builtVersion == version }

    /// The records without registering an observation: for one-off reads
    /// (setting up a form) that must not make the caller's view redraw on
    /// every later change to the index.
    var untrackedRecords: [ExpenseRecord] { _records }

    /// A save touching more expenses than this reloads in the background
    /// instead of updating one by one on the main actor.
    private static let incrementalLimit = 200

    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private var modelIDs: [PersistentIdentifier: UUID] = [:]
    @ObservationIgnored private var fullLoad: Task<Void, Never>?
    @ObservationIgnored private var saveObserver: NSObjectProtocol?

    private init() {}

    /// Starts the index for the app's container. Idempotent.
    func attach(_ container: ModelContainer) {
        guard self.container == nil else { return }
        self.container = container
        saveObserver = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave, object: nil, queue: .main
        ) { [weak self] note in
            // Delivered on the main queue.
            MainActor.assumeIsolated {
                self?.saved(SaveChanges(note),
                            fromMainContext: (note.object as? ModelContext) === container.mainContext)
            }
        }
        trackScope()
        reloadAll()
    }

    /// Rebuilds from the store on a background context. For launch, saves
    /// made elsewhere (other contexts, the share extension) and big batches.
    func reloadAll() {
        guard let container else { return }
        version += 1
        let target = version
        let scope = PrivacySession.shared.scope
        fullLoad?.cancel()
        fullLoad = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                Self.load(container, scope: scope)
            }.value
            guard let self, !Task.isCancelled, target == self.version else { return }
            self.records = loaded.records
            self.modelIDs = loaded.modelIDs
            self.builtVersion = target
            self.fullLoad = nil
        }
    }

    nonisolated private static func load(
        _ container: ModelContainer, scope: PrivacyScope
    ) -> (records: [ExpenseRecord], modelIDs: [PersistentIdentifier: UUID]) {
        let signpost = aggregatesSignposter.beginInterval("Index load", id: aggregatesSignposter.makeSignpostID())
        defer { aggregatesSignposter.endInterval("Index load", signpost) }
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        let expenses = (try? context.fetch(descriptor)) ?? []
        var modelIDs: [PersistentIdentifier: UUID] = [:]
        modelIDs.reserveCapacity(expenses.count)
        let records = expenses.map { expense in
            modelIDs[expense.persistentModelID] = expense.id
            return ExpenseRecord(expense, scope: scope)
        }
        return (records, modelIDs)
    }

    // MARK: Saves

    /// Expense identifiers a save inserted, updated or deleted. Nil lists
    /// mean the notification didn't say, which forces a full reload.
    private struct SaveChanges {
        var changed: [PersistentIdentifier]?
        var deleted: [PersistentIdentifier]?

        init(_ note: Notification) {
            let info = note.userInfo ?? [:]
            func ids(_ key: ModelContext.NotificationKey) -> [PersistentIdentifier]? {
                (info[key.rawValue] as? [PersistentIdentifier])?.filter { $0.entityName == Self.entity }
            }
            let inserted = ids(.insertedIdentifiers)
            let updated = ids(.updatedIdentifiers)
            let deleted = ids(.deletedIdentifiers)
            if inserted == nil && updated == nil && deleted == nil {
                changed = nil
                self.deleted = nil
            } else {
                changed = (inserted ?? []) + (updated ?? [])
                self.deleted = deleted ?? []
            }
        }

        static let entity = String(describing: Expense.self)
    }

    private func saved(_ changes: SaveChanges, fromMainContext: Bool) {
        guard let container else { return }
        guard let changed = changes.changed, let deleted = changes.deleted else {
            reloadAll()
            return
        }
        guard !changed.isEmpty || !deleted.isEmpty else { return }
        // Other contexts' objects may be stale in the main context; a load
        // in flight would be overwritten. Both reload from the store.
        guard fromMainContext, fullLoad == nil,
              changed.count + deleted.count <= Self.incrementalLimit else {
            reloadAll()
            return
        }

        let signpost = aggregatesSignposter.beginInterval("Index update", id: aggregatesSignposter.makeSignpostID(), "\(changed.count + deleted.count) changes")
        defer { aggregatesSignposter.endInterval("Index update", signpost) }

        version += 1
        let scope = PrivacySession.shared.scope
        var removedIDs = Set(deleted.compactMap { modelIDs.removeValue(forKey: $0) })
        var updated: [ExpenseRecord] = []
        for modelID in changed {
            guard let expense = container.mainContext.model(for: modelID) as? Expense,
                  !expense.isDeleted else { continue }
            if let previous = modelIDs[modelID] { removedIDs.insert(previous) }
            modelIDs[modelID] = expense.id
            removedIDs.insert(expense.id)
            updated.append(ExpenseRecord(expense, scope: scope))
        }
        var next = removedIDs.isEmpty ? records : records.filter { !removedIDs.contains($0.id) }
        for record in updated {
            next.insert(record, at: Self.insertionIndex(for: record.date, in: next))
        }
        records = next
        builtVersion = version
    }

    /// First position whose date is older than `date` (records are newest
    /// first).
    private static func insertionIndex(for date: Date, in records: [ExpenseRecord]) -> Int {
        var low = 0
        var high = records.count
        while low < high {
            let mid = (low + high) / 2
            if records[mid].date > date { low = mid + 1 } else { high = mid }
        }
        return low
    }

    // MARK: Privacy rules

    private func trackScope() {
        withObservationTracking {
            _ = PrivacySession.shared.scope
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.scopeChanged()
                self?.trackScope()
            }
        }
    }

    private func scopeChanged() {
        version += 1
        // A load in flight read the old rules; restart it.
        if fullLoad != nil {
            reloadAll()
            return
        }
        let scope = PrivacySession.shared.scope
        records = records.map { $0.applying(scope) }
        builtVersion = version
    }
}

/// Starts the index with the app's container. Placed once in the root view.
struct SpendingIndexFeeder: View {
    @Environment(\.modelContext) private var context

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear { SpendingIndex.shared.attach(context.container) }
    }
}

/// Runs `make` off the main thread for the index's current records and
/// returns the result only if the data did not change meanwhile.
@MainActor
enum SnapshotRunner {
    static func compute<Snapshot: Sendable>(
        _ make: @escaping @Sendable ([ExpenseRecord]) -> Snapshot
    ) async -> (version: Int, snapshot: Snapshot)? {
        let index = SpendingIndex.shared
        guard index.isCurrent else { return nil }
        let version = index.version
        let records = index.records
        let snapshot = await Task.detached(priority: .userInitiated) {
            let signpost = aggregatesSignposter.beginInterval("Snapshot", id: aggregatesSignposter.makeSignpostID(), "\(String(describing: Snapshot.self), privacy: .public)")
            defer { aggregatesSignposter.endInterval("Snapshot", signpost) }
            return make(records)
        }.value
        guard index.version == version else { return nil }
        return (version, snapshot)
    }
}
