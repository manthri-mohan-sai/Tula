import CoreGraphics
import Foundation
import Testing
@testable import Tula

@Suite("Ask Tula")
struct AskTulaTests {
    private let calendar = TestCalendar.utc
    private let today = TestCalendar.day(2026, 12, 12)

    private var engine: AskTulaEngine {
        AskTulaEngine(calendar: calendar, format: { "₹" + String(Int($0.rounded())) })
    }

    private func day(_ m: Int, _ d: Int, year: Int = 2026) -> Date { TestCalendar.day(year, m, d) }

    private var records: [AskTulaRecord] {
        [
            AskTulaRecord(amount: 400, date: day(12, 2), category: "Food", merchant: "Swiggy", account: "HDFC"),
            AskTulaRecord(amount: 250, date: day(12, 8), category: "Food", merchant: "Swiggy Instamart", account: "HDFC"),
            AskTulaRecord(amount: 1200, date: day(12, 10), category: "Shopping", merchant: "Croma", account: "Cash"),
            AskTulaRecord(amount: 500, date: day(11, 15), category: "Food", merchant: "Zomato", account: "HDFC"),
            AskTulaRecord(amount: 100, date: day(11, 20), category: "Transport", merchant: "Uber", account: "Cash"),
        ]
    }

    private func query(_ json: [String: Any]) -> AskTulaQuery? {
        AskTulaQuery.parse(json, today: today, calendar: calendar)
    }

    // MARK: Query parsing

    @Test("pulls future dates back to today, swaps reversed ranges and clamps limits")
    func sanitises() throws {
        let q = try #require(query(["kind": "top", "from": "2026-12-31", "to": "2026-12-01", "limit": 99]))
        #expect(q.range.start == calendar.startOfDay(for: day(12, 1)))
        #expect(q.range.end == calendar.startOfDay(for: today))
        #expect(q.limit == AskTulaQuery.maxLimit)
        #expect(q.groupBy == .category)
    }

    @Test("fills a missing compare period with the same length just before")
    func compareDefault() throws {
        let q = try #require(query(["kind": "compare", "from": "2026-12-01", "to": "2026-12-10"]))
        #expect(q.compareRange?.start == calendar.startOfDay(for: day(11, 21)))
        #expect(q.compareRange?.end == calendar.startOfDay(for: day(11, 30)))
    }

    @Test("rejects unknown kinds and missing dates, keeps unsupported with its note")
    func rejects() {
        #expect(query(["kind": "predict", "from": "2026-12-01", "to": "2026-12-10"]) == nil)
        #expect(query(["kind": "total"]) == nil)
        #expect(query(["kind": "unsupported", "note": "Investment advice"])?.note == "Investment advice")
    }

    // MARK: Engine

    @Test("total filters by category and shows where the money went")
    func total() throws {
        let q = try #require(query(["kind": "total", "from": "2026-12-01", "to": "2026-12-12", "category": "food"]))
        let a = engine.answer(q, records: records)
        #expect(a.headline == "₹650 spent")
        #expect(a.detail == "2 expenses · biggest ₹400 at Swiggy.")
        #expect(a.rows.map(\.label) == ["Swiggy", "Swiggy Instamart"])
        #expect(a.scope == "food · 1–12 Dec")
    }

    @Test("merchant filter matches partial names")
    func merchantMatch() throws {
        let q = try #require(query(["kind": "count", "from": "2026-11-01", "to": "2026-12-12", "merchant": "swiggy"]))
        #expect(engine.answer(q, records: records).headline == "2 expenses")
    }

    @Test("compare reports the change and the biggest movers")
    func compare() throws {
        let q = try #require(query(["kind": "compare", "from": "2026-12-01", "to": "2026-12-12",
                                    "compare_from": "2026-11-01", "compare_to": "2026-11-30"]))
        let a = engine.answer(q, records: records)
        #expect(a.headline == "₹1850, up 208% from ₹600")
        #expect(a.detail == "1–12 Dec vs Nov 2026.")
        #expect(a.rows.first == AskTulaAnswer.Row(label: "Shopping", value: "+₹1200", share: nil))
    }

    @Test("top merchants are ordered by amount with shares")
    func top() throws {
        let q = try #require(query(["kind": "top", "from": "2026-11-01", "to": "2026-12-12", "group_by": "merchant", "limit": 2]))
        let a = engine.answer(q, records: records)
        #expect(a.rows.map(\.label) == ["Croma", "Zomato"])
        #expect(a.headline == "₹2450 across 5 merchants")
        #expect(a.footnote == "3 more not shown.")
        let share = try #require(a.rows.first?.share)
        #expect(abs(share - 1200.0 / 2450.0) < 0.0001)
    }

    @Test("largest names the merchant and the day")
    func largest() throws {
        let q = try #require(query(["kind": "largest", "from": "2026-11-01", "to": "2026-11-30"]))
        #expect(engine.answer(q, records: records).headline == "Biggest: ₹500 at Zomato on 15 Nov")
    }

    @Test("average per day divides by the days in the range")
    func average() throws {
        let q = try #require(query(["kind": "average", "from": "2026-12-01", "to": "2026-12-10", "average_per": "day"]))
        #expect(engine.answer(q, records: records).headline == "₹185 a day on average")
    }

    @Test("empty results and private items are said plainly")
    func emptyAndPrivate() throws {
        let q = try #require(query(["kind": "total", "from": "2026-10-01", "to": "2026-10-31"]))
        let a = engine.answer(q, records: records, hiddenPrivateCount: 2)
        #expect(a.headline == "No expenses found.")
        #expect(a.footnote == "Private items aren't included.")
    }

    // MARK: Several receipts in one photo

    @Test("two closing lines side by side mean two receipts")
    func sideBySide() {
        let lines = [
            ReceiptCountCheck.Line(text: "GRAND TOTAL 450.00", box: CGRect(x: 0.05, y: 0.2, width: 0.3, height: 0.03)),
            ReceiptCountCheck.Line(text: "Net Payable 1,210", box: CGRect(x: 0.6, y: 0.25, width: 0.3, height: 0.03)),
        ]
        #expect(ReceiptCountCheck.decide(lines: lines, rectangles: []))
    }

    @Test("one receipt with sub-total and grand total stacked is one receipt")
    func stackedTotals() {
        let lines = [
            ReceiptCountCheck.Line(text: "Sub Total 400", box: CGRect(x: 0.3, y: 0.3, width: 0.3, height: 0.03)),
            ReceiptCountCheck.Line(text: "Grand Total 450", box: CGRect(x: 0.32, y: 0.25, width: 0.3, height: 0.03)),
        ]
        #expect(!ReceiptCountCheck.decide(lines: lines, rectangles: [CGRect(x: 0.2, y: 0.1, width: 0.6, height: 0.8)]))
    }

    @Test("two separate paper outlines, each with a total, mean two receipts")
    func twoOutlines() {
        let left = CGRect(x: 0.05, y: 0.1, width: 0.4, height: 0.8)
        let right = CGRect(x: 0.55, y: 0.1, width: 0.4, height: 0.8)
        let lines = [
            ReceiptCountCheck.Line(text: "Total 120", box: CGRect(x: 0.1, y: 0.3, width: 0.2, height: 0.03)),
            ReceiptCountCheck.Line(text: "Amount 80", box: CGRect(x: 0.6, y: 0.3, width: 0.2, height: 0.03)),
        ]
        #expect(ReceiptCountCheck.decide(lines: lines, rectangles: [left, right]))
        // Boxes without totals (a table inside one bill) don't count.
        #expect(!ReceiptCountCheck.decide(lines: [], rectangles: [left, right]))
    }
}
