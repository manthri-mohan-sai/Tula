import Foundation
import Testing
@testable import Tula

@Suite("Receipts · date and time")
struct ReceiptDateParserTests {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return c
    }()

    /// 3 Oct 2026, 9 PM in India.
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 21))! }

    private func parts(_ found: ReceiptDateTime?) -> String? {
        guard let found else { return nil }
        let p = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: found.date)
        let day = String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
        return found.hasTime ? day + String(format: " %02d:%02d", p.hour!, p.minute!) : day
    }

    private func lines(_ text: String) -> String? {
        parts(ReceiptDateParser.fromLines(text.components(separatedBy: "\n"), now: now, calendar: calendar))
    }

    private func fields(_ date: String?, _ time: String?) -> String? {
        parts(ReceiptDateParser.fromFields(date: date, time: time, now: now, calendar: calendar))
    }

    @Test("Indian receipt dates, day first")
    func dates() {
        #expect(lines("Date: 03/10/2026") == "2026-10-03")
        #expect(lines("Dt:03-10-26") == "2026-10-03")
        #expect(lines("Bill Date 03-Oct-2026") == "2026-10-03")
        #expect(lines("BILL DT 03 OCT 2026") == "2026-10-03")
        #expect(lines("03.10.26") == "2026-10-03")
        #expect(lines("Inv Date: 3rd Oct 2026") == "2026-10-03")
        #expect(lines("Txn Date 2026-10-03") == "2026-10-03")
        #expect(lines("Oct 2, 2026") == "2026-10-02")
        #expect(lines("Date: 3/9/26") == "2026-09-03")
    }

    @Test("month first only when day first can't be right")
    func monthFirstFallback() {
        #expect(lines("09/23/2026") == "2026-09-23")
    }

    @Test("times on the date line, a Time line, or the next line")
    func times() {
        #expect(lines("03/10/2026 20:38") == "2026-10-03 20:38")
        #expect(lines("Date: 03/10/2026\nTime: 8:38 PM") == "2026-10-03 20:38")
        #expect(lines("Bill Dt 03-10-26\n20:38:12") == "2026-10-03 20:38")
        #expect(lines("Date: 03.10.26 Time: 20.38") == "2026-10-03 20:38")
        #expect(lines("Date 03/10/2026  12:05 AM") == "2026-10-03 00:05")
    }

    @Test("prices, invoice numbers and GSTINs aren't dates or times")
    func notDates() {
        #expect(lines("Total 1234.50\nGSTIN 36AABCU9603R1ZX\nINV/23-24/1234") == nil)
        #expect(lines("Date: 03/10/2026\nTotal 20.38") == "2026-10-03")
    }

    @Test("future and very old dates are misreads")
    func bounds() {
        #expect(lines("Date: 10/10/2026") == nil)
        #expect(lines("Date: 03/10/2023") == nil)
        #expect(lines("Expiry 12/12/2026\nDate 01/10/2026") == "2026-10-01")
    }

    @Test("the AI's fields, in any shape")
    func aiFields() {
        #expect(fields("2026-10-03", "20:38") == "2026-10-03 20:38")
        #expect(fields("2026-10-03", "8:38 PM") == "2026-10-03 20:38")
        #expect(fields("2026-10-03", "20:38:12") == "2026-10-03 20:38")
        #expect(fields("2026-10-03", "20.38") == "2026-10-03 20:38")
        #expect(fields("2026-10-03T20:38:00", nil) == "2026-10-03 20:38")
        #expect(fields("03/10/2026", "null") == "2026-10-03")
        #expect(fields("3-Oct-2026", "") == "2026-10-03")
        #expect(fields(nil, "20:38") == nil)
        #expect(fields("null", nil) == nil)
    }

    @Test("OCR fills in the time the AI left out, only for the same day")
    func merge() {
        let ai = ReceiptDateParser.fromFields(date: "2026-10-03", time: nil, now: now, calendar: calendar)
        let ocr = ReceiptDateParser.fromLines(["03/10/2026 20:38"], now: now, calendar: calendar)
        let otherDay = ReceiptDateParser.fromLines(["02/10/2026 20:38"], now: now, calendar: calendar)
        #expect(parts(ReceiptDateParser.merge(ai: ai, ocr: ocr, calendar: calendar)) == "2026-10-03 20:38")
        #expect(parts(ReceiptDateParser.merge(ai: ai, ocr: otherDay, calendar: calendar)) == "2026-10-03")
        #expect(parts(ReceiptDateParser.merge(ai: nil, ocr: ocr, calendar: calendar)) == "2026-10-03 20:38")
    }

    @Test("the expense keeps the printed time, never later than now")
    func expenseDate() {
        let printed = ReceiptDateTime(date: calendar.date(from: DateComponents(year: 2026, month: 10, day: 2, hour: 13, minute: 5))!, hasTime: true)
        #expect(ReceiptDateParser.expenseDate(for: printed, now: now, calendar: calendar) == printed.date)
        let later = ReceiptDateTime(date: calendar.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 23, minute: 30))!, hasTime: true)
        #expect(ReceiptDateParser.expenseDate(for: later, now: now, calendar: calendar) == now)
        let dayOnly = ReceiptDateTime(date: calendar.date(from: DateComponents(year: 2026, month: 10, day: 1))!, hasTime: false)
        let result = calendar.dateComponents([.day, .hour], from: ReceiptDateParser.expenseDate(for: dayOnly, now: now, calendar: calendar))
        #expect(result.day == 1 && result.hour == 21)
    }
}
