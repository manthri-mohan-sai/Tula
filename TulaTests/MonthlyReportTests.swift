import Foundation
import SwiftData
import Testing
@testable import Tula

@MainActor
@Suite("Monthly report")
struct MonthlyReportTests {

    private let calendar = TestCalendar.utc
    private let food = UUID()
    private let transport = UUID()

    private func expense(_ amount: Double, _ year: Int, _ month: Int, _ day: Int,
                         category: UUID? = nil, name: String? = nil,
                         merchant: String? = nil, bill: Bool = false) -> ReportExpense {
        ReportExpense(amount: amount, date: TestCalendar.day(year, month, day),
                      merchant: merchant, categoryID: category, categoryName: name, isBill: bill)
    }

    private func build(_ expenses: [ReportExpense],
                       budgets: [ReportBudget] = [],
                       noSpend: Set<String> = [],
                       streak: Int = 0) -> MonthlyReport {
        MonthlyReportBuilder.build(month: TestCalendar.day(2026, 12, 15), expenses: expenses,
                                   budgets: budgets, noSpendKeys: noSpend, streakDays: streak,
                                   currency: "INR", calendar: calendar)
    }

    @Test("totals are integer paise with comparison to the previous month")
    func totals() {
        let report = build([
            expense(100.25, 2026, 12, 1, category: food, name: "Food"),
            expense(9.99, 2026, 12, 31, category: food, name: "Food"),
            expense(100, 2026, 11, 30, category: food, name: "Food"),
            expense(500, 2027, 1, 1),        // next month: ignored
        ])
        #expect(report.month == "2026-12")
        #expect(report.total == 11_024)
        #expect(report.previousTotal == 10_000)
        #expect(report.changePct == 10.2)
        #expect(report.transactions == 2)
        #expect(report.dailyAverage == 356) // 11024 / 31 days
    }

    @Test("no previous spend leaves changePct nil")
    func noPrevious() {
        let report = build([expense(50, 2026, 12, 3)])
        #expect(report.changePct == nil)
        #expect(report.previousTotal == 0)
    }

    @Test("top categories: max 5, share and change vs last month")
    func categories() {
        var list: [ReportExpense] = []
        for (index, name) in ["A", "B", "C", "D", "E", "F"].enumerated() {
            list.append(expense(Double(100 * (index + 1)), 2026, 12, 5, name: name))
        }
        list.append(expense(300, 2026, 11, 5, name: "F"))
        let report = build(list)

        #expect(report.topCategories.count == 5)
        #expect(report.topCategories.first?.name == "F")
        #expect(report.topCategories.first?.amount == 60_000)
        #expect(report.topCategories.first?.share == 28.6) // 600 / 2100
        #expect(report.topCategories.first?.changePct == 100)
        #expect(report.topCategories.last?.name == "B")
        #expect(report.topCategories[1].changePct == nil)
    }

    @Test("monthly budgets: within and over (largest overrun first)")
    func budgets() {
        let report = build(
            [
                expense(700, 2026, 12, 2, category: food, name: "Food"),
                expense(300, 2026, 12, 3, category: transport, name: "Transport"),
            ],
            budgets: [
                ReportBudget(name: "Food", amount: 500, categoryID: food),
                ReportBudget(name: "Transport", amount: 1_000, categoryID: transport),
                ReportBudget(name: "Overall", amount: 900, categoryID: nil),
            ]
        )
        #expect(report.budgets.total == 3)
        #expect(report.budgets.within == 1)
        #expect(report.budgets.over.map(\.name) == ["Food", "Overall"])
        #expect(report.budgets.over.first?.overBy == 20_000)
    }

    @Test("biggest expense, bills, no-spend days and streak")
    func highlights() {
        let report = build(
            [
                expense(18_999, 2026, 12, 14, name: "Shopping", merchant: "Croma"),
                expense(999, 2026, 12, 1, bill: true),
                expense(499, 2026, 12, 2, bill: true),
            ],
            noSpend: ["2026-12-05", "2026-12-06", "2026-12-14", "2026-11-30"],
            streak: 23
        )
        #expect(report.biggestExpense?.merchant == "Croma")
        #expect(report.biggestExpense?.amount == 1_899_900)
        #expect(report.biggestExpense?.date == "2026-12-14")
        #expect(report.billsPaid == 2)
        #expect(report.noSpendDays == 2) // 14th had spend; Nov key is out of range
        #expect(report.streakDays == 23)
    }

    @Test("wire format matches the contract keys")
    func encoding() throws {
        let report = build([expense(10, 2026, 12, 1, name: "Food")])
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report.wirePayload)) as? [String: Any]
        let keys = Set(object?.keys.map { $0 } ?? [])
        // Only contract keys: the server rejects unknown fields; nil optionals are omitted.
        let required: Set<String> = ["month", "currency", "total", "previousTotal", "transactions", "dailyAverage",
                                     "topCategories", "budgets", "noSpendDays", "streakDays", "billsPaid"]
        let optional: Set<String> = ["changePct", "biggestExpense", "verdict", "wins", "watch", "nextStep", "setAside"]
        #expect(required.isSubset(of: keys))
        #expect(keys.isSubset(of: required.union(optional)))
        #expect(object?["total"] as? Int == 1_000)
    }

    @Test("recap numbers stay on the device")
    func recapIsLocalOnly() throws {
        let report = build([expense(10, 2026, 12, 1, name: "Food")])
        #expect(report.recap != nil)
        let archived = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any]
        #expect(archived?["recap"] != nil)
        #expect(report.wirePayload.recap == nil)
        #expect(try JSONDecoder().decode(MonthlyReport.self, from: JSONEncoder().encode(report)) == report)
    }

    @Test("names are cleaned and truncated to the server limits")
    func sanitising() {
        let longName = String(repeating: "C", count: 50)
        let longMerchant = "Big\u{0007} Store " + String(repeating: "x", count: 80)
        let report = build(
            [expense(100, 2026, 12, 2, category: food, name: longName, merchant: longMerchant)],
            budgets: [ReportBudget(name: longName, amount: 10, categoryID: food)]
        )
        #expect(report.topCategories.first?.name.count == MonthlyReport.maxNameLength)
        #expect(report.budgets.over.first?.name.count == MonthlyReport.maxNameLength)
        let merchant = report.biggestExpense?.merchant ?? ""
        #expect(merchant.count == MonthlyReport.maxMerchantLength)
        #expect(!merchant.contains("\u{0007}"))
        #expect(report.budgets.within <= report.budgets.total)
    }

    @Test("uncategorised spend gets a readable name")
    func uncategorised() {
        let report = build([expense(10, 2026, 12, 2)])
        #expect(report.topCategories.first?.name == "Uncategorised")
    }

    // MARK: - Scheduling and email

    @Test("notification fires on the coming 1st at 09:00")
    func notificationDate() {
        let mid = TestCalendar.day(2026, 12, 15)
        #expect(MonthlyReportCenter.nextNotificationDate(after: mid, calendar: calendar)
                == calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 9)))
        let earlyFirst = TestCalendar.day(2027, 1, 1, hour: 7)
        #expect(MonthlyReportCenter.nextNotificationDate(after: earlyFirst, calendar: calendar)
                == calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 9)))
    }

    @Test("notification copy compares with the month before")
    func notificationCopy() {
        var report = build([expense(45_230, 2026, 12, 2), expense(41_200, 2026, 11, 2)])
        report.currency = "INR"
        let body = MonthlyReportCenter.notificationBody(report: report, monthName: "December", calendar: calendar)
        #expect(body.hasPrefix("Your December report is ready — "))
        #expect(body.hasSuffix("10% more than November."))
    }

    @Test("email retries only transient failures")
    func submissionOutcomes() {
        #expect(MonthlyReportCenter.submissionOutcome(for: .alreadyExists(reason: "sent")) == .done)
        #expect(MonthlyReportCenter.submissionOutcome(for: .failedPrecondition(reason: "no-email")) == .disableEmail)
        #expect(MonthlyReportCenter.submissionOutcome(for: .failedPrecondition(reason: "email-off")) == .disableEmail)
        #expect(MonthlyReportCenter.submissionOutcome(for: .invalidArgument) == .done)
        #expect(MonthlyReportCenter.submissionOutcome(for: .invalidArgument) == .done)
        #expect(MonthlyReportCenter.submissionOutcome(for: .network) == .retryLater)
        #expect(MonthlyReportCenter.submissionOutcome(for: .resourceExhausted(reason: "rate")) == .retryLater)
    }

    @Test("paid back counts money received this month and what's still waiting")
    func paidBack() {
        let refunds = [
            // October bill, paid back in December.
            ReportRefund(date: TestCalendar.day(2026, 10, 5), expected: 68_000, received: 68_000, receivedAt: TestCalendar.day(2026, 12, 3)),
            // December bill, paid back in January: still waiting at December's end.
            ReportRefund(date: TestCalendar.day(2026, 12, 20), expected: 1_200, received: 1_200, receivedAt: TestCalendar.day(2027, 1, 4)),
            // Waiting, private: left out by default.
            ReportRefund(date: TestCalendar.day(2026, 12, 21), expected: 500, isPrivate: true),
        ]
        let report = MonthlyReportBuilder.build(month: TestCalendar.day(2026, 12, 15), expenses: [], budgets: [],
                                                noSpendKeys: [], streakDays: 0, currency: "INR", calendar: calendar,
                                                refunds: refunds)
        #expect(report.paidBack == MonthlyReport.PaidBack(received: 6_800_000, bills: 1, waiting: 120_000))
        #expect(report.wirePayload.paidBack == nil)
        #expect(build([]).paidBack == nil)
    }

    @Test("server accepts the previous month and two before it")
    func eligibleMonths() {
        let months = MonthlyReportCenter.eligibleMonths(now: TestCalendar.day(2027, 1, 1), calendar: calendar)
        #expect(months == ["2026-12", "2026-11", "2026-10"])
    }

    @Test("the email waits for the morning of the 1st, and the background wake follows it")
    func newYearMorning() throws {
        let nine = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 9)))
        let midnight = TestCalendar.day(2027, 1, 1, hour: 0)
        #expect(MonthlyReportCenter.emailTime(inMonthOf: midnight, calendar: calendar) == nine)
        #expect(MonthlyReportCenter.nextBackgroundBuild(after: TestCalendar.day(2026, 12, 31), calendar: calendar) == midnight.addingTimeInterval(300))
        #expect(MonthlyReportCenter.nextBackgroundBuild(after: midnight.addingTimeInterval(600), calendar: calendar) == nine.addingTimeInterval(300))
        #expect(MonthlyReportCenter.nextBackgroundBuild(after: nine.addingTimeInterval(600), calendar: calendar)
                == TestCalendar.day(2027, 2, 1, hour: 0).addingTimeInterval(300))
    }

    @Test("an expense added after the report was built is noticed, one from the new month isn't")
    func lateExpense() throws {
        let context = ModelContext(try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        let december = TestCalendar.day(2026, 12, 15)
        func source() -> String { MonthlyReportCenter.source(of: december, in: context, calendar: calendar) }
        func add(_ amount: Double, _ date: Date) -> Expense {
            let expense = Expense(amount: amount, date: date, merchant: nil, note: nil, source: .manual, category: nil, account: nil)
            context.insert(expense)
            return expense
        }
        let lunch = add(200, TestCalendar.day(2026, 12, 3))
        let built = source()
        #expect(source() == built)
        _ = add(90, TestCalendar.day(2027, 1, 1))
        #expect(source() == built)
        _ = add(1_500, TestCalendar.day(2026, 12, 31, hour: 21))
        let withDinner = source()
        #expect(withDinner != built)
        lunch.amount = 250
        #expect(source() != withDinner)
    }
}
