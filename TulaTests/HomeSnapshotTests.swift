import Foundation
import Testing
@testable import Tula

/// Home's numbers from the spending index must match what Home showed when
/// it read the models directly.
@Suite("Home snapshot")
struct HomeSnapshotTests {
    private let cal = Calendar(identifier: .gregorian)
    private let food = UUID()
    private let travel = UUID()

    private var today: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 12))! }
    private var inputs: HomeSnapshot.Inputs {
        let month = cal.dateInterval(of: .month, for: today)!
        let lastStart = cal.date(byAdding: .month, value: -1, to: month.start)!
        return HomeSnapshot.Inputs(
            today: today, month: month,
            lastMonthComparable: DateInterval(start: lastStart, end: cal.date(byAdding: .day, value: 12, to: lastStart)!),
            revealed: false, noSpendDays: []
        )
    }

    /// Uncategorised records are pending review since they were logged,
    /// unless `reviewed` says the user already accepted them.
    private func record(_ amount: Double, daysAgo: Double, category: UUID?, merchant: String? = nil,
                        isPrivate: Bool = false, reviewed: Bool = false) -> ExpenseRecord {
        let date = today.addingTimeInterval(-daysAgo * 86_400 + 3_600)
        return ExpenseRecord(id: UUID(), amount: amount, date: date,
                             categoryID: category, accountID: nil, merchant: merchant,
                             isPrivate: isPrivate, inVault: false,
                             reviewPendingSince: category == nil && !reviewed ? date : nil)
    }

    private func make(_ records: [ExpenseRecord]) -> HomeSnapshot {
        HomeSnapshot.make(records: records.sorted { $0.date > $1.date }, inputs: inputs, calendar: cal)
    }

    @Test("should count private spend in totals but not in categories or recent rows")
    func privateCountsInTotalsOnly() {
        let hidden = record(500, daysAgo: 0, category: food, isPrivate: true)
        let shown = record(100, daysAgo: 0, category: travel, merchant: "Uber")
        let snapshot = make([hidden, shown])
        #expect(snapshot.totalThisMonth == 600)
        #expect(snapshot.totalToday == 600)
        #expect(snapshot.todayVisibleCount == 1)
        #expect(snapshot.monthByCategory == [travel: 100])
        #expect(snapshot.recentIDs == [shown.id])
        #expect(snapshot.topCategoryID == travel)
    }

    @Test("should put each of the last seven days in its own bucket, today last")
    func weekBuckets() {
        let snapshot = make([record(10, daysAgo: 0, category: food), record(20, daysAgo: 6, category: food),
                             record(99, daysAgo: 7, category: food)])
        #expect(snapshot.last7Days.map(\.total) == [20, 0, 0, 0, 0, 0, 10])
        #expect(snapshot.last7Days.last?.day == today)
    }

    @Test("should compare with last month only up to the same day")
    func lastMonthWindow() {
        let snapshot = make([record(300, daysAgo: 25, category: food), record(700, daysAgo: 40, category: food)])
        // 25 days ago = 17 Nov (outside 1–12 Nov); 40 days ago = 2 Nov (inside).
        #expect(snapshot.lastMonthComparableTotal == 700)
        #expect(snapshot.lastMonthByCategory == [food: 700])
    }

    @Test("should count uncategorised visible expenses for review")
    func reviewCount() {
        let snapshot = make([record(10, daysAgo: 1, category: nil), record(10, daysAgo: 2, category: nil, isPrivate: true),
                             record(10, daysAgo: 3, category: food)])
        #expect(snapshot.reviewCount == 1)
    }

    @Test("should drop accepted and week-old uncategorised expenses from review")
    func reviewCountSkipsAcceptedAndExpired() {
        let snapshot = make([record(10, daysAgo: 1, category: nil),
                             record(10, daysAgo: 2, category: nil, reviewed: true),
                             record(10, daysAgo: 8, category: nil)])
        #expect(snapshot.reviewCount == 1)
        #expect(snapshot.totalThisMonth == 30)
    }

    @Test("should rank merchants by how often they're used")
    func frequentMerchants() {
        let snapshot = make([record(1, daysAgo: 1, category: food, merchant: "Swiggy"),
                             record(1, daysAgo: 2, category: food, merchant: "Swiggy"),
                             record(1, daysAgo: 3, category: food, merchant: "Uber")])
        #expect(snapshot.frequentMerchants == ["Swiggy", "Uber"])
    }
}

@Suite("Accounts snapshot")
struct AccountsSnapshotTests {
    @Test("the rows under a card are this month's only")
    func rowsAreThisMonths() throws {
        let cal = Calendar(identifier: .gregorian)
        let today = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 12)))
        let month = try #require(cal.dateInterval(of: .month, for: today))
        let previous = try #require(cal.dateInterval(of: .month, for: month.start.addingTimeInterval(-1)))
        let used = UUID(), quiet = UUID()
        func record(_ account: UUID, on date: Date) -> ExpenseRecord {
            ExpenseRecord(id: UUID(), amount: 10, date: date, categoryID: nil, accountID: account,
                          merchant: nil, isPrivate: false, inVault: false)
        }
        let recent = record(used, on: today)
        let older = [record(used, on: previous.start), record(quiet, on: previous.start)]
        let snapshot = AccountsSnapshot.make(records: [recent] + older, inputs: .init(
            month: month, previousMonthToDate: previous, previousMonth: previous, revealed: false))
        #expect(snapshot.recentIDs == [used: [recent.id]])
        // Quiet this month, but not never used.
        #expect(snapshot.lastExpenseDate[quiet] == previous.start)
    }
}
