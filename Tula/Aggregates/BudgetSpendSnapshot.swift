//
//  BudgetSpendSnapshot.swift
//  Tula
//
//  Every number the Budgets screen shows, computed in one pass over the
//  spending index off the main thread. Same rules as `Budget.spent(in:)`:
//  current period window, category match (Overall counts everything), vault
//  budgets count vault spend only, private spend counts.
//

import Foundation

/// A budget reduced to what its spend depends on.
nonisolated struct BudgetSpec: Sendable, Hashable {
    let id: UUID
    let categoryID: UUID?
    let isVault: Bool
    let start: Date
    let end: Date

    func counts(_ record: ExpenseRecord) -> Bool {
        record.date >= start && record.date < end
            && (!isVault || record.inVault)
            && (categoryID == nil || record.categoryID == categoryID)
    }
}

nonisolated struct BudgetSpendSnapshot: Sendable, Equatable {
    struct Inputs: Hashable, Sendable {
        var specs: [BudgetSpec]
        var month: DateInterval
        var lastMonth: DateInterval
        var revealed: Bool
    }

    /// What leads this month's spend, for the summary card.
    enum TopKey: Hashable, Sendable {
        case category(UUID)
        case uncategorized
        case hidden
    }

    var spentByBudget: [UUID: Double] = [:]
    var monthTotal: Double = 0
    var lastMonthTotal: Double = 0
    var top: (key: TopKey, amount: Double)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.spentByBudget == rhs.spentByBudget
            && lhs.monthTotal == rhs.monthTotal
            && lhs.lastMonthTotal == rhs.lastMonthTotal
            && lhs.top?.key == rhs.top?.key
            && lhs.top?.amount == rhs.top?.amount
    }

    @MainActor
    func spent(_ budget: Budget) -> Double {
        spentByBudget[budget.id] ?? 0
    }

    static func make(records: [ExpenseRecord], inputs: Inputs) -> Self {
        var snapshot = Self()
        var monthByKey: [TopKey: Double] = [:]
        for spec in inputs.specs {
            snapshot.spentByBudget[spec.id] = 0
        }
        for record in records {
            for spec in inputs.specs where spec.counts(record) {
                snapshot.spentByBudget[spec.id, default: 0] += record.amount
            }
            if inputs.month.contains(record.date), record.date < inputs.month.end {
                snapshot.monthTotal += record.amount
                let key: TopKey
                if record.isHidden(revealed: inputs.revealed) {
                    key = .hidden
                } else if let categoryID = record.categoryID {
                    key = .category(categoryID)
                } else {
                    key = .uncategorized
                }
                monthByKey[key, default: 0] += record.amount
            } else if inputs.lastMonth.contains(record.date), record.date < inputs.lastMonth.end {
                snapshot.lastMonthTotal += record.amount
            }
        }
        snapshot.top = monthByKey.max { $0.value < $1.value }.map { ($0.key, $0.value) }
        return snapshot
    }
}

extension Budget {
    var spendSpec: BudgetSpec {
        let window = currentPeriodWindow()
        return BudgetSpec(id: id, categoryID: category?.id, isVault: isVault,
                          start: window.start, end: window.end)
    }

    func progress(spent: Double) -> Double {
        amount > 0 ? spent / amount : 0
    }

    func status(spent: Double) -> Status {
        let p = progress(spent: spent)
        if p > 1.0 { return .overBudget }
        if p >= 0.75 { return .warning }
        return .healthy
    }

    func pace(spent: Double, now: Date = .now) -> BudgetPace {
        let spentFrac = progress(spent: spent)
        if spentFrac > 1.0 { return .overBudget }
        let delta = spentFrac - elapsedFraction(now: now)
        if delta > 0.1 { return .overPace }
        if delta < -0.1 { return .underPace }
        return .onTrack
    }
}
