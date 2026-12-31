import Foundation
import PDFKit
import Testing
@testable import Tula

/// Reads whole files, laid out as the banks lay them out, with invented people and payments. `statements.json` has what each
/// file says, written down without looking at what Tula makes of it.
@Suite("Bank statements")
struct StatementTests {
    private struct Sample: Decodable, Sendable { let password: String?, rows: [String] }
    private final class Token {}

    private static let samples: [String: Sample] = {
        guard let url = Bundle(for: Token.self).url(forResource: "statements", withExtension: "json"), let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Sample].self, from: data)) ?? [:]
    }()

    @Test("the samples are there")
    func present() { #expect(Self.samples.count == 46) }

    private func read(_ name: String) throws -> [Statement] {
        let sample = try #require(Self.samples[name]), url = try #require(Bundle(for: Token.self).url(forResource: name, withExtension: nil)), data = try Data(contentsOf: url)
        guard name.hasSuffix(".pdf") else { return try Statement.read(data, named: name, password: sample.password) }
        let document = try #require(PDFDocument(data: data))
        if document.isLocked { #expect(document.unlock(withPassword: sample.password ?? "")) }
        do { return Statement.read(try StatementPDF.pages(in: document)) } catch StatementPDF.Problem.picture { return [] }
    }

    @Test("every payment, once, with its day, amount and direction", arguments: samples.keys.sorted())
    func whole(name: String) throws {
        let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        let found = try read(name).first
        let rows = (found?.rows ?? []).map { "\($0.date.formatted(day)) \(String(format: "%.2f", $0.amount)) \($0.isIncoming ? "in" : "out")" }
        let wanted = try #require(Self.samples[name]).rows
        let missing = wanted.filter { !rows.contains($0) }.prefix(3), extra = rows.filter { !wanted.contains($0) }.prefix(3)
        #expect(rows == wanted, "\(rows.count) of \(wanted.count) rows, missing \(missing), extra \(extra)")
        #expect(found?.unreadable ?? 0 == 0)
    }

    @Test("a balance that doesn't add up is pointed out, and a good statement isn't doubted")
    func doubts() throws {
        #expect(try #require(try read("statement-h01-balance-mismatch.pdf").first).rows.contains(where: \.isDoubtful))
        #expect(try #require(try read("statement-sbi-yono.pdf").first).isProven)
    }

    @Test("a file with three accounts gives three statements")
    func accounts() throws { #expect(try Set(read("statement-kotak-three-accounts.pdf").compactMap(\.accountEnding)).count == 3) }

    @Test("a wrong password is said to be wrong")
    func password() throws {
        let url = try #require(Bundle(for: Token.self).url(forResource: "statement-sbi-yono-locked.xlsx", withExtension: nil)), data = try Data(contentsOf: url)
        #expect(throws: ExcelReader.Problem.needsPassword) { try Statement.read(data, named: "a") }
        #expect(throws: ExcelReader.Problem.wrongPassword) { try Statement.read(data, named: "a", password: "1234") }
    }

    // MARK: Descriptions

    @Test("who was paid", arguments: [
        ("UPI-RAVI STORES-ravistores@ybl-YESB0YBLUPI-434512345678-UPI", "Ravi Stores", "434512345678"),
        ("UPI/DR/434512345678/RAVI STORES/YESB/q48213377@ybl/Payment", "Ravi Stores", "434512345678"),
        ("UPI/434512345678/dinner split/priya.nair@okaxis/UTIB", "Priya Nair", "434512345678"),
        ("POS 416021XXXXXX1234 LAKSHMI TEXTILES", "Lakshmi Textiles", nil),
        ("MMT/IMPS/434512345678/rent/RAVI KUMAR/HDFC0001234", "Ravi Kumar", "434512345678"),
        ("TO TRANSFER-UPI/DR/434512345678/RAVI STO/YESB/ravi.sto/Paymen--", "Ravi Sto", "434512345678"),
        ("IMPS-434512345678-RAVI KUMAR-UTIB-XXXXXXX4567-TRIP", "Ravi Kumar", "434512345678"),
    ] as [(String, String, String?)])
    func merchants(text: String, merchant: String, reference: String?) {
        let read = Narration(text, isIncoming: false, isCard: false)
        #expect(read.merchant == merchant && read.reference == reference && read.nature == .spending)
    }

    @Test("what isn't spending", arguments: [
        ("ATW-416021XXXXXX1234-S1ANHY05-HYDERABAD", Narration.Nature.cash), ("CC 000416021XXXXXX1234 AUTOPAY SI-TAD", .cardBill), ("NEFT DR-SBIN0000131-RAVI KUMAR-NETBANK-SELF", .ownMoney),
        ("SMS CHARGES QTR ENDED 30-SEP-26", .charge), ("FD BOOKING 1234", .ownMoney), ("UPI/DR/434512345678/CASHEW SHOP/YESB/x@ybl/Payment", .spending),
    ])
    func natures(text: String, nature: Narration.Nature) { #expect(Narration(text, isIncoming: false, isCard: false).nature == nature) }

    // MARK: Already in Tula

    private func day(_ day: Int) -> Date { Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 9)) ?? .now }

    private func known(_ date: Int, _ amount: Double, _ merchant: String?, source: String? = nil) -> StatementMatcher.Known {
        StatementMatcher.Known(id: UUID(), date: day(date), amount: amount, merchant: merchant, account: nil, source: source)
    }

    private func payment(_ date: Int, _ amount: Double, _ merchant: String, _ reference: String? = nil) -> StatementMatcher.Payment {
        StatementMatcher.Payment(date: day(date), amount: amount, merchant: merchant, reference: reference)
    }

    @Test("one expense stands for one payment")
    func twoTeas() {
        let found = StatementMatcher.matches([payment(10, 20, "Ravi"), payment(10, 20, "Ravi"), payment(10, 20, "Ravi")], in: [known(10, 20, "Tea"), known(10, 20, "Tea")], account: nil)
        #expect(found.count { $0 != nil } == 2)
    }

    @Test("the nearest day wins, a name allows more days, and the reference decides")
    func nearest() {
        let monday = known(7, 20, "Tea"), tuesday = known(8, 20, "Tea")
        #expect(StatementMatcher.matches([payment(8, 20, "Ravi"), payment(7, 20, "Ravi")], in: [monday, tuesday], account: nil).map { $0?.id } == [tuesday.id, monday.id])
        #expect(StatementMatcher.matches([payment(10, 500, "Ravi Stores")], in: [known(7, 500, "Ravi")], account: nil)[0] != nil)
        #expect(StatementMatcher.matches([payment(10, 500, "Ravi Stores")], in: [known(7, 500, "Milk")], account: nil)[0] == nil)
        #expect(StatementMatcher.matches([payment(10, 500, "Ravi", "434512345678")], in: [known(4, 500, "Milk", source: "Rs.500 debited UPI Ref 434512345678")], account: nil)[0] != nil)
    }
}
