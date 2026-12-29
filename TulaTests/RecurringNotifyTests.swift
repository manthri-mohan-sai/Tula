import Foundation
import Testing
@testable import Tula

@MainActor
@Suite("Recurring · Notify me")
struct RecurringNotifyTests {

    private func rule(_ frequency: RecurringFrequency) -> RecurringRule {
        RecurringRule(name: "Milk", amount: 60, kind: .expense, dayOfMonth: 1, frequency: frequency, startDate: .now)
    }

    @Test("daily means every day, not most days")
    func daily() {
        let everyDay = rule(.weekly)
        everyDay.weekdaysSet = Set(1...7)
        #expect(everyDay.isDaily)

        let weekdays = rule(.weekly)
        weekdays.weekdaysSet = Set(2...6)
        #expect(!weekdays.isDaily)

        let custom = rule(.custom)
        custom.customUnit = .day
        custom.customInterval = 1
        #expect(custom.isDaily)
        custom.customInterval = 2
        #expect(!custom.isDaily)

        #expect(!rule(.monthly).isDaily)
    }

    @Test("which rules queue a notification per occurrence")
    func occurrenceNotices() {
        let confirm = rule(.monthly)
        confirm.confirmationRequired = true
        #expect(RecurringEngine.queuesOccurrenceNotices(confirm))

        let auto = rule(.monthly)
        #expect(RecurringEngine.queuesOccurrenceNotices(auto))

        let bill = rule(.monthly)
        bill.isBill = true
        #expect(!RecurringEngine.queuesOccurrenceNotices(bill))

        auto.notify = false
        confirm.notify = false
        #expect(!RecurringEngine.queuesOccurrenceNotices(auto))
        #expect(!RecurringEngine.queuesOccurrenceNotices(confirm))
    }

    @Test("a monthly item plans its next 14 dates, each at 9:00")
    func noticeDates() throws {
        let calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 10)))
        let netflix = rule(.monthly)
        netflix.startDate = try #require(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 15)))
        let dates = RecurringEngine.noticeDates(for: netflix, now: now, calendar: calendar)
        #expect(dates.count == 14)
        #expect(dates.first == calendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 9)))
        #expect(Set(dates).count == dates.count)
    }

    @Test("opened before 9:00 on the due day, a bill still reminds that day")
    func billOnTheDay() throws {
        let calendar = Calendar.current
        let early = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 7)))
        let bill = rule(.monthly)
        bill.isBill = true
        bill.dueDayOfMonth = 28
        bill.startDate = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        let planned = BillReminderEngine.notifications(for: [bill], now: early)
        #expect(planned.contains { $0.fireAt == calendar.date(bySettingHour: 9, minute: 0, second: 0, of: early) })
    }
}
