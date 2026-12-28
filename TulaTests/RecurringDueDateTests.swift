import Foundation
import SwiftData
import Testing
@testable import Tula

@MainActor
@Suite("Recurring · which day is due")
struct RecurringDueDateTests {

    private let cal = TestCalendar.utc
    private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> Date { TestCalendar.day(y, m, d, hour: h) }

    private func bill(day: Int, start: Date, handled: Date? = nil) -> RecurringRule {
        let rule = RecurringRule(name: "Test", amount: 250, kind: .expense, dayOfMonth: day, startDate: start)
        rule.isBill = true
        rule.dueDayOfMonth = day
        rule.lastGeneratedDate = handled
        return rule
    }

    private func isDue(_ rule: RecurringRule, on expected: Date, now: Date) -> Bool {
        guard let due = RecurringEngine.pendingDate(for: rule, now: now, calendar: cal) else { return false }
        return cal.isDate(due, inSameDayAs: expected)
    }

    @Test("a bill starting today is due today, not next month")
    func startsToday() {
        let now = at(2026, 12, 27, 10)
        let rule = bill(day: 27, start: at(2026, 12, 27, 9),
                        handled: RecurringEngine.boundaryIncludingStart(at(2026, 12, 27, 9), calendar: cal))
        #expect(isDue(rule, on: now, now: now))
        #expect(!RecurringEngine.hasHandledOccurrence(rule, calendar: cal))

        rule.lastGeneratedDate = at(2026, 12, 27, 9)
        #expect(isDue(rule, on: at(2027, 1, 27), now: now))
    }

    @Test("a future start date is the first due date")
    func startsLater() {
        let start = at(2027, 1, 5, 9)
        let rule = bill(day: 5, start: start, handled: RecurringEngine.boundaryIncludingStart(start, calendar: cal))
        #expect(isDue(rule, on: start, now: at(2026, 12, 27)))
    }

    @Test("handled at any time of day covers that day")
    func wholeDay() {
        let rule = bill(day: 27, start: at(2026, 1, 27, 18), handled: at(2026, 12, 27, 0))
        #expect(isDue(rule, on: at(2027, 1, 27), now: at(2026, 12, 27, 20)))
    }

    @Test("oldest unpaid first, and paying early moves on one period")
    func overdueAndEarly() {
        let now = at(2026, 12, 27)
        #expect(isDue(bill(day: 1, start: at(2026, 1, 1), handled: at(2026, 11, 1)), on: at(2026, 12, 1), now: now))
        #expect(isDue(bill(day: 1, start: at(2026, 1, 1), handled: at(2027, 1, 1)), on: at(2027, 2, 1), now: now))
    }

    @Test("an old unpaid month doesn't stop the next reminder")
    func remindersKeepGoing() throws {
        let now = at(2026, 12, 27)
        let rule = bill(day: 1, start: at(2026, 1, 1), handled: at(2026, 10, 1))
        let next = try #require(RecurringEngine.reminderDate(for: rule, now: now, calendar: cal))
        #expect(cal.isDate(next, inSameDayAs: at(2027, 1, 1)))
    }

    @Test("a new rule knows which payments are already behind it")
    func passedDues() {
        let now = at(2026, 12, 27, 10)
        func days(_ rule: RecurringRule) -> [String] {
            RecurringEngine.passedDueDates(forNew: rule, now: now, calendar: cal).map { DayKey.string(from: $0, calendar: cal) }
        }
        // The reported case: due on the 23rd, start date left at today, or set to the 23rd.
        #expect(days(bill(day: 23, start: now)) == ["2026-12-23"])
        #expect(days(bill(day: 23, start: at(2026, 12, 23))) == ["2026-12-23"])
        #expect(days(bill(day: 27, start: now)) == ["2026-12-27"])
        #expect(days(bill(day: 23, start: at(2026, 10, 23))) == ["2026-10-23", "2026-11-23", "2026-12-23"])
        #expect(days(bill(day: 2, start: now)).isEmpty)
        #expect(days(bill(day: 5, start: at(2027, 1, 5))).isEmpty)
    }

    @Test("day 31 falls on the last day of short months")
    func monthEnd() {
        let rule = bill(day: 31, start: at(2026, 1, 31), handled: at(2027, 1, 31))
        #expect(isDue(rule, on: at(2027, 2, 28), now: at(2027, 2, 1)))
        #expect(cal.isDate(RecurringEngine.occurrence(after: at(2027, 2, 28), for: rule, calendar: cal),
                           inSameDayAs: at(2027, 3, 31)))
    }

    @Test("paying early is never dated in the future")
    func earlyPayment() throws {
        let container = try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let due = try #require(Calendar.current.date(byAdding: .day, value: 20, to: .now))
        let rule = bill(day: 1, start: .now)
        context.insert(rule)

        let id = RecurringEngine.logOccurrence(rule: rule, due: due, paidOn: due, in: context)
        let expense = try #require(try context.fetch(FetchDescriptor<Expense>()).first)
        #expect(expense.id == id)
        #expect(expense.date <= .now)
        #expect(rule.lastGeneratedDate == due)
    }
}
