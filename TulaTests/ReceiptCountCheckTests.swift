import CoreGraphics
import Testing
@testable import Tula

@Suite("Several receipts in one photo")
struct ReceiptCountCheckTests {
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
