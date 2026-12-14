import Foundation
import Testing
@testable import Tula

@Suite("Lend & borrow")
@MainActor
struct DebtTests {

    // MARK: - Plan

    @Test("new lending and borrowing need Plus; Pro includes it")
    func planGate() {
        #expect(Entitlements.local(plan: .free, source: .free).access(.lendBorrow) == .locked(requires: .plus))
        #expect(Entitlements.local(plan: .plus, source: .store).access(.lendBorrow) == .granted)
        #expect(Entitlements.local(plan: .pro, source: .store).access(.lendBorrow) == .granted)
    }

    // MARK: - Ledger arithmetic

    @Test("outstanding is principal minus repayments and write-offs, never negative")
    func outstanding() {
        #expect(DebtMath.outstanding([(.principal, 2000), (.repayment, 500)]) == 1500)
        #expect(DebtMath.outstanding([(.principal, 2000), (.principal, 500), (.repayment, 2500)]) == 0)
        #expect(DebtMath.outstanding([(.principal, 1000), (.writeOff, 1000)]) == 0)
        #expect(DebtMath.outstanding([(.principal, 100), (.repayment, 150)]) == 0)
    }

    @Test("lending and repaying a loan take money out; the other two bring it in")
    func accountFlow() {
        #expect(DebtMath.accountFlow(direction: .lent, kind: .principal, amount: 500) == -500)
        #expect(DebtMath.accountFlow(direction: .lent, kind: .repayment, amount: 500) == 500)
        #expect(DebtMath.accountFlow(direction: .borrowed, kind: .principal, amount: 500) == 500)
        #expect(DebtMath.accountFlow(direction: .borrowed, kind: .repayment, amount: 500) == -500)
        #expect(DebtMath.accountFlow(direction: .lent, kind: .writeOff, amount: 500) == 0)
    }

    @Test("one person, however the name is written")
    func personKey() {
        #expect(DebtMath.personKey("Mr. Kaavuri  Gopi") == "kaavuri gopi")
        #expect(DebtMath.personKey("KAAVURI GOPI") == DebtMath.personKey("kaavuri gopi"))
        #expect(DebtMath.personKey("  ") == "")
    }

    @Test("matches alert spellings of the same person, not strangers")
    func matching() {
        #expect(DebtMath.matchScore("Kaavuri Gopi", "kaavuri gopi") == 1)
        #expect(DebtMath.matchScore("Satyanarayana M", "Madhupada Satyanarayana")
                >= DebtMath.matchThreshold)
        #expect(DebtMath.matchScore("Gopi K", "Kaavuri Gopi") >= DebtMath.matchThreshold)
        #expect(DebtMath.matchScore("Ravi Kumar", "Anil Sharma") == 0)
        // Short name parts alone are too common to count.
        #expect(DebtMath.matchScore("Sri M", "Sri Ram") == 0)
    }

    // MARK: - Sentences

    @Test("reads lend and borrow sentences", arguments: [
        ("lent 2000 to ravi", DebtPhrase.Action.lend, 2000.0, "Ravi"),
        ("Lent Ravi 2000", .lend, 2000, "Ravi"),
        ("I lent 1.5k to Ravi Kumar via HDFC", .lend, 1500, "Ravi Kumar"),
        ("borrowed 500 from anil", .borrow, 500, "Anil"),
        ("borrowed 2 lakh from dad", .borrow, 200_000, "Dad"),
        ("Ravi paid me back 500", .repaidToMe, 500, "Ravi"),
        ("got 500 back from ravi", .repaidToMe, 500, "Ravi"),
        ("paid back 500 to anil", .repaidByMe, 500, "Anil"),
        ("i repaid anil 500", .repaidByMe, 500, "Anil"),
        ("lent ₹2,000 to ravi.", .lend, 2000, "Ravi"),
    ])
    func phrases(_ text: String, _ action: DebtPhrase.Action, _ amount: Double, _ person: String) {
        let phrase = DebtPhraseParser.parse(text)
        #expect(phrase?.action == action)
        #expect(phrase?.amount == amount)
        #expect(phrase?.person == person)
    }

    @Test("keeps the account named after the person")
    func accountHint() {
        #expect(DebtPhraseParser.parse("lent 2000 to ravi via hdfc")?.accountHint == "hdfc")
        #expect(DebtPhraseParser.parse("lent 2000 to ravi")?.accountHint == nil)
    }

    @Test("leaves ordinary expenses to the expense interpreter", arguments: [
        "450 swiggy", "coffee 120", "i paid back 500", "took 500 from atm",
        "paid 300 for lunch", "lent", "",
    ])
    func notPhrases(_ text: String) {
        #expect(DebtPhraseParser.parse(text) == nil)
    }

    // MARK: - Repayment alerts

    @Test("finds who sent the money on credit alerts", arguments: [
        ("Received Rs.500.00 in your HDFC Bank A/c **9732 from KAAVURI GOPI on 13-12-26 UPI Ref 634648318727", "Kaavuri Gopi"),
        ("Money Received - INR 500.00 in your A/c XX9732 on 13-12-26 by A/c linked to VPA gopi.k@okaxis (UPI Ref No 434512345678)", "Gopi K"),
        ("Dear Customer, Acct XX123 is credited with Rs 500.00 on 13-Dec-26 from KAAVURI GOPI. UPI:434512345678-ICICI Bank.", "Kaavuri Gopi"),
        ("INR 500.00 credited to A/c no. XX1234 on 13-12-26 at 10:11:12 IST. Info- UPI/P2A/434512345678/KAAVURI GOPI/HDFC", "Kaavuri Gopi"),
    ])
    func creditCounterparty(_ sms: String, _ expected: String) {
        let transaction = BankMessageParser.parse(sms)
        #expect(transaction?.direction == .credit)
        #expect(transaction?.counterparty == expected)
    }

    @Test("names no sender when the alert doesn't, and none on debits")
    func noCounterparty() {
        let sbi = "Dear SBI UPI User, ur A/cX7858 credited by Rs500 on 13Dec26 by (Ref no 434512345678)"
        #expect(BankMessageParser.parse(sbi)?.counterparty == nil)
        let debit = "Sent Rs.5090.00 From HDFC Bank A/C *9732 To MADHUPADA SATYANARAYANA On 12/12/26 Ref 634648318727"
        #expect(BankMessageParser.parse(debit)?.counterparty == nil)
    }
}
