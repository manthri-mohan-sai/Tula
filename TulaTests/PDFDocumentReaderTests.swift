import CoreGraphics
import Foundation
import Testing
@testable import Tula

@Suite("PDF receipts")
struct PDFDocumentReaderTests {

    // MARK: - Layout

    @Test("rebuilds printed rows from text runs, top to bottom and left to right")
    func rows() {
        let runs = [
            PDFTextRun(text: "₹280", minX: 400, midY: 600, height: 10),
            PDFTextRun(text: "Paneer Tikka", minX: 40, midY: 601, height: 10),
            PDFTextRun(text: "Swiggy Tax Invoice", minX: 40, midY: 700, height: 14),
            PDFTextRun(text: "1", minX: 300, midY: 599, height: 10),
        ]
        #expect(PDFMarkdown.rows(from: runs) == [["Swiggy Tax Invoice"], ["Paneer Tikka", "1", "₹280"]])
    }

    @Test("splits a single run on wide gaps")
    func gaps() {
        #expect(PDFMarkdown.splitOnGaps("Paneer Tikka    2\t₹480") == ["Paneer Tikka", "2", "₹480"])
        #expect(PDFMarkdown.splitOnGaps("Order ID 1234") == ["Order ID 1234"])
    }

    @Test("turns consecutive multi-cell rows into a Markdown table")
    func markdown() {
        let page: [[String]] = [
            ["Swiggy Tax Invoice"],
            ["Item", "Qty", "Price"],
            ["Paneer Tikka", "1", "280"],
            ["Butter Naan", "2", "80"],
            ["Grand Total ₹312"],
        ]
        let expected = """
        Swiggy Tax Invoice
        | Item | Qty | Price |
        | --- | --- | --- |
        | Paneer Tikka | 1 | 280 |
        | Butter Naan | 2 | 80 |
        Grand Total ₹312
        """
        #expect(PDFMarkdown.markdown(pages: [page]) == expected)
    }

    @Test("labels pages and says when middle pages were left out")
    func pages() {
        let markdown = PDFMarkdown.markdown(pages: [[["First"]], [["Second"]], [["Total ₹900"]]], skippedPages: 2)
        #expect(markdown.contains("## Page 1"))
        #expect(markdown.contains("## Last page"))
        #expect(markdown.hasSuffix("(2 middle pages not included)"))
    }

    @Test("reads the first two pages and the last of a long PDF")
    func pageSelection() {
        #expect(PDFDocumentReader.pageIndices(count: 1) == [0])
        #expect(PDFDocumentReader.pageIndices(count: 3) == [0, 1, 2])
        #expect(PDFDocumentReader.pageIndices(count: 9) == [0, 1, 8])
    }

    // MARK: - Statements

    @Test("recognises a bank statement")
    func bankStatement() {
        var lines = ["HDFC Bank", "Statement of Account", "Statement Period: 01/11/2026 to 30/11/2026", "Opening Balance 45,230.10"]
        for day in 1...12 {
            lines.append(String(format: "%02d/11/26  UPI-SWIGGY-%d  450.00  44,780.10", day, day))
        }
        #expect(StatementDetector.looksLikeStatement(lines))
    }

    @Test("recognises a credit card statement with few transactions")
    func cardStatement() {
        let lines = [
            "Credit Card Statement", "Statement Date 15 Dec 2026", "Total Amount Due ₹12,480.00",
            "Minimum Amount Due ₹624.00", "Credit Limit ₹2,00,000",
            "02 Dec 26 AMAZON 2,499.00", "05 Dec 26 SWIGGY 480.00", "09 Dec 26 UBER 312.50", "11 Dec 26 BPCL 2,000.00",
        ]
        #expect(StatementDetector.looksLikeStatement(lines))
    }

    @Test("leaves invoices and bills alone", arguments: [
        ["Swiggy", "Tax Invoice", "Order Date: 12/12/2026", "Paneer Tikka 280.00", "Butter Naan 80.00", "Grand Total 312.00"],
        ["Amazon.in", "Invoice Date: 10/12/2026", "Order Date: 09/12/2026", "boAt Airdopes 1,299.00", "Total 1,299.00"],
        ["TSSPDCL Electricity Bill", "Bill Date 05/12/2026", "Due Date 19/12/2026", "Units 212", "Net Amount ₹1,845.00"],
    ])
    func notStatements(_ lines: [String]) {
        #expect(!StatementDetector.looksLikeStatement(lines))
    }
}
