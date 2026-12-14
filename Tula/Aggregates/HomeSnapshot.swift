//
//  HomeSnapshot.swift
//  Tula
//
//  Every number and list Home derives from expenses, computed in one pass
//  over the spending index off the main thread. Totals include private
//  spend (it counts in monthly totals); anything itemised or named
//  (categories, merchants, recent rows, review count) uses visible spend
//  only, exactly as before.
//

import Foundation

nonisolated struct HomeSnapshot: Sendable, Equatable {
    struct Inputs: Hashable, Sendable {
        var today: Date
        var month: DateInterval
        /// Last month from its start up to the same day-of-month as today,
        /// for a like-for-like comparison. Nil in the first month of data
        /// arithmetic edge cases.
        var lastMonthComparable: DateInterval?
        var revealed: Bool
        var noSpendDays: Set<String>
    }

    struct Day: Sendable, Equatable {
        var day: Date
        var total: Double
    }

    var totalThisMonth: Double = 0
    var totalToday: Double = 0
    /// Visible expenses today, for "· 3 transactions".
    var todayVisibleCount = 0
    /// Visible spend this month by category.
    var monthByCategory: [UUID: Double] = [:]
    /// All spend in the comparable window last month.
    var lastMonthComparableTotal: Double = 0
    /// Visible spend in that window by category.
    var lastMonthByCategory: [UUID: Double] = [:]
    /// Seven trailing days ending today, oldest first.
    var last7Days: [Day] = []
    /// Visible expenses still in the review queue (see `ExpenseReviewPolicy`).
    var reviewCount = 0
    var firstVisibleDate: Date?
    /// Newest visible expenses, for the Recent list.
    var recentIDs: [UUID] = []
    /// Most-used visible merchant names, for voice recognition hints.
    var frequentMerchants: [String] = []
    /// From yesterday on (future-dated included), for "already logged"
    /// checks against upcoming recurring payments.
    var nearRecords: [ExpenseRecord] = []
    var loggingStreak = 0
    var hasAnyExpense = false

    static let recentLimit = 5
    static let merchantLimit = 50

    var topCategoryID: UUID? {
        monthByCategory.max { $0.value < $1.value }?.key
    }

    /// `records` newest first, as the spending index keeps them.
    static func make(records: [ExpenseRecord], inputs: Inputs,
                     calendar: Calendar = .current) -> Self {
        var snapshot = Self()
        snapshot.hasAnyExpense = !records.isEmpty

        let today = inputs.today
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        let weekStart = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let nearStart = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        var weekTotals = [Double](repeating: 0, count: 7)
        var merchantCounts: [String: Int] = [:]
        var dates: [Date] = []
        dates.reserveCapacity(records.count)

        for record in records {
            let visible = !record.isHidden(revealed: inputs.revealed)
            let date = record.date
            dates.append(date)

            if date >= inputs.month.start && date < inputs.month.end {
                snapshot.totalThisMonth += record.amount
                if visible, let categoryID = record.categoryID {
                    snapshot.monthByCategory[categoryID, default: 0] += record.amount
                }
            }
            if date >= today && date < tomorrow {
                snapshot.totalToday += record.amount
            }
            if date >= weekStart && date < tomorrow,
               let offset = calendar.dateComponents([.day], from: weekStart, to: calendar.startOfDay(for: date)).day,
               weekTotals.indices.contains(offset) {
                weekTotals[offset] += record.amount
            }
            if let window = inputs.lastMonthComparable,
               date >= window.start && date < window.end {
                snapshot.lastMonthComparableTotal += record.amount
                if visible, let categoryID = record.categoryID {
                    snapshot.lastMonthByCategory[categoryID, default: 0] += record.amount
                }
            }
            if date >= nearStart {
                snapshot.nearRecords.append(record)
            }

            guard visible else { continue }
            if date >= today && date < tomorrow { snapshot.todayVisibleCount += 1 }
            if let since = record.reviewPendingSince,
               ExpenseReviewPolicy.needsReview(hasCategory: false, reviewedAt: nil,
                                               createdAt: since, now: today) {
                snapshot.reviewCount += 1
            }
            if snapshot.recentIDs.count < recentLimit { snapshot.recentIDs.append(record.id) }
            if snapshot.firstVisibleDate.map({ date < $0 }) ?? true {
                snapshot.firstVisibleDate = date
            }
            if let merchant = record.merchant?.trimmingCharacters(in: .whitespacesAndNewlines),
               !merchant.isEmpty {
                merchantCounts[merchant, default: 0] += 1
            }
        }

        snapshot.last7Days = weekTotals.enumerated().map { offset, total in
            Day(day: calendar.date(byAdding: .day, value: offset, to: weekStart) ?? weekStart, total: total)
        }
        snapshot.frequentMerchants = merchantCounts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(merchantLimit)
            .map(\.key)
        snapshot.loggingStreak = LoggingStreak.current(
            dates: dates, noSpendDays: inputs.noSpendDays, now: today, calendar: calendar
        )
        return snapshot
    }
}
