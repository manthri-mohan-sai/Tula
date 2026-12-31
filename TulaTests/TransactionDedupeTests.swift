import Foundation
import Testing
@testable import Tula

/// Two alerts about one payment are logged once, and two payments are both logged.
@MainActor
@Suite("Duplicate bank alerts")
struct TransactionDedupeTests {

    private let noon = Date(timeIntervalSince1970: 1_796_884_200)

    /// Whether `second`, coming `minutes` after `first`, is about the same payment. The order never matters.
    private func isSame(_ first: String, _ second: String, after minutes: Double = 0) throws -> Bool {
        func alert(_ message: String, _ receivedAt: Date) throws -> PaymentAlert {
            PaymentAlert(message, try #require(BankMessageParser.parse(message), "not read: \(message)"), receivedAt: receivedAt)
        }
        let a = try alert(first, noon), b = try alert(second, noon.addingTimeInterval(minutes * 60))
        let same = b.isSamePayment(as: a)
        #expect(a.isSamePayment(as: b) == same)
        return same
    }

    private let cardSMS = "Spent Rs.1250 On HDFC Bank Card 1234 At SWIGGY On 2026-12-10:18:20:15 Not You? Call 18002323232"
    private let cardMail = "Thank you for using your HDFC Bank Credit Card ending 1234 for Rs 1,250.00 at SWIGGY INSTAMART on 10-12-2026 18:21:02."

    // MARK: One payment

    @Test("an SMS and a mail that name the shop differently")
    func differentNames() throws { #expect(try isSame(cardSMS, cardMail)) }

    @Test("a mail that comes hours later")
    func lateMail() throws {
        #expect(try isSame(cardSMS, cardMail, after: 300))
        let undated = "Rs.1,250.00 spent on your SBI Credit Card ending 1234 at AMAZON on 10/12/26"
        let mail = "Your Credit Card XX1234 has been used for a transaction of INR 1,250.00 on Dec 10, 2026 at 18:20:15. Info: AMAZON."
        #expect(try isSame(undated, mail, after: 300))
    }

    @Test("a mail that writes an evening time as a morning one")
    func twelveHourClock() throws {
        #expect(try isSame("INR 1250.00 spent on Card XX1234 at AMAZON on 10-12-26 18:20:15", "Your ICICI Bank Credit Card XX1234 has been used for a transaction of INR 1,250.00 on Dec 10, 2026 at 06:20:15. Info: AMAZON."))
    }

    @Test("one names the shop and the other its payment address")
    func addressAndName() throws {
        #expect(try isSame("Rs.120.00 debited from A/c XX1234 to RAVI STORES on 10-12-26", "Rs.120.00 has been debited from account **1234 to VPA q48812@ybl on 10-12-26."))
    }

    @Test("one leaves out the shop, or the card")
    func missingParts() throws {
        #expect(try isSame("Rs.120.00 debited from A/c XX1234 on 10-12-26", "Rs.120.00 debited from A/c XX1234 to RAVI STORES on 10-12-26"))
        #expect(try isSame("ICICI Bank Acct XX234 debited for Rs 120.00 on 10-Dec-26; SWIGGY credited.", "Rs.120.00 debited from A/c XX1234 to SWIGGY on 10-12-26"))
    }

    @Test("the same reference, days later and in other words")
    func sameReference() throws {
        #expect(try isSame("Sent Rs.120.00 From HDFC Bank A/C *1234 To RAVI On 10/12/26 Ref 434512345678", "Rs.120 paid to R KUMAR. UPI Ref 434512345678", after: 2 * 24 * 60))
    }

    @Test("the same message twice, when two automations run on it")
    func sameMessageTwice() throws {
        #expect(try isSame(cardSMS, cardSMS))
        #expect(try isSame("Rs.120.00 debited from A/c XX1234 on 10-12-26", "Rs.120.00 debited from A/c XX1234 on 10-12-26", after: 1))
    }

    // MARK: Two payments

    @Test("different amounts, cards, shops or days")
    func differentFacts() throws {
        let sms = "Rs.120.00 debited from A/c XX1234 to SWIGGY on 10-12-26"
        #expect(try !isSame(sms, "Rs.121.00 debited from A/c XX1234 to SWIGGY on 10-12-26"))
        #expect(try !isSame(sms, "Rs.120.00 debited from A/c XX9068 to SWIGGY on 10-12-26"))
        #expect(try !isSame(sms, "Rs.120.00 debited from A/c XX1234 to ABHIBUS on 10-12-26"))
        #expect(try !isSame(sms, "Rs.120.00 debited from A/c XX1234 to SWIGGY on 11-12-26"))
    }

    @Test("two teas at the same shop, minutes apart, each with its own reference or time")
    func twoTeas() throws {
        #expect(try !isSame("Sent Rs.20.00 From HDFC Bank A/C *1234 To RAVI On 10/12/26 Ref 434512345678", "Sent Rs.20.00 From HDFC Bank A/C *1234 To RAVI On 10/12/26 Ref 434512345999", after: 5))
        #expect(try !isSame("Spent Rs.20 On HDFC Bank Card 1234 At RAVI On 2026-12-10:18:20:15", "Spent Rs.20 On HDFC Bank Card 1234 At RAVI On 2026-12-10:18:40:15", after: 20))
    }

    @Test("the same sender writing again hours later")
    func sameSenderLater() throws {
        #expect(try !isSame("Rs.20.00 spent on your SBI Credit Card ending 1234 at RAVI on 10/12/26", "Rs.20.00 spent on your SBI Credit Card ending 1234 at RAVI on 10/12/26", after: 120))
    }

    // MARK: Against saved expenses

    private func saved(_ message: String?, source: ExpenseSource = .automation) -> Expense {
        let expense = Expense(amount: 1250, merchant: "Renamed since", source: source)
        expense.rawInput = message
        return expense
    }

    @Test("a renamed expense is still known by its alert, however it was added")
    func renamed() throws {
        let alert = PaymentAlert(cardMail, try #require(BankMessageParser.parse(cardMail)), receivedAt: .now)
        #expect(alert.isAbout(saved(cardSMS)))
        #expect(alert.isAbout(saved(cardSMS, source: .nlp)))
    }

    @Test("an alert without a card number, filed under another account, is still the same payment")
    func filedElsewhere() throws {
        let expense = saved("Rs 1250 debited at SWIGGY on 10-12-26")
        let account = Account(name: "Savings", kind: .bank)
        account.last4Digits = "8009"
        expense.account = account
        #expect(PaymentAlert(cardMail, try #require(BankMessageParser.parse(cardMail)), receivedAt: .now).isAbout(expense))
    }

    @Test("what a person typed never holds back an alert")
    func typedByHand() throws {
        let alert = PaymentAlert(cardMail, try #require(BankMessageParser.parse(cardMail)), receivedAt: .now)
        #expect(!alert.isAbout(saved(nil, source: .manual)))
        #expect(!alert.isAbout(saved("1250 swiggy", source: .siri)))
    }
}
