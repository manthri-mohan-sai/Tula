//
//  AccountsSnapshot.swift
//  Tula
//
//  Expense-side figures for the Accounts screen, from the spending index
//  off the main thread. Totals count every expense on the account (private
//  and vault included, as `Account.derivedBalance` does); the recent rows
//  are visible expenses only. Transfers and adjustments are few and stay on
//  the models.
//

import Foundation

nonisolated struct AccountsSnapshot: Sendable, Equatable {
    struct Inputs: Hashable, Sendable {
        var month: DateInterval
        /// Last month from its 1st to the same day as today, for a fair comparison.
        var previousMonthToDate: DateInterval
        var previousMonth: DateInterval
        var revealed: Bool
    }

    var expenseTotal: [UUID: Double] = [:]
    var monthSpent: [UUID: Double] = [:]
    var monthCount: [UUID: Int] = [:]
    /// Everything spent this month, with or without an account: the same total Home shows.
    var monthTotal: Double = 0
    var lastMonthSpent: [UUID: Double] = [:]
    var lastMonthSpentToDate: [UUID: Double] = [:]
    var lastExpenseDate: [UUID: Date] = [:]
    /// This month's newest visible expenses per account.
    var recentIDs: [UUID: [UUID]] = [:]

    static let recentLimit = 4

    /// `records` newest first, as the spending index keeps them.
    static func make(records: [ExpenseRecord], inputs: Inputs) -> Self {
        var snapshot = Self()
        for record in records {
            let isThisMonth = record.date >= inputs.month.start && record.date < inputs.month.end
            if isThisMonth { snapshot.monthTotal += record.amount }
            // What left the account, less money that came back into one.
            if let refundAccount = record.refundAccountID { snapshot.expenseTotal[refundAccount, default: 0] -= record.refundIn }
            guard let accountID = record.accountID else { continue }
            snapshot.expenseTotal[accountID, default: 0] += record.paid
            if isThisMonth {
                snapshot.monthSpent[accountID, default: 0] += record.amount
                snapshot.monthCount[accountID, default: 0] += 1
            } else if record.date >= inputs.previousMonth.start && record.date < inputs.previousMonth.end {
                snapshot.lastMonthSpent[accountID, default: 0] += record.amount
                if record.date < inputs.previousMonthToDate.end {
                    snapshot.lastMonthSpentToDate[accountID, default: 0] += record.amount
                }
            }
            if snapshot.lastExpenseDate[accountID].map({ record.date > $0 }) ?? true {
                snapshot.lastExpenseDate[accountID] = record.date
            }
            if isThisMonth, !record.isHidden(revealed: inputs.revealed),
               snapshot.recentIDs[accountID, default: []].count < recentLimit {
                snapshot.recentIDs[accountID, default: []].append(record.id)
            }
        }
        return snapshot
    }
}
