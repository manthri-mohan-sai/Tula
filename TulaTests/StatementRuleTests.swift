import Foundation
import SwiftData
import Testing
@testable import Tula

/// The mistakes that would lose or invent money without a word: across months and years, for payments that came back, and
/// for what is in Tula already.
@Suite("Statement rules")
struct StatementRuleTests {
    private func day(_ text: String) -> Date {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)) ?? .now
    }

    private func read(_ text: String) throws -> Statement { try #require(try Statement.read(Data(text.utf8), named: "a").first) }

    private func days(_ statement: Statement) -> [String] {
        statement.rows.map { let day = Calendar.current.dateComponents([.year, .month, .day], from: $0.date); return "\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)" }
    }

    private func known(_ date: String, _ amount: Double, _ merchant: String?, _ source: String? = nil, number: String? = nil, isImported: Bool = false) -> StatementMatcher.Known {
        StatementMatcher.Known(id: UUID(), date: day(date), amount: amount, merchant: merchant, account: nil, source: source, number: number, isImported: isImported)
    }

    private func payment(_ date: String, _ amount: Double, _ merchant: String?, _ reference: String? = nil) -> StatementMatcher.Payment {
        StatementMatcher.Payment(date: day(date), amount: amount, merchant: merchant, reference: reference)
    }

    // MARK: Already in Tula

    @Test("milk every day is new again in the next month")
    func monthEnd() {
        let november = (24...30).map { known("2026-11-\($0)", 60, "Ravi Milk", "UPI-RAVI MILK-4245123450\($0)-UPI", number: "4245123450\($0)", isImported: true) }
        let december = (1...5).map { payment("2026-12-\($0)", 60, "Ravi Milk", "43451234500\($0)") }
        #expect(StatementMatcher.matches(december, in: november, account: nil).allSatisfy { $0 == nil })
        // Without the bank's number the day has to be the same.
        let bare = [known("2026-11-30", 60, "Metro", "METRO", isImported: true)]
        #expect(StatementMatcher.matches([payment("2026-12-1", 60, "Metro")], in: bare, account: nil)[0] == nil)
        #expect(StatementMatcher.matches([payment("2026-11-30", 60, "Metro")], in: bare, account: nil)[0] != nil)
    }

    @Test("a mandate keeps its number, so the day counts too")
    func mandate() {
        let found = StatementMatcher.matches(["2026-1-5", "2026-7-5", "2026-12-5"].map { payment($0, 5000, "Fund", "123456789012") }, in: [known("2026-7-5", 5000, "Fund", "ACH FUND 123456789012", number: "123456789012")], account: nil)
        #expect(found.map { $0 != nil } == [false, true, false])
    }

    @Test("an expense changed to one's own share is still the same payment")
    func share() {
        let mine = known("2026-12-10", 250, "Dinner", "UPI-RAVI-434512345678-UPI", number: "434512345678", isImported: true)
        #expect(StatementMatcher.matches([payment("2026-12-10", 1000, "Ravi", "434512345678")], in: [mine], account: nil)[0]?.id == mine.id)
    }

    @Test("what is close is mentioned and not left out")
    func maybes() {
        func maybe(_ paid: StatementMatcher.Payment, _ known: [StatementMatcher.Known]) -> Int {
            StatementMatcher.maybes([paid], matched: StatementMatcher.matches([paid], in: known, account: nil), in: known)[0].count
        }
        #expect(maybe(payment("2026-12-10", 449.5, "Ravi Stores"), [known("2026-12-10", 450, "Groceries")]) == 1)
        #expect(maybe(payment("2026-12-12", 1299, "Pyu Designs"), [known("2026-12-10", 1299, "Shirt")]) == 1)
        #expect(maybe(payment("2026-12-10", 1000, "Ravi Stores"), [known("2026-12-10", 600, "Ravi Stores"), known("2026-12-10", 400, "Ravi Stores")]) == 2)
        #expect(maybe(payment("2026-12-10", 1000, "Ravi Stores"), [known("2026-12-10", 700, "Petrol")]) == 0)
    }

    @Test("an alert that comes after the import isn't logged again")
    func alertAfterImport() throws {
        let message = "Rs.500.00 debited from A/c XX1234 on 10-12-26 to VPA ravistores@ybl RAVI STORES. UPI Ref No 434512345678 -HDFC Bank"
        let alert = PaymentAlert(message, try #require(BankMessageParser.parse(message)), receivedAt: day("2026-12-14"))
        func isAbout(_ text: String, _ amount: Double, _ date: String, last4: String? = "1234") -> Bool { alert.isAbout(imported: text, amount: amount, date: day(date), merchant: "Ravi Stores", last4: last4) }
        #expect(isAbout("UPI-RAVI STORES-ravistores@ybl-434512345678-UPI", 500, "2026-12-10"))
        // Changed since.
        #expect(isAbout("UPI-RAVI STORES-ravistores@ybl-434512345678-UPI", 250, "2026-12-10"))
        #expect(!isAbout("UPI-RAVI STORES-ravistores@ybl-434512345679-UPI", 500, "2026-12-10"))
        #expect(isAbout("RAVI STORES HYDERABAD", 500, "2026-12-10"))
        #expect(!isAbout("RAVI STORES HYDERABAD", 500, "2026-12-9"))
        #expect(!isAbout("RAVI STORES HYDERABAD", 500, "2026-12-10", last4: "9876"))
    }

    // MARK: Days

    @Test("days without a year fall inside the statement's own period")
    func years() throws {
        let year = try read("Statement of account 1234567890 from 01 Apr 2025 to 31 Mar 2026\nDate,Particulars,Debit,Credit,Balance\n15 Apr,UPI/A,100.00,,900.00\n20 Jul,UPI/B,100.00,,800.00\n05 Dec,UPI/C,100.00,,700.00\n10 Jan,UPI/D,100.00,,600.00\n12 Mar,UPI/E,100.00,,500.00\n")
        #expect(days(year) == ["2025-4-15", "2025-7-20", "2025-12-5", "2026-1-10", "2026-3-12"])
        let card = try read("Generated on 20 Jan 2026\nCredit Card Statement 16 Oct 2025 to 14 Jan 2026 Card No 4160XXXXXXXX1234\nDate,Transaction Details,Amount\n18 Oct,RAVI STORES,100.00\n05 Nov,METRO,200.00\n10 Jan,BUS,300.00\n")
        #expect(days(card) == ["2025-10-18", "2025-11-5", "2026-1-10"])
    }

    // MARK: Direction

    @Test("equal amounts, newest first, stay money that went out")
    func equalAmounts() throws {
        let found = try read("Account No : 50100012341234\nTxn Date,Description,Withdrawal,Deposit,Balance\n12/12/2026,UPI/DR/434512345678/METRO,60.00,,9000.00\n11/12/2026,UPI/DR/434512345677/METRO,60.00,,9060.00\n10/12/2026,UPI/DR/434512345676/METRO,60.00,,9120.00\n")
        #expect(found.rows.allSatisfy { !$0.isIncoming } && found.isProven)
    }

    @Test("one wrong balance puts a question on one row, and the rest still counts")
    func wrongBalance() throws {
        let found = try read("Account No : 50100012341234\nTxn Date,Description,Withdrawal,Deposit,Balance\n10/12/2026,UPI/RAVI,500.00,,9500.00\n11/12/2026,UPI/MILK,60.00,,9440.00\n12/12/2026,UPI/BUS,60.00,,9340.00\n13/12/2026,UPI/TEA,60.00,,9280.00\n")
        #expect(found.rows.map(\.isDoubtful) == [false, false, true, false])
    }

    // MARK: Printed pages

    private func page(_ lines: [[(Double, String)]]) -> [PageWord] {
        lines.enumerated().flatMap { row, cells in
            cells.flatMap { left, text in
                var left = left
                return text.split(separator: " ").map { word in
                    defer { left += Double(word.count) * 5 + 3 }
                    return PageWord(text: String(word), left: left, right: left + Double(word.count) * 5, top: Double(row) * 14, bottom: Double(row) * 14 + 9)
                }
            }
        }
    }

    @Test("amounts without paise are read")
    func wholeRupees() throws {
        let rows = [("500", "9500"), ("60.50", "9439.50"), ("1,200", "8239.50"), ("40.00", "8199.50")].enumerated().map { [(30, "1\($0)/12/2026"), (120, "UPI/SHOP"), (340, $1.0), (500, $1.1)] as [(Double, String)] }
        let found = try #require(Statement.read([page([[(30, "Account No 50100012341234")], [(30, "Date"), (120, "Description"), (340, "Debit"), (420, "Credit"), (500, "Balance")]] + rows)]).first)
        #expect(found.rows.map(\.amount) == [500, 60.5, 1200, 40] && found.isProven && found.unreadable == 0)
    }

    @Test("a payment app's own statement")
    func paymentApp() throws {
        let rows = ["₹450", "₹1,200", "₹99.50"].enumerated().flatMap { [[(30, "1\($0) Dec, 2026"), (150, "Paid to Ravi Stores"), (480, $1)], [(30, "09:12 PM"), (150, "UPI Transaction ID: 43451234567\($0)")]] as [[(Double, String)]] }
        let back: [[(Double, String)]] = [[(30, "14 Dec, 2026"), (150, "Received from Priya Nair"), (480, "₹300")], [(30, "09:12 PM"), (150, "UPI Transaction ID: 434512345679")]]
        let found = try #require(Statement.read([page([[(30, "Transaction statement")], [(30, "Date & time"), (150, "Transaction details"), (480, "Amount")]] + rows + back)]).first)
        #expect(found.rows.map(\.amount) == [450, 1200, 99.5, 300] && found.rows.map(\.isIncoming) == [false, false, false, true])
        #expect(found.narrations[0].merchant == "Ravi Stores" && found.narrations[1].reference == "434512345671")
    }

    // MARK: What isn't spending

    @Test("a failed payment, a refund and an EMI conversion take their payment out")
    func returned() throws {
        let bank = try read("Account No : 50100012341234\nDate,Narration,Withdrawal Amt.,Deposit Amt.,Closing Balance\n10/12/26,UPI-RAVI STORES-r@ybl-434512345678-UPI,500.00,,9500.00\n10/12/26,UPI-REV-434512345678-RAVI STORES,,500.00,10000.00\n11/12/26,UPI-PRIYA NAIR-p@ybl-434512345679-UPI,300.00,,9700.00\n12/12/26,UPI-PRIYA NAIR-p@ybl-434512345680-UPI,,300.00,10000.00\n")
        // A friend who pays the same back isn't a refund.
        #expect(bank.returned == [0])
        let card = try read("Credit Card Statement\nCard No: 4160 21XX XXXX 1234\nDate,Transaction Description,Amount\n01/12/2026,LAKSHMI ELECTRONICS,12000.00 Dr\n05/12/2026,EMI CONVERSION LAKSHMI ELECTRONICS,12000.00 Cr\n06/12/2026,LAKSHMI ELECTRONICS EMI 1/6 PRINCIPAL,2000.00 Dr\n07/12/2026,RAVI STORES,999.00 Dr\n09/12/2026,RAVI STORES REFUND,999.00 Cr\n11/12/2026,PAYMENT RECEIVED THANK YOU,9000.00 Cr\n")
        #expect(card.returned == [0, 3])
    }

    @Test("own money and shops that sound like it", arguments: [
        ("UPI-WALLET ADD MONEY-addmoney@ybl-434512345680-UPI", Narration.Nature.ownMoney), ("UPILITE LOAD-434512345684", .ownMoney), ("NEFT DR-SBIN0000131-RAVI KUMAR-NETBANK-SELF", .ownMoney), ("RD INSTALLMENT 1234", .ownMoney),
        ("UPI-SELFIE STUDIO-l@ybl-434512345682-PAID TO SELFIE STUDIO", .spending), ("UPI-LAKSHMI-l@ybl-434512345681-SWEEPER SALARY", .spending), ("UPI-CRED-cred.club@axisb-434512345683-RENT", .spending), ("UPI-CRED-cred.club@axisb-434512345683-BILL", .cardBill),
    ])
    func natures(text: String, nature: Narration.Nature) { #expect(Narration(text, isIncoming: false, isCard: false).nature == nature) }

    @Test("money to the name on the statement only moved")
    func holder() throws {
        let found = try read("MR. RAVI KUMAR\nNominee Name : SITA KUMAR\nAccount No : 50100012341234\nDate,Narration,Withdrawal Amt.,Deposit Amt.,Closing Balance\n10/12/26,UPI-RAVI KUMAR-r@ybl-434512345678-UPI,500.00,,9500.00\n11/12/26,UPI-SITA KUMAR-s@ybl-434512345679-UPI,100.00,,9400.00\n")
        #expect(found.isHolder("Ravi Kumar") && !found.isHolder("Sita Kumar") && !found.isHolder("Ravi") && !found.isHolder(nil))
    }

    // MARK: Undo, and what was left out

    @MainActor
    @Test("undo puts everything back, and what was unticked or deleted stays out the next time")
    func undo() throws {
        let context = try makeContext(), account = Account(name: "Bank", kind: .bank)
        account.last4Digits = "1234"
        let check = BalanceAdjustment(delta: 100, resultingBalance: 100, account: account, date: day("2026-12-31"))
        context.insert(account)
        context.insert(check)
        if account.adjustments.isEmpty { account.adjustments = [check] }
        let statement = try read("Account No : 50100012341234\nDate,Narration,Withdrawal Amt.,Deposit Amt.,Closing Balance\n10/12/26,UPI-RAVI STORES-r@ybl-434512345678-UPI,500.00,,9500.00\n11/12/26,UPI-METRO RAIL-m@ybl-434512345679-UPI,100.00,,9400.00\n12/12/26,BUS PASS,50.00,,9350.00\n")
        var history = ImportHistory()
        func open() throws -> StatementImport {
            try StatementImport(statement, accounts: [account], saved: .init(in: context) { _ in false }, categories: [], rules: [], history: history)
        }

        var first = try open()
        #expect(first.items(in: .new).count == 3 && first.account?.id == account.id)
        first.toggle(first.items[1].id)
        let record = try first.save(into: context)
        history.add(record)
        #expect(record.added.count == 2 && check.delta == 650)

        // Again: two are here, one was left out.
        #expect(try open().items.map(\.group) == [.known, .leftOut, .known])
        // Changed by hand, and it is still known by its own row.
        let bus = try #require(try context.fetch(FetchDescriptor<Expense>()).first { $0.amount == 50 })
        bus.amount = 25
        #expect(try open().items.map(\.group) == [.known, .leftOut, .known])
        context.delete(bus)
        try context.save()
        #expect(try open().items.map(\.group) == [.known, .leftOut, .leftOut])

        #expect(try StatementImport.undo(record, in: context) == 1)
        history.remove(record.id)
        #expect(check.delta == 100)
        #expect(try context.fetch(FetchDescriptor<Expense>()).isEmpty)
        #expect(try open().items(in: .new).count == 3)
    }

    @MainActor
    @Test("a payment logged while the list is open, a transfer and a loan aren't added again")
    func elsewhere() throws {
        let context = try makeContext(), bank = Account(name: "Bank", kind: .bank), wallet = Account(name: "Wallet", kind: .wallet)
        bank.last4Digits = "1234"
        let debt = Debt(person: "Gopi Rao", direction: .lent), lent = DebtEntry(amount: 700, kind: .principal, date: day("2026-12-12"))
        for model in [bank, wallet, debt, lent, Transfer(amount: 500, fromAccount: bank, toAccount: wallet, date: day("2026-12-10"))] as [any PersistentModel] { context.insert(model) }
        lent.debt = debt
        try context.save()
        let statement = try read("Account No : 50100012341234\nDate,Narration,Withdrawal Amt.,Deposit Amt.,Closing Balance\n10/12/26,UPI-WALLET CO-w@ybl-434512345678-UPI,500.00,,9500.00\n11/12/26,UPI-METRO RAIL-m@ybl-434512345679-UPI,100.00,,9400.00\n12/12/26,UPI-GOPI RAO-g@ybl-434512345680-UPI,700.00,,8700.00\n")
        var found = try StatementImport(statement, accounts: [bank, wallet], saved: .init(in: context) { _ in false }, categories: [], rules: [], history: ImportHistory())
        #expect(found.items.map(\.group) == [.known, .new, .known])

        #expect(try found.update(.init(in: context) { _ in false }) == 0)
        context.insert(Expense(amount: 100, date: day("2026-12-11"), merchant: "Metro", account: bank))
        try context.save()
        #expect(try found.update(.init(in: context) { _ in false }) == 1)
        #expect(found.added == 0)
    }

    @MainActor
    private func makeContext() throws -> ModelContext {
        ModelContext(try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
    }
}
