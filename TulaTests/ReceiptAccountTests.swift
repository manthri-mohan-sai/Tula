import Foundation
import SwiftData
import Testing
@testable import Tula

/// Which account a receipt or payment screenshot says paid. All text is made up.
@Suite("Receipt account matching")
struct ReceiptAccountTests {

    private func account(_ name: String, last4: String? = nil) -> Account {
        let account = Account(name: name, kind: .bank)
        account.last4Digits = last4
        return account
    }

    private func match(_ accounts: [Account], last4: String? = nil, mode: String? = nil, text: String? = nil) -> Account? {
        AccountMatcher.matchReceipt(accounts: accounts, last4: last4, paymentMode: mode, text: text).account
    }

    private let upiText = """
        Paid
        ₹250.00
        Banking Name
        Corner Store
        Transaction ID
        100200300400
        To UPI ID
        cornerstore@okaxis
        Debited account
        State Bank Of India
        XXXX4821
        Payment received by Corner Store
        """

    @Test("the debited account's digits match when the AI only says UPI")
    func debitedAccountDigits() {
        let cash = account("Cash")
        let salary = account("Salary", last4: "4821")
        #expect(match([cash, salary], mode: "UPI", text: upiText) === salary)
    }

    @Test("SBI is State Bank Of India, with no digits saved")
    func bankNameOnly() {
        let axis = account("Axis Bank")
        let sbi = account("SBI Savings")
        #expect(match([axis, sbi], mode: "UPI", text: upiText) === sbi)
    }

    @Test("State Bank of India is not Bank of India")
    func similarBankNames() {
        let boi = account("Bank of India")
        #expect(match([boi], mode: "UPI", text: upiText) == nil)
        #expect(BankNames.banks(in: "Union Bank of India") == ["union"])
        #expect(BankNames.banks(in: "Bobby's Cafe").isEmpty)
    }

    @Test("without the receipt's text there is nothing to go on")
    func noText() {
        #expect(match([account("Salary", last4: "4821")], mode: "UPI") == nil)
    }

    @Test("a payee's number is never the paying account")
    func payeeNumberIgnored() {
        let mine = account("Salary", last4: "4821")
        let other = account("Joint", last4: "7788")
        let transfer = "Credited to\nHDFC Bank\nXX7788\nDebited from\nState Bank Of India\nXX4821"
        #expect(match([other, mine], text: transfer) === mine)
        #expect(match([other], text: "Credited to\nXX7788") == nil)
    }

    @Test("the payee's bank doesn't pick an account", arguments: ["Paid to\nHDFC Life", "To UPI ID\nshop@okhdfcbank", "Total 250.00\nHDFC Mall"])
    func payeeBankIgnored(text: String) {
        #expect(match([account("HDFC Bank")], mode: "UPI", text: text) == nil)
    }

    @Test("other ways apps print it", arguments: [
        "Debited from\nXXXXXXXX4821", "HDFC Bank •••• 4821", "Paid via card ending in 4821",
        "A/c no. 4821", "From: ASHA (HDFC Bank 4821)\nA/C ...4821", "1234XXXXXXXX4821", "HDFC Bank 4821",
    ])
    func formats(text: String) {
        let hdfc = account("HDFC Bank", last4: "4821")
        #expect(match([account("Cash"), hdfc], text: text) === hdfc)
    }

    @Test("amounts, dates and longer numbers aren't account digits", arguments: [
        "Total ₹4821", "Ref 48211234", "HDFC Bank ₹4821.00", "XXXX48217", "Card total ..4821.50",
    ])
    func notDigits(text: String) {
        #expect(match([account("Salary", last4: "4821")], text: text) == nil)
    }

    @Test("cards shown with two digits", arguments: [
        "Debited from\nHDFC Bank Credit Card\nXX43", "HDFC Bank Credit Card\nXXXXXXXXXXXXXX43", "Paid via RuPay Credit Card •••• 43",
        "Debit card XX-43", "Card ending in 43", "Paid using\n****43",
    ])
    func twoDigits(text: String) {
        let savings = account("HDFC Savings", last4: "1111"), card = account("HDFC Regalia", last4: "8743")
        #expect(match([savings, card], text: text) === card)
    }

    @Test("two digits that fit two accounts need the name")
    func twoDigitsAmbiguous() {
        let hdfc = account("HDFC Card", last4: "8743"), icici = account("ICICI Card", last4: "2043")
        #expect(match([hdfc, icici], text: "ICICI Bank Credit Card\nXX43") === icici)
        #expect(match([hdfc, icici], text: "Card ending 43") == nil)
        #expect(match([hdfc, icici], last4: "43", mode: "ICICI Credit Card") === icici)
        #expect(match([hdfc], last4: "43", mode: "Credit Card") === hdfc)
    }

    @Test("two digits of another bank, a payee, a phone or an amount don't match", arguments: [
        "ICICI Bank Credit Card\nXX43", "Credited to\nCard XX43", "Mobile XXXXXXXX43", "4367 XXXX XXXX XX43", "Tea.....43", "Card total **43.50",
    ])
    func twoDigitsIgnored(text: String) {
        #expect(match([account("HDFC Card", last4: "8743")], text: text) == nil)
    }

    @Test("digits the AI read win over the text")
    func aiDigitsFirst() {
        let card = account("Travel Card", last4: "9090")
        #expect(match([account("Salary", last4: "4821"), card], last4: "9090", text: upiText) === card)
    }

    @Test("archived accounts are never matched")
    func archived() {
        let old = account("SBI", last4: "4821")
        old.isArchived = true
        #expect(match([old], text: upiText) == nil)
    }

    @Test("nothing on the receipt: this merchant's account, then the last used, then the first")
    func usualAccount() throws {
        let container = try ModelContainer(
            for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = ModelContext(container)
        let first = account("Cash"), card = account("Card"), bank = account("Bank"), vault = account("Vault")
        vault.isVault = true
        let all = [first, card, bank, vault]
        all.forEach(context.insert)
        #expect(AccountMatcher.usualAccount(merchant: "Corner Store", among: all, in: context) === first)

        func spend(_ merchant: String, _ account: Account, day: Int, source: ExpenseSource = .manual) {
            let date = TestCalendar.day(2026, 12, day)
            let expense = Expense(amount: 10, date: date, merchant: merchant, source: source, account: account)
            expense.createdAt = date
            context.insert(expense)
        }
        spend("corner store ", card, day: 1)
        spend("Cafe", bank, day: 2)
        spend("Rent", first, day: 3, source: .recurring)
        spend("Corner Store", vault, day: 4)

        #expect(AccountMatcher.usualAccount(merchant: "Corner Store", among: all, in: context) === card)
        #expect(AccountMatcher.usualAccount(merchant: "New Place", among: all, in: context) === bank)
        #expect(AccountMatcher.usualAccount(merchant: "", among: all, in: context) === bank)
    }
}
