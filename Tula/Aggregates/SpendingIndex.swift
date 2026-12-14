//
//  SpendingIndex.swift
//  Tula
//
//  Value copy of every expense for aggregation off the main thread.
//
//  Why: Stats, Budgets and Home used to recompute totals inside `body`,
//  re-filtering every expense several times per render (the chart alone
//  scanned the period once per day). Tab switches re-render, so every
//  switch stuttered. Now SwiftData is read once per change, on the main
//  actor (models are main-actor bound), into Sendable records; screens
//  derive their numbers from those records in background tasks.
//
//  Correctness ("never show wrong numbers"): `version` moves the moment a
//  change is seen, before the rebuild finishes. Screens key their snapshot
//  on `version` and treat a snapshot built for an older version as absent
//  (placeholders, not old totals). Changes are seen through:
//  - inserts and deletes: the feeder view's @Query result changes;
//  - edits to any field a total depends on: Observation tracking on those
//    model properties;
//  - private/vault rules: Observation on PrivacySession.scope.
//

import Foundation
import os
import Observation
import SwiftData
import SwiftUI

nonisolated struct ExpenseRecord: Sendable, Hashable {
    let id: UUID
    let amount: Double
    let date: Date
    let categoryID: UUID?
    let accountID: UUID?
    let merchant: String?
    /// Private by any rule: the expense, its category, its merchant.
    let isPrivate: Bool
    /// In a vault account: never itemised in main screens.
    let inVault: Bool
    var note: String? = nil

    /// Itemised in main screens? Mirrors `PrivacySession.isHiddenFromMainViews`.
    func isHidden(revealed: Bool) -> Bool {
        inVault || (!revealed && isPrivate)
    }
}

/// Instruments › Points of Interest shows each rebuild and snapshot as an
/// interval, so their cost can be read at any data size.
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

    @ObservationIgnored private var pendingRebuild: Task<Void, Never>?
    @ObservationIgnored private var source: [Expense] = []

    private init() {}

    /// Called by `SpendingIndexFeeder` whenever the set of expenses changes.
    func expensesChanged(_ expenses: [Expense]) {
        source = expenses
        invalidate()
    }

    private func invalidate() {
        version += 1
        // Coalesce bursts (a multi-expense save, an import) into one rebuild
        // on the next main-actor turn.
        pendingRebuild?.cancel()
        pendingRebuild = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled else { return }
            self.rebuild()
        }
    }

    private func rebuild() {
        let signpost = aggregatesSignposter.beginInterval("Index rebuild", id: aggregatesSignposter.makeSignpostID(), "\(self.source.count) expenses")
        defer { aggregatesSignposter.endInterval("Index rebuild", signpost) }
        let target = version
        let built = withObservationTracking {
            let scope = PrivacySession.shared.scope
            return source.map { expense in
                ExpenseRecord(
                    id: expense.id,
                    amount: expense.amount,
                    date: expense.date,
                    categoryID: expense.category?.id,
                    accountID: expense.account?.id,
                    merchant: expense.merchant,
                    isPrivate: scope.isPrivate(expense),
                    inVault: expense.account?.isVault ?? false,
                    note: expense.note
                )
            }
        } onChange: { [weak self] in
            // Fires once, off any thread, when a tracked property changes.
            Task { @MainActor in self?.invalidate() }
        }
        guard target == version else { return } // a newer change is pending
        records = built
        builtVersion = target
    }
}

/// Feeds the index from one app-wide @Query. Placed once in the root view.
struct SpendingIndexFeeder: View {
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: expenses.map(\.persistentModelID), initial: true) { _, _ in
                SpendingIndex.shared.expensesChanged(expenses)
            }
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
