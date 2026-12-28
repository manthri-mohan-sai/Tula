import Foundation
import Testing
@testable import Tula

struct EMILabelTests {
    @Test func flaggedPlanUsesItsCount() {
        #expect(RecurringRule.emiInstallmentTotal(isEMI: true, installmentTotal: 6, note: nil) == 6)
    }

    @Test func lostFlagsFallBackToThePlannerNote() {
        #expect(RecurringRule.emiInstallmentTotal(isEMI: false, installmentTotal: 0, note: "EMI · 6 months") == 6)
        #expect(RecurringRule.emiInstallmentTotal(isEMI: true, installmentTotal: 0, note: "EMI · 12 months") == 12)
    }

    @Test func ordinaryRecurringRulesHaveNoCount() {
        #expect(RecurringRule.emiInstallmentTotal(isEMI: false, installmentTotal: 0, note: "Rent") == 0)
        #expect(RecurringRule.emiInstallmentTotal(isEMI: false, installmentTotal: 0, note: nil) == 0)
        #expect(RecurringRule.emiInstallmentTotal(isEMI: false, installmentTotal: 0, note: "EMI · lots months") == 0)
    }

    @Test func labelIsClampedToThePlan() {
        #expect(RecurringRule.emiLabel(index: 3, total: 6) == "EMI 3/6")
        #expect(RecurringRule.emiLabel(index: 0, total: 6) == "EMI 1/6")
        #expect(RecurringRule.emiLabel(index: 8, total: 6) == "EMI 6/6")
    }

    @Test @MainActor func pastPaymentsStopAtTheTenure() {
        let first = TestCalendar.day(2026, 1, 31)
        let now = TestCalendar.day(2026, 12, 26)
        let dates = EMIPlanner.dueDates(from: first, months: 6, now: now, calendar: TestCalendar.utc)
        #expect(dates.count == 6)
        #expect(dates.last == TestCalendar.day(2026, 6, 30, hour: 0))
    }

    @Test @MainActor func onlyPaymentsAlreadyDueCount() {
        let now = TestCalendar.day(2026, 12, 26)
        #expect(EMIPlanner.dueDates(from: TestCalendar.day(2026, 11, 5), months: 12, now: now, calendar: TestCalendar.utc).count == 2)
        #expect(EMIPlanner.dueDates(from: TestCalendar.day(2027, 1, 5), months: 12, now: now, calendar: TestCalendar.utc).isEmpty)
    }
}
