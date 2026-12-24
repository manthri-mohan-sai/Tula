//
//  StatsSnapshot.swift
//  Tula
//
//  Everything the Stats screen shows for one period, computed in one pass
//  over the period's records, off the main thread. Pure: same records and
//  inputs, same numbers. Totals, chart, calendar and weekday include
//  private spend (aggregates); category and merchant lists itemise only
//  what may be shown, with hidden spend as one private total.
//

import Foundation

nonisolated struct StatsSnapshot: Sendable, Equatable {
    struct Inputs: Hashable, Sendable {
        var range: DateInterval
        var previousRange: DateInterval
        var isCurrentPeriod: Bool
        /// `.day` buckets for week/month, `.month` for six months.
        var monthlyBuckets: Bool
        var revealed: Bool
        var now: Date
    }

    struct Merchant: Sendable, Equatable {
        var name: String
        var count: Int
        var amount: Double
    }

    var total: Double = 0
    var count = 0
    var previousTotal: Double = 0
    /// Previous period up to the same elapsed fraction (current period only).
    var comparablePreviousTotal: Double = 0
    var elapsedDays = 1
    /// Visible categories, largest first. Uncategorised spend is left out, as before.
    var categoryTotals: [(id: UUID, amount: Double)] = []
    /// Per visible category, its subcategories largest first; nil name is the
    /// part not sorted (or not itemised). Only categories with at least one
    /// named subcategory are listed.
    var subcategoryTotals: [UUID: [(name: String?, amount: Double)]] = [:]
    /// The previous period up to the same point (all of it when browsing a
    /// past period), per visible category and named subcategory: the change pills.
    var previousCategoryTotals: [UUID: Double] = [:]
    var previousSubcategoryTotals: [UUID: [String: Double]] = [:]
    var hiddenTotal: Double = 0
    var topMerchants: [Merchant] = []
    var chart: [(label: Date, total: Double)] = []
    var daily: [Date: Double] = [:]
    var weekdayTotals: [Int: Double] = [:]
    var weekdayCounts: [Int: Int] = [:]
    var biggestDay: (date: Date, amount: Double)?
    /// Six-month view: the visible category with the most spend in each
    /// month (nil inner value = uncategorised). Colours the bars.
    var topCategoryByMonth: [Date: UUID?] = [:]

    static func make(records: [ExpenseRecord], inputs: Inputs, calendar: Calendar = .current) -> StatsSnapshot {
        var s = StatsSnapshot()
        let range = inputs.range
        let previous = inputs.previousRange

        let totalSpan = range.end.timeIntervalSince(range.start)
        let fraction = inputs.isCurrentPeriod
            ? max(0, min(1, inputs.now.timeIntervalSince(range.start) / max(totalSpan, 1)))
            : 1
        let comparableCap = previous.start.addingTimeInterval(totalSpan * fraction)

        var byCategory: [UUID: Double] = [:]
        var bySubcategory: [UUID: [String?: Double]] = [:]
        var merchants: [String: Merchant] = [:]
        var monthCategory: [Date: [UUID?: Double]] = [:]

        for record in records {
            if record.date >= previous.start && record.date < previous.end {
                s.previousTotal += record.amount
                let comparable = record.date < comparableCap
                if comparable { s.comparablePreviousTotal += record.amount }
                if comparable || !inputs.isCurrentPeriod, !record.isHidden(revealed: inputs.revealed) {
                    for share in record.categoryShares {
                        guard let categoryID = share.categoryID else { continue }
                        s.previousCategoryTotals[categoryID, default: 0] += share.amount
                        if let name = share.subcategory {
                            s.previousSubcategoryTotals[categoryID, default: [:]][name, default: 0] += share.amount
                        }
                    }
                }
                continue
            }
            guard record.date >= range.start && record.date < range.end else { continue }

            s.total += record.amount
            s.count += 1
            let day = calendar.startOfDay(for: record.date)
            s.daily[day, default: 0] += record.amount
            let weekday = calendar.component(.weekday, from: record.date)
            s.weekdayTotals[weekday, default: 0] += record.amount
            s.weekdayCounts[weekday, default: 0] += 1

            if record.isHidden(revealed: inputs.revealed) {
                s.hiddenTotal += record.amount
                continue
            }
            for share in record.categoryShares {
                if let categoryID = share.categoryID {
                    byCategory[categoryID, default: 0] += share.amount
                    bySubcategory[categoryID, default: [:]][share.subcategory, default: 0] += share.amount
                }
                if inputs.monthlyBuckets, let month = calendar.dateInterval(of: .month, for: record.date)?.start {
                    monthCategory[month, default: [:]][share.categoryID, default: 0] += share.amount
                }
            }
            if let name = record.merchant, !name.isEmpty {
                merchants[name, default: Merchant(name: name, count: 0, amount: 0)].count += 1
                merchants[name]?.amount += record.amount
            }
        }
        if !inputs.isCurrentPeriod { s.comparablePreviousTotal = s.previousTotal }

        s.categoryTotals = byCategory
            .map { (id: $0.key, amount: $0.value) }
            .sorted { $0.amount > $1.amount }
        s.subcategoryTotals = bySubcategory
            .filter { $0.value.keys.contains { $0 != nil } }
            .mapValues { parts in
                parts.map { (name: $0.key, amount: $0.value) }
                    // Named ones largest first; the unsorted rest last.
                    .sorted { ($0.name == nil ? 1 : 0, -$0.amount) < ($1.name == nil ? 1 : 0, -$1.amount) }
            }
        s.topMerchants = Array(merchants.values.sorted { $0.amount > $1.amount }.prefix(5))
        s.topCategoryByMonth = monthCategory.mapValues { totals in
            totals.max { $0.value < $1.value }?.key ?? nil
        }
        s.biggestDay = s.daily.max { $0.value < $1.value }.map { (date: $0.key, amount: $0.value) }
        s.chart = buckets(range: range, monthly: inputs.monthlyBuckets, daily: s.daily, calendar: calendar)
        s.elapsedDays = elapsedDays(range: range, isCurrent: inputs.isCurrentPeriod, now: inputs.now, calendar: calendar)
        return s
    }

    /// Bucket totals from the per-day map: no second pass over records.
    private static func buckets(range: DateInterval, monthly: Bool, daily: [Date: Double], calendar: Calendar) -> [(label: Date, total: Double)] {
        let unit: Calendar.Component = monthly ? .month : .day
        var result: [(label: Date, total: Double)] = []
        var current = range.start
        while current < range.end {
            let next = calendar.date(byAdding: unit, value: 1, to: current) ?? range.end
            if monthly {
                let total = daily.reduce(0) { $1.key >= current && $1.key < next ? $0 + $1.value : $0 }
                result.append((current, total))
            } else {
                result.append((current, daily[calendar.startOfDay(for: current)] ?? 0))
            }
            current = next
        }
        return result
    }

    private static func elapsedDays(range: DateInterval, isCurrent: Bool, now: Date, calendar: Calendar) -> Int {
        let days = max(1, calendar.dateComponents([.day], from: range.start, to: range.end).day ?? 1)
        guard isCurrent else { return days }
        return min(days, max(1, (calendar.dateComponents([.day], from: range.start, to: now).day ?? 0) + 1))
    }

    static func == (lhs: StatsSnapshot, rhs: StatsSnapshot) -> Bool {
        lhs.total == rhs.total && lhs.count == rhs.count && lhs.previousTotal == rhs.previousTotal
            && lhs.comparablePreviousTotal == rhs.comparablePreviousTotal && lhs.hiddenTotal == rhs.hiddenTotal
            && lhs.daily == rhs.daily && lhs.topMerchants == rhs.topMerchants
            && lhs.categoryTotals.map(\.id) == rhs.categoryTotals.map(\.id)
            && lhs.categoryTotals.map(\.amount) == rhs.categoryTotals.map(\.amount)
            && lhs.subcategoryTotals.mapValues { $0.map(\.amount) } == rhs.subcategoryTotals.mapValues { $0.map(\.amount) }
            && lhs.previousCategoryTotals == rhs.previousCategoryTotals
            && lhs.previousSubcategoryTotals == rhs.previousSubcategoryTotals
    }
}
