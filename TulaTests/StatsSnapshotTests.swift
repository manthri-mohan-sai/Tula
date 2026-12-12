import Foundation
import Testing
@testable import Tula

@Suite("Stats snapshot")
struct StatsSnapshotTests {
    private let cal = TestCalendar.utc
    private let food = UUID()
    private let travel = UUID()

    private func record(_ amount: Double, _ day: Date, category: UUID? = nil, merchant: String? = nil,
                        isPrivate: Bool = false, inVault: Bool = false) -> ExpenseRecord {
        ExpenseRecord(id: UUID(), amount: amount, date: day, categoryID: category, accountID: nil,
                      merchant: merchant, isPrivate: isPrivate, inVault: inVault)
    }

    private func month(_ y: Int, _ m: Int) -> DateInterval {
        cal.dateInterval(of: .month, for: TestCalendar.day(y, m, 15))!
    }

    private func inputs(current: Bool = true, now: Date, monthly: Bool = false, revealed: Bool = false) -> StatsSnapshot.Inputs {
        StatsSnapshot.Inputs(range: month(2026, 12), previousRange: month(2026, 11), isCurrentPeriod: current,
                             monthlyBuckets: monthly, revealed: revealed, now: now)
    }

    private var records: [ExpenseRecord] {
        [
            record(400, TestCalendar.day(2026, 12, 2), category: food, merchant: "Swiggy"),
            record(250, TestCalendar.day(2026, 12, 2), category: food, merchant: "Zomato"),
            record(1000, TestCalendar.day(2026, 12, 9), category: travel, merchant: "Uber", isPrivate: true),
            record(300, TestCalendar.day(2026, 11, 3), category: food),
            record(900, TestCalendar.day(2026, 11, 25), category: travel),
        ]
    }

    @Test("totals include private spend; categories and merchants don't itemise it")
    func privacy() {
        let s = StatsSnapshot.make(records: records, inputs: inputs(now: TestCalendar.day(2026, 12, 12)), calendar: cal)
        #expect(s.total == 1650)
        #expect(s.count == 3)
        #expect(s.hiddenTotal == 1000)
        #expect(s.categoryTotals.map(\.id) == [food])
        #expect(s.topMerchants.map(\.name) == ["Swiggy", "Zomato"])

        let revealed = StatsSnapshot.make(records: records, inputs: inputs(now: TestCalendar.day(2026, 12, 12), revealed: true), calendar: cal)
        #expect(revealed.hiddenTotal == 0)
        #expect(revealed.categoryTotals.first?.id == travel)
    }

    @Test("vault spend is never itemised, even when private items are revealed")
    func vault() {
        let rs = [record(500, TestCalendar.day(2026, 12, 3), category: food, inVault: true)]
        let s = StatsSnapshot.make(records: rs, inputs: inputs(now: TestCalendar.day(2026, 12, 12), revealed: true), calendar: cal)
        #expect(s.total == 500)
        #expect(s.hiddenTotal == 500)
    }

    @Test("current period compares with the same share of the previous one")
    func comparable() {
        // 12 Dec noon is about 37% into December; 25 Nov is past that point of November.
        let s = StatsSnapshot.make(records: records, inputs: inputs(now: TestCalendar.day(2026, 12, 12)), calendar: cal)
        #expect(s.previousTotal == 1200)
        #expect(s.comparablePreviousTotal == 300)
        let past = StatsSnapshot.make(records: records, inputs: inputs(current: false, now: TestCalendar.day(2026, 12, 12)), calendar: cal)
        #expect(past.comparablePreviousTotal == 1200)
    }

    @Test("daily chart, calendar and biggest day come from one pass")
    func days() {
        let s = StatsSnapshot.make(records: records, inputs: inputs(now: TestCalendar.day(2026, 12, 12)), calendar: cal)
        #expect(s.chart.count == 31)
        #expect(s.chart[1].total == 650)
        #expect(s.daily[cal.startOfDay(for: TestCalendar.day(2026, 12, 9))] == 1000)
        #expect(s.biggestDay?.amount == 1000)
        #expect(s.elapsedDays == 12)
    }

    @Test("six-month buckets sum each month and pick its top visible category")
    func months() {
        let range = DateInterval(start: month(2026, 11).start, end: month(2026, 12).end)
        let input = StatsSnapshot.Inputs(range: range, previousRange: DateInterval(start: month(2026, 9).start, end: month(2026, 10).end),
                                         isCurrentPeriod: true, monthlyBuckets: true, revealed: false, now: TestCalendar.day(2026, 12, 12))
        let s = StatsSnapshot.make(records: records, inputs: input, calendar: cal)
        #expect(s.chart.map(\.total) == [1200, 1650])
        #expect(s.topCategoryByMonth[month(2026, 11).start] == .some(travel))
        #expect(s.topCategoryByMonth[month(2026, 12).start] == .some(food))
    }
}
