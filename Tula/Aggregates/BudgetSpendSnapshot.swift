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
        /// Today and the current week, for "safe to spend today" and the
        /// week strip. Optional so callers that don't show them can skip.
        var today: DateInterval? = nil
        var week: DateInterval? = nil
    }

    /// What leads this month's spend, for the summary card.
    enum TopKey: Hashable, Sendable {
        case category(UUID)
        case uncategorized
        case hidden
    }

    var spentByBudget: [UUID: Double] = [:]
    /// Of that spend, what's waiting to be paid back (still counted as spending).
    var waitingByBudget: [UUID: Double] = [:]
    var monthTotal: Double = 0
    var lastMonthTotal: Double = 0
    var todayTotal: Double = 0
    /// Spend per day of the current week, first day first.
    var weekTotals: [Double] = []
    var top: (key: TopKey, amount: Double)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.spentByBudget == rhs.spentByBudget
            && lhs.waitingByBudget == rhs.waitingByBudget
            && lhs.monthTotal == rhs.monthTotal
            && lhs.lastMonthTotal == rhs.lastMonthTotal
            && lhs.todayTotal == rhs.todayTotal
            && lhs.weekTotals == rhs.weekTotals
            && lhs.top?.key == rhs.top?.key
            && lhs.top?.amount == rhs.top?.amount
    }

    @MainActor
    func spent(_ budget: Budget) -> Double {
        spentByBudget[budget.id] ?? 0
    }

    @MainActor
    func waiting(_ budget: Budget) -> Double {
        waitingByBudget[budget.id] ?? 0
    }

    static func make(records: [ExpenseRecord], inputs: Inputs) -> Self {
        var snapshot = Self()
        var monthByKey: [TopKey: Double] = [:]
        for spec in inputs.specs {
            snapshot.spentByBudget[spec.id] = 0
        }
        if inputs.week != nil { snapshot.weekTotals = [Double](repeating: 0, count: 7) }
        for record in records {
            if let today = inputs.today, record.date >= today.start, record.date < today.end {
                snapshot.todayTotal += record.amount
            }
            if let week = inputs.week, record.date >= week.start, record.date < week.end {
                let calendar = Calendar.current
                if let day = calendar.dateComponents([.day], from: week.start, to: calendar.startOfDay(for: record.date)).day,
                   snapshot.weekTotals.indices.contains(day) {
                    snapshot.weekTotals[day] += record.amount
                }
            }
            for spec in inputs.specs where spec.counts(record) {
                snapshot.spentByBudget[spec.id, default: 0] += record.amount
                if record.awaiting > 0 { snapshot.waitingByBudget[spec.id, default: 0] += record.awaiting }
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
}
