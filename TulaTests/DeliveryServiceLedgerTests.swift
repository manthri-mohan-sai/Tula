import Foundation
import Testing
import UserNotifications
@testable import Tula

@MainActor
@Suite("Deliveries and services: timing, leaves, check-ins")
struct DeliveryServiceLedgerTests {

    private func day(_ d: Int, hour: Int = 0, minute: Int = 0) throws -> Date {
        try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: d, hour: hour, minute: minute)))
    }

    /// Lakshmi: ₹6,000 a month, 4 leaves allowed, ₹200 for each one over.
    private func lakshmi(mask: Int = 127) throws -> Supplier {
        let s = Supplier(name: "Lakshmi", item: "Cleaning", price: 6000, billing: .monthly)
        s.kind = SupplierKind.service.rawValue
        s.weekdaysMask = mask
        s.startDate = try day(1)
        s.allowedLeaves = 4
        s.leaveDeduction = 200
        return s
    }

    // MARK: - As needed

    private func waterCan() throws -> Supplier {
        let s = Supplier(name: "Ramesh Water", item: "20 L can", price: 40)
        s.weekdaysMask = 0
        s.startDate = try day(1)
        return s
    }

    @Test("as needed, only the days marked are owed, and nobody is asked about the rest")
    func asNeeded() throws {
        let can = try waterCan()
        #expect(can.isAsNeeded)
        #expect(can.tally(through: try day(30)).due == 0)
        can.setQuantity(1, on: try day(2))
        can.setQuantity(2, on: try day(12))
        let tally = can.tally(through: try day(30))
        #expect(tally.due == 120 && tally.delivered == 2 && tally.skipped == 0)
        #expect(can.timelineStatus(on: try day(20)) == .due)
        can.checkInEnabled = true
        #expect(DeliveryCheckIns.checkInDates(for: can, from: try day(3)).isEmpty)
        can.setQuantity(0, on: try day(12))
        #expect(can.timelineStatus(on: try day(12)) == .due)
    }

    @Test("how often comes from the days marked, once there are three")
    func asNeededHabit() throws {
        let can = try waterCan()
        #expect(can.asNeededLine(through: try day(30)) == nil)
        for d in [1, 11] { can.setQuantity(1, on: try day(d)) }
        #expect(can.asNeededLine(through: try day(30))?.contains("every") == false)
        can.setQuantity(1, on: try day(21))
        #expect(can.asNeededLine(through: try day(30))?.hasSuffix("about every 10 days") == true)
    }

    @Test("changing between fixed days and as needed leaves what is owed as it was")
    func switchingDays() throws {
        let milk = Supplier(name: "Milk", price: 30)
        milk.startDate = try day(1)
        milk.setQuantity(0, on: try day(4))
        let yesterday = try day(9), today = try day(10), owed = milk.tally(through: yesterday).due
        #expect(owed == 240)
        milk.changeDays(to: 0, today: today)
        #expect(milk.isAsNeeded && milk.tally(through: yesterday).due == owed)
        #expect(milk.quantity(on: today) == 0)
        milk.changeDays(to: 127, today: today)
        #expect(milk.tally(through: yesterday).due == owed)
        #expect(milk.quantity(on: today) == 1)
    }

    // MARK: - Monthly due

    @Test("without a deduction the full month is due, leaves only counted")
    func noDeduction() {
        #expect(Supplier.monthlyDue(pay: 6000, leaves: 9, allowed: 4, deduction: nil) == 6000)
        #expect(Supplier.monthlyDue(pay: 6000, leaves: 9, allowed: 4, deduction: 0) == 6000)
    }

    @Test("each leave over the allowance takes the deduction off")
    func deductionOverAllowance() {
        #expect(Supplier.monthlyDue(pay: 6000, leaves: 6, allowed: 4, deduction: 200) == 5600)
        #expect(Supplier.monthlyDue(pay: 6000, leaves: 4, allowed: 4, deduction: 200) == 6000)
        #expect(Supplier.monthlyDue(pay: 6000, leaves: 2, allowed: 4, deduction: 200) == 6000)
    }

    @Test("no allowance counts every leave, and the due never goes below zero")
    func noAllowanceAndFloor() {
        #expect(Supplier.monthlyDue(pay: 6000, leaves: 3, allowed: nil, deduction: 100) == 5700)
        #expect(Supplier.monthlyDue(pay: 6000, leaves: 31, allowed: 0, deduction: 500) == 0)
    }

    @Test("the tally takes the month's extra leaves off what's owed")
    func tallyWithLeaves() throws {
        let s = try lakshmi()
        for d in 2...7 { s.setQuantity(0, on: try day(d)) }
        let tally = s.tally(through: try day(20))
        #expect(tally.due == 5600)
        #expect(tally.skipped == 6)
        #expect(tally.delivered == 14)
    }

    @Test("leaves count per month: each month gets its own allowance")
    func leavesPerMonth() throws {
        let s = try lakshmi()
        s.startDate = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        for d in 2...7 { s.setQuantity(0, on: try day(d)) }  // December: 2 over
        let tally = s.tally(through: try day(20))
        #expect(tally.due == 6000 + 5600)
    }

    @Test("a paused monthly supplier owes nothing")
    func pausedOwesNothing() throws {
        let s = try lakshmi()
        s.isPaused = true
        #expect(s.tally(through: try day(20)).due == 0)
    }

    // MARK: - Attendance

    @Test("a month's attendance: present, leaves, over and the cut")
    func attendance() throws {
        let s = try lakshmi()
        for d in 2...7 { s.setQuantity(0, on: try day(d)) }
        let a = s.attendance(inMonthOf: try day(15), today: try day(20))
        #expect(a.scheduled == 31)
        #expect(a.present == 14)
        #expect(a.leaves == 6)
        #expect(a.over == 2)
        #expect(a.cut == 400)
        #expect(a.due == 5600)
    }

    @Test("days off aren't scheduled, so they're neither present nor leave")
    func daysOffNotCounted() throws {
        let s = try lakshmi(mask: 0b1111110)  // not Sundays
        let a = s.attendance(inMonthOf: try day(1), today: try day(31))
        #expect(a.scheduled == 27)  // December 2026 has four Sundays
        #expect(a.present == 27)
        #expect(a.leaves == 0)
        #expect(a.due == 6000)
    }

    // MARK: - Timing

    @Test("check-in comes 15 minutes after a fixed time, at a window's end, never when it varies")
    func checkInMinute() {
        let s = Supplier(name: "Dairy", price: 32)
        s.timing = SupplierTiming.fixed.rawValue
        s.fixedTime = 8 * 60
        #expect(s.checkInMinute == 8 * 60 + 15)
        s.fixedTime = 23 * 60 + 55
        #expect(s.checkInMinute == 23 * 60 + 59)
        s.timing = SupplierTiming.window.rawValue
        s.windowStart = 9 * 60
        s.windowEnd = 10 * 60
        #expect(s.checkInMinute == 10 * 60)
        s.checkInEnabled = false
        #expect(s.checkInMinute == nil)
        s.checkInEnabled = true
        s.timing = SupplierTiming.varies.rawValue
        #expect(s.checkInMinute == nil)
    }

    @Test("the timeline runs by time, with 'any time' last")
    func timelineOrder() {
        let water = Supplier(name: "Water", price: 40)
        water.timing = SupplierTiming.window.rawValue
        water.windowStart = 9 * 60
        let milk = Supplier(name: "Milk", price: 32)
        milk.timing = SupplierTiming.fixed.rawValue
        milk.fixedTime = 8 * 60
        let news = Supplier(name: "News", price: 10)
        let help = Supplier(name: "Asha", price: 5000)
        let sorted = [news, water, help, milk].sorted(by: Supplier.timelineOrder(on: .now)).map(\.name)
        #expect(sorted == ["Milk", "Water", "Asha", "News"])
    }

    @Test("an 'any time' one sorts at the minute it was marked, unmarked last")
    func variesSortsByMark() {
        let today = Date.now
        let news = Supplier(name: "News", price: 10)
        news.timing = SupplierTiming.varies.rawValue
        #expect(news.timelineSortMinute(on: today) == Supplier.unmarkedSortMinute)
        news.markTimes[DayKey.string(from: today)] = Calendar.current.date(bySettingHour: 7, minute: 30, second: 0, of: today)
        #expect(news.timelineSortMinute(on: today) == 7 * 60 + 30)
        let milk = Supplier(name: "Milk", price: 32)
        milk.timing = SupplierTiming.fixed.rawValue
        milk.fixedTime = 8 * 60
        #expect([milk, news].sorted(by: Supplier.timelineOrder(on: today)).map(\.name) == ["News", "Milk"])
    }

    // MARK: - Marks and check-ins

    @Test("today's mark keeps its time, even when it matches the usual")
    func markTimes() throws {
        let s = Supplier(name: "Dairy", price: 32)
        s.startDate = try day(1)
        let today = Date.now
        s.setQuantity(1, on: today)
        #expect(s.isMarked(today))
        #expect(s.markTime(on: today) != nil)
        #expect(s.marks[DayKey.string(from: today)] == nil)

        let earlier = try #require(Calendar.current.date(byAdding: .day, value: -3, to: today))
        s.setQuantity(0, on: earlier)
        #expect(s.markTime(on: earlier) == nil)
        #expect(s.isMarked(earlier))

        s.clearMark(on: today)
        #expect(!s.isMarked(today))
    }

    @Test("check-ins: the next seven days, skipping days already marked or passed")
    func checkInDates() throws {
        let s = Supplier(name: "Dairy", price: 32)
        s.startDate = try day(1)
        s.timing = SupplierTiming.fixed.rawValue
        s.fixedTime = 8 * 60

        let early = try day(20, hour: 7)
        let dates = DeliveryCheckIns.checkInDates(for: s, from: early)
        #expect(dates.count == 7)
        let firstCheckIn = try day(20, hour: 8, minute: 15)
        #expect(dates.first == firstCheckIn)

        s.setQuantity(0, on: try day(21))
        #expect(DeliveryCheckIns.checkInDates(for: s, from: early).count == 6)

        let late = try day(20, hour: 9)
        let nextCheckIn = try day(22, hour: 8, minute: 15)
        #expect(DeliveryCheckIns.checkInDates(for: s, from: late).first == nextCheckIn)

        s.timing = SupplierTiming.varies.rawValue
        #expect(DeliveryCheckIns.checkInDates(for: s, from: early).isEmpty)
    }

    @Test("check-ins follow the supplier's days")
    func checkInsOnScheduledDaysOnly() throws {
        let s = Supplier(name: "Asha", price: 5000, billing: .monthly)
        s.startDate = try day(1)
        s.weekdaysMask = 0b1111110  // not Sundays
        s.timing = SupplierTiming.window.rawValue
        s.windowStart = 9 * 60
        s.windowEnd = 10 * 60
        let dates = DeliveryCheckIns.checkInDates(for: s, from: try day(21, hour: 6))  // Mon 21 → Sun 27
        let sunday = try day(27, hour: 10)
        #expect(dates.count == 6)
        #expect(!dates.contains(sunday))
    }

    @Test("a check-in carries what its Lock Screen buttons need")
    func checkInNotification() throws {
        let s = Supplier(name: "Dairy", item: "Milk · 1 L", price: 32)
        s.startDate = try day(1)
        s.timing = SupplierTiming.fixed.rawValue
        s.fixedTime = 8 * 60
        let planned = try #require(DeliveryCheckIns.notifications(for: s, from: try day(20, hour: 7)).first)
        let content = NotificationPlanner.request(for: planned).content
        #expect(content.sound != nil)
        #expect(content.categoryIdentifier == DeliveryCheckIns.deliveryCategoryID)
        #expect(content.userInfo["supplierID"] as? String == s.id.uuidString)
        #expect(NotificationPlan.owns(planned.id))
    }

    // MARK: - Sync and backup

    @Test("the new fields round-trip through the shared record")
    func dtoRoundTrip() throws {
        let s = try lakshmi()
        s.timing = SupplierTiming.window.rawValue
        s.windowStart = 9 * 60
        s.windowEnd = 10 * 60
        s.checkInEnabled = false
        s.markTimes = ["2026-12-20": try day(20, hour: 9, minute: 12)]

        let data = try JSONEncoder().encode(SupplierDTO.from(s))
        let dto = try JSONDecoder().decode(SupplierDTO.self, from: data)
        let copy = Supplier(name: "", price: 0)
        dto.apply(to: copy)
        #expect(copy.kindValue == .service)
        #expect(copy.timingValue == .window)
        #expect(copy.windowStart == 9 * 60 && copy.windowEnd == 10 * 60)
        #expect(copy.checkInEnabled == false)
        #expect(copy.allowedLeaves == 4 && copy.leaveDeduction == 200)
        #expect(copy.markTimes == s.markTimes)
    }

    @Test("a record from an older build keeps the timing set here")
    func olderRecordKeepsLocalFields() throws {
        let local = try lakshmi()
        local.timing = SupplierTiming.fixed.rawValue
        local.fixedTime = 8 * 60
        let old = SupplierDTO(id: local.id, name: "Lakshmi", price: 6000, startDate: local.startDate,
                              createdAt: local.createdAt, updatedAt: .now)
        old.apply(to: local)
        #expect(local.kindValue == .service)
        #expect(local.fixedTime == 8 * 60)
        #expect(local.allowedLeaves == 4)
    }

    // MARK: - Marking a run of days

    @Test("marking a range skips only due days, never past today, and Delivered clears it again")
    func markRange() throws {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let start = try #require(cal.date(byAdding: .day, value: -13, to: today))
        let s = Supplier(name: "Water", price: 20)
        s.startDate = start
        // Every day but the weekday of `start`.
        let offDay = cal.component(.weekday, from: start)
        s.weekdaysMask = 127 & ~(1 << (offDay - 1))

        let tomorrow = try #require(cal.date(byAdding: .day, value: 1, to: today))
        let weekBefore = try #require(cal.date(byAdding: .day, value: -30, to: today))
        s.markRange(from: weekBefore, to: tomorrow, quantity: 0)

        #expect(s.marks[DayKey.string(from: start)] == nil)   // not due, left alone
        #expect(s.marks[DayKey.string(from: tomorrow)] == nil) // capped at today
        let dueDays = (0...13).compactMap { cal.date(byAdding: .day, value: -$0, to: today) }.filter(s.isScheduled)
        #expect(dueDays.allSatisfy { s.quantity(on: $0) == 0 })
        #expect(s.tally(through: today).skipped == dueDays.count)

        s.markRange(from: start, to: today, quantity: 1)
        #expect(dueDays.allSatisfy { s.quantity(on: $0) == 1 })
        #expect(s.tally(through: today).skipped == 0)
    }
}

@MainActor
@Suite("Deliveries logged to a Pay Later account")
struct DeliveryLoggingTests {
    private func day(_ d: Int) throws -> Date {
        try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: d)))
    }

    /// ₹35 a day from the 1st.
    private func milk() throws -> Supplier {
        let s = Supplier(name: "Heritage", item: "Milk", price: 35)
        s.startDate = try day(1)
        return s
    }

    @Test("only the days someone said came are logged")
    func onlyAnsweredDays() throws {
        let s = try milk()
        s.startLogging(today: try day(20))
        #expect(s.state(on: try day(20)) == .unanswered)
        s.setQuantity(1, on: try day(20))
        s.setQuantity(2, on: try day(21))
        s.setQuantity(0, on: try day(22))
        let logged = s.loggedThisMonth(through: try day(24))
        #expect(logged.due == 105)
        #expect(logged.delivered == 2)
        #expect(logged.skipped == 1)
        // Only the days before it began are left to settle.
        #expect(s.tally(through: try day(24)).due == 35 * 19)
    }

    @Test("closing the earlier days leaves nothing to settle")
    func closingEarlierDays() throws {
        let s = try milk()
        s.startLogging(today: try day(20))
        s.closeEarlier()
        #expect(s.tally(through: try day(24)).due == 0)
    }

    @Test("logging starts after what's already settled")
    func startsAfterSettled() throws {
        let s = try milk()
        s.settledThrough = try day(20)
        s.startLogging(today: try day(20))
        #expect(s.loggedFrom == "2026-12-21")
    }

    @Test("stopping doesn't owe the logged days again")
    func stopping() throws {
        let s = try milk()
        s.startLogging(today: try day(20))
        s.setQuantity(1, on: try day(20))
        s.stopLogging(today: try day(22))
        #expect(s.tally(through: try day(22)).due == 35 * 19)
    }

    @Test("earlier days are logged as they were marked")
    func loggingEarlierDays() throws {
        let s = try milk()
        for d in [12, 13, 16] { s.setQuantity(0, on: try day(d)) }
        s.startLogging(today: try day(20))
        #expect(s.earlierDays.count == 16)
        s.logEarlier()
        #expect(s.loggedFrom == "2026-12-01")
        #expect(s.tally(through: try day(20)).due == 0)
        #expect(s.quantity(on: try day(12)) == 0)
        #expect(s.quantity(on: try day(17)) == 1)
        let month = s.loggedThisMonth(through: try day(20))
        #expect(month.due == 35 * 16)
        #expect(month.skipped == 3)
    }

    @Test("days already in the balance keep their marks and still count for the month")
    func earlierDaysIncluded() throws {
        let s = try milk()
        s.setQuantity(0, on: try day(12))
        s.startLogging(today: try day(20))
        s.closeEarlier()
        #expect(s.quantity(on: try day(12)) == 0)
        #expect(s.loggedThisMonth(through: try day(20)).due == 35 * 18)
    }

    @Test("a price for one day leaves the others alone")
    func oneDayPrice() throws {
        let s = try milk()
        s.setPrice(30, onlyOn: try day(5))
        #expect(s.price(on: try day(4)) == 35)
        #expect(s.price(on: try day(5)) == 30)
        #expect(s.price(on: try day(6)) == 35)
        s.changePrice(to: 40, from: try day(5))
        #expect(s.price(on: try day(9)) == 40)
    }

    @Test("a price can apply from that day on, or to every day")
    func priceScopes() throws {
        let later = try milk()
        later.setPrice(30, on: try day(5), scope: .thisAndLater)
        #expect(later.price(on: try day(4)) == 35)
        #expect(later.price(on: try day(20)) == 30)
        #expect(later.price == 30)

        let all = try milk()
        all.settledThrough = try day(2)
        all.setPrice(30, on: try day(5), scope: .allDays)
        #expect(all.price(on: try day(1)) == 30)
        #expect(all.price(on: try day(20)) == 30)

        // Back to the usual price from a day in the middle of another one.
        later.setPrice(35, on: try day(3), scope: .thisAndLater)
        later.setPrice(35, on: try day(3), scope: .allDays)
        #expect(later.price(on: try day(20)) == 35)
    }
}

@Suite("Account search")
@MainActor
struct AccountSearchTests {
    @Test("an amount finds its whole rupees, and paise only when typed")
    func amounts() {
        #expect(AccountSearch("35").isAmount(35))
        #expect(AccountSearch("₹1,250").isAmount(1250.5))
        #expect(AccountSearch("1250.50").isAmount(1250.5))
        #expect(!AccountSearch("1250.40").isAmount(1250.5))
        #expect(!AccountSearch("12").isAmount(1250.5))
    }

    @Test("a number alone never matches a date")
    func days() throws {
        let day = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 12)))
        #expect(AccountSearch("12 \(day.formatted(.dateTime.month(.abbreviated)))").isDay(day))
        #expect(!AccountSearch("2026").isDay(day))
    }
}
