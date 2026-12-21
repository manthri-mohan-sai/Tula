import Foundation
import Testing
@testable import Tula

@MainActor
@Suite("Widget snapshot · day rollover")
struct WidgetSnapshotRolloverTests {

    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return cal
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
    }

    private func snapshot(at generated: Date) -> WidgetSnapshot {
        var s = WidgetSnapshot.empty
        s.todayTotal = 450
        s.monthTotal = 9_000
        s.dailyTotals = [1, 2, 3, 4, 5, 6, 450]
        s.generatedAt = generated
        return s
    }

    @Test("same day is unchanged")
    func sameDay() {
        let s = snapshot(at: date(2026, 12, 21, 9))
        #expect(s.asOf(date(2026, 12, 21, 23), calendar: calendar) == s)
    }

    @Test("next day starts today at zero and shifts the sparkline")
    func nextDay() {
        let rolled = snapshot(at: date(2026, 12, 21, 23)).asOf(date(2026, 12, 22, 0), calendar: calendar)
        #expect(rolled.todayTotal == 0)
        #expect(rolled.dailyTotals == [2, 3, 4, 5, 6, 450, 0])
        #expect(rolled.monthTotal == 9_000)
    }

    @Test("several days shift by that many, capped at the week")
    func severalDays() {
        let s = snapshot(at: date(2026, 12, 18))
        #expect(s.asOf(date(2026, 12, 21), calendar: calendar).dailyTotals == [4, 5, 6, 450, 0, 0, 0])
        #expect(s.asOf(date(2026, 12, 30), calendar: calendar).dailyTotals == Array(repeating: 0, count: 7))
    }

    @Test("a new month resets the month's figures")
    func newMonth() {
        let rolled = snapshot(at: date(2026, 12, 31, 22)).asOf(date(2027, 1, 1, 8), calendar: calendar)
        #expect(rolled.monthTotal == 0)
        #expect(rolled.categoryBreakdown.isEmpty)
    }
}
