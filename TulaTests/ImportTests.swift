import Foundation
import Testing
@testable import Tula

@MainActor @Suite("Importing files")
struct ImportTests {
    private let day: (Date) -> String = { date in
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"; return f.string(from: date)
    }
    private func read(_ csv: String) -> ImportManager.Reading {
        let table = ImportTable.fromHeader(ImportTable.rows(fromCSV: csv))
        return ImportManager.parseGeneric(table, mapping: ImportTable.suggestedMapping(table[0]))
    }

    @Test("quoted fields keep their commas, quotes and line breaks")
    func quotes() {
        #expect(ImportTable.rows(fromCSV: "a,\"b, c\",\"say \"\"hi\"\"\",\"two\nlines\"\r\nx,,\"\",y\n") == [["a", "b, c", "say \"hi\"", "two\nlines"], ["x", "", "", "y"]])
        #expect(ImportTable.rows(fromCSV: "\u{FEFF}Date;Amount\n2026-03-04;12,50") == [["Date", "Amount"], ["2026-03-04", "12,50"]])
        #expect(ImportTable.rows(fromCSV: "Date\tAmount\n2026-03-04\t5").count == 2)
    }

    @Test("amounts as people and banks write them", arguments: [
        ("1,234.50", 1234.5), ("₹1,25,000", 125_000), ("Rs. 450", 450), ("INR 60", 60), ("450.00 Dr", 450), ("450.00 Cr", -450), ("(300)", -300),
        ("-20", -20), ("1.234,50", 1234.5), ("12,50", 12.5), ("1,250", 1250), (".5", 0.5), ("$ 5", 5),
        ("500/-", 500), ("Rs.450/-", 450), ("₹500 (Rs.)", 500), ("₹ -20", -20), ("20-", -20), ("US$ 5.25", 5.25), ("AED 90", 90), ("1.234.567", 1_234_567), ("1,25,000.50 CR.", -125_000.5),
    ])
    func amounts(text: String, value: Double) { #expect(ImportTable.amount(text) == value) }

    @Test("not an amount", arguments: ["", "-", "n/a", "12%", "see the attached bill 5", "100+50", "2 x 50", "12/5", "Milk 2", "50-60", "1,2,3", "04.03.2026", "CUPS 2", "2 500", "5E-2"])
    func notAmounts(text: String) { #expect(ImportTable.amount(text) == nil) }

    @Test("one file, one order of day and month")
    func dayMonthOrder() {
        #expect(ImportTable.dates(["03/04/2026", "25/04/2026"], region: .init("US")).compactMap { $0 }.map(day) == ["2026-04-03 00:00", "2026-04-25 00:00"])
        #expect(ImportTable.dates(["03/04/2026", "04/25/2026"], region: .init("IN")).compactMap { $0 }.map(day) == ["2026-03-04 00:00", "2026-04-25 00:00"])
        #expect(ImportTable.dates(["03/04/2026"], region: .init("IN")).compactMap { $0 }.map(day) == ["2026-04-03 00:00"])
        #expect(ImportTable.dates(["03/04/2026"], region: .init("US")).compactMap { $0 }.map(day) == ["2026-03-04 00:00"])
    }

    @Test("ways of writing a date", arguments: [
        ("4 Mar 2026", "2026-03-04 00:00"), ("04-Mar-26", "2026-03-04 00:00"), ("25/03/26", "2026-03-25 00:00"), ("2026-03-25 18:45", "2026-03-25 18:45"),
        ("25/03/2026 6:45 PM", "2026-03-25 18:45"), ("2026-03-25T18:45:10", "2026-03-25 18:45"), ("Mar 4, 2026", "2026-03-04 00:00"),
        ("25/03/2026, 18:45:10", "2026-03-25 18:45"), ("25/03/2026, 6:45:10 pm", "2026-03-25 18:45"), ("25/03/2026 6:45PM", "2026-03-25 18:45"), ("Mar 25, 2026, 6:45pm", "2026-03-25 18:45"),
        ("4 Sept 2026", "2026-09-04 00:00"), ("04-Sept-26", "2026-09-04 00:00"), ("Sept 4, 2026", "2026-09-04 00:00"),
    ])
    func dateForms(text: String, is expected: String) { #expect(ImportTable.dates([text], region: .init("IN")).first.flatMap { $0 }.map(day) == expected) }

    @Test("rows that can't be read are counted, not dropped quietly")
    func counts() {
        let reading = read("Date,Amount,Shop\n2026-03-04,\"1,234.50\",Lakshmi\nsoon,50,Udupi\n2026-03-05,lots,Udupi\n2026-03-06,,Udupi\n2026-03-07,-20,Refund\nTotal,,\n")
        #expect(reading.rows.map(\.amount) == [1234.5])
        #expect(reading.unreadable == 2 && reading.notSpending == 2)
    }

    @Test("a missing date is counted, and never takes a total for an expense")
    func missingDates() {
        let reading = read("Date,Item,Amount\n2026-03-04,Milk,60/-\n,Bread,40\n,,\nTotal,,100\n")
        #expect(reading.rows.map(\.amount) == [60] && reading.unreadable == 2)
    }

    @Test("income told by its own column isn't spending", arguments: ["Dr / Cr|DR|CR", "Income/Expense|Expense|Income", "Type|Debit|Credit"])
    func direction(form: String) {
        let parts = form.split(separator: "|")
        let reading = read("Date,Amount,\(parts[0])\n2026-03-04,450,\(parts[1])\n2026-03-05,50000,\(parts[2])\n2026-03-06,30,\(parts[1])\nTotal,480,both\n")
        #expect(reading.rows.map(\.amount) == [450, 30] && reading.notSpending == 1 && reading.unreadable == 1)
        #expect(reading.rows.allSatisfy { $0.categoryName == nil })
        // A card, not a direction.
        #expect(read("Date,Amount,Paid by\n2026-03-04,450,Credit\n2026-03-05,20,Debit\n").rows.count == 2)
    }

    @Test("columns are suggested only by name")
    func suggestions() {
        #expect(ImportTable.suggestedMapping(["Date", "Item", "Total"]).amountCol == 2)
        #expect(ImportTable.suggestedMapping(["Date", "Qty", "Price", "Total"]).amountCol == 3)
        #expect(ImportTable.suggestedMapping(["Date", "Paid to", "Rate"]).amountCol == nil)
    }

    @Test("a column written with decimal commas")
    func decimalCommas() { #expect(ImportTable.amounts(["12,50", "1.250", "1.234,50"]) == [12.5, 1250, 1234.5]) }

    @Test("apps that write spending below zero")
    func negatives() {
        let reading = read("Date,Amount\n2026-03-04,-50\n2026-03-05,-60\n2026-03-06,1000\n")
        #expect(reading.rows.map(\.amount) == [50, 60] && reading.notSpending == 1)
    }

    // MARK: Files

    /// Two sheets, the second hidden. Dates as Excel stores them, text in two pieces, and an empty column C.
    private static let workbook = Data(base64Encoded: """
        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
        ALcEAAAAAA==
        """, options: .ignoreUnknownCharacters)!

    @Test("a workbook's cells, dates and hidden sheets")
    func workbook() throws {
        let sheets = try ExcelReader.sheets(in: Self.workbook)
        #expect(sheets == [ExcelReader.Sheet(name: "Expenses", rows: [
            ["Date", "Amount", "", "Shop"], ["2026-03-04", "1234.5", "", "Lakshmi & Sons"], ["2026-03-25 18:45", "0.3", "", "Udupi"],
        ])])
        let table = ImportTable.fromHeader(try #require(sheets.first).rows), rows = ImportManager.parseGeneric(table, mapping: ImportTable.suggestedMapping(table[0])).rows
        #expect(rows.map(\.amount) == [1234.5, 0.3])
        #expect(rows.map(\.merchant) == ["Lakshmi & Sons", "Udupi"])
        #expect(rows.map { day($0.date) } == ["2026-03-04 00:00", "2026-03-25 18:45"])
    }

    @Test("a moment before midnight is the next day, without a time", arguments: [
        (46_085.0, "2026-03-04"), (46_085.99999, "2026-03-04 23:59"), (46_085.999995, "2026-03-05"), (46_085.9999999999, "2026-03-05"), (0.78125, "18:45"),
    ])
    func serials(serial: Double, is expected: String) { #expect(ExcelReader.text(ofSerial: serial, startsIn1904: false) == expected) }

    @Test("Tula's own export")
    func tula() throws {
        let rows = ImportTable.rows(fromCSV: "\u{FEFF}Tula Expense Report\r\nRange,All\r\n\r\nDate,Time,Amount,Currency,Merchant,Category,Account,Source,Note\r\n2026-03-04,09:15,1200.50,INR,\"Lakshmi, Sons\",Food,Cash,manual,\"said \"\"hi\"\"\"\r\n")
        #expect(ImportManager.detectFormat(rows) == .tulaExport)
        let row = try #require(ImportManager.parseTulaFormat(rows).rows.first)
        #expect(row.amount == 1200.5 && row.merchant == "Lakshmi, Sons" && row.note == "said \"hi\"" && day(row.date) == "2026-03-04 09:15")
    }

    @Test("a bank statement: the heading is skipped and deposits aren't spending")
    func bank() {
        let reading = read("Example Bank\nStatement,,1 Mar 2026\n\nTxn Date,Narration,Withdrawal Amt.,Deposit Amt.,Closing Balance\n04/03/2026,UPI-UDUPI,450,,10000\n25/03/2026,SALARY,,50000,60000\n")
        #expect(reading.rows.map(\.amount) == [450] && reading.rows.first?.merchant == "UPI-UDUPI")
        #expect(reading.notSpending == 1 && reading.unreadable == 0)
    }

    @Test("what isn't a workbook says why, and damage never crashes")
    func broken() throws {
        #expect(throws: ExcelReader.Problem.notExcel) { try ExcelReader.sheets(in: Data([0xD0, 0xCF, 0x11, 0xE0, 0, 0])) }
        #expect(throws: ExcelReader.Problem.notExcel) { try ExcelReader.sheets(in: Data("hello".utf8)) }
        for cut in 0..<Self.workbook.count { _ = try? ExcelReader.sheets(in: Self.workbook.prefix(cut)) }
        // The list of files at the end, and the first file's own header.
        let list = (Self.workbook.count - 500)..<Self.workbook.count
        for place in Array(0..<30) + Array(list) {
            for value in [0, 1, 0x7F, 0xFF] as [UInt8] {
                var bad = Self.workbook
                bad[place] = value
                _ = try? ExcelReader.sheets(in: bad)
            }
        }
    }

    @Test("formats that show a date", arguments: [("dd/mm/yyyy", true), ("[$-409]d-mmm-yy;@", true), ("h:mm AM/PM", true), ("#,##0.00", false), ("[Red]0.00", false), ("\"Rs.\" 0", false), ("[$₹-4009] #,##0", false), ("General", false)])
    func formats(format: String, isDate: Bool) { #expect(ExcelReader.showsDate(format) == isDate) }
}
