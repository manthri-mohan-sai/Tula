//
//  MonthlyReport.swift
//  Tula
//
//  Monthly spending report (CONTRACT.md v1.3). Free on every plan, rule-based,
//  built on device. Amounts are integer paise. Only these summary numbers
//  may ever leave the device (and only if the user turns on the email).
//

import Foundation
import SwiftData

// MARK: - Model (wire format)

nonisolated struct MonthlyReport: Codable, Equatable, Identifiable, Sendable {
    nonisolated struct CategoryLine: Codable, Equatable, Sendable {
        var name: String
        var amount: Int
        /// Percent of the month's total, one decimal.
        var share: Double
        /// Change vs the same category last month; nil when it had no spend.
        var changePct: Double?
    }

    nonisolated struct OverBudget: Codable, Equatable, Sendable {
        var name: String
        var overBy: Int
    }

    nonisolated struct BudgetSummary: Codable, Equatable, Sendable {
        var total: Int
        var within: Int
        var over: [OverBudget]
    }

    /// Money that came back for bills (work claims, refunds).
    nonisolated struct PaidBack: Codable, Equatable, Sendable {
        /// Received this month, whatever month the bills were from.
        var received: Int
        /// Bills it came back for.
        var bills: Int
        /// Still waiting at the month's end; counted in full as spending.
        var waiting: Int
    }

    nonisolated struct BiggestExpense: Codable, Equatable, Sendable {
        var merchant: String?
        var amount: Int
        var category: String?
        /// `yyyy-MM-dd`.
        var date: String
    }

    /// `yyyy-MM`.
    var month: String
    var currency: String
    var total: Int
    var previousTotal: Int
    /// Nil when last month had no spend.
    var changePct: Double?
    var transactions: Int
    var dailyAverage: Int
    var topCategories: [CategoryLine]
    var budgets: BudgetSummary
    var biggestExpense: BiggestExpense?
    var noSpendDays: Int
    var streakDays: Int
    var billsPaid: Int

    // v1.4 story (optional; omitted when nil).
    var verdict: ReportVerdict?
    var wins: [ReportInsight]?
    var watch: [ReportInsight]?
    var nextStep: ReportNextStep?
    var setAside: ReportSetAside?

    /// Recap numbers for the in-app recap. Local only: stored in the archive,
    /// stripped by `wirePayload` because the server rejects unknown fields.
    var recap: MonthlyRecap? = nil

    /// Local only, like `recap`: the email contract has no field for it yet.
    var paidBack: PaidBack? = nil

    /// What may leave the device (CONTRACT.md): the report without `recap` or `paidBack`.
    var wirePayload: MonthlyReport {
        var copy = self
        copy.recap = nil
        copy.paidBack = nil
        return copy
    }

    var id: String { month }

    static let maxTopCategories = 5
    static let maxOverBudgets = 5
    /// Server validation limits (CONTRACT.md v1.3).
    static let maxNameLength = 40
    static let maxMerchantLength = 60
}

// MARK: - Builder inputs (plain values, so the maths is testable)

nonisolated struct ReportExpense: Equatable, Sendable {
    var amount: Double
    var date: Date
    var merchant: String?
    var categoryID: UUID?
    var categoryName: String?
    /// Logged from a recurring rule marked as a bill.
    var isBill: Bool
    /// Private expense or vault item (`PrivacyScope.isPrivate`).
    var isPrivate: Bool = false
    /// Where the amount counts, by item category (`CategoryShare`); empty
    /// means all of it under `categoryID`.
    var shares: [ReportShare] = []

    /// `shares`, or all of the amount under the expense's own category.
    var categoryShares: [ReportShare] {
        shares.isEmpty ? [ReportShare(categoryID: categoryID, categoryName: categoryName, amount: amount)] : shares
    }
}

/// A bill money is coming back for, as the report sees it.
nonisolated struct ReportRefund: Equatable, Sendable {
    /// The bill's date.
    var date: Date
    var expected: Double
    var received: Double?
    var receivedAt: Date?
    var isPrivate: Bool = false
}

nonisolated struct ReportShare: Equatable, Sendable {
    var categoryID: UUID?
    var categoryName: String?
    var amount: Double
}

nonisolated struct ReportBudget: Equatable, Sendable {
    var name: String
    var amount: Double
    /// Nil = Overall budget.
    var categoryID: UUID?
    /// On a private category, or a vault budget: never named in the report.
    var isPrivate: Bool = false
}

/// How private items enter the monthly report (screen and email alike).
nonisolated enum ReportPrivacyMode: Equatable, Sendable {
    /// Left out entirely (default).
    case exclude
    /// Pro option: one "Private" category line, never itemised — no
    /// merchant, not the biggest expense, not named in wins / watch items.
    case oneTotal

    /// Applies the mode to the builder's input.
    static func prepare(_ expenses: [ReportExpense], mode: ReportPrivacyMode) -> [ReportExpense] {
        switch mode {
        case .exclude:
            return expenses.filter { !$0.isPrivate }
        case .oneTotal:
            return expenses.map { expense in
                guard expense.isPrivate else { return expense }
                return ReportExpense(amount: expense.amount, date: expense.date, merchant: nil,
                                     categoryID: nil, categoryName: PrivateAggregate.label,
                                     isBill: false, isPrivate: true)
            }
        }
    }
}

// MARK: - Builder

enum MonthlyReportBuilder {

    /// Rupees → integer paise.
    static func paise(_ rupees: Double) -> Int {
        Int((rupees * 100).rounded())
    }

    static func monthKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    /// The month before the one containing `now` — what the 1st reports on.
    static func previousMonth(of now: Date, calendar: Calendar) -> Date {
        let thisMonth = calendar.dateInterval(of: .month, for: now)?.start ?? now
        return calendar.date(byAdding: .month, value: -1, to: thisMonth) ?? thisMonth
    }

    /// Strips control characters and truncates to the server's limit.
    static func clean(_ text: String, max: Int) -> String {
        let scalars = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let stripped = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(stripped.prefix(max))
    }

    /// One decimal place, e.g. 9.83 → 9.8.
    static func roundedPct(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }

    /// - Parameters:
    ///   - month: any date inside the month to report on.
    ///   - expenses: every expense (any month); filtered here.
    ///   - budgets: active **monthly** budgets.
    ///   - noSpendKeys: `yyyy-MM-dd` days the user closed as "nothing spent".
    ///   - streakDays: logging streak as of the month's last day.
    ///   - billsDue: bills expected in the month (for "all bills paid").
    static func build(month: Date,
                      expenses: [ReportExpense],
                      budgets: [ReportBudget],
                      noSpendKeys: Set<String>,
                      streakDays: Int,
                      currency: String,
                      calendar: Calendar,
                      billsDue: Int = 0,
                      privacy: ReportPrivacyMode = .exclude,
                      refunds: [ReportRefund] = []) -> MonthlyReport {
        // Private items are filtered before any maths, so neither the
        // in-app report nor the email payload can carry them itemised.
        let expenses = ReportPrivacyMode.prepare(expenses, mode: privacy)
        let budgets = budgets.filter { !$0.isPrivate }
        let interval = calendar.dateInterval(of: .month, for: month)
            ?? DateInterval(start: month, duration: 0)
        let previousStart = calendar.date(byAdding: .month, value: -1, to: interval.start) ?? interval.start
        let previousInterval = calendar.dateInterval(of: .month, for: previousStart)
            ?? DateInterval(start: previousStart, duration: 0)

        func categoryName(_ expense: ReportExpense) -> String {
            let name = clean(expense.categoryName ?? "", max: MonthlyReport.maxNameLength)
            return name.isEmpty ? "Uncategorised" : name
        }
        func kind(_ expense: ReportExpense) -> ReportRules.CategoryKind {
            ReportRules.kind(ofCategory: categoryName(expense))
        }

        let currentAll = expenses.filter { $0.date >= interval.start && $0.date < interval.end }
        let previousAll = expenses.filter { $0.date >= previousInterval.start && $0.date < previousInterval.end }
        // Investments count as spend: money out of pocket this month. They're
        // still called out as invested.
        let current = currentAll
        let previous = previousAll
        let setAsideExpenses = currentAll.filter { kind($0) == .setAside }

        let total = current.reduce(0) { $0 + paise($1.amount) }
        let previousTotal = previous.reduce(0) { $0 + paise($1.amount) }
        let changePct: Double? = previousTotal > 0
            ? roundedPct(Double(total - previousTotal) / Double(previousTotal) * 100)
            : nil

        let daysInMonth = calendar.range(of: .day, in: .month, for: interval.start)?.count ?? 30
        let dailyAverage = daysInMonth > 0 ? Int((Double(total) / Double(daysInMonth)).rounded()) : 0

        func sums(_ list: [ReportExpense], key: (ReportExpense) -> String) -> [String: Int] {
            var result: [String: Int] = [:]
            for expense in list { result[key(expense), default: 0] += paise(expense.amount) }
            return result
        }
        /// Category totals count each bill's items where they were sorted.
        func shareSums(_ list: [ReportExpense]) -> [String: Int] {
            var result: [String: Int] = [:]
            for expense in list {
                for share in expense.categoryShares {
                    let name = clean(share.categoryName ?? "", max: MonthlyReport.maxNameLength)
                    result[name.isEmpty ? "Uncategorised" : name, default: 0] += paise(share.amount)
                }
            }
            return result
        }
        let currentByCategory = shareSums(current)
        let previousByCategory = shareSums(previous)
        let topCategories = currentByCategory
            .sorted { lhs, rhs in lhs.value != rhs.value ? lhs.value > rhs.value : lhs.key < rhs.key }
            .prefix(MonthlyReport.maxTopCategories)
            .map { name, amount -> MonthlyReport.CategoryLine in
                let before = previousByCategory[name] ?? 0
                return MonthlyReport.CategoryLine(
                    name: name,
                    amount: amount,
                    share: total > 0 ? roundedPct(Double(amount) / Double(total) * 100) : 0,
                    changePct: before > 0 ? roundedPct(Double(amount - before) / Double(before) * 100) : nil
                )
            }

        // Monthly budgets against this month's spend.
        var over: [ReportInsightsInput.OverBudget] = []
        var within = 0
        for budget in budgets {
            let spent = budget.categoryID == nil
                ? total
                : current.reduce(0) { sum, expense in
                    sum + expense.categoryShares.filter { $0.categoryID == budget.categoryID }.reduce(0) { $0 + paise($1.amount) }
                }
            let limit = paise(budget.amount)
            if spent > limit {
                over.append(ReportInsightsInput.OverBudget(
                    name: clean(budget.name, max: MonthlyReport.maxNameLength),
                    overBy: spent - limit, limit: limit))
            } else {
                within += 1
            }
        }
        over.sort { $0.overBy > $1.overBy }

        let biggestSpend = current.filter { !$0.isPrivate }.max { lhs, rhs in lhs.amount < rhs.amount }
        let biggest = biggestSpend.map {
            MonthlyReport.BiggestExpense(
                merchant: $0.merchant.map { clean($0, max: MonthlyReport.maxMerchantLength) }.flatMap { $0.isEmpty ? nil : $0 },
                amount: paise($0.amount),
                category: categoryName($0),
                date: DayKey.string(from: $0.date, calendar: calendar)
            )
        }

        // Explicit "nothing spent" days in the month that really had no spend.
        let spendDays = Set(currentAll.map { DayKey.string(from: $0.date, calendar: calendar) })
        let monthPrefix = monthKey(interval.start, calendar: calendar) + "-"
        let noSpendDays = noSpendKeys.filter { $0.hasPrefix(monthPrefix) && !spendDays.contains($0) }.count
        let billsPaid = currentAll.filter(\.isBill).count

        // Set aside
        let setAsideByCategory = sums(setAsideExpenses, key: categoryName)
        let setAsideTotal = setAsideByCategory.values.reduce(0, +)
        let setAside: ReportSetAside? = setAsideTotal > 0
            ? ReportSetAside(
                total: setAsideTotal,
                categories: setAsideByCategory
                    .sorted { $0.value > $1.value }
                    .prefix(ReportRules.maxSetAsideCategories)
                    .map { ReportSetAside.Line(name: $0.key, amount: $0.value) })
            : nil

        // Story
        func merchantKey(_ expense: ReportExpense) -> String {
            clean(expense.merchant ?? "", max: MonthlyReport.maxMerchantLength)
        }
        let deltas = currentByCategory.map { name, amount -> ReportInsightsInput.CategoryDelta in
            let now = sums(current.filter { categoryName($0) == name }, key: merchantKey)
            let before = sums(previous.filter { categoryName($0) == name }, key: merchantKey)
            let topMerchant = now
                .filter { !$0.key.isEmpty }
                .map { (name: $0.key, increase: $0.value - (before[$0.key] ?? 0)) }
                .max { $0.increase < $1.increase }
            return ReportInsightsInput.CategoryDelta(
                name: name, amount: amount, previous: previousByCategory[name] ?? 0,
                isLoan: ReportRules.kind(ofCategory: name) == .loan,
                topMerchant: topMerchant?.name,
                topMerchantIncrease: Swift.max(0, topMerchant?.increase ?? 0))
        }.sorted { $0.name < $1.name }

        let biggestForStory = current
            .filter { kind($0) != .loan && !$0.isPrivate }
            .max { lhs, rhs in lhs.amount < rhs.amount }
            .map { expense -> ReportInsightsInput.Expense in
                let merchant = merchantKey(expense)
                return ReportInsightsInput.Expense(amount: paise(expense.amount),
                                                   merchant: merchant.isEmpty ? nil : merchant,
                                                   category: categoryName(expense), date: expense.date)
            }

        func monthName(of date: Date) -> String {
            // Mid-month so the name can't slip a month across time zones.
            let mid = calendar.date(byAdding: .day, value: 14, to: date) ?? date
            return mid.formatted(.dateTime.month(.wide))
        }
        // Recap extras, from the same two months of spend.
        let merchantNow = sums(current.filter { !merchantKey($0).isEmpty }, key: merchantKey)
        let merchantBefore = sums(previous.filter { !merchantKey($0).isEmpty }, key: merchantKey)
        let merchantDrop = merchantBefore
            .map { ReportInsightsInput.MerchantMove(name: $0.key, amount: merchantNow[$0.key] ?? 0, previous: $0.value) }
            .max { lhs, rhs in
                let l = lhs.previous - lhs.amount, r = rhs.previous - rhs.amount
                return l != r ? l < r : lhs.name > rhs.name
            }
        let biggestDay = sums(current, key: { DayKey.string(from: $0.date, calendar: calendar) })
            .max { lhs, rhs in lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key > rhs.key }
            .flatMap { day in
                DayKey.date(from: day.key, calendar: calendar)
                    .map { ReportInsightsInput.DaySpend(date: $0, amount: day.value) }
            }
        var visits: [String: Int] = [:]
        for expense in current where !merchantKey(expense).isEmpty { visits[merchantKey(expense), default: 0] += 1 }
        let frequentMerchant = visits
            .max { lhs, rhs in lhs.value != rhs.value ? lhs.value < rhs.value : lhs.key > rhs.key }
            .map { ReportInsightsInput.MerchantVisits(name: $0.key, visits: $0.value, amount: merchantNow[$0.key] ?? 0) }

        let story = ReportInsights.build(ReportInsightsInput(
            currency: currency,
            monthName: monthName(of: interval.start),
            previousMonthName: monthName(of: previousInterval.start),
            nextMonthName: monthName(of: interval.end),
            hasPrevious: previousTotal > 0,
            spend: total,
            previousSpend: previousTotal,
            transactions: current.count,
            categories: deltas,
            setAside: setAside,
            budgetsTotal: budgets.count,
            budgetsOver: over,
            biggest: biggestForStory,
            weekendSpend: current.filter { calendar.isDateInWeekend($0.date) }.reduce(0) { $0 + paise($1.amount) },
            streakDays: streakDays,
            noSpendDays: noSpendDays,
            billsPaid: billsPaid,
            billsDue: billsDue,
            previousTransactions: previous.count,
            merchantDrop: merchantDrop,
            biggestDay: biggestDay,
            frequentMerchant: frequentMerchant,
            phraseKey: monthKey(interval.start, calendar: calendar)
        ))

        return MonthlyReport(
            month: monthKey(interval.start, calendar: calendar),
            currency: currency,
            total: total,
            previousTotal: previousTotal,
            changePct: changePct,
            transactions: current.count,
            dailyAverage: dailyAverage,
            topCategories: Array(topCategories),
            budgets: MonthlyReport.BudgetSummary(
                total: budgets.count,
                within: within,
                over: over.prefix(MonthlyReport.maxOverBudgets).map {
                    MonthlyReport.OverBudget(name: $0.name, overBy: $0.overBy)
                }
            ),
            biggestExpense: biggest,
            noSpendDays: noSpendDays,
            streakDays: streakDays,
            billsPaid: billsPaid,
            verdict: story.verdict,
            wins: story.wins,
            watch: story.watch,
            nextStep: story.nextStep,
            setAside: setAside,
            recap: story.recap,
            // Private bills stay out even as one total: the line would name what came back.
            paidBack: paidBack(refunds.filter { !$0.isPrivate }, in: interval)
        )
    }

    /// Received this month, and what's still waiting at the month's end. Nil when neither.
    static func paidBack(_ refunds: [ReportRefund], in interval: DateInterval) -> MonthlyReport.PaidBack? {
        let received = refunds.filter { $0.receivedAt.map { $0 >= interval.start && $0 < interval.end } ?? false }
        let waiting = refunds.filter { $0.date < interval.end && ($0.receivedAt.map { $0 >= interval.end } ?? true) }
        let result = MonthlyReport.PaidBack(
            received: received.reduce(0) { $0 + paise($1.received ?? 0) },
            bills: received.count,
            waiting: waiting.reduce(0) { $0 + paise($1.expected) }
        )
        return result.received > 0 || result.waiting > 0 ? result : nil
    }
}

// MARK: - SwiftData adapter

extension MonthlyReportBuilder {
    /// Builds the report for the month containing `month` from the store.
    static func build(month: Date,
                      context: ModelContext,
                      noSpendRaw: String,
                      currency: String,
                      calendar: Calendar = .current,
                      privacy: ReportPrivacyMode = .exclude) -> MonthlyReport {
        let interval = calendar.dateInterval(of: .month, for: month)
            ?? DateInterval(start: month, duration: 0)
        let from = calendar.date(byAdding: .month, value: -1, to: interval.start) ?? interval.start
        let end = interval.end
        let descriptor = FetchDescriptor<Expense>(predicate: #Predicate { $0.date >= from && $0.date < end })
        let expenses = (try? context.fetch(descriptor)) ?? []
        let scope = PrivacyScope.make(in: context)

        let categoryNames = Dictionary(((try? context.fetch(FetchDescriptor<Category>())) ?? []).map { ($0.id, $0.name) },
                                       uniquingKeysWith: { first, _ in first })
        let snapshots = expenses.map { expense in
            let shares = CategoryShare.split(expense)
            return ReportExpense(
                amount: expense.spendAmount,
                date: expense.date,
                merchant: expense.merchant,
                categoryID: expense.category?.id,
                categoryName: expense.category?.name,
                isBill: expense.recurringRule?.isBill ?? false,
                isPrivate: scope.isPrivate(expense),
                shares: shares.count > 1 || shares.first?.categoryID != expense.category?.id
                    ? shares.map { ReportShare(categoryID: $0.categoryID, categoryName: $0.categoryID.flatMap { categoryNames[$0] }, amount: $0.amount) }
                    : []
            )
        }

        let budgets = ((try? context.fetch(FetchDescriptor<Budget>())) ?? [])
            .filter { $0.isActive && $0.period == .monthly }
            .map { ReportBudget(name: $0.displayName, amount: $0.amount, categoryID: $0.category?.id,
                                isPrivate: scope.isPrivate($0)) }

        // Streak as of the month's last moment, over all logging history.
        let lastMoment = end.addingTimeInterval(-1)
        let streakDescriptor = FetchDescriptor<Expense>(predicate: #Predicate { $0.date < end })
        let history = (try? context.fetch(streakDescriptor)) ?? []
        let noSpendKeys = NoSpendDayStore(raw: noSpendRaw).keys
        let streak = LoggingStreak.current(expenses: history, noSpendDays: noSpendKeys,
                                           now: lastMoment, calendar: calendar)

        // Bills expected this month: active bill rules that had started.
        let rules = (try? context.fetch(FetchDescriptor<RecurringRule>())) ?? []
        let billsDue = rules.filter { rule in
            rule.isBill && !rule.isPaused && rule.startDate < end
                && (rule.endDate.map { $0 >= interval.start } ?? true)
        }.count

        let refundDescriptor = FetchDescriptor<Expense>(predicate: #Predicate { $0.reimburseKind != nil && $0.date < end })
        let refunds = ((try? context.fetch(refundDescriptor)) ?? []).map {
            ReportRefund(date: $0.date, expected: $0.reimburseExpectedAmount, received: $0.reimbursedAmount,
                         receivedAt: $0.reimbursedAt, isPrivate: scope.isPrivate($0))
        }

        return build(month: month, expenses: snapshots, budgets: budgets, noSpendKeys: noSpendKeys,
                     streakDays: streak, currency: currency, calendar: calendar, billsDue: billsDue,
                     privacy: privacy, refunds: refunds)
    }
}
