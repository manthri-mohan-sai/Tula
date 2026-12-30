import Foundation
import Testing
@testable import Tula

@MainActor
@Suite("Report insights")
struct ReportInsightsTests {

    private let calendar = TestCalendar.utc

    private func input(
        spend: Int = 10_000_000,
        previousSpend: Int = 12_000_000,
        hasPrevious: Bool = true,
        categories: [ReportInsightsInput.CategoryDelta] = [],
        setAside: ReportSetAside? = nil,
        budgetsTotal: Int = 0,
        over: [ReportInsightsInput.OverBudget] = [],
        biggest: ReportInsightsInput.Expense? = nil,
        weekendSpend: Int = 0,
        streak: Int = 0,
        noSpend: Int = 1,
        billsPaid: Int = 0,
        billsDue: Int = 0,
        transactions: Int = 40
    ) -> ReportInsightsInput {
        ReportInsightsInput(
            currency: "INR", monthName: "November", previousMonthName: "October", nextMonthName: "December",
            hasPrevious: hasPrevious, spend: spend, previousSpend: previousSpend, transactions: transactions,
            categories: categories, setAside: setAside, budgetsTotal: budgetsTotal, budgetsOver: over,
            biggest: biggest, weekendSpend: weekendSpend, streakDays: streak, noSpendDays: noSpend,
            billsPaid: billsPaid, billsDue: billsDue
        )
    }

    private func delta(_ name: String, _ amount: Int, _ previous: Int,
                       merchant: String? = nil, merchantIncrease: Int = 0) -> ReportInsightsInput.CategoryDelta {
        ReportInsightsInput.CategoryDelta(
            name: name, amount: amount, previous: previous,
            isLoan: ReportRules.kind(ofCategory: name) == .loan,
            topMerchant: merchant, topMerchantIncrease: merchantIncrease)
    }

    // MARK: - Recap, new kinds and wording

    @Test("each ranked insight carries its recap numbers in the same order")
    func recapMirrorsInsights() {
        let story = ReportInsights.build(input(
            spend: 9_000_000, previousSpend: 10_000_000,
            categories: [delta("Shopping", 2_230_000, 2_937_000)],
            over: [.init(name: "Food", overBy: 124_000, limit: 860_000)]
        ))
        #expect(story.recap.wins.map(\.kind) == story.wins.map(\.kind))
        #expect(story.recap.watch.map(\.kind) == story.watch.map(\.kind))
        let shopping = story.recap.wins.first { $0.kind == "categoryDown" }
        #expect(shopping?.figure == "24%")
        #expect(shopping?.caption == "less on Shopping")
        #expect(shopping?.bar == RecapHighlight.Bar(current: 2_230_000, baseline: 2_937_000,
                                       currentLabel: "November ₹22,300", baselineLabel: "October ₹29,370",
                                       isLimit: false))
        let food = story.recap.watch.first { $0.kind == "budgetOver" }
        #expect(food?.figure == "₹1,240")
        #expect(food?.bar?.isLimit == true)
        #expect(food?.bar?.current == 984_000)
    }

    @Test("merchant drop, fewer purchases, big day and frequent merchant")
    func newKinds() {
        var extras = input(spend: 5_000_000, previousSpend: 5_000_000, transactions: 40)
        extras.previousTransactions = 52
        extras.merchantDrop = ReportInsightsInput.MerchantMove(name: "Amazon", amount: 300_000, previous: 676_000)
        extras.biggestDay = ReportInsightsInput.DaySpend(date: calendar.date(from: DateComponents(year: 2026, month: 11, day: 14))!,
                                  amount: 1_200_000)
        extras.frequentMerchant = ReportInsightsInput.MerchantVisits(name: "Swiggy", visits: 12, amount: 486_000)
        let story = ReportInsights.build(extras)
        #expect(story.wins.contains { $0.kind == "merchantDown" && $0.title == "Amazon down ₹3,760" })
        #expect(story.wins.contains { $0.kind == "fewerPurchases" && $0.title == "12 fewer purchases" })
        #expect(story.watch.contains { $0.kind == "bigDay" && $0.title == "One day took 24% of the month" })
        #expect(story.watch.contains { $0.kind == "frequentMerchant" && $0.title == "12 visits to Swiggy" })

        var quiet = input(spend: 5_000_000, previousSpend: 5_000_000, transactions: 40)
        quiet.previousTransactions = 43                                   // only 3 fewer
        quiet.merchantDrop = ReportInsightsInput.MerchantMove(name: "Amazon", amount: 300_000, previous: 350_000)   // −₹500
        quiet.frequentMerchant = ReportInsightsInput.MerchantVisits(name: "Swiggy", visits: 7, amount: 200_000)
        let none = ReportInsights.build(quiet)
        #expect(!none.wins.contains { ["merchantDown", "fewerPurchases"].contains($0.kind) })
        #expect(!none.watch.contains { ["bigDay", "frequentMerchant"].contains($0.kind) })
    }

    @Test("wording varies by month, is stable for a month, and stays within limits")
    func phrasing() {
        #expect(ReportInsights.phraseVariant(key: "", kind: "streak", count: 3) == 0)
        #expect(ReportInsights.phraseVariant(key: "2026-11", kind: "streak", count: 3)
                == ReportInsights.phraseVariant(key: "2026-11", kind: "streak", count: 3))
        let months = (1...12).map { String(format: "2026-%02d", $0) }
        let variants = Set(months.map { ReportInsights.phraseVariant(key: $0, kind: "verdictLess", count: 3) })
        #expect(variants.count > 1)
        for month in months {
            var keyed = input(streak: 9, noSpend: 4)
            keyed.phraseKey = month
            let story = ReportInsights.build(keyed)
            #expect(story.verdict.headline.count <= ReportRules.maxHeadline)
            #expect(story.wins.allSatisfy { $0.detail.count <= ReportRules.maxDetail })
        }
    }

    // MARK: - Verdict

    @Test("great: down ≥ 10% with no budget overrun")
    func greatVerdict() {
        let story = ReportInsights.build(input(spend: 8_000_000, previousSpend: 10_000_000))
        #expect(story.verdict.tone == .great)
        #expect(story.verdict.headline == "You spent 20% less than October")
        #expect(story.verdict.sub == "₹20,000 less than October")
    }

    @Test("watch: up ≥ 10%, or two budgets over")
    func watchVerdict() {
        #expect(ReportInsights.build(input(spend: 12_000_000, previousSpend: 10_000_000)).verdict.tone == .watch)
        let overs = [
            ReportInsightsInput.OverBudget(name: "Food", overBy: 50_000, limit: 500_000),
            ReportInsightsInput.OverBudget(name: "Fun", overBy: 20_000, limit: 300_000),
        ]
        #expect(ReportInsights.build(input(spend: 9_500_000, previousSpend: 10_000_000, budgetsTotal: 3, over: overs))
                .verdict.tone == .watch)
    }

    @Test("good: down under 10%, or all budgets kept; steady otherwise")
    func goodAndSteady() {
        #expect(ReportInsights.build(input(spend: 9_500_000, previousSpend: 10_000_000)).verdict.tone == .good)
        #expect(ReportInsights.build(input(spend: 10_300_000, previousSpend: 10_000_000, budgetsTotal: 2))
                .verdict.tone == .good)
        #expect(ReportInsights.build(input(spend: 10_300_000, previousSpend: 10_000_000)).verdict.tone == .steady)
        let first = ReportInsights.build(input(spend: 500_000, previousSpend: 0, hasPrevious: false))
        #expect(first.verdict.tone == .steady)
        #expect(first.verdict.headline == "You spent ₹5,000 in November")
    }

    // MARK: - Wins and worth a look

    @Test("wins ranked by rupee impact; category drops need ≥ 15% and ≥ ₹1,000")
    func wins() {
        let story = ReportInsights.build(input(
            spend: 9_000_000, previousSpend: 10_000_000,
            categories: [
                delta("Shopping", 2_230_000, 2_937_000),   // −24%, −₹7,070
                delta("Snacks", 40_000, 90_000),           // −56% but only −₹500
            ],
            setAside: ReportSetAside(total: 3_950_001, categories: [.init(name: "Investments", amount: 3_950_001)]),
            streak: 9, noSpend: 4
        ))
        #expect(story.wins.count == ReportRules.maxWins)
        #expect(story.wins.first?.kind == "setAside")
        #expect(story.wins.first?.title == "₹39,500 invested")
        #expect(story.wins.contains { $0.title == "Shopping down 24%" && $0.detail == "₹7,070 less than October" })
        #expect(!story.wins.contains { $0.title.hasPrefix("Snacks") })
    }

    @Test("category rise names the merchant behind most of it and suggests a budget")
    func categoryUpAndNextStep() {
        let story = ReportInsights.build(input(
            spend: 10_500_000, previousSpend: 10_000_000,
            categories: [delta("Transport", 1_494_000, 1_075_000, merchant: "Uber", merchantIncrease: 300_000)]
        ))
        let watch = story.watch.first
        #expect(watch?.title == "Transport up 39%")
        #expect(watch?.detail == "₹4,190 more than October — mostly Uber")
        #expect(story.nextStep.kind == "budget")
        #expect(story.nextStep.category == "Transport")
        #expect(story.nextStep.amount == 1_100_000) // ₹10,750 → nearest ₹500 = ₹11,000
        #expect(story.nextStep.title == "Cap Transport at ₹11,000 in December")
    }

    @Test("loan repayments are never flagged")
    func loansNotFlagged() {
        let story = ReportInsights.build(input(
            categories: [delta("Loan Repayments", 5_000_000, 2_000_000)],
            over: [ReportInsightsInput.OverBudget(name: "EMI", overBy: 100_000, limit: 1_000_000)]
        ))
        #expect(!story.watch.contains { $0.kind == "categoryUp" || $0.kind == "budgetOver" })
    }

    @Test("budget overrun suggests raise-or-keep")
    func budgetReview() {
        let story = ReportInsights.build(input(
            spend: 9_900_000, previousSpend: 10_000_000, budgetsTotal: 2,
            over: [ReportInsightsInput.OverBudget(name: "Food", overBy: 160_000, limit: 1_000_000)]
        ))
        #expect(story.watch.first?.title == "Food budget over by ₹1,600")
        #expect(story.nextStep.kind == "budgetReview")
        #expect(story.nextStep.amount == 1_200_000) // ₹11,600 → up to ₹12,000
    }

    @Test("big single expense, weekend-heavy spending and a gentle no-spend tip")
    func otherWatchItems() {
        let story = ReportInsights.build(input(
            spend: 10_000_000, previousSpend: 10_000_000,
            biggest: .init(amount: 2_000_000, merchant: "Croma", category: "Shopping",
                           date: TestCalendar.day(2026, 11, 14)),
            weekendSpend: 5_000_000, noSpend: 0
        ))
        #expect(story.watch.count == ReportRules.maxWatch)
        #expect(story.watch.map(\.kind) == ["weekends", "bigExpense", "noSpendTip"])
        #expect(story.nextStep.kind == "keepGoing")
    }

    @Test("copy respects the contract limits and kind format")
    func limits() {
        let longName = String(repeating: "Category", count: 5)
        let story = ReportInsights.build(input(
            spend: 20_000_000, previousSpend: 10_000_000,
            categories: [delta(longName, 9_000_000, 1_000_000)]
        ))
        let all = story.wins + story.watch
        for item in all {
            #expect(item.title.count <= ReportRules.maxTitle)
            #expect(item.detail.count <= ReportRules.maxDetail)
            #expect(item.kind.range(of: "^[A-Za-z][A-Za-z0-9_]{0,31}$", options: .regularExpression) != nil)
        }
        #expect(story.verdict.headline.count <= ReportRules.maxHeadline)
        #expect(story.nextStep.title.count <= ReportRules.maxTitle)
    }

    // MARK: - Classification and builder integration

    @Test("investment and loan categories are recognised by name")
    func classification() {
        #expect(ReportRules.kind(ofCategory: "Investments") == .setAside)
        #expect(ReportRules.kind(ofCategory: "Mutual Funds") == .setAside)
        #expect(ReportRules.kind(ofCategory: "SIP") == .setAside)
        #expect(ReportRules.kind(ofCategory: "Loan Repayments") == .loan)
        #expect(ReportRules.kind(ofCategory: "Food") == .spend)
        #expect(ReportRules.kind(ofCategory: "Fdance") == .spend)
    }

    @Test("investments count as spend and are also called out as set aside")
    func builderReportsSetAside() {
        let investments = UUID()
        let food = UUID()
        let expenses = [
            ReportExpense(amount: 39_500.01, date: TestCalendar.day(2026, 11, 5), merchant: "Zerodha",
                          categoryID: investments, categoryName: "Investments", isBill: false),
            ReportExpense(amount: 1_000, date: TestCalendar.day(2026, 11, 6), merchant: nil,
                          categoryID: food, categoryName: "Food", isBill: false),
            ReportExpense(amount: 2_000, date: TestCalendar.day(2026, 10, 6), merchant: nil,
                          categoryID: food, categoryName: "Food", isBill: false),
        ]
        let report = MonthlyReportBuilder.build(month: TestCalendar.day(2026, 11, 15), expenses: expenses,
                                                budgets: [], noSpendKeys: [], streakDays: 0,
                                                currency: "INR", calendar: calendar)
        #expect(report.total == 4_050_001)
        #expect(report.topCategories.map(\.name) == ["Investments", "Food"])
        #expect(report.setAside?.total == 3_950_001)
        #expect(report.verdict?.tone == .watch)
        #expect(report.wins?.contains { $0.kind == "setAside" } == true)
        #expect(report.biggestExpense?.category == "Investments")
    }

    @Test("amounts are whole rupees with Indian grouping")
    func wholeRupees() {
        #expect(ReportInsights.rupees(12_315_924, currency: "INR") == "₹1,23,159")
        #expect(ReportFormat.money(410_531, currency: "INR") == "₹4,105")
    }
}
