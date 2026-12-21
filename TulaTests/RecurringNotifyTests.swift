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
}
