//
//  ExportReportPDF.swift
//  Tula
//
//  The PDF export: an A4 spending report for a month, a year or any other range.
//  A cover with the total and how it compares, where the money went, budgets,
//  money coming back, the biggest payments, and every expense for the records.
//  Android's PdfReportWriter draws the same pages with the same words and spacing.
//

import CoreText
import SwiftData
import SwiftUI
import UIKit

// MARK: - Spacing

/// One spacing system for every page. Android's PdfLayout uses the same values.
enum PDFLayout {
    static let page = CGSize(width: 595.2, height: 841.8)   // A4 at 72 dpi
    static let marginX: CGFloat = 40
    static let marginY: CGFloat = 36
    static let headerHeight: CGFloat = 14
    static let headerGap: CGFloat = 14                      // header → first card
    static let footerHeight: CGFloat = 10
    static let footerRuleGap: CGFloat = 10                  // the rule sits this far above the footer text
    static let footerClearance: CGFloat = 8                 // nothing comes closer to the rule
    static let cardPadding: CGFloat = 16
    static let cardGap: CGFloat = 12
    static let cardRadius: CGFloat = 18
    static let headingToNote: CGFloat = 4
    static let noteToContent: CGFloat = 10
    static let rowHeight: CGFloat = 22
    static let cellPadding: CGFloat = 8

    static var contentWidth: CGFloat { page.width - 2 * marginX }
    static var innerWidth: CGFloat { contentWidth - 2 * cardPadding }
    static var innerLeft: CGFloat { marginX + cardPadding }
    static var innerRight: CGFloat { marginX + contentWidth - cardPadding }
    static var contentTop: CGFloat { marginY + headerHeight + headerGap }
    static var footerTextY: CGFloat { page.height - marginY - footerHeight }
    static var footerRuleY: CGFloat { footerTextY - footerRuleGap }
    static var contentBottom: CGFloat { footerRuleY - footerClearance }
}

// MARK: - Content

/// Everything the report shows, worked out before drawing so the renderer only lays out.
struct ExportReportContent {
    enum Kind { case monthly, yearly, custom }

    struct CategoryRow {
        let name: String
        let colorHex: String
        let iconKey: String
        let amount: Double
        let count: Int
        /// The same category in the comparison period; nil when there's nothing to compare with.
        let previous: Double?
        /// Named subcategories first, the rest (nil) last. Empty when no bill items are sorted.
        let parts: [(name: String?, amount: Double)]
    }

    struct BudgetLine {
        let name: String
        let colorHex: String
        let spent: Double
        let limit: Double
    }

    struct MoneyBack {
        let bill: String
        let from: String
        let status: String
        let cameBack: Bool
        let amount: Double
    }

    struct Line {
        let title: String
        let detail: String
        let amount: Double
    }

    struct Transaction {
        let date: Date
        let description: String
        let category: String
        let colorHex: String
        let account: String
        let amount: Double
    }

    struct Chart {
        /// Running totals (monthly, custom) or one value per month (yearly).
        let current: [Double]
        let previous: [Double]
        /// Points along the x axis; the current line can stop early while a month is still running.
        let slots: Int
        let axis: [String]
        let barLabels: [String]
        let biggestIndex: Int?
        let biggestLabel: String?
        let weekly: Bool
    }

    struct MonthRow {
        let name: String
        let longName: String
        let spent: Double
        let previous: Double?
        let top: String
        let kept: Int
        let budgets: Int
    }

    struct BudgetYear {
        let name: String
        let colorHex: String
        /// One per elapsed month: within the budget or not.
        let months: [Bool]
    }

    let kind: Kind
    let kindLabel: String
    let periodTitle: String
    let periodLong: String
    let periodRow: String
    let days: Int
    let compareName: String?
    let compareLong: String?
    let comparedWithRow: String?
    let preparedFor: String?
    let preparedOn: Date
    let total: Double
    let count: Int
    let previousTotal: Double?
    let perDay: Double
    let perMonth: Double
    let biggestDay: (day: Date, total: Double)?
    let paidBack: Double
    let waiting: Double
    let privateLeftOut: Bool
    let categories: [CategoryRow]
    let budgets: [BudgetLine]
    let moneyBack: [MoneyBack]
    let biggest: [Line]
    let payees: [Line]
    let accounts: [Line]
    let chart: Chart?
    let months: [MonthRow]
    let budgetYear: [BudgetYear]
    let emptyRange: String
    let transactions: [Transaction]

    static let otherHex = "#9CA3AF"
    /// The cover's blocks and the category table both show this many before folding the rest.
    static let topCategories = 6

    /// `inRange`: the exported expenses in the range. `all`: every exported expense, for the
    /// comparison and money that came back in the range for older bills.
    @MainActor
    static func make(inRange: [Expense], all: [Expense], insights: ExportInsights, range: ExportRange,
                     privateLeftOut: Bool, now: Date = .now, calendar: Calendar = .current) -> ExportReportContent {
        let kind = kind(of: range)
        let window = range.interval(calendar: calendar)
        let first = insights.dailyTotals.first?.day ?? window.start
        let last = insights.dailyTotals.last?.day ?? first
        let context = all.first?.modelContext ?? inRange.first?.modelContext
        var byID: [UUID: Category] = [:]
        for c in (try? context?.fetch(FetchDescriptor<Category>())) ?? [] { byID[c.id] = c }
        for e in inRange { if let c = e.category { byID[c.id] = c } }

        let compare = comparison(range: range, first: first, last: last, now: now, calendar: calendar)
        let previous = compare.map { c in all.filter { $0.date >= c.start && $0.date < c.end } }
        let days = max(1, insights.dailyTotals.count)
        let months = kind == .yearly
            ? monthRows(inRange, all: all, window: window, last: last, byID: byID, context: context, calendar: calendar) : []

        return ExportReportContent(
            kind: kind,
            kindLabel: kind == .monthly ? "Monthly report" : kind == .yearly ? "Yearly report" : "Custom range",
            periodTitle: title(kind: kind, window: window, first: first, last: last, calendar: calendar),
            periodLong: long(kind: kind, window: window, first: first, last: last, calendar: calendar),
            periodRow: "\(span(first, last, calendar: calendar)) · \(days) \(days == 1 ? "day" : "days")",
            days: days,
            compareName: compare?.name,
            compareLong: compare?.long,
            comparedWithRow: kind == .custom ? compare.map { span($0.start, $0.end.addingTimeInterval(-1), calendar: calendar) } : nil,
            preparedFor: preparedFor(),
            preparedOn: now,
            total: insights.total,
            count: insights.count,
            previousTotal: previous.map { $0.reduce(0) { $0 + $1.spendAmount } },
            perDay: insights.averagePerDay,
            perMonth: months.isEmpty ? 0 : insights.total / Double(months.count),
            biggestDay: insights.biggestDay,
            paidBack: all.filter { e in e.reimbursedAt.map { $0 >= window.start && $0 < window.end } ?? false }
                .reduce(0) { $0 + max(0, $1.amount - $1.spendAmount) },
            waiting: inRange.filter(\.isAwaitingReimbursement).reduce(0) { $0 + $1.reimburseExpectedAmount },
            privateLeftOut: privateLeftOut,
            categories: categoryRows(inRange, previous: previous, byID: byID),
            budgets: kind == .monthly ? budgetLines(inRange, context: context) : [],
            moneyBack: moneyBack(inRange, all: all, window: window, now: now, calendar: calendar),
            biggest: biggest(inRange),
            payees: insights.merchantBreakdown.prefix(5).map {
                Line(title: $0.name, detail: "\($0.count) \($0.count == 1 ? "payment" : "payments")", amount: $0.amount)
            },
            accounts: accounts(inRange),
            chart: chart(kind: kind, insights: insights, window: window, previous: previous, compare: compare, calendar: calendar),
            months: months,
            budgetYear: kind == .yearly ? budgetYear(inRange, window: window, last: last, context: context, calendar: calendar) : [],
            emptyRange: span(window.start, window.end.addingTimeInterval(-1), calendar: calendar, long: true),
            transactions: inRange.sorted { $0.date < $1.date }.map {
                Transaction(date: $0.date, description: $0.merchant ?? $0.note ?? $0.category?.name ?? "Expense",
                            category: $0.category?.name ?? "Uncategorised", colorHex: $0.category?.colorHex ?? otherHex,
                            account: $0.account?.name ?? "—", amount: $0.spendAmount)
            }
        )
    }

    static func kind(of range: ExportRange) -> Kind {
        switch range {
        case .month: .monthly
        case .year: .yearly
        case .allTime, .custom: .custom
        }
    }

    // MARK: Period words

    static func formatter(_ format: String) -> DateFormatter {
        let df = DateFormatter()
        df.dateFormat = format
        return df
    }

    /// "1–31 Dec", "12 Oct – 25 Dec", with years when they differ; `long` spells the months out and adds the year.
    static func span(_ start: Date, _ end: Date, calendar: Calendar, long: Bool = false) -> String {
        let month = long ? "MMMM" : "MMM"
        let year = long ? " yyyy" : ""
        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: end)
        let sameMonth = sameYear && calendar.component(.month, from: start) == calendar.component(.month, from: end)
        if sameMonth {
            let startDay = calendar.component(.day, from: start)
            let tail = formatter("d \(month)\(year)").string(from: end)
            return startDay == calendar.component(.day, from: end) ? tail : "\(startDay)–\(tail)"
        }
        if sameYear { return "\(formatter("d \(month)").string(from: start)) – \(formatter("d \(month)\(year)").string(from: end))" }
        return "\(formatter("d \(month) yyyy").string(from: start)) – \(formatter("d \(month) yyyy").string(from: end))"
    }

    private static func title(kind: Kind, window: (start: Date, end: Date), first: Date, last: Date, calendar: Calendar) -> String {
        switch kind {
        case .monthly: formatter("MMMM yyyy").string(from: window.start)
        case .yearly: formatter("yyyy").string(from: window.start)
        case .custom: span(first, last, calendar: calendar)
        }
    }

    private static func long(kind: Kind, window: (start: Date, end: Date), first: Date, last: Date, calendar: Calendar) -> String {
        switch kind {
        case .monthly, .yearly: span(window.start, window.end.addingTimeInterval(-1), calendar: calendar, long: true)
        case .custom: span(first, last, calendar: calendar, long: true)
        }
    }

    private static func preparedFor() -> String? {
        let d = UserDefaults.standard
        return UserName.fullName(first: d.string(forKey: UserName.key) ?? "", last: d.string(forKey: UserName.lastKey) ?? "")
    }

    // MARK: Comparison

    private struct Compare {
        let start: Date
        let end: Date
        let name: String
        let long: String
    }

    /// The period of the same length just before: the month before, the year before, or the N days before.
    /// A month or year still running compares with the same days of the one before.
    private static func comparison(range: ExportRange, first: Date, last: Date, now: Date, calendar: Calendar) -> Compare? {
        let w = range.interval(calendar: calendar)
        let running = range.isRunning(now: now, calendar: calendar)
        func back(_ d: Date, _ unit: Calendar.Component) -> Date? { calendar.date(byAdding: unit, value: -1, to: d) }
        switch range {
        case .month:
            guard let s = back(w.start, .month) else { return nil }
            let e = running ? (back(now, .month) ?? w.start) : w.start
            return Compare(start: s, end: e, name: formatter("MMMM").string(from: s), long: formatter("MMMM yyyy").string(from: s))
        case .year:
            guard let s = back(w.start, .year) else { return nil }
            let e = running ? (back(now, .year) ?? w.start) : w.start
            let year = formatter("yyyy").string(from: s)
            return Compare(start: s, end: e, name: year, long: year)
        case .allTime, .custom:
            let startDay = calendar.startOfDay(for: first)
            let length = (calendar.dateComponents([.day], from: startDay, to: calendar.startOfDay(for: last)).day ?? 0) + 1
            guard let s = calendar.date(byAdding: .day, value: -length, to: startDay) else { return nil }
            return Compare(start: s, end: startDay, name: "the \(length) days before", long: "the \(length) days before")
        }
    }

    // MARK: Categories

    private struct Totals {
        var amount: [UUID?: Double] = [:]
        var count: [UUID?: Int] = [:]
        var subs: [UUID?: [String?: Double]] = [:]
    }

    /// What counts in each category: items sorted into another category count there, as in Stats.
    @MainActor
    private static func totals(_ expenses: [Expense]) -> Totals {
        var t = Totals()
        for e in expenses {
            var seen = Set<UUID?>()
            for share in CategoryShare.split(e) {
                t.amount[share.categoryID, default: 0] += share.amount
                t.subs[share.categoryID, default: [:]][share.subcategory, default: 0] += share.amount
                if seen.insert(share.categoryID).inserted { t.count[share.categoryID, default: 0] += 1 }
            }
        }
        return t
    }

    @MainActor
    private static func categoryRows(_ expenses: [Expense], previous: [Expense]?, byID: [UUID: Category]) -> [CategoryRow] {
        let now = totals(expenses)
        let before = previous.map { totals($0) }
        return now.amount.filter { $0.value > 0.004 }
            .sorted { $0.value > $1.value }
            .map { id, amount in
                let category = id.flatMap { byID[$0] }
                let raw = (now.subs[id] ?? [:]).map { (name: $0.key, amount: $0.value) }
                return CategoryRow(
                    name: category?.name ?? "Uncategorised",
                    colorHex: category?.colorHex ?? otherHex,
                    iconKey: category?.iconKey ?? "questionmark.circle",
                    amount: amount,
                    count: now.count[id] ?? 0,
                    previous: before.map { $0.amount[id] ?? 0 },
                    parts: category.map { SubcategoryParts.merge(raw, of: $0) } ?? []
                )
            }
    }

    // MARK: Budgets

    /// Monthly category budgets. Overall budgets are left out: private expenses left out of the
    /// export would make them look lower than they are.
    @MainActor
    private static func monthlyBudgets(_ context: ModelContext?) -> [Budget] {
        ((try? context?.fetch(FetchDescriptor<Budget>())) ?? []).filter {
            $0.isActive && !$0.isVault && $0.period == .monthly && $0.category != nil && $0.amount > 0
        }
    }

    @MainActor
    private static func budgetLines(_ expenses: [Expense], context: ModelContext?) -> [BudgetLine] {
        monthlyBudgets(context).compactMap { b in
            guard let category = b.category else { return nil }
            let spent = expenses.filter { $0.category?.id == category.id }.reduce(0) { $0 + $1.spendAmount }
            guard spent > 0 else { return nil }
            return BudgetLine(name: category.name, colorHex: category.colorHex, spent: spent, limit: b.amount)
        }
        .sorted { $0.spent / $0.limit > $1.spent / $1.limit }
    }

    // MARK: Lists

    @MainActor
    private static func moneyBack(_ inRange: [Expense], all: [Expense], window: (start: Date, end: Date),
                                  now: Date, calendar: Calendar) -> [MoneyBack] {
        let day = formatter("d MMM")
        func bill(_ e: Expense) -> String { "\(e.merchant ?? e.note ?? e.category?.name ?? "Bill") · \(day.string(from: e.date))" }
        let came = all.compactMap { e -> MoneyBack? in
            guard let at = e.reimbursedAt, at >= window.start, at < window.end else { return nil }
            return MoneyBack(bill: bill(e), from: e.reimbursePayer ?? "—", status: "Came back \(day.string(from: at))",
                             cameBack: true, amount: max(0, e.amount - e.spendAmount))
        }
        let waiting = inRange.filter(\.isAwaitingReimbursement).map { e -> MoneyBack in
            let days = max(0, calendar.dateComponents([.day], from: calendar.startOfDay(for: e.date), to: calendar.startOfDay(for: now)).day ?? 0)
            return MoneyBack(bill: bill(e), from: e.reimbursePayer ?? "—", status: "Still waiting · \(days) \(days == 1 ? "day" : "days")",
                             cameBack: false, amount: e.reimburseExpectedAmount)
        }
        return Array((came + waiting).prefix(12))
    }

    @MainActor
    private static func biggest(_ expenses: [Expense]) -> [Line] {
        let day = formatter("d MMM")
        return expenses.sorted { $0.spendAmount > $1.spendAmount }.prefix(5).map { e in
            Line(title: e.merchant ?? e.note ?? e.category?.name ?? "Expense",
                 detail: "\(day.string(from: e.date)) · \(e.category?.name ?? "Uncategorised")", amount: e.spendAmount)
        }
    }

    @MainActor
    private static func accounts(_ expenses: [Expense]) -> [Line] {
        var sums: [String: Double] = [:]
        for e in expenses { sums[e.account?.name ?? "No account", default: 0] += e.spendAmount }
        return sums.filter { $0.value > 0.004 }.sorted { $0.value > $1.value }.prefix(6)
            .map { Line(title: $0.key, detail: "", amount: $0.value) }
    }

    // MARK: Chart

    @MainActor
    private static func chart(kind: Kind, insights: ExportInsights, window: (start: Date, end: Date),
                              previous: [Expense]?, compare: Compare?, calendar: Calendar) -> Chart? {
        let daily = insights.dailyTotals
        guard insights.total > 0, !daily.isEmpty else { return nil }
        if kind == .yearly { return monthBars(insights, window: window, calendar: calendar) }
        // A month is drawn across all its days, even while it's still running.
        let axisStart = kind == .monthly ? calendar.startOfDay(for: window.start) : calendar.startOfDay(for: daily[0].day)
        let offset = max(0, calendar.dateComponents([.day], from: axisStart, to: calendar.startOfDay(for: daily[0].day)).day ?? 0)
        let days = kind == .monthly ? (calendar.range(of: .day, in: .month, for: window.start)?.count ?? daily.count) : daily.count
        let weekly = days > 120
        func bucket(_ index: Int) -> Int { weekly ? index / 7 : index }
        let slots = bucket(days - 1) + 1
        var current = Array(repeating: 0.0, count: min(slots, bucket(offset + daily.count - 1) + 1))
        for (i, d) in daily.enumerated() where bucket(offset + i) < current.count { current[bucket(offset + i)] += d.total }
        var before = Array(repeating: 0.0, count: slots)
        if let previous, let compare {
            let base = calendar.startOfDay(for: compare.start)
            for e in previous {
                let i = calendar.dateComponents([.day], from: base, to: calendar.startOfDay(for: e.date)).day ?? -1
                if i >= 0, bucket(i) < slots { before[bucket(i)] += e.spendAmount }
            }
            if kind == .monthly, let end = calendar.dateComponents([.day], from: base, to: calendar.startOfDay(for: compare.end)).day {
                before = Array(before.prefix(max(1, bucket(max(0, end - 1)) + 1)))
            }
        }
        let day = formatter("d MMM")
        let biggest = current.indices.max { current[$0] < current[$1] }
        let biggestLabel = biggest.map { i -> String in
            let date = calendar.date(byAdding: .day, value: weekly ? i * 7 : i, to: axisStart) ?? axisStart
            return weekly ? "week of \(day.string(from: date))" : day.string(from: date)
        }
        let axisDates = [0, (days - 1) / 2, days - 1].map { calendar.date(byAdding: .day, value: $0, to: axisStart) ?? axisStart }
        return Chart(current: running(current), previous: previous == nil ? [] : running(before), slots: slots,
                     axis: axisDates.map { day.string(from: $0) }, barLabels: [], biggestIndex: biggest,
                     biggestLabel: biggestLabel, weekly: weekly)
    }

    private static func running(_ values: [Double]) -> [Double] {
        var sum = 0.0
        return values.map { v -> Double in
            sum += v
            return sum
        }
    }

    private static func monthBars(_ insights: ExportInsights, window: (start: Date, end: Date), calendar: Calendar) -> Chart {
        var sums = Array(repeating: 0.0, count: 12)
        for d in insights.dailyTotals {
            let m = calendar.component(.month, from: d.day) - 1
            if (0..<12).contains(m) { sums[m] += d.total }
        }
        let names = formatter("MMM")
        let full = formatter("MMMM")
        let dates = (0..<12).map { calendar.date(byAdding: .month, value: $0, to: window.start) ?? window.start }
        let biggest = sums.indices.max { sums[$0] < sums[$1] }
        return Chart(current: sums, previous: [], slots: 12, axis: [], barLabels: dates.map { names.string(from: $0) },
                     biggestIndex: biggest, biggestLabel: biggest.map { full.string(from: dates[$0]) }, weekly: false)
    }

    // MARK: Year

    @MainActor
    private static func monthRows(_ inRange: [Expense], all: [Expense], window: (start: Date, end: Date), last: Date,
                                  byID: [UUID: Category], context: ModelContext?, calendar: Calendar) -> [MonthRow] {
        let budgets = monthlyBudgets(context)
        let short = formatter("MMM yyyy")
        let full = formatter("MMMM")
        var rows: [MonthRow] = []
        var month = window.start
        var before: Double? = calendar.date(byAdding: .month, value: -1, to: window.start).map { s in
            all.filter { $0.date >= s && $0.date < window.start }.reduce(0) { $0 + $1.spendAmount }
        }
        while month <= last, rows.count < 12 {
            let next = calendar.date(byAdding: .month, value: 1, to: month) ?? window.end
            let inMonth = inRange.filter { $0.date >= month && $0.date < next }
            let spent = inMonth.reduce(0) { $0 + $1.spendAmount }
            // `?.key` flattens the optional, so keep the entry to tell "no spend" from "uncategorised".
            let top = totals(inMonth).amount.max { $0.value < $1.value }
            let topName = top.map { entry in entry.key.flatMap { byID[$0]?.name } ?? "Uncategorised" } ?? "—"
            let kept = budgets.filter { b in
                inMonth.filter { $0.category?.id == b.category?.id }.reduce(0) { $0 + $1.spendAmount } <= b.amount
            }.count
            rows.append(MonthRow(name: short.string(from: month), longName: full.string(from: month), spent: spent,
                                 previous: before, top: spent > 0 ? topName : "—", kept: kept, budgets: budgets.count))
            before = spent
            month = next
        }
        return rows
    }

    @MainActor
    private static func budgetYear(_ inRange: [Expense], window: (start: Date, end: Date), last: Date,
                                   context: ModelContext?, calendar: Calendar) -> [BudgetYear] {
        monthlyBudgets(context).compactMap { b in
            guard let category = b.category else { return nil }
            var months: [Bool] = []
            var month = window.start
            while month <= last, months.count < 12 {
                let next = calendar.date(byAdding: .month, value: 1, to: month) ?? window.end
                let spent = inRange.filter { $0.date >= month && $0.date < next && $0.category?.id == category.id }
                    .reduce(0) { $0 + $1.spendAmount }
                months.append(spent <= b.amount)
                month = next
            }
            return BudgetYear(name: category.name, colorHex: category.colorHex, months: months)
        }
    }

    // MARK: Derived

    /// The top categories shown on their own; the cover's "Others" and the table's folded row hold the same rest.
    var shownCategories: [CategoryRow] {
        categories.count > Self.topCategories + 1 ? Array(categories.prefix(Self.topCategories)) : categories
    }

    var foldedCategories: [CategoryRow] {
        categories.count > Self.topCategories + 1 ? Array(categories.dropFirst(Self.topCategories)) : []
    }

    /// The three biggest moves against the comparison period, in rupees.
    var moves: [(row: CategoryRow, change: Double)] {
        guard previousTotal != nil else { return [] }
        let all = categories.compactMap { r -> (row: CategoryRow, change: Double)? in r.previous.map { (row: r, change: r.amount - $0) } }
        return Array(all.filter { abs($0.change) >= 1 }.sorted { abs($0.change) > abs($1.change) }.prefix(3))
    }

    var biggestMonth: MonthRow? {
        months.max { $0.spent < $1.spent }.flatMap { $0.spent > 0 ? $0 : nil }
    }
}

// MARK: - Renderer

/// Draws [ExportReportContent] on A4 pages. Always light: PDFs ignore dark mode.
@MainActor
enum ExportReportPDF {
    typealias L = PDFLayout
    typealias Content = ExportReportContent

    // MARK: Colours

    static let ground = UIColor.from(hex: "#F6F4F0")
    static let brand = UIColor.from(hex: "#E8A33D")
    static let markUpper = UIColor.from(hex: "#F5A53A")
    static let markLower = UIColor.from(hex: "#E8692C")
    static let brandInk = UIColor.from(hex: "#8A4E00")
    static let ink = UIColor(white: 0.10, alpha: 1)
    static let ink2 = UIColor(white: 0.38, alpha: 1)
    static let ink3 = UIColor(white: 0.56, alpha: 1)
    static let rule = UIColor(white: 0.89, alpha: 1)
    static let zebraFill = UIColor(white: 0.972, alpha: 1)
    static let track = UIColor(white: 0.92, alpha: 1)

    /// Words-and-tint labels for states; change pills use `up` and `down` instead, so the two never read alike.
    struct Tone {
        let text: UIColor
        let fill: UIColor
        static let good = Tone(text: .from(hex: "#1F7A3A"), fill: .from(hex: "#E4F3E8"))
        static let wait = Tone(text: .from(hex: "#8A4E00"), fill: .from(hex: "#FBEFD9"))
        static let over = Tone(text: .from(hex: "#B42318"), fill: .from(hex: "#FCE8E6"))
        static let up = Tone(text: .from(hex: "#B4530A"), fill: .from(hex: "#FDEBD8"))
        static let down = Tone(text: .from(hex: "#1D5FA8"), fill: .from(hex: "#E3EEFA"))
    }

    /// A category colour softened over white for backgrounds; text on it stays dark.
    static func tint(_ hex: String, _ strength: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor.from(hex: hex).getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: 1 - (1 - r) * strength, green: 1 - (1 - g) * strength, blue: 1 - (1 - b) * strength, alpha: 1)
    }

    // MARK: Fonts

    /// Manrope, the app's text face; tabular figures for anything that lines up in columns.
    static func sans(_ size: CGFloat, _ weight: Font.Weight = .regular, tabular: Bool = false) -> UIFont {
        let base = TulaType.uiSans(size: size, weight: weight)
        guard tabular else { return base }
        let feature: [UIFontDescriptor.FeatureKey: Int] = [.type: kNumberSpacingType, .selector: kMonospacedNumbersSelector]
        return UIFont(descriptor: base.fontDescriptor.addingAttributes([.featureSettings: [feature]]), size: base.pointSize)
    }

    /// Instrument Serif, for the period title only.
    static func serif(_ size: CGFloat) -> UIFont {
        UIFont(name: TulaType.serif, size: size) ?? .systemFont(ofSize: size, weight: .regular)
    }

    // MARK: Entry

    static func render(_ content: Content, currencyCode: String, password: String? = nil) -> Data {
        // Laid out once to count the pages, then drawn with "Page n of N".
        let count = draw(content, code: currencyCode, totalPages: 0).pages
        return draw(content, code: currencyCode, totalPages: count, password: password).data
    }

    private static func draw(_ c: Content, code: String, totalPages: Int, password: String? = nil) -> (data: Data, pages: Int) {
        var pages = 0
        let format = UIGraphicsPDFRendererFormat()
        if let password {
            format.documentInfo = [
                kCGPDFContextUserPassword as String: password,
                kCGPDFContextOwnerPassword as String: password,
                // 40 bits unless told otherwise, which a laptop breaks in minutes.
                kCGPDFContextEncryptionKeyLength as String: 128,
            ]
        }
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: L.page), format: format).pdfData { ctx in
            let pager = Pager(ctx: ctx, content: c, total: totalPages)
            Report(c: c, code: code, pager: pager).run()
            pager.finish()
            pages = pager.number
        }
        return (data, pages)
    }

    /// The app icon's two beams: a light upper one over a deeper lower one, with a gap between them
    /// (a ground-coloured stroke around the upper beam) so they never read as one shape.
    static func mark(in rect: CGRect) {
        guard let cg = UIGraphicsGetCurrentContext() else { return }
        let upper = TulaMarkPart.upper.path(in: rect).cgPath
        cg.saveGState()
        cg.setFillColor(markLower.cgColor)
        cg.addPath(TulaMarkPart.lower.path(in: rect).cgPath)
        cg.fillPath()
        cg.setStrokeColor(ground.cgColor)
        cg.setLineWidth(max(0.8, rect.width * 0.09))
        cg.setLineJoin(.round)
        cg.addPath(upper)
        cg.strokePath()
        cg.setFillColor(markUpper.cgColor)
        cg.addPath(upper)
        cg.fillPath()
        cg.restoreGState()
    }

    // MARK: Pages

    /// Where the next card goes, and the header and footer every page gets.
    final class Pager {
        let ctx: UIGraphicsPDFRendererContext
        let header: String
        let footer: String
        let total: Int
        var number = 0
        var y: CGFloat = 0
        var open = false

        init(ctx: UIGraphicsPDFRendererContext, content: Content, total: Int) {
            self.ctx = ctx
            self.total = total
            header = "Spending report · \(content.periodLong)"
            let name = content.kind == .monthly ? "Monthly report" : content.kind == .yearly ? "Yearly report" : "Custom report"
            footer = "Tula · \(name) · \(content.kind == .custom ? content.periodLong : content.periodTitle)"
        }

        var room: CGFloat { L.contentBottom - y }

        func begin() {
            ctx.beginPage()
            number += 1
            open = true
            let pen = Pen(on: true)
            pen.rect(CGRect(origin: .zero, size: L.page), ExportReportPDF.ground)
            ExportReportPDF.mark(in: CGRect(x: L.marginX, y: L.marginY + 1, width: 10, height: 10))
            pen.text("Tula", ExportReportPDF.sans(9.5, .bold), ExportReportPDF.ink, x: L.marginX + 17, y: L.marginY - 1, w: 80)
            pen.text(header, ExportReportPDF.sans(8), ExportReportPDF.ink2, x: L.marginX + 100, y: L.marginY + 1,
                     w: L.contentWidth - 100, align: .right)
            y = L.contentTop
        }

        func finish() {
            guard open else { return }
            let pen = Pen(on: true)
            pen.rect(CGRect(x: L.marginX, y: L.footerRuleY, width: L.contentWidth, height: 0.5), ExportReportPDF.rule)
            ExportReportPDF.mark(in: CGRect(x: L.marginX, y: L.footerTextY + 1, width: 7, height: 7))
            pen.text(footer, ExportReportPDF.sans(7.5), ExportReportPDF.ink2, x: L.marginX + 13, y: L.footerTextY - 0.5, w: L.contentWidth - 100)
            let pageText = total > 0 ? "Page \(number) of \(total)" : "Page \(number)"
            pen.text(pageText, ExportReportPDF.sans(7.5, tabular: true), ExportReportPDF.ink2, x: L.marginX, y: L.footerTextY - 0.5,
                     w: L.contentWidth, align: .right)
            open = false
        }

        /// Starts a new page when `height` doesn't fit.
        func ensure(_ height: CGFloat) {
            if !open { begin(); return }
            if height > room && y > L.contentTop { newPage() }
        }

        func newPage() {
            finish()
            begin()
        }
    }

    /// Draws when `on`, measures either way: every block returns the height it takes.
    struct Pen {
        let on: Bool

        @discardableResult
        func text(_ s: String, _ font: UIFont, _ color: UIColor, x: CGFloat, y: CGFloat, w: CGFloat,
                  align: NSTextAlignment = .left, wrap: Bool = false) -> CGFloat {
            // Names typed with stray spaces ("Investments ") never leave double gaps in a sentence.
            let s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            let p = NSMutableParagraphStyle()
            p.alignment = align
            p.lineBreakMode = wrap ? .byWordWrapping : .byTruncatingTail
            let str = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
            let options: NSStringDrawingOptions = wrap ? [.usesLineFragmentOrigin, .usesFontLeading] : [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
            let size = CGSize(width: max(1, w), height: .greatestFiniteMagnitude)
            let h: CGFloat = wrap ? ceil(str.boundingRect(with: size, options: options, context: nil).height) : ceil(font.lineHeight)
            if on { str.draw(with: CGRect(x: x, y: y, width: max(1, w), height: h + 2), options: options, context: nil) }
            return h
        }

        func width(_ s: String, _ font: UIFont) -> CGFloat {
            ceil(NSAttributedString(string: s, attributes: [.font: font]).size().width)
        }

        func rect(_ r: CGRect, _ color: UIColor, radius: CGFloat = 0) {
            guard on else { return }
            color.setFill()
            if radius > 0 { UIBezierPath(roundedRect: r, cornerRadius: radius).fill() } else { UIRectFill(r) }
        }

        func hairline(y: CGFloat, from x0: CGFloat = L.innerLeft, to x1: CGFloat = L.innerRight) {
            rect(CGRect(x: x0, y: y, width: x1 - x0, height: 0.5), ExportReportPDF.rule)
        }

        func dot(_ center: CGPoint, _ radius: CGFloat, _ color: UIColor) {
            guard on else { return }
            color.setFill()
            UIBezierPath(ovalIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).fill()
        }

        /// A small label in a box, right-aligned at `right` and centred on `midY`. Rounded for change, square for state.
        @discardableResult
        func pill(_ s: String, right: CGFloat, midY: CGFloat, tone: Tone, square: Bool = false) -> CGFloat {
            let font = ExportReportPDF.sans(7.5, .bold, tabular: true)
            let w = width(s, font) + 12
            let r = CGRect(x: right - w, y: midY - 7, width: w, height: 14)
            rect(r, tone.fill, radius: square ? 3 : 7)
            text(s, font, tone.text, x: r.minX, y: midY - font.lineHeight / 2, w: w, align: .center)
            return w
        }

        /// The width a pill takes, for sizing a column of them.
        func pillWidth(_ s: String) -> CGFloat { width(s, ExportReportPDF.sans(7.5, .bold, tabular: true)) + 12 }

        /// A pill that leads a row: left-aligned at `left`.
        @discardableResult
        func pill(_ s: String, left: CGFloat, midY: CGFloat, tone: Tone) -> CGFloat {
            pill(s, right: left + pillWidth(s), midY: midY, tone: tone)
        }

        func symbol(_ name: String, _ color: UIColor, in r: CGRect, pointSize: CGFloat) {
            guard on else { return }
            let config = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            guard let image = (UIImage(systemName: name, withConfiguration: config) ?? UIImage(systemName: "circle.fill", withConfiguration: config))?
                .withTintColor(color, renderingMode: .alwaysOriginal) else { return }
            let s = image.size
            image.draw(in: CGRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height))
        }

        /// The category's icon in a rounded square tinted from its own colour, as in the app.
        func icon(_ name: String, hex: String, at origin: CGPoint, size: CGFloat) {
            let r = CGRect(x: origin.x, y: origin.y, width: size, height: size)
            rect(r, ExportReportPDF.tint(hex, 0.2), radius: size * 0.28)
            symbol(name, .from(hex: hex), in: r, pointSize: size * 0.5)
        }
    }
}

// MARK: - Report

extension ExportReportPDF {
    /// The sections in order. Each section takes a pen and a top edge and returns its height:
    /// measured with the pen off, placed on a page where it fits, then drawn.
    struct Report {
        let c: Content
        let code: String
        let pager: Pager

        /// Exact amounts, for tables of expenses, totals and the grand total.
        func money(_ v: Double) -> String { Currency.plainFormat(v, code: code) }
        /// Whole amounts, for sentences, pills and derived figures, where paise are noise.
        func whole(_ v: Double) -> String { Currency.plainFormat(v.rounded(), code: code) }

        /// Top of a single line of `font` centred on `midY`.
        func centred(_ font: UIFont, _ midY: CGFloat) -> CGFloat { midY - font.lineHeight / 2 }

        func run() {
            pager.begin()
            place(cover)
            guard c.count > 0 else { place(empty); return }
            place(summary)
            if c.shownCategories.count > 1 { place(blocks) }
            if c.chart != nil { placeChart() }
            if c.kind == .yearly {
                if !c.months.isEmpty { place(monthByMonth) }
                if !c.budgetYear.isEmpty { place(budgetYear) }
                if c.months.count > 1 { place(worthKnowing) }
            } else if !c.moves.isEmpty {
                place(moves)
            }
            place(categoryTable)
            if !insideTop.isEmpty { place(inside) }
            if !c.budgets.isEmpty { place(budgets) }
            if !c.moneyBack.isEmpty { place(moneyBack) }
            if !c.biggest.isEmpty { place(biggest) }
            if !c.payees.isEmpty { place(payees) }
            if c.accounts.count > 1 { place(paidFrom) }
            transactions()
            place(grandTotal)
            place(notes)
        }

        /// The chart takes what's left on the page (a plot of 80–120pt) so it stays beside the cover;
        /// with less room than that it moves to the next page at full height.
        func placeChart() {
            let fixed = chart(Pen(on: false), 0, height: 0)
            let room = pager.room - fixed
            let height: CGFloat = room >= chartMin ? min(chartMax, room) : chartMax
            place { chart($0, $1, height: height) }
        }

        /// Plot area plus the axis labels under it (26pt).
        var chartMin: CGFloat { 80 + 26 }
        var chartMax: CGFloat { 120 + 26 }

        /// Measures a card, moves to a new page when it doesn't fit, then draws it.
        func place(_ block: (Pen, CGFloat) -> CGFloat) {
            let h = block(Pen(on: false), 0)
            pager.ensure(h)
            _ = block(Pen(on: true), pager.y)
            pager.y += h + L.cardGap
        }

        // MARK: Card chrome

        /// A white card around `body`, which lays out from the top of the padded area and returns its height.
        func cardBlock(_ pen: Pen, _ y: CGFloat, fill: UIColor = .white, body: (Pen, CGFloat) -> CGFloat) -> CGFloat {
            let h = body(Pen(on: false), 0) + 2 * L.cardPadding
            pen.rect(CGRect(x: L.marginX, y: y, width: L.contentWidth, height: h), fill, radius: L.cardRadius)
            if pen.on { _ = body(pen, y + L.cardPadding) }
            return h
        }

        /// Section heading, an optional right-hand aside, and the one-line explanation; returns the height to the content.
        @discardableResult
        func heading(_ pen: Pen, y: CGFloat, _ title: String, note: String, aside: String? = nil) -> CGFloat {
            let titleFont = sans(12, .bold)
            let asideW: CGFloat = aside == nil ? 0 : 170
            pen.text(title, titleFont, ink, x: L.innerLeft, y: y, w: L.innerWidth - asideW)
            if let aside { pen.text(aside, sans(8.5), ink2, x: L.innerRight - asideW, y: y + 2, w: asideW, align: .right) }
            let titleH = ceil(titleFont.lineHeight)
            let noteH = pen.text(note, sans(8.5), ink2, x: L.innerLeft, y: y + titleH + L.headingToNote, w: L.innerWidth, wrap: true)
            return titleH + L.headingToNote + noteH + L.noteToContent
        }

        var periodWord: String { c.kind == .monthly ? "month" : c.kind == .yearly ? "year" : "range" }

        var sinceWords: String {
            guard let name = c.compareName else { return "" }
            return c.kind == .custom ? "compared with \(name)" : "since \(name)"
        }

        // MARK: Cover

        func cover(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y, fill: tint("#E8A33D", c.count == 0 ? 0.12 : 0.24)) { p, top in coverBody(p, top: top) }
        }

        func coverBody(_ p: Pen, top: CGFloat) -> CGFloat {
            var yy = top
            let lf = sans(7.5, .bold)
            let lw = p.width(c.kindLabel, lf) + 14
            p.rect(CGRect(x: L.innerLeft, y: yy, width: lw, height: 16), .white, radius: 8)
            p.text(c.kindLabel, lf, brandInk, x: L.innerLeft, y: yy + 8 - lf.lineHeight / 2, w: lw, align: .center)
            yy += 16 + 8
            yy += p.text(c.periodTitle, serif(26), ink, x: L.innerLeft, y: yy, w: L.innerWidth) + 2
            let totalFont = sans(28, .bold, tabular: true)
            let totalText = money(c.total)
            p.text(totalText, totalFont, ink, x: L.innerLeft, y: yy, w: L.innerWidth)
            if let chip = changeChip {
                let chipFont = sans(8, .semibold)
                let x = L.innerLeft + p.width(totalText, totalFont) + 10
                let w = p.width(chip, chipFont) + 14
                let mid = yy + totalFont.lineHeight / 2 + 1
                p.rect(CGRect(x: x, y: mid - 9, width: w, height: 18), ink, radius: 9)
                p.text(chip, chipFont, .white, x: x, y: mid - chipFont.lineHeight / 2, w: w, align: .center)
            }
            yy += ceil(totalFont.lineHeight) + 4
            if c.count == 0 {
                yy += p.text("Nothing spent in this period.", sans(10), ink2, x: L.innerLeft, y: yy, w: L.innerWidth)
            } else {
                yy += p.text(contextLine, sans(9), ink2, x: L.innerLeft, y: yy, w: L.innerWidth, wrap: true) + 8
                yy += p.text(headline, sans(10, .medium), ink, x: L.innerLeft, y: yy, w: L.innerWidth, wrap: true)
            }
            return yy - top
        }

        var changeChip: String? {
            guard c.count > 0, let prev = c.previousTotal, let name = c.compareName,
                  let change = SpendChange.between(c.total, prev) else { return nil }
            return "\(change.isUp ? "▲" : "▼") \(change.label) vs \(name)"
        }

        var contextLine: String {
            let categories = c.categories.count
            let spread = "\(c.count.formatted()) \(c.count == 1 ? "expense" : "expenses") in \(categories) \(categories == 1 ? "category" : "categories")"
            switch c.kind {
            case .yearly:
                return "\(whole(c.perMonth)) a month on average · \(spread)"
            case .custom:
                return "\(c.days) days · \(whole(c.perDay)) a day · \(spread)"
            case .monthly:
                guard let prev = c.previousTotal, let name = c.compareName, abs(c.total - prev) >= 1 else { return spread }
                return "\(whole(abs(c.total - prev))) \(c.total >= prev ? "more" : "less") than \(name) · \(spread)"
            }
        }

        var headline: String {
            guard let top = c.categories.first else { return "" }
            if c.categories.count == 1 { return "All of it went to \(top.name)." }
            let share = Int((top.amount / max(c.total, 1) * 100).rounded())
            var s = c.kind == .monthly
                ? "Most of it went to \(top.name) (\(whole(top.amount)), \(share)%)."
                : "Most of it went to \(top.name) (\(share)%)."
            if c.kind == .yearly {
                if let month = c.biggestMonth { s += " \(month.longName) was the biggest month." }
            } else if let grew = c.moves.first(where: { $0.change > 0 }) {
                s += grew.row.name == top.name
                    ? " \(top.name) also grew the most \(sinceWords)."
                    : " \(grew.row.name) grew the most \(sinceWords)."
            }
            return s
        }

        // MARK: Summary

        var summaryRows: [(label: String, value: String)] {
            var rows: [(label: String, value: String)] = [("Period", c.periodRow)]
            if c.kind == .custom, let row = c.comparedWithRow, let prev = c.previousTotal {
                rows.append(("Compared with", "\(row) · \(money(prev))"))
            }
            rows.append(("Expenses", c.count.formatted()))
            if c.kind == .yearly {
                rows.append(("Monthly average", whole(c.perMonth)))
                if let m = c.biggestMonth { rows.append(("Biggest month", "\(m.name.prefix(3)) · \(money(m.spent))")) }
            } else {
                rows.append(("Daily average", whole(c.perDay)))
                if c.kind == .monthly, let d = c.biggestDay {
                    rows.append(("Biggest day", "\(ExportReportContent.formatter("d MMM").string(from: d.day)) · \(money(d.total))"))
                }
            }
            if c.paidBack > 0 { rows.append(("Money back received", money(c.paidBack))) }
            if c.waiting > 0 { rows.append(("Still waiting to come back", money(c.waiting))) }
            return rows
        }

        func summary(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                var note = c.kind == .custom && c.compareName != nil
                    ? "This range in numbers, against the same number of days just before it."
                    : "The \(periodWord) in numbers."
                if let name = c.preparedFor {
                    note += " Prepared for \(name) on \(ExportReportContent.formatter("d MMMM yyyy").string(from: c.preparedOn))."
                }
                var yy = top + heading(p, y: top, "Summary", note: note)
                let colGap: CGFloat = 24
                let colW = (L.innerWidth - colGap) / 2
                let rows = summaryRows
                let perColumn = (rows.count + 1) / 2
                for (i, row) in rows.enumerated() {
                    let x = L.innerLeft + CGFloat(i / perColumn) * (colW + colGap)
                    let ry = yy + CGFloat(i % perColumn) * L.rowHeight
                    let mid = ry + L.rowHeight / 2
                    p.text(row.label, sans(8.5), ink2, x: x, y: centred(sans(8.5), mid), w: colW * 0.55)
                    p.text(row.value, sans(9, .semibold, tabular: true), ink, x: x + colW * 0.4, y: centred(sans(9, .semibold, tabular: true), mid),
                           w: colW * 0.6, align: .right)
                    p.hairline(y: ry + L.rowHeight - 0.5, from: x, to: x + colW)
                }
                yy += CGFloat(perColumn) * L.rowHeight
                if c.privateLeftOut {
                    yy += 8
                    p.symbol("lock.fill", ink2, in: CGRect(x: L.innerLeft, y: yy, width: 10, height: 12), pointSize: 8)
                    yy += p.text("Private expenses are left out of this report.", sans(8.5), ink2, x: L.innerLeft + 14, y: yy, w: L.innerWidth - 14)
                }
                return yy - top
            }
        }

        // MARK: Where it went

        /// The same top categories as the table, the rest as "Others".
        var blockItems: [(name: String, hex: String, amount: Double)] {
            var items = c.shownCategories.map { (name: $0.name, hex: $0.colorHex, amount: $0.amount) }
            let rest = c.foldedCategories.reduce(0) { $0 + $1.amount }
            if rest > 0 { items.append((name: "Others", hex: ExportReportContent.otherHex, amount: rest)) }
            return items
        }

        func blocks(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                let note = c.kind == .yearly
                    ? "Each block is a category, sized by how much went to it over the year."
                    : "Each block is a category, sized by how much went to it."
                let yy = top + heading(p, y: top, "Where it went", note: note, aside: "of \(whole(c.total))")
                // Short enough that cover, summary, blocks and the chart share page 1.
                let height: CGFloat = 96
                drawBlocks(p, CGRect(x: L.innerLeft, y: yy, width: L.innerWidth, height: height))
                return yy - top + height
            }
        }

        /// The biggest category on the left, the rest in up to two rows on the right, each sized by amount.
        func drawBlocks(_ p: Pen, _ r: CGRect) {
            let items = blockItems
            guard p.on, let lead = items.first else { return }
            let total = max(items.reduce(0) { $0 + $1.amount }, 1)
            let gap: CGFloat = 6
            let leftW = (r.width - gap) * CGFloat(min(0.6, max(0.3, lead.amount / total)))
            tile(p, lead, share: lead.amount / total, rect: CGRect(x: r.minX, y: r.minY, width: leftW, height: r.height), big: true)
            let rest = Array(items.dropFirst())
            guard !rest.isEmpty else { return }
            let rows = rest.count > 3 ? [Array(rest.prefix(3)), Array(rest.dropFirst(3))] : [rest]
            let rowH = (r.height - gap * CGFloat(rows.count - 1)) / CGFloat(rows.count)
            let rightX = r.minX + leftW + gap
            for (ri, row) in rows.enumerated() {
                let sum = max(row.reduce(0) { $0 + $1.amount }, 1)
                let usable = r.maxX - rightX - gap * CGFloat(row.count - 1)
                var x = rightX
                for item in row {
                    let w = usable * CGFloat(item.amount / sum)
                    tile(p, item, share: item.amount / total,
                         rect: CGRect(x: x, y: r.minY + CGFloat(ri) * (rowH + gap), width: w, height: rowH), big: false)
                    x += w + gap
                }
            }
        }

        /// A block tinted from the category's own colour, with its swatch, name and share.
        func tile(_ p: Pen, _ item: (name: String, hex: String, amount: Double), share: Double, rect: CGRect, big: Bool) {
            p.rect(rect, tint(item.hex, 0.22), radius: 8)
            if rect.width >= 52 {
                p.rect(CGRect(x: rect.minX + 8, y: rect.minY + 11, width: 6, height: 6), .from(hex: item.hex), radius: 1.5)
                p.text(item.name, sans(8, .semibold), ink, x: rect.minX + 18, y: rect.minY + 7.5, w: rect.width - 24)
            }
            let f = sans(big ? 22 : 13, .bold, tabular: true)
            p.text("\(Int((share * 100).rounded()))%", f, ink, x: rect.minX + 8, y: rect.maxY - f.lineHeight - 6, w: rect.width - 12)
        }

        // MARK: Chart

        func chart(_ pen: Pen, _ y: CGFloat, height: CGFloat) -> CGFloat {
            guard let chart = c.chart else { return 0 }
            return cardBlock(pen, y) { p, top in
                let title: String
                let note: String
                if c.kind == .yearly {
                    title = "Each month"
                    note = "How much you spent in each month. The dashed line is your monthly average."
                } else {
                    title = "Spent so far"
                    let through = c.kind == .monthly ? "the month" : "the range"
                    note = c.compareName.map { "Your running total through \(through). The dashed line is \($0)." }
                        ?? "Your running total through \(through)."
                }
                let unit = c.kind == .yearly ? "month" : chart.weekly ? "week" : "day"
                let aside = chart.biggestLabel.map { "Biggest \(unit): \($0)" }
                let yy = top + heading(p, y: top, title, note: note, aside: aside)
                let r = CGRect(x: L.innerLeft, y: yy, width: L.innerWidth, height: height)
                if c.kind == .yearly { drawMonthBars(p, chart, r) } else { drawRunning(p, chart, r) }
                return yy - top + height
            }
        }

        /// A round ceiling for the axis: 1, 2, 2.5 or 5 times a power of ten.
        func niceMax(_ v: Double) -> Double {
            guard v > 0 else { return 1 }
            let magnitude = pow(10, floor(log10(v)))
            for step in [1.0, 2.0, 2.5, 5.0, 10.0] where step * magnitude >= v { return step * magnitude }
            return 10 * magnitude
        }

        /// Short axis amounts: ₹40k, ₹1.2L.
        func compact(_ v: Double) -> String {
            let symbol = Currency.symbol(for: code)
            if v >= 100_000 { return "\(symbol)\(String(format: "%.1fL", v / 100_000))" }
            if v >= 1_000 { return "\(symbol)\(String(format: "%.0fk", v / 1_000))" }
            return whole(v)
        }

        /// Three light gridlines with amounts on the left; returns the plot area.
        func grid(_ p: Pen, _ r: CGRect, top: Double) -> CGRect {
            let labelW: CGFloat = 38
            let plot = CGRect(x: r.minX + labelW, y: r.minY + 6, width: r.width - labelW - 60, height: r.height - 26)
            for i in 0...3 {
                let gy = plot.maxY - plot.height * CGFloat(i) / 3
                p.hairline(y: gy, from: plot.minX, to: plot.maxX)
                p.text(compact(top * Double(i) / 3), sans(7, tabular: true), ink3, x: r.minX, y: gy - 5, w: labelW - 6, align: .right)
            }
            return plot
        }

        /// The running total as an amber line with a soft fill, the comparison period dashed, the end values
        /// labelled, and a dot on the biggest day.
        func drawRunning(_ p: Pen, _ chart: Content.Chart, _ r: CGRect) {
            let lastNow = chart.current.last ?? 0
            let lastBefore = chart.previous.last ?? 0
            let top = niceMax(max(lastNow, lastBefore))
            let plot = grid(p, r, top: top)
            for (i, label) in chart.axis.enumerated() {
                let x = plot.minX + plot.width * CGFloat(i) / CGFloat(max(1, chart.axis.count - 1))
                let align: NSTextAlignment = i == 0 ? .left : i == chart.axis.count - 1 ? .right : .center
                let lx: CGFloat = align == .left ? x : align == .right ? x - 60 : x - 30
                p.text(label, sans(7.5), ink3, x: lx, y: plot.maxY + 6, w: 60, align: align)
            }
            guard p.on, chart.slots > 1, !chart.current.isEmpty else { return }
            func point(_ i: Int, _ v: Double) -> CGPoint {
                CGPoint(x: plot.minX + plot.width * CGFloat(i) / CGFloat(chart.slots - 1), y: plot.maxY - plot.height * CGFloat(v / top))
            }
            func path(_ values: [Double]) -> UIBezierPath {
                let path = UIBezierPath()
                for (i, v) in values.enumerated() { if i == 0 { path.move(to: point(i, v)) } else { path.addLine(to: point(i, v)) } }
                return path
            }
            if chart.previous.count > 1 {
                let dashed = path(chart.previous)
                dashed.lineWidth = 1
                dashed.setLineDash([3, 3], count: 2, phase: 0)
                ink3.setStroke()
                dashed.stroke()
            }
            let line = path(chart.current)
            if let area = line.copy() as? UIBezierPath {
                area.addLine(to: CGPoint(x: point(chart.current.count - 1, 0).x, y: plot.maxY))
                area.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
                area.close()
                brand.withAlphaComponent(0.16).setFill()
                area.fill()
            }
            line.lineWidth = 1.8
            line.lineJoinStyle = .round
            brand.setStroke()
            line.stroke()
            if let b = chart.biggestIndex, b < chart.current.count { p.dot(point(b, chart.current[b]), 2.5, brandInk) }
            let end = point(chart.current.count - 1, lastNow)
            p.dot(end, 3.5, brand)
            p.text(compact(lastNow), sans(8, .bold, tabular: true), ink, x: end.x + 6, y: end.y - 6, w: 54)
            if chart.previous.count > 1 {
                let before = point(chart.previous.count - 1, lastBefore)
                p.dot(before, 2.5, ink3)
                if abs(before.y - end.y) > 12 || before.x < end.x - 40 {
                    p.text(compact(lastBefore), sans(7.5, tabular: true), ink2, x: before.x + 6, y: before.y - 5, w: 54)
                }
            }
        }

        /// One bar per month, the biggest in brand amber, with the monthly average dashed across.
        func drawMonthBars(_ p: Pen, _ chart: Content.Chart, _ r: CGRect) {
            let top = niceMax(chart.current.max() ?? 0)
            let plot = grid(p, r, top: top)
            let slot = plot.width / 12
            for (i, v) in chart.current.enumerated() {
                let h = plot.height * CGFloat(v / top)
                let color: UIColor = i == chart.biggestIndex ? brand : tint("#E8A33D", 0.45)
                p.rect(CGRect(x: plot.minX + CGFloat(i) * slot + slot * 0.18, y: plot.maxY - h, width: slot * 0.64, height: h), color, radius: 2)
                p.text(chart.barLabels[i], sans(7), ink3, x: plot.minX + CGFloat(i) * slot, y: plot.maxY + 6, w: slot, align: .center)
            }
            let elapsed = (chart.current.lastIndex { $0 > 0 } ?? -1) + 1
            guard elapsed > 0, p.on else { return }
            let average = chart.current.prefix(elapsed).reduce(0, +) / Double(elapsed)
            let ay = plot.maxY - plot.height * CGFloat(average / top)
            let dashed = UIBezierPath()
            dashed.move(to: CGPoint(x: plot.minX, y: ay))
            dashed.addLine(to: CGPoint(x: plot.maxX, y: ay))
            dashed.lineWidth = 1
            dashed.setLineDash([3, 3], count: 2, phase: 0)
            ink2.setStroke()
            dashed.stroke()
            p.text("Average \(compact(average))", sans(7.5, .semibold), ink2, x: plot.maxX + 4, y: ay - 5, w: 58)
        }

        // MARK: What changed

        func moves(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                var yy = top + heading(p, y: top, "What changed \(sinceWords)", note: "The three biggest moves, in plain words.")
                func label(_ m: (row: Content.CategoryRow, change: Double)) -> String { "\(m.change > 0 ? "▲" : "▼") \(whole(abs(m.change)))" }
                let textX = L.innerLeft + (c.moves.map { p.pillWidth(label($0)) }.max() ?? 0) + 10
                let font = sans(9)
                for (i, m) in c.moves.enumerated() {
                    let up = m.change > 0
                    let sentence = "\(m.row.name) went \(up ? "up" : "down") from \(whole(m.row.previous ?? 0)) to \(whole(m.row.amount))."
                    let textH = Pen(on: false).text(sentence, font, ink, x: textX, y: 0, w: L.innerRight - textX, wrap: true)
                    let rowH = max(L.rowHeight, textH + 8)
                    let mid = yy + rowH / 2
                    p.pill(label(m), left: L.innerLeft, midY: mid, tone: up ? .up : .down)
                    p.text(sentence, font, ink, x: textX, y: mid - textH / 2, w: L.innerRight - textX, wrap: true)
                    yy += rowH
                    if i < c.moves.count - 1 { p.hairline(y: yy - 0.5) }
                }
                return yy - top
            }
        }

        // MARK: Category table

        /// Right edges of the number columns, so every amount lines up on the same edge.
        var columns: (amount: CGFloat, change: CGFloat, share: CGFloat, count: CGFloat) {
            let amount = L.innerRight
            return (amount, amount - 96, amount - 172, amount - 228)
        }

        var nameLeft: CGFloat { L.innerLeft + 20 }

        func changeCell(_ p: Pen, now: Double, before: Double?, right: CGFloat, midY: CGFloat) {
            guard let before else {
                p.text("—", sans(8.5), ink3, x: right - 60, y: centred(sans(8.5), midY), w: 60, align: .right)
                return
            }
            if let change = SpendChange.between(now, before) {
                p.pill("\(change.isUp ? "▲" : "▼") \(change.label)", right: right, midY: midY, tone: change.isUp ? .up : .down)
            } else {
                let text = before >= SpendChange.minimumBase && now > 0 ? "No change" : "—"
                p.text(text, sans(8), ink3, x: right - 60, y: centred(sans(8), midY), w: 60, align: .right)
            }
        }

        func tableHeader(_ p: Pen, y: CGFloat, _ labels: [(text: String, x: CGFloat, align: NSTextAlignment)]) -> CGFloat {
            for label in labels {
                let lx: CGFloat = label.align == .right ? label.x - 90 : label.x
                p.text(label.text, sans(7.5, .semibold), ink2, x: lx, y: y, w: 90, align: label.align)
            }
            p.hairline(y: y + 15.5)
            return 16
        }

        func zebra(_ p: Pen, y: CGFloat, index: Int, height: CGFloat = L.rowHeight) {
            // Stripes reach half the card padding past the text edges, so text keeps one left and right edge.
            if index % 2 == 1 {
                p.rect(CGRect(x: L.innerLeft - L.cellPadding, y: y, width: L.innerWidth + 2 * L.cellPadding, height: height), zebraFill, radius: 4)
            }
        }

        func categoryTable(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                let note: String
                if c.categories.count == 1 {
                    note = "One category this \(periodWord), so there is no chart."
                } else {
                    let compare = c.compareName.map { " Change compares with \($0)." } ?? ""
                    note = "Bills split into items count each item under its own category.\(compare)"
                }
                var yy = top + heading(p, y: top, "Spending by category", note: note)
                let col = columns
                yy += tableHeader(p, y: yy, [("Category", L.innerLeft, .left), ("Expenses", col.count, .right),
                                             ("Share", col.share, .right), ("Change", col.change, .right), ("Amount", col.amount, .right)])
                for (i, row) in c.shownCategories.enumerated() {
                    zebra(p, y: yy, index: i)
                    categoryRow(p, row, y: yy)
                    yy += L.rowHeight
                }
                if !c.foldedCategories.isEmpty {
                    yy += foldedRow(p, y: yy, index: c.shownCategories.count)
                }
                p.hairline(y: yy)
                let mid = yy + L.rowHeight / 2
                p.text("Total", sans(9, .bold), ink, x: L.innerLeft, y: centred(sans(9, .bold), mid), w: 120)
                p.text(c.count.formatted(), sans(8.5, .semibold, tabular: true), ink, x: col.count - 60, y: centred(sans(8.5, .semibold, tabular: true), mid), w: 60, align: .right)
                p.text("100%", sans(8.5, .semibold, tabular: true), ink, x: col.share - 60, y: centred(sans(8.5, .semibold, tabular: true), mid), w: 60, align: .right)
                changeCell(p, now: c.total, before: c.previousTotal, right: col.change, midY: mid)
                p.text(money(c.total), sans(9, .bold, tabular: true), ink, x: col.amount - 90, y: centred(sans(9, .bold, tabular: true), mid), w: 90, align: .right)
                return yy + L.rowHeight - top
            }
        }

        func categoryRow(_ p: Pen, _ row: Content.CategoryRow, y: CGFloat) {
            let col = columns
            let mid = y + L.rowHeight / 2
            p.icon(row.iconKey, hex: row.colorHex, at: CGPoint(x: L.innerLeft, y: mid - 7), size: 14)
            p.text(row.name, sans(9, .medium), ink, x: nameLeft, y: centred(sans(9, .medium), mid), w: col.count - 64 - nameLeft)
            p.text("\(row.count)", sans(8.5, tabular: true), ink2, x: col.count - 60, y: centred(sans(8.5, tabular: true), mid), w: 60, align: .right)
            p.text(percent(row.amount), sans(8.5, tabular: true), ink2, x: col.share - 60, y: centred(sans(8.5, tabular: true), mid), w: 60, align: .right)
            changeCell(p, now: row.amount, before: row.previous, right: col.change, midY: mid)
            p.text(money(row.amount), sans(9, .semibold, tabular: true), ink, x: col.amount - 90, y: centred(sans(9, .semibold, tabular: true), mid), w: 90, align: .right)
        }

        func percent(_ v: Double) -> String { String(format: "%.1f%%", v / max(c.total, 1) * 100) }

        /// "7 smaller categories", with each one listed under it so nothing is hidden.
        func foldedRow(_ p: Pen, y: CGFloat, index: Int) -> CGFloat {
            let col = columns
            let rows = c.foldedCategories
            let amount = rows.reduce(0) { $0 + $1.amount }
            let before: Double? = rows.allSatisfy { $0.previous != nil } ? rows.reduce(0) { $0 + ($1.previous ?? 0) } : nil
            let perColumn = (rows.count + 1) / 2
            let lineH: CGFloat = 14
            let height = L.rowHeight + CGFloat(perColumn) * lineH + 6
            zebra(p, y: y, index: index, height: height)
            let mid = y + L.rowHeight / 2
            p.text("\(rows.count) smaller categories", sans(9, .medium), ink, x: nameLeft, y: centred(sans(9, .medium), mid), w: col.count - 64 - nameLeft)
            p.text("\(rows.reduce(0) { $0 + $1.count })", sans(8.5, tabular: true), ink2, x: col.count - 60, y: centred(sans(8.5, tabular: true), mid), w: 60, align: .right)
            p.text(percent(amount), sans(8.5, tabular: true), ink2, x: col.share - 60, y: centred(sans(8.5, tabular: true), mid), w: 60, align: .right)
            changeCell(p, now: amount, before: before, right: col.change, midY: mid)
            p.text(money(amount), sans(9, .semibold, tabular: true), ink, x: col.amount - 90, y: centred(sans(9, .semibold, tabular: true), mid), w: 90, align: .right)
            let listW = (col.change - 70 - nameLeft - 16) / 2
            for (i, r) in rows.enumerated() {
                let x = nameLeft + CGFloat(i / perColumn) * (listW + 16)
                let ly = y + L.rowHeight + CGFloat(i % perColumn) * lineH
                p.dot(CGPoint(x: x + 3, y: ly + 6), 2.5, .from(hex: r.colorHex))
                p.text(r.name, sans(8), ink2, x: x + 10, y: ly, w: listW - 70)
                p.text(money(r.amount), sans(8, tabular: true), ink2, x: x, y: ly, w: listW, align: .right)
            }
            return height
        }

        // MARK: Inside the top categories

        var insideTop: [Content.CategoryRow] {
            Array(c.categories.filter { $0.parts.contains { $0.name != nil } }.prefix(3))
        }

        func inside(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                let yy = top + heading(p, y: top, "Inside the top categories", note: "Where bills were split into items, this is what they were.")
                let rows = insideTop
                let gap: CGFloat = 16
                let w = (L.innerWidth - gap * CGFloat(rows.count - 1)) / CGFloat(rows.count)
                var tallest: CGFloat = 0
                for (i, row) in rows.enumerated() {
                    tallest = max(tallest, split(p, row, x: L.innerLeft + CGFloat(i) * (w + gap), y: yy, width: w))
                }
                return yy - top + tallest
            }
        }

        /// One category's subcategories, then what wasn't split into items. When that's most of it, the bar
        /// shows only the itemised part and a sentence says how much that is.
        func split(_ p: Pen, _ row: Content.CategoryRow, x: CGFloat, y: CGFloat, width: CGFloat) -> CGFloat {
            var yy = y
            p.text(row.name, sans(9.5, .semibold), ink, x: x, y: yy, w: width - 74)
            p.text(money(row.amount), sans(9, .semibold, tabular: true), ink, x: x, y: yy, w: width, align: .right)
            yy += 18
            let named = row.parts.filter { $0.name != nil }
            let rest = row.parts.first { $0.name == nil }?.amount ?? 0
            let itemised = named.reduce(0) { $0 + $1.amount }
            let restDominates = rest > row.amount * 0.7
            if restDominates {
                yy += p.text("Only \(whole(itemised)) of \(whole(row.amount)) was split into items.", sans(8), ink2,
                             x: x, y: yy, w: width, wrap: true) + 6
            }
            let base = UIColor.from(hex: row.colorHex)
            let shades: [UIColor] = named.indices.map { base.withAlphaComponent(max(0.3, 1 - CGFloat($0) * 0.2)) }
            var segments: [(amount: Double, color: UIColor)] = zip(named.map(\.amount), shades).map { (amount: $0, color: $1) }
            if !restDominates && rest > 0 { segments.append((amount: rest, color: track)) }
            bar(p, segments, rect: CGRect(x: x, y: yy, width: width, height: 8))
            yy += 16
            for (i, part) in named.prefix(3).enumerated() {
                yy += splitLine(p, part.name ?? "", part.amount, shades[i], x: x, y: yy, width: width)
            }
            if named.count > 3 {
                let more = named.dropFirst(3).reduce(0) { $0 + $1.amount }
                yy += splitLine(p, "\(named.count - 3) more", more, shades[3], x: x, y: yy, width: width)
            }
            if rest > 0 { yy += splitLine(p, "Not split into items", rest, track, x: x, y: yy, width: width, muted: true) }
            return yy - y
        }

        func bar(_ p: Pen, _ segments: [(amount: Double, color: UIColor)], rect: CGRect) {
            let total = max(segments.reduce(0) { $0 + $1.amount }, 1)
            let gap: CGFloat = 2
            let usable = rect.width - gap * CGFloat(max(0, segments.count - 1))
            var x = rect.minX
            for s in segments {
                let w = max(2, usable * CGFloat(s.amount / total))
                p.rect(CGRect(x: x, y: rect.minY, width: w, height: rect.height), s.color, radius: 2)
                x += w + gap
            }
        }

        func splitLine(_ p: Pen, _ name: String, _ amount: Double, _ color: UIColor, x: CGFloat, y: CGFloat,
                       width: CGFloat, muted: Bool = false) -> CGFloat {
            p.rect(CGRect(x: x, y: y + (sans(8.5).lineHeight - 6) / 2, width: 6, height: 6), color, radius: 1.5)
            p.text(name, sans(8.5, muted ? .regular : .medium), muted ? ink2 : ink, x: x + 11, y: y, w: width - 80)
            p.text(money(amount), sans(8.5, tabular: true), ink2, x: x, y: y, w: width, align: .right)
            return 16
        }

        // MARK: Budgets

        func budgets(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                let within = c.budgets.filter { $0.spent <= $0.limit }.count
                var yy = top + heading(p, y: top, "Budgets", note: "Your monthly limits and how much of each you used.",
                                       aside: "\(within) of \(c.budgets.count) within budget")
                for (i, b) in c.budgets.enumerated() {
                    let rowH: CGFloat = 30
                    let mid = yy + rowH / 2
                    let used = b.spent / b.limit
                    let over = b.spent > b.limit
                    let tone: Tone = over ? .over : used >= 0.9 ? .wait : .good
                    ring(p, center: CGPoint(x: L.innerLeft + 10, y: mid), fraction: used, color: tone.text)
                    let nameFont = sans(9, .semibold), subFont = sans(8, tabular: true)
                    let nameTop = mid - (nameFont.lineHeight + 1 + subFont.lineHeight) / 2
                    p.text(b.name, nameFont, ink, x: L.innerLeft + 28, y: nameTop, w: L.innerRight - 200 - L.innerLeft - 36)
                    p.text("\(whole(b.spent)) of \(whole(b.limit))", subFont, ink2, x: L.innerLeft + 28, y: nameTop + nameFont.lineHeight + 1,
                           w: L.innerRight - 200 - L.innerLeft - 36)
                    p.text("\(Int((used * 100).rounded()))%", sans(9, .semibold, tabular: true), ink, x: L.innerRight - 200, y: centred(sans(9, .semibold, tabular: true), mid), w: 60, align: .right)
                    p.pill(over ? "Over by \(whole(b.spent - b.limit))" : "Within budget", right: L.innerRight, midY: mid, tone: tone, square: true)
                    yy += rowH
                    if i < c.budgets.count - 1 { p.hairline(y: yy - 0.5) }
                }
                return yy - top
            }
        }

        func ring(_ p: Pen, center: CGPoint, fraction: Double, color: UIColor) {
            guard p.on else { return }
            let radius: CGFloat = 8
            let full = UIBezierPath(arcCenter: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: true)
            full.lineWidth = 3
            track.setStroke()
            full.stroke()
            let end = -CGFloat.pi / 2 + .pi * 2 * CGFloat(min(1, max(0, fraction)))
            let arc = UIBezierPath(arcCenter: center, radius: radius, startAngle: -.pi / 2, endAngle: end, clockwise: true)
            arc.lineWidth = 3
            arc.lineCapStyle = .round
            color.setStroke()
            arc.stroke()
        }

        // MARK: Money coming back

        func moneyBack(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                var yy = top + heading(p, y: top, "Money coming back",
                                       note: "Work claims and refunds. Bills still waiting count as spending until the money arrives.")
                let amountRight = L.innerRight
                let statusRight = amountRight - 96
                let fromX = L.innerLeft + L.innerWidth * 0.4
                yy += tableHeader(p, y: yy, [("Bill", L.innerLeft, .left), ("From", fromX, .left),
                                             ("Status", statusRight, .right), ("Amount", amountRight, .right)])
                for (i, m) in c.moneyBack.enumerated() {
                    zebra(p, y: yy, index: i)
                    let mid = yy + L.rowHeight / 2
                    p.text(m.bill, sans(8.5, .medium), ink, x: L.innerLeft, y: centred(sans(8.5, .medium), mid), w: fromX - L.innerLeft - 18)
                    p.text(m.from, sans(8.5), ink2, x: fromX, y: centred(sans(8.5), mid), w: statusRight - fromX - 120)
                    p.pill(m.status, right: statusRight, midY: mid, tone: m.cameBack ? .good : .wait, square: true)
                    p.text(money(m.amount), sans(9, .semibold, tabular: true), ink, x: amountRight - 90, y: centred(sans(9, .semibold, tabular: true), mid), w: 90, align: .right)
                    yy += L.rowHeight
                }
                p.hairline(y: yy)
                let came = c.moneyBack.filter(\.cameBack).reduce(0) { $0 + $1.amount }
                let wait = c.moneyBack.filter { !$0.cameBack }.reduce(0) { $0 + $1.amount }
                let mid = yy + L.rowHeight / 2
                p.text("Came back \(whole(came)) · still waiting \(whole(wait))", sans(8.5), ink2, x: L.innerLeft, y: centred(sans(8.5), mid), w: 320)
                p.text(money(came + wait), sans(9, .bold, tabular: true), ink, x: amountRight - 90, y: centred(sans(9, .bold, tabular: true), mid), w: 90, align: .right)
                return yy + L.rowHeight - top
            }
        }

        // MARK: Lists

        func list(_ pen: Pen, _ y: CGFloat, title: String, note: String, lines: [Content.Line]) -> CGFloat {
            cardBlock(pen, y) { p, top in
                var yy = top + heading(p, y: top, title, note: note)
                let amountRight = L.innerRight
                for (i, line) in lines.enumerated() {
                    let mid = yy + L.rowHeight / 2
                    p.text(line.title, sans(9, .medium), ink, x: L.innerLeft, y: centred(sans(9, .medium), mid), w: L.innerWidth * 0.48)
                    if !line.detail.isEmpty {
                        p.text(line.detail, sans(8.5), ink2, x: L.innerLeft + L.innerWidth * 0.52, y: centred(sans(8.5), mid), w: L.innerWidth * 0.28)
                    }
                    p.text(money(line.amount), sans(9, .semibold, tabular: true), ink, x: amountRight - 100, y: centred(sans(9, .semibold, tabular: true), mid), w: 100, align: .right)
                    yy += L.rowHeight
                    if i < lines.count - 1 { p.hairline(y: yy - 0.5) }
                }
                return yy - top
            }
        }

        func biggest(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            list(pen, y, title: "Biggest expenses", note: "The five largest single payments.", lines: c.biggest)
        }

        func payees(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            list(pen, y, title: "Where you paid most", note: "Shops and people you paid the most.", lines: c.payees)
        }

        func paidFrom(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            list(pen, y, title: "Paid from", note: "Which accounts the money left from.", lines: c.accounts)
        }

        // MARK: Year

        func monthByMonth(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                var yy = top + heading(p, y: top, "Month by month", note: "Change compares each month with the one before.")
                let monthX = L.innerLeft
                let spentRight = L.innerLeft + 170
                let changeRight = L.innerLeft + 250
                let topX = L.innerLeft + 268
                let keptRight = L.innerRight
                let showBudgets = (c.months.first?.budgets ?? 0) > 0
                var labels: [(text: String, x: CGFloat, align: NSTextAlignment)] = [("Month", monthX, .left), ("Spent", spentRight, .right),
                                                                                    ("Change", changeRight, .right), ("Biggest category", topX, .left)]
                if showBudgets { labels.append(("Budgets kept", keptRight, .right)) }
                yy += tableHeader(p, y: yy, labels)
                for (i, m) in c.months.enumerated() {
                    zebra(p, y: yy, index: i)
                    let mid = yy + L.rowHeight / 2
                    p.text(m.name, sans(8.5, .medium), ink, x: monthX, y: centred(sans(8.5, .medium), mid), w: 90)
                    p.text(money(m.spent), sans(9, .semibold, tabular: true), ink, x: spentRight - 100, y: centred(sans(9, .semibold, tabular: true), mid), w: 100, align: .right)
                    changeCell(p, now: m.spent, before: m.previous, right: changeRight, midY: mid)
                    p.text(m.top, sans(8.5), ink2, x: topX, y: centred(sans(8.5), mid), w: keptRight - topX - 80)
                    if showBudgets {
                        p.text("\(m.kept) of \(m.budgets)", sans(8.5, tabular: true), ink2, x: keptRight - 80, y: centred(sans(8.5, tabular: true), mid), w: 80, align: .right)
                    }
                    yy += L.rowHeight
                }
                return yy - top
            }
        }

        func budgetYear(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                var yy = top + heading(p, y: top, "Budgets across the year", note: "Each square is a month. Green means you stayed within that budget.")
                for b in c.budgetYear {
                    let mid = yy + L.rowHeight / 2
                    p.dot(CGPoint(x: L.innerLeft + 3, y: mid), 3, .from(hex: b.colorHex))
                    p.text(b.name, sans(9, .medium), ink, x: L.innerLeft + 12, y: centred(sans(9, .medium), mid), w: 130)
                    for m in 0..<12 {
                        let color: UIColor = m < b.months.count ? (b.months[m] ? Tone.good.text.withAlphaComponent(0.85) : Tone.over.text.withAlphaComponent(0.75)) : track
                        p.rect(CGRect(x: L.innerLeft + 170 + CGFloat(m) * 15, y: mid - 5.5, width: 11, height: 11), color, radius: 2)
                    }
                    let kept = b.months.filter { $0 }.count
                    p.text("\(kept) of \(b.months.count) months", sans(8.5, tabular: true), ink2,
                           x: L.innerRight - 110, y: centred(sans(8.5, tabular: true), mid), w: 110, align: .right)
                    yy += L.rowHeight
                }
                return yy - top
            }
        }

        func worthKnowing(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                var yy = top + heading(p, y: top, "Worth knowing", note: "What shaped the year.")
                var lines: [String] = []
                if let m = c.biggestMonth { lines.append("\(m.longName) was the biggest month, at \(whole(m.spent)).") }
                let rises = c.months.compactMap { m -> (month: Content.MonthRow, rise: Double)? in m.previous.map { (month: m, rise: m.spent - $0) } }
                if let jump = rises.max(by: { $0.rise < $1.rise }), jump.rise >= 1 {
                    lines.append("\(jump.month.longName) went up the most from the month before, by \(whole(jump.rise)).")
                }
                for (i, line) in lines.enumerated() {
                    if i > 0 { yy += 6 }
                    p.dot(CGPoint(x: L.innerLeft + 3, y: yy + sans(9).lineHeight / 2), 2.5, brand)
                    yy += p.text(line, sans(9), ink, x: L.innerLeft + 12, y: yy, w: L.innerWidth - 12, wrap: true)
                }
                return yy - top
            }
        }

        // MARK: Empty

        func empty(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                let between = c.emptyRange.replacingOccurrences(of: " – ", with: " and ").replacingOccurrences(of: "–", with: " and ")
                var yy = top + heading(p, y: top, "Why this page is empty", note: "No expenses were saved between \(between).")
                for line in ["If you did spend, add those bills in Tula and export this report again.",
                             "Private expenses are never included, so a period with only private expenses also shows as empty."].enumerated() {
                    if line.offset > 0 { yy += 6 }
                    yy += p.text(line.element, sans(9), ink, x: L.innerLeft, y: yy, w: L.innerWidth, wrap: true)
                }
                return yy - top
            }
        }

        // MARK: All expenses

        var txColumns: (date: CGFloat, desc: CGFloat, category: CGFloat, account: CGFloat, amount: CGFloat) {
            (L.innerLeft, L.innerLeft + 58, L.innerLeft + 250, L.innerLeft + 360, L.innerRight)
        }

        /// Every expense in a zebra table, one card per page, each with the total of its rows.
        func transactions() {
            let rows = c.transactions
            var index = 0
            var first = true
            let headingH = heading(Pen(on: false), y: 0, "All expenses", note: "Every expense in the period, for your records.")
            // Heading, column row, page total and the "continued" line around the rows.
            let fixed = headingH + 16 + L.rowHeight + 14 + 2 * L.cardPadding
            while index < rows.count {
                if pager.room < fixed + L.rowHeight * 4 { pager.newPage() }
                let fit = max(1, Int((pager.room - fixed) / L.rowHeight))
                let part = Array(rows[index..<min(rows.count, index + fit)])
                let more = index + part.count < rows.count
                let title = first ? "All expenses" : "All expenses, continued"
                let note = first ? "Every expense in the period, for your records." : "Continued from the previous page."
                let h = expensesCard(Pen(on: false), y: 0, title: title, note: note, rows: part, more: more)
                _ = expensesCard(Pen(on: true), y: pager.y, title: title, note: note, rows: part, more: more)
                pager.y += h + L.cardGap
                index += part.count
                first = false
                if more { pager.newPage() }
            }
        }

        func expensesCard(_ pen: Pen, y: CGFloat, title: String, note: String, rows: [Content.Transaction], more: Bool) -> CGFloat {
            cardBlock(pen, y) { p, top in
                var yy = top + heading(p, y: top, title, note: note)
                let col = txColumns
                yy += tableHeader(p, y: yy, [("Date", col.date, .left), ("Description", col.desc, .left), ("Category", col.category, .left),
                                             ("Paid from", col.account, .left), ("Amount", col.amount, .right)])
                let day = ExportReportContent.formatter("d MMM")
                for (i, t) in rows.enumerated() {
                    zebra(p, y: yy, index: i)
                    let ty = centred(sans(8.5), yy + L.rowHeight / 2)
                    p.text(day.string(from: t.date), sans(8.5, tabular: true), ink2, x: col.date, y: ty, w: 48)
                    p.text(t.description, sans(8.5, .medium), ink, x: col.desc, y: ty, w: col.category - col.desc - 10)
                    p.dot(CGPoint(x: col.category + 3, y: yy + L.rowHeight / 2), 2.5, .from(hex: t.colorHex))
                    p.text(t.category, sans(8.5), ink2, x: col.category + 10, y: ty, w: col.account - col.category - 18)
                    p.text(t.account, sans(8.5), ink2, x: col.account, y: ty, w: col.amount - 88 - col.account)
                    p.text(money(t.amount), sans(8.5, .semibold, tabular: true), ink, x: col.amount - 90, y: ty, w: 90, align: .right)
                    yy += L.rowHeight
                }
                p.hairline(y: yy)
                let total = rows.reduce(0) { $0 + $1.amount }
                let mid = yy + L.rowHeight / 2
                p.text("Page total · \(rows.count) \(rows.count == 1 ? "expense" : "expenses")", sans(8.5, .semibold), ink, x: col.date, y: centred(sans(8.5, .semibold), mid), w: 240)
                p.text(money(total), sans(9, .bold, tabular: true), ink, x: col.amount - 90, y: centred(sans(9, .bold, tabular: true), mid), w: 90, align: .right)
                yy += L.rowHeight
                if more { yy += p.text("Continued on the next page.", sans(8), ink3, x: col.date, y: yy, w: L.innerWidth) }
                return yy - top
            }
        }

        func grandTotal(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            let h: CGFloat = 52
            pen.rect(CGRect(x: L.marginX, y: y, width: L.contentWidth, height: h), ink, radius: L.cardRadius)
            let label = "Total of all \(c.count.formatted()) \(c.count == 1 ? "expense" : "expenses") · \(c.periodLong)"
            let labelFont = sans(9.5, .semibold), subFont = sans(8), totalFont = sans(16, .bold, tabular: true)
            let labelTop = y + (h - labelFont.lineHeight - 2 - subFont.lineHeight) / 2
            pen.text(label, labelFont, .white, x: L.innerLeft, y: labelTop, w: L.innerWidth - 150)
            pen.text("Matches the total on page 1.", subFont, UIColor(white: 1, alpha: 0.72), x: L.innerLeft,
                     y: labelTop + labelFont.lineHeight + 2, w: L.innerWidth - 150)
            pen.text(money(c.total), totalFont, .white, x: L.innerRight - 140, y: centred(totalFont, y + h / 2), w: 140, align: .right)
            return h
        }

        func notes(_ pen: Pen, _ y: CGFloat) -> CGFloat {
            cardBlock(pen, y) { p, top in
                var yy = top + heading(p, y: top, "How these numbers are counted", note: "So the totals here match what you see in the app.")
                var points = [
                    "Amounts are what you paid, on the date of each bill.",
                    "Bills split into items count each item under its own category, as in the Tula app. Bills without items count in full under the bill’s category (“Not split into items”).",
                    "Money that came back is taken off the bill it was for. Bills still waiting count in full until the money arrives.",
                    "Moving money between your own accounts is not counted as spending.",
                ]
                if let long = c.compareLong { points.append("Change compares with the previous period of the same length: \(long) for this report.") }
                if c.privateLeftOut { points.append("Private expenses are left out of every total and list in this report.") }
                for (i, point) in points.enumerated() {
                    if i > 0 { yy += 5 }
                    p.text("\(i + 1)", sans(8.5, .bold, tabular: true), brandInk, x: L.innerLeft, y: yy, w: 14)
                    yy += p.text(point, sans(8.5), ink, x: L.innerLeft + 16, y: yy, w: L.innerWidth - 16, wrap: true)
                }
                return yy - top
            }
        }
    }
}
