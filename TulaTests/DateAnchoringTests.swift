import Foundation
import Testing
@testable import Tula

/// Catch-up resolves dates against the day being filled in, not today.
@MainActor
@Suite("Relative date anchoring")
struct DateAnchoringTests {
    private let calendar = Calendar.current

    private func days(_ offset: Int, from date: Date) -> Date {
        calendar.date(byAdding: .day, value: offset, to: date) ?? date
    }

    private func day(of text: String, anchor: Date) -> Date? {
        ExpenseInterpreter(accounts: [], categories: [], merchantRules: [], defaultAccount: nil, referenceDate: anchor)
            .interpret(text).first?.date
    }

    @Test("day words count from the anchor", arguments: [
        ("chai 30", 0), ("today 150 lunch", 0), ("yesterday chai 30", -1), ("kal 80 auto", -1),
        ("day before yesterday 200 groceries", -2), ("parso 60 chai", -2),
    ])
    func anchored(text: String, offset: Int) throws {
        for anchor in [Date.now, days(-4, from: .now)] {
            let date = try #require(day(of: text, anchor: anchor))
            #expect(calendar.isDate(date, inSameDayAs: days(offset, from: anchor)))
        }
    }

    @Test("ExpenseInterpreter defaults referenceDate to now")
    func interpreterDefaultsToNow() {
        let interpreter = ExpenseInterpreter(accounts: [], categories: [], merchantRules: [], defaultAccount: nil)
        #expect(calendar.isDate(interpreter.referenceDate, inSameDayAs: .now))
    }
}

@Suite("DayKey")
struct DayKeyTests {

    @Test("formats a stable yyyy-MM-dd key")
    func formatsKey() {
        let date = TestCalendar.day(2026, 8, 5)
        #expect(DayKey.string(from: date, calendar: TestCalendar.utc) == "2026-08-05")
    }

    @Test("round-trips through parsing")
    func roundTrips() {
        let calendar = TestCalendar.utc
        let original = TestCalendar.day(2026, 12, 31)
        let key = DayKey.string(from: original, calendar: calendar)

        let parsed = DayKey.date(from: key, calendar: calendar)

        #expect(parsed.map { calendar.isDate($0, inSameDayAs: original) } == true)
    }

    @Test("rejects a malformed key")
    func rejectsMalformed() {
        #expect(DayKey.date(from: "not-a-date") == nil)
        #expect(DayKey.date(from: "2026-08") == nil)
    }
}

@Suite("NoSpendDayStore")
struct NoSpendDayStoreTests {

    private let calendar = TestCalendar.utc

    @Test("marks and unmarks a day")
    func marksAndUnmarks() {
        var store = NoSpendDayStore(raw: "")
        let day = TestCalendar.day(2026, 8, 24)

        store.set(true, for: day, calendar: calendar)
        #expect(store.contains(day, calendar: calendar))

        store.set(false, for: day, calendar: calendar)
        #expect(!store.contains(day, calendar: calendar))
    }

    @Test("round-trips through its raw string")
    func roundTripsRaw() {
        var store = NoSpendDayStore(raw: "")
        store.set(true, for: TestCalendar.day(2026, 8, 24), calendar: calendar)
        store.set(true, for: TestCalendar.day(2026, 8, 23), calendar: calendar)

        let restored = NoSpendDayStore(raw: store.rawValue)

        #expect(restored.keys == store.keys)
        #expect(restored.keys.count == 2)
    }

    @Test("an empty raw string yields no keys")
    func emptyRaw() {
        #expect(NoSpendDayStore(raw: "").keys.isEmpty)
    }

    @Test("prune drops markers past the retention window")
    func prunesOldKeys() {
        let now = TestCalendar.day(2026, 8, 25)
        var store = NoSpendDayStore(raw: "")
        let recent = TestCalendar.day(2026, 8, 20)
        let ancient = calendar.date(
            byAdding: .day, value: -(NoSpendDayStore.retentionDays + 10), to: now
        ) ?? now

        store.set(true, for: recent, calendar: calendar)
        store.set(true, for: ancient, calendar: calendar)
        store.prune(now: now, calendar: calendar)

        #expect(store.contains(recent, calendar: calendar))
        #expect(!store.contains(ancient, calendar: calendar))
    }
}
