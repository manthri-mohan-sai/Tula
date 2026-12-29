import Foundation
import SwiftUI

// MARK: - Change Formatting

/// Formats a fractional change (e.g. 0.32 → "32%", 2.5 → "2.5x") into a
/// compact, human-readable label. Percentages up to 100% read fine as-is;
/// above 100% we switch to a one-decimal multiplier ("2.5x" instead of
/// "250%") following Apple's Screen Time convention. Returns just the number
/// portion; callers add directional words ("above", "below") as needed.
func formatDeltaPercent(_ change: Double) -> String {
    let absChange = abs(change)
    let percent = Int((absChange * 100).rounded())
    if percent > 100 {
        let multiplier = (absChange * 10).rounded() / 10 // one decimal
        if multiplier == multiplier.rounded() {
            return "\(Int(multiplier))x" // drop trailing .0 → "3x"
        }
        return String(format: "%.1fx", multiplier)
    }
    return "\(percent)%"
}

// MARK: - Models

/// One actionable observation about the user's spending. Insights are
/// generated fresh on each view render based on the current data — no
/// caching, no stale state.
struct Insight: Identifiable {
    let id: String
    let kind: InsightKind
    let title: String
    let detail: String
    let icon: String
    let color: Color
    let priority: Int   // higher = more important; engine sorts by this
    var suggestion: RecurringSuggestion? = nil
    var categoryID: UUID? = nil
    var accountID: UUID? = nil
    /// Original merchant display name — used by merchantAutoRule so the
    /// confirmation sheet can reference the exact merchant string without
    /// fragile title-parsing.
    var merchantName: String? = nil
}

extension Insight {
    /// Home shows one tip at a time and only when the user can act on it.
    /// Reassurance ("Food on track", streaks, "you saved") stays in Stats
    /// and Budgets, where the user went looking for it.
    var isActionableOnHome: Bool {
        switch kind {
        case .cardDue, .categoryAlert, .recurringSuggestion, .anomaly, .merchantAutoRule, .bigSpender:
            return true
        case .budgetPacing:
            // Over pace (4) or over budget (5); "on track" is 2.
            return priority >= 4
        case .streak, .biggestToday, .todayTotal, .monthPace, .quietToday, .youSaved:
            return false
        }
    }

    /// Pattern-based tips are noise until there is history to compare
    /// against; a card due date is urgent from day one.
    var needsHistory: Bool { kind != .cardDue }
}

enum InsightKind {
    case streak
    case cardDue
    case categoryAlert
    case biggestToday
    case todayTotal
    case monthPace
    case quietToday
    case bigSpender
    case recurringSuggestion
    case youSaved
    case budgetPacing
    case anomaly
    case merchantAutoRule
}

// MARK: - Recurring Suggestion

struct RecurringSuggestion: Identifiable {
    let id = UUID()
    let merchant: String
    let frequency: RecurringFrequency
    let category: Category?
    let account: Account?
    let isVariable: Bool
    let lastAmount: Double
    let amountRange: (low: Double, high: Double)?
    let dayOfMonth: Int
}

// MARK: - Engine

enum InsightEngine {

    /// Returns insights ordered by priority (highest first). The view layer
    /// usually shows just the top one or a small carousel.
    static func generate(
        expenses: [Expense],
        accounts: [Account],
        currencyCode: String,
        recurringRules: [RecurringRule] = [],
        dailyBudget: Double? = nil,
        noSpendDays: Set<String> = []
    ) -> [Insight] {
        var insights: [Insight] = []

        let calendar = Calendar.current
        let now = Date.now

        // MARK: Today insights

        let todayStart = calendar.startOfDay(for: now)
        let todayExpenses = expenses.filter { calendar.isDate($0.date, inSameDayAs: now) }
        let todayTotal = todayExpenses.reduce(0) { $0 + $1.spendAmount }

        if todayExpenses.isEmpty {
            // Quiet day prompt — encourages logging habit
            insights.append(Insight(
                id: "quietToday",
                kind: .quietToday,
                title: "Quiet day so far",
                detail: "Tap Quick Log to capture today's spends.",
                icon: "leaf.fill",
                color: .green,
                priority: 2
            ))
        } else {
            // Today total
            insights.append(Insight(
                id: "todayTotal",
                kind: .todayTotal,
                title: Currency.format(todayTotal, code: currencyCode),
                detail: "Spent today across \(todayExpenses.count) transaction\(todayExpenses.count == 1 ? "" : "s").",
                icon: "sun.max.fill",
                color: .orange,
                priority: 3
            ))

            // Biggest single expense today
            if let biggest = todayExpenses.max(by: { $0.spendAmount < $1.spendAmount }),
               biggest.spendAmount >= todayTotal * 0.4,
               todayExpenses.count > 1 {
                let label = biggest.merchant ?? biggest.category?.name ?? "Top spend"
                insights.append(Insight(
                    id: "biggestToday",
                    kind: .biggestToday,
                    title: Currency.format(biggest.spendAmount, code: currencyCode),
                    detail: "Biggest today — \(label).",
                    icon: "flame.fill",
                    color: .red,
                    priority: 3
                ))
            }
        }

        // MARK: Under-budget streak

        let streak = computeUnderBudgetStreak(
            expenses: expenses, dailyBudget: dailyBudget,
            noSpendDays: noSpendDays, calendar: calendar, now: now
        )
        if streak >= 3 {
            insights.append(Insight(
                id: "streak",
                kind: .streak,
                title: "\(streak)-day streak",
                detail: underBudgetMessage(for: streak),
                icon: "leaf.fill",
                color: .green,
                priority: streak >= 7 ? 5 : 4
            ))
        }

        // MARK: Monthly pace

        if let monthStart = calendar.dateInterval(of: .month, for: now)?.start,
           let lastMonthStart = calendar.date(byAdding: .month, value: -1, to: monthStart) {

            let thisMonth = expenses.filter { $0.date >= monthStart }
            let thisTotal = thisMonth.reduce(0) { $0 + $1.spendAmount }

            // Fair comparison: same number of days elapsed.
            let day = calendar.component(.day, from: now)
            if let cap = calendar.date(byAdding: .day, value: day, to: lastMonthStart) {
                let lastWindow = expenses
                    .filter { $0.date >= lastMonthStart && $0.date < cap }
                    .reduce(0) { $0 + $1.spendAmount }

                if lastWindow > 0 && thisTotal > 0 {
                    let change = (thisTotal - lastWindow) / lastWindow
                    let percent = Int(abs(change * 100).rounded())

                    // Only show if meaningfully different
                    if percent >= 20 {
                        let isUp = change > 0
                        let label = formatDeltaPercent(change)
                        insights.append(Insight(
                            id: "monthPace",
                            kind: .monthPace,
                            title: "\(label) \(isUp ? "above" : "below") last month",
                            detail: "At this point in \(now.formatted(.dateTime.month(.wide))).",
                            icon: isUp ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill",
                            color: isUp ? .red : .green,
                            priority: percent >= 50 ? 4 : 2
                        ))
                    }
                }
            }
        }

        // MARK: Category spike (vs trailing-90-day baseline)

        if let monthStart = calendar.dateInterval(of: .month, for: now)?.start {
            let thisMonth = expenses.filter { $0.date >= monthStart }
            let thisMonthTotal = thisMonth.reduce(0) { $0 + $1.spendAmount }
            let categoryTotals = Dictionary(grouping: thisMonth) { $0.category?.id }
                .compactMapValues { exps -> (Category, Double)? in
                    guard let cat = exps.first?.category else { return nil }
                    return (cat, exps.reduce(0) { $0 + $1.spendAmount })
                }

            guard let trailingStart = calendar.date(byAdding: .day, value: -90, to: now) else {
                return prioritized(insights)
            }
            let trailing90 = expenses.filter { $0.date >= trailingStart && $0.date < monthStart }
            let trailingByCategory = Dictionary(grouping: trailing90) { $0.category?.id }

            for (catID, value) in categoryTotals {
                guard let catID else { continue }
                let (cat, amount) = value
                guard let catTrailing = trailingByCategory[catID], !catTrailing.isEmpty else { continue }

                // Skip categories that are a tiny share of total spending —
                // a large relative spike in a 1% category is noise, not signal.
                guard thisMonthTotal > 0, amount / thisMonthTotal >= 0.05 else { continue }

                let trailingTotal = catTrailing.reduce(0) { $0 + $1.spendAmount }
                guard trailingTotal > 0 else { continue }

                let activeMonths = Set(catTrailing.map { calendar.component(.month, from: $0.date) }).count
                let divisor = max(Double(activeMonths), 1.0)
                let monthlyAvg = trailingTotal / divisor
                guard monthlyAvg >= 500 else { continue }

                let ratio = amount / monthlyAvg
                if ratio >= 1.5 {
                    let changeLabel = formatDeltaPercent(ratio - 1)
                    let title = "\(cat.name) +\(changeLabel)"
                    insights.append(Insight(
                        id: "catAlert-\(cat.id)",
                        kind: .categoryAlert,
                        title: title,
                        detail: "Above your typical monthly \(cat.name.lowercased()) spend.",
                        icon: cat.iconKey,
                        color: Color(hex: cat.colorHex),
                        priority: ratio >= 3 ? 5 : 3,
                        categoryID: catID
                    ))
                }
            }
        }

        // MARK: Recurring pattern suggestions

        let suggestions = RecurringPatternDetector.detect(
            expenses: expenses,
            existingRules: recurringRules,
            currencyCode: currencyCode
        )
        for suggestion in suggestions.prefix(2) {
            let freqLabel: String
            switch suggestion.frequency {
            case .custom:  freqLabel = "daily"
            case .weekly:  freqLabel = "weekly"
            case .monthly: freqLabel = "monthly"
            case .yearly:  freqLabel = "yearly"
            }
            let variableHint = suggestion.isVariable ? " (amount varies)" : ""
            // Daily patterns are the most actionable — user is duplicating
            // manually every day. Give them higher priority (5) to surface
            // above weekly/monthly suggestions (4).
            let priority = suggestion.frequency == .custom ? 5 : 4
            insights.append(Insight(
                id: "recurringSuggestion-\(suggestion.merchant.lowercased())",
                kind: .recurringSuggestion,
                title: "\(suggestion.merchant) looks \(freqLabel)",
                detail: "Paid \(freqLabel)\(variableHint). Tap to set up auto-tracking.",
                icon: "arrow.clockwise.circle.fill",
                color: Color(hex: suggestion.category?.colorHex ?? "#D97706"),
                priority: priority,
                suggestion: suggestion
            ))
        }

        // MARK: "You Saved" positive reinforcement

        if let monthStart = calendar.dateInterval(of: .month, for: now)?.start,
           let lastMonthStart = calendar.date(byAdding: .month, value: -1, to: monthStart) {

            let day = calendar.component(.day, from: now)

            // Compare like-for-like: this month-to-date vs. last month up to the
            // SAME day. Comparing a fresh month against last month's FULL total
            // made day 1 read as "saved ₹1,50,000 / 100% less" — nonsense.
            // Also require a few days elapsed and real spend this month, so we
            // never celebrate savings that are just "haven't logged yet".
            if day >= 4, let cap = calendar.date(byAdding: .day, value: day, to: lastMonthStart) {
                let lastWindow = expenses
                    .filter { $0.date >= lastMonthStart && $0.date < cap }
                    .reduce(0) { $0 + $1.spendAmount }
                let thisTotal = expenses
                    .filter { $0.date >= monthStart }
                    .reduce(0) { $0 + $1.spendAmount }

                if lastWindow > 0, thisTotal > 0, thisTotal < lastWindow {
                    let saved = lastWindow - thisTotal
                    let percent = Int((saved / lastWindow * 100).rounded())
                    if percent >= 10 {
                        insights.append(Insight(
                            id: "youSaved",
                            kind: .youSaved,
                            title: "You saved \(Currency.format(saved, code: currencyCode))",
                            detail: "\(percent)% less than last month at this point. Keep it up!",
                            icon: "leaf.fill",
                            color: .green,
                            priority: 4
                        ))
                    }
                }
            }
        }

        // MARK: Spending anomaly (single expense unusually large)

        if let biggest = todayExpenses.max(by: { $0.spendAmount < $1.spendAmount }) {
            let trailing30Start = calendar.date(byAdding: .day, value: -30, to: now) ?? now
            let trailing = expenses.filter { $0.date >= trailing30Start && $0.date < todayStart }
            if !trailing.isEmpty {
                let avg = trailing.reduce(0) { $0 + $1.spendAmount } / Double(trailing.count)
                if avg > 0 && biggest.spendAmount > avg * 5 && biggest.spendAmount > 500 {
                    let label = biggest.merchant ?? biggest.category?.name ?? "expense"
                    insights.append(Insight(
                        id: "anomaly-\(biggest.id)",
                        kind: .anomaly,
                        title: "\(label) is unusually high",
                        detail: "\(Currency.format(biggest.spendAmount, code: currencyCode)) — \(Int((biggest.spendAmount / avg).rounded()))x your average transaction.",
                        icon: "exclamationmark.triangle.fill",
                        color: .red,
                        priority: 5
                    ))
                }
            }
        }

        // MARK: Smart merchant auto-rule suggestion

        let merchantCounts = Dictionary(
            grouping: expenses.filter { $0.merchant != nil && !$0.merchant!.isEmpty },
            by: { $0.merchant!.lowercased() }
        )
        let existingRulePatterns = Set(
            recurringRules.compactMap { $0.merchant?.lowercased() }
            + recurringRules.map { $0.name.lowercased() }
        )
        for (merchant, exps) in merchantCounts {
            guard exps.count >= 3, !existingRulePatterns.contains(merchant) else { continue }
            let categories = exps.compactMap(\.category)
            let accounts = exps.compactMap(\.account)
            let topCat = categories.isEmpty ? nil : Dictionary(grouping: categories, by: { $0.id }).max(by: { $0.value.count < $1.value.count })?.value.first
            let topAcc = accounts.isEmpty ? nil : Dictionary(grouping: accounts, by: { $0.id }).max(by: { $0.value.count < $1.value.count })?.value.first
            let allSameCat = topCat != nil && categories.allSatisfy { $0.id == topCat!.id }
            let allSameAcc = topAcc != nil && accounts.allSatisfy { $0.id == topAcc!.id }
            if allSameCat && allSameAcc {
                let displayName = exps.last?.merchant ?? merchant
                insights.append(Insight(
                    id: "merchantRule-\(merchant)",
                    kind: .merchantAutoRule,
                    title: "Auto-categorize \(displayName)?",
                    detail: "Tap to always assign \(topCat!.name) · \(topAcc!.name) for future \(displayName) expenses.",
                    icon: "wand.and.stars",
                    color: Color(hex: topCat!.colorHex),
                    priority: 3,
                    categoryID: topCat!.id,
                    accountID: topAcc!.id,
                    merchantName: displayName
                ))
                break // Only show one auto-rule suggestion
            }
        }

        return prioritized(insights)
    }

    // MARK: - Helpers

    private static func prioritized(_ insights: [Insight]) -> [Insight] {
        // Sort highest-priority first; cap at 6 for the carousel.
        Array(insights.sorted { $0.priority > $1.priority }.prefix(6))
    }

    /// Public-facing wrapper around the streak computation. Used by Home
    /// to render the streak chip in the hero card. Same algorithm as the
    /// internal insight engine — exposed so the chip and the insight
    /// stay perfectly in sync (no divergent "5-day streak" vs "6-day
    /// streak" between two surfaces).
    /// Generates budget pacing insights from active budgets. Called separately
    /// from the main `generate` because it needs Budget objects not available
    /// in the main signature.
    static func budgetPacingInsights(
        budgets: [Budget],
        expenses: [Expense],
        currencyCode: String
    ) -> [Insight] {
        var results: [Insight] = []
        for budget in budgets where budget.isActive {
            let pace = budget.pace(in: expenses)
            let remaining = budget.remaining(in: expenses)
            let days = budget.daysRemaining()
            switch pace {
            case .overPace:
                let dailyPace = remaining > 0 && days > 0 ? remaining / Double(days) : 0
                let hint = dailyPace > 0
                    ? "Target \(Currency.format(dailyPace, code: currencyCode))/day."
                    : "Consider slowing down."
                results.append(Insight(
                    id: "budgetPace-\(budget.id)",
                    kind: .budgetPacing,
                    title: "\(budget.displayName) spending fast",
                    detail: "\(Currency.format(max(0, remaining), code: currencyCode)) left, \(days) days to go. \(hint)",
                    icon: "gauge.open.with.lines.needle.33percent.and.arrowtriangle",
                    color: .orange,
                    priority: 4,
                    categoryID: budget.category?.id
                ))
            case .underPace where remaining > 0:
                results.append(Insight(
                    id: "budgetPace-\(budget.id)",
                    kind: .budgetPacing,
                    title: "\(budget.displayName) on track",
                    detail: "\(Currency.format(remaining, code: currencyCode)) left, \(days) days to go.",
                    icon: "gauge.open.with.lines.needle.67percent.and.arrowtriangle",
                    color: .green,
                    priority: 2,
                    categoryID: budget.category?.id
                ))
            case .overBudget:
                results.append(Insight(
                    id: "budgetPace-\(budget.id)",
                    kind: .budgetPacing,
                    title: "\(budget.displayName) over budget",
                    detail: "\(Currency.format(abs(remaining), code: currencyCode)) over, \(days) days left.",
                    icon: "exclamationmark.circle.fill",
                    color: .red,
                    priority: 5,
                    categoryID: budget.category?.id
                ))
            default: break
            }
        }
        return results
    }

    /// Under-budget streak for the hero chip. Returns 0 when no daily
    /// budget is available (no streak shown if no budget is set).
    static func underBudgetStreak(
        expenses: [Expense],
        dailyBudget: Double?,
        noSpendDays: Set<String> = []
    ) -> Int {
        guard let dailyBudget, dailyBudget > 0 else { return 0 }
        return computeUnderBudgetStreak(
            expenses: expenses, dailyBudget: dailyBudget,
            noSpendDays: noSpendDays, calendar: .current, now: .now
        )
    }

    /// Count consecutive days (including today) where daily spending stayed
    /// at or below the daily budget pace.
    ///
    /// **A day the user did not log does not count.** The spend map has no
    /// entry for an unlogged day, so `?? 0` used to make it indistinguishable
    /// from a genuine zero-spend day — and `0 <= dailyBudget` always holds.
    /// The streak therefore grew for every day the user was away, which meant
    /// the one number surfaced to the user rewarded *not logging*. A day now
    /// counts only when we actually know what happened on it: it has
    /// expenses, or the user explicitly closed it as no-spend.
    private static func computeUnderBudgetStreak(
        expenses: [Expense], dailyBudget: Double?,
        noSpendDays: Set<String>,
        calendar: Calendar, now: Date
    ) -> Int {
        guard let dailyBudget, dailyBudget > 0 else { return 0 }

        // Build a map of day → total spend
        var spendByDay: [Date: Double] = [:]
        for expense in expenses {
            let day = calendar.startOfDay(for: expense.date)
            spendByDay[day, default: 0] += expense.spendAmount
        }

        var streak = 0
        var cursor = calendar.startOfDay(for: now)

        // Today is still in progress, so it is never a *break* — only a
        // possible contribution. Two cases move the cursor back a day without
        // ending the walk: today is already over budget, or today has no data
        // yet (no expenses and no no-spend marker). The second case matters
        // most: opening the app before the day's first spend must not read
        // "0-day streak" after a fortnight of daily logging.
        let todayIsKnown = knownDaySpend(
            cursor, spendByDay: spendByDay,
            noSpendDays: noSpendDays, calendar: calendar
        ) != nil
        let todaySpend = spendByDay[cursor] ?? 0
        if !todayIsKnown || todaySpend > dailyBudget {
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }

        // Only count back to the earliest expense date — days before any
        // expense data exist aren't meaningful. Also caps the loop so it
        // can't spin forever on an empty expense list.
        let earliest = expenses.map(\.date).min().map { calendar.startOfDay(for: $0) }
            ?? cursor // no expenses → streak is at most 1 (today)
        while cursor >= earliest {
            guard let daySpend = knownDaySpend(
                cursor, spendByDay: spendByDay,
                noSpendDays: noSpendDays, calendar: calendar
            ) else { break }
            guard daySpend <= dailyBudget else { break }
            streak += 1
            guard let prev = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }

        return streak
    }

    /// Spend on a day we have real information about: logged expenses, or an
    /// explicit no-spend marker. Returns nil for a day the user simply never
    /// logged, which breaks the streak rather than silently extending it.
    private static func knownDaySpend(
        _ day: Date,
        spendByDay: [Date: Double],
        noSpendDays: Set<String>,
        calendar: Calendar
    ) -> Double? {
        if let spend = spendByDay[day] { return spend }
        if noSpendDays.contains(DayKey.string(from: day, calendar: calendar)) { return 0 }
        return nil
    }

    private static func underBudgetMessage(for streak: Int) -> String {
        switch streak {
        case 3...6: return "Spending under control — \(streak) days on track."
        case 7...13: return "A full week within budget. Great discipline."
        case 14...29: return "Two weeks within budget. Nicely done."
        case 30...: return "A month under budget. Impressive restraint."
        default: return "Staying within your daily pace."
        }
    }
}

// MARK: - Recurring Pattern Detector

enum RecurringPatternDetector {

    struct MerchantGroup {
        let merchant: String
        let expenses: [Expense]
        let category: Category?
        let account: Account?
    }

    static func detect(
        expenses: [Expense],
        existingRules: [RecurringRule],
        currencyCode: String
    ) -> [RecurringSuggestion] {
        let calendar = Calendar.current
        let now = Date.now
        let existingMerchants = Set(
            existingRules.compactMap { $0.merchant?.lowercased().trimmingCharacters(in: .whitespaces) }
            + existingRules.map { $0.name.lowercased().trimmingCharacters(in: .whitespaces) }
        )

        let merchantExpenses = Dictionary(grouping: expenses) { exp -> String? in
            guard let m = exp.merchant?.trimmingCharacters(in: .whitespaces),
                  !m.isEmpty else { return nil }
            return m.lowercased()
        }

        var suggestions: [RecurringSuggestion] = []

        for (key, exps) in merchantExpenses {
            guard let key, !key.isEmpty else { continue }
            if existingMerchants.contains(key) { continue }

            // Need at least 2 occurrences to detect a pattern
            guard exps.count >= 2 else { continue }

            let sorted = exps.sorted { $0.date < $1.date }
            let displayName = sorted.last?.merchant ?? key

            // Compute intervals between consecutive expenses (in days)
            var intervals: [Int] = []
            for i in 1..<sorted.count {
                let days = calendar.dateComponents([.day], from: sorted[i-1].date, to: sorted[i].date).day ?? 0
                intervals.append(days)
            }

            guard !intervals.isEmpty else { continue }

            let avgInterval = Double(intervals.reduce(0, +)) / Double(intervals.count)

            // Detect frequency based on average interval.
            // Daily detection requires 3+ occurrences to reduce false
            // positives (two expenses on consecutive days isn't a pattern).
            let frequency: RecurringFrequency?
            if avgInterval <= 2 && exps.count >= 3 {
                // Daily pattern (every 0-2 days, at least 3 occurrences)
                let allDaily = intervals.allSatisfy { $0 <= 3 }
                frequency = allDaily ? .custom : nil
            } else if avgInterval >= 5 && avgInterval <= 10 {
                // Weekly pattern (7 days ± 3)
                let allWeekly = intervals.allSatisfy { $0 >= 4 && $0 <= 11 }
                frequency = allWeekly ? .weekly : nil
            } else if avgInterval >= 25 && avgInterval <= 38 {
                // Monthly pattern (30 days ± 8)
                let allMonthly = intervals.allSatisfy { $0 >= 20 && $0 <= 45 }
                frequency = allMonthly ? .monthly : nil
            } else {
                frequency = nil
            }

            guard let detectedFrequency = frequency else { continue }

            // Determine if fixed or variable amount
            let amounts = sorted.map(\.amount)
            let minAmt = amounts.min() ?? 0
            let maxAmt = amounts.max() ?? 0
            let avgAmt = amounts.reduce(0, +) / Double(amounts.count)
            let spread = avgAmt > 0 ? (maxAmt - minAmt) / avgAmt : 0
            let isVariable = spread > 0.05

            // Most common category and account
            let category = mostCommon(sorted.compactMap(\.category))
            let account = mostCommon(sorted.compactMap(\.account))

            // Best guess for day of month
            let dayOfMonth: Int
            if detectedFrequency == .monthly {
                let days = sorted.map { calendar.component(.day, from: $0.date) }
                dayOfMonth = mostCommonValue(days) ?? calendar.component(.day, from: sorted.last!.date)
            } else {
                dayOfMonth = calendar.component(.day, from: sorted.last!.date)
            }

            let lastAmount = sorted.last?.amount ?? avgAmt

            suggestions.append(RecurringSuggestion(
                merchant: displayName,
                frequency: detectedFrequency,
                category: category,
                account: account,
                isVariable: isVariable,
                lastAmount: lastAmount,
                amountRange: isVariable ? (low: minAmt, high: maxAmt) : nil,
                dayOfMonth: dayOfMonth
            ))
        }

        // Score suggestions by a combination of occurrence count and
        // recency. A daily expense with 5 occurrences this week should
        // rank above a twice-seen expense from last week. The recency
        // boost gives a 2x multiplier to expenses from the last 7 days,
        // fading to 1x for older expenses.
        return suggestions.sorted { a, b in
            let aExps = merchantExpenses[a.merchant.lowercased()] ?? []
            let bExps = merchantExpenses[b.merchant.lowercased()] ?? []
            let aScore = recurrencyScore(for: aExps, now: now, calendar: calendar)
            let bScore = recurrencyScore(for: bExps, now: now, calendar: calendar)
            return aScore > bScore
        }
    }

    /// Computes a ranking score for a set of merchant expenses.
    /// Score = sum of per-expense recency weights. Recent expenses
    /// (last 7 days) get a 2.0 weight; older ones get 1.0. This
    /// means a daily expense with 5 recent occurrences (score ~10)
    /// outranks a weekly expense with 2 older occurrences (score ~2).
    private static func recurrencyScore(
        for expenses: [Expense],
        now: Date,
        calendar: Calendar
    ) -> Double {
        let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: now) ?? now
        return expenses.reduce(0) { total, expense in
            total + (expense.date >= sevenDaysAgo ? 2.0 : 1.0)
        }
    }

    private static func mostCommon<T: Identifiable>(_ items: [T]) -> T? {
        let counts = Dictionary(grouping: items, by: { $0.id })
        return counts.max(by: { $0.value.count < $1.value.count })?.value.first
    }

    private static func mostCommonValue(_ values: [Int]) -> Int? {
        let counts = Dictionary(grouping: values, by: { $0 })
        return counts.max(by: { $0.value.count < $1.value.count })?.key
    }
}

// MARK: - Insights Carousel View

/// Horizontally-paged carousel of insights with a custom dot indicator
/// rendered *below* the cards (not overlaid). The system `TabView` page
/// dots overlap card content at our compact height, so we hide them
/// (`indexDisplayMode: .never`) and draw our own row underneath.
///
/// Auto-rotates every 7 seconds. Manual swipes reset the timer so it
/// doesn't jump immediately after the user interacts. Single-insight
/// case skips the dot row entirely.
struct InsightsCarousel: View {
    let insights: [Insight]

    @State private var index: Int = 0
    @State private var autoRotateTask: Task<Void, Never>?
    /// Read in the view, not the Task: the timer stops while the page scrolls and restarts after.
    @Environment(\.decorativeMotionPaused) private var motionPaused

    /// Tappable target on a dot — taps animate the page change.
    private func go(to i: Int) {
        Haptics.selection()
        withAnimation(AppAnimation.gentle) { index = i }
    }

    var body: some View {
        if insights.isEmpty {
            EmptyView()
        } else {
            VStack(spacing: Spacing.sm) {
                TabView(selection: $index) {
                    ForEach(Array(insights.enumerated()), id: \.element.id) { i, insight in
                        InsightCard(insight: insight)
                            .tag(i)
                    }
                }
                // Native page swipe with system dots disabled — we draw
                // our own below.
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(height: 110)

                if insights.count > 1 {
                    dotIndicator
                }
            }
            .onAppear { startAutoRotate() }
            .onDisappear { stopAutoRotate() }
            .onChange(of: index) { _, _ in
                // Restart timer on swipe/tap — user wants a beat to read.
                stopAutoRotate()
                startAutoRotate()
            }
            .onChange(of: motionPaused) { _, _ in
                stopAutoRotate()
                startAutoRotate()
            }
        }
    }

    /// Custom dot row. Active dot is wider (capsule), inactive dots are
    /// circles — the iOS-stock "scrollable indicator" pattern. Brand
    /// amber on the active dot anchors the carousel to Tula's palette
    /// without being loud.
    private var dotIndicator: some View {
        HStack(spacing: 6) {
            ForEach(insights.indices, id: \.self) { i in
                let isActive = i == index
                Capsule()
                    .fill(isActive ? Color.tulaBrandFallback : Color.gray.opacity(0.25))
                    .frame(width: isActive ? 16 : 6, height: 6)
                    .onTapGesture { go(to: i) }
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: index)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }

    private func startAutoRotate() {
        guard insights.count > 1, !motionPaused else { return }
        autoRotateTask = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 7_000_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(AppAnimation.gentle) {
                    index = (index + 1) % insights.count
                }
            }
        }
    }

    private func stopAutoRotate() {
        autoRotateTask?.cancel()
        autoRotateTask = nil
    }
}

// MARK: - Single Card

/// Single insight card. Layout:
/// - Color-tinted circular icon on the left
/// - Title + detail stacked, left-aligned
/// - Subtle "chip" badge in the top-right (when relevant) for context
private struct InsightCard: View {
    let insight: Insight

    var body: some View {
        HStack(alignment: .center, spacing: Spacing.md) {
            ZStack {
                Circle()
                    .fill(insight.color.opacity(0.18))
                    .frame(width: 44, height: 44)
                Image(systemName: insight.icon)
                    .font(.tula(.title3, weight: .semibold))
                    .foregroundStyle(insight.color)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(insight.title)
                    .font(.tula(.subheadline, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(insight.detail)
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm + 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        // Content tile, not a floating control — opaque card surface per HIG.
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
    }
}

/// When Home may show a tip. Kept apart from the view so it is testable.
enum InsightPolicy {
    static let historyDays = 21

    static func hasHistory(firstExpense: Date, now: Date, calendar: Calendar = .current) -> Bool {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: firstExpense),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        return days >= historyDays
    }

    static func dayKey(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
