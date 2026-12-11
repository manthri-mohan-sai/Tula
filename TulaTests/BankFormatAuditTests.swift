import Foundation
import Testing
@testable import Tula

/// Regression cover for the SBI amount bug and an audit of the same failure
/// class across the major Indian issuers.
///
/// The bug: SBI UPI alerts carry no currency marker ("debited by 120.0"), the
/// parser found no amount, and the alert fell through to the free-text
/// interpreter — which took the masked account digits as the amount. The rule
/// these cases pin: an amount is only ever an *anchored* figure (currency
/// marker, transaction verb, "amount" label), never a masked account token,
/// reference, date, helpline or balance. No confident amount, no transaction.
///
/// Samples are shaped on real alerts with digits, names and references
/// replaced.
@Suite("Bank format audit")
struct BankFormatAuditTests {

    // MARK: - SBI

    @Test("SBI UPI debit with no currency marker takes the verb-anchored amount")
    func sbiUpiDebitWithoutCurrency() {
        let sms = """
        Dear UPI user A/C X1234 debited by 120.0 on date 10Dec26 trf to SWIGGY \
        Refno 434512345678. If not u? call 1800111109. -SBI
        """
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 120)
        #expect(result?.amount != 1234)
        #expect(result?.direction == .debit)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.merchant == "Swiggy")
        #expect(result?.reference == "434512345678")
        #expect(result?.date != nil)
    }

    @Test("SBI UPI credit with the account glued to A/c is a credit of the stated amount")
    func sbiUpiCredit() {
        let sms = "Dear SBI UPI User, ur A/cX1234 credited by Rs500 on 10Dec26 by (Ref no 434512345678)"
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 500)
        #expect(result?.direction == .credit)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.reference == "434512345678")
        #expect(result?.isLoggableExpense == false)
    }

    @Test("SBI account debit ignores the balance and the masked account")
    func sbiAccountDebit() {
        let sms = """
        Your A/C XXXXX1234 Debited INR 2,000.00 on 10/12/26 -Transferred to MR JOHN DOE. \
        Avl Bal INR 12,345.67
        """
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 2000)
        #expect(result?.direction == .debit)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.merchant == "Mr John Doe")
    }

    @Test("SBI Card spend takes the amount, not the card digits")
    func sbiCardSpend() {
        let sms = "Rs.1,234.00 spent on your SBI Credit Card ending 5678 at AMAZON on 10/12/26"
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 1234)
        #expect(result?.accountLast4 == "5678")
        #expect(result?.merchant == "Amazon")
    }

    /// The lookbehind on the currency marker: "users" ends in "rs" and used
    /// to anchor on whatever number followed it.
    @Test("'rs' inside a word is not a currency marker")
    func currencyMarkerInsideWord() {
        let sms = "Dear UPI users, your A/C X1234 debited by 75.5 on 10Dec26 trf to CHAI POINT Refno 434512345679 -SBI"
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 75.5)
        #expect(result?.merchant == "Chai Point")
    }

    @Test("an alert with no anchored amount yields no transaction")
    func noAnchoredAmount() {
        #expect(BankMessageParser.parse("Your A/C X1234 has a new mandate. Ref 434512345678") == nil)
        #expect(BankMessageParser.parse("A/C XX1234 call 1800111109 for help") == nil)
    }

    @Test("an unparseable alert is still recognised as one")
    func bankShapeWithoutAmount() {
        // `logIfBankAlert` relies on this to stop an alert reaching the
        // free-text interpreter, which is where the account digits became
        // the amount.
        #expect(BankMessageParser.looksLikeBankAlert("Dear UPI user A/C X1234 debited on 10Dec26 -SBI"))
        #expect(!BankMessageParser.looksLikeBankAlert("450 swiggy hdfc cc"))
        #expect(!BankMessageParser.looksLikeBankAlert("120 chai and 80 samosa"))
    }

    // MARK: - Other issuers

    @Test("HDFC UPI multi-line SMS")
    func hdfcUpiSms() {
        let sms = """
        Sent Rs.120.00
        From HDFC Bank A/C *1234
        To SWIGGY
        On 10/12/26
        Ref 434512345678
        Not You?
        Call 18002586161/SMS BLOCK UPI to 7308080808
        """
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 120)
        #expect(result?.direction == .debit)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.merchant == "Swiggy")
        #expect(result?.reference == "434512345678")
    }

    @Test("HDFC card SMS with an ISO timestamp")
    func hdfcCardSms() {
        let sms = """
        Spent Rs.1250 On HDFC Bank Card 1234 At AMAZON On 2026-12-10:18:20:15 \
        Not You? To Block+Reissue Call 18002323232/SMS BLOCK CC 1234 to 7308080808
        """
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 1250)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.merchant == "Amazon")
        #expect(result?.date.map { Calendar.current.component(.hour, from: $0) } == 18)
    }

    @Test("ICICI UPI SMS with a three-digit mask and payee before 'credited'")
    func iciciUpiSms() {
        let sms = """
        ICICI Bank Acct XX234 debited for Rs 120.00 on 10-Dec-26; SWIGGY credited. \
        UPI:434512345678. Call 18002662 for dispute.
        """
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 120)
        #expect(result?.direction == .debit)
        #expect(result?.merchant == "Swiggy")
        #expect(result?.reference == "434512345678")
    }

    @Test("Axis UPI SMS with the UPI/P2M/ref/payee field")
    func axisUpiSms() {
        let sms = """
        INR 500.00 debited from A/c no. XX1234 on 10-12-2026 at 18:20:15 IST. \
        UPI/P2M/434512345678/SWIGGY. Not you? Call 18001035577
        """
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 500)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.merchant == "Swiggy")
        #expect(result?.reference == "434512345678")
    }

    @Test("Axis card SMS ignores the available limit and the block-SMS digits")
    func axisCardSms() {
        let sms = """
        Spent INR 500 Axis Bank Card no. XX1234 10-12-26 18:20:15 IST SWIGGY \
        Avl Limit: INR 10000 Not you? SMS BLOCK 1234 to 919951860002
        """
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 500)
        #expect(result?.accountLast4 == "1234")
    }

    @Test("Kotak 'Sent' UPI SMS")
    func kotakUpiSms() {
        let sms = """
        Sent Rs.120.00 from Kotak Bank AC X1234 to xyz@ybl on 10-12-26.UPI Ref 434512345678. \
        Not you, kotak.com/fraud
        """
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 120)
        #expect(result?.direction == .debit)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.merchantRaw == "xyz@ybl")
        #expect(result?.reference == "434512345678")
    }

    @Test("PNB debit with a trailing balance")
    func pnbDebit() {
        let sms = "Your A/c XX1234 debited INR 500.00 on 10-12-26 UPI:434512345678 Bal INR 1000.00"
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 500)
        #expect(result?.reference == "434512345678")
    }

    @Test("Bank of Baroda Dr./Cr. abbreviations and glued balance")
    func bobDebit() {
        let sms = """
        Rs.500.00 Dr. from A/C XXXXXX1234 and Cr. to xyz@ybl. Ref:434512345678. \
        AvlBal:Rs10000.00(2026:12:10 18:20:15). Not you? Call 18005700-BOB
        """
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 500)
        #expect(result?.direction == .debit)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.merchantRaw == "xyz@ybl")
    }

    @Test("Canara 'amount of' with the payee in a UPI field")
    func canaraDebit() {
        let sms = """
        An amount of INR 500.00 has been DEBITED to your account XXX1234 on 10/12/2026 \
        towards UPI/434512345678/SWIGGY. Total Avail.bal INR 1,000.00. - Canara Bank
        """
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 500)
        #expect(result?.direction == .debit)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.merchant == "Swiggy")
    }

    @Test("Union Bank 'Rs:' currency marker")
    func unionDebit() {
        let sms = """
        A/c *1234 Debited for Rs:500.00 on 10-12-2026 by Mob Bk ref no 434512345678 \
        Avl Bal Rs:1000.00. If not you, Call 1800222243 -Union Bank of India
        """
        let result = BankMessageParser.parse(sms)
        #expect(result?.amount == 500)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.reference == "434512345678")
    }

    // MARK: - Not transactions

    @Test("OTPs, statements, mandate notices, declines and offers never parse")
    func nonTransactional() {
        let messages = [
            "123456 is your OTP for txn of Rs 500 at AMAZON. Do not share.",
            "OTP: 445566 for INR 1,250.00 on HDFC Bank Card x1234",
            "Your HDFC Bank Credit Card statement is ready. Total Amount Due Rs. 12,345. Minimum Amount Due Rs. 620.",
            "Rs.649 will be debited on 12-12-26 from A/c XX1234 for Netflix mandate",
            "Txn of Rs.500 on Card XX1234 at AMAZON declined due to insufficient balance",
            "Get a pre-approved loan of Rs 5,00,000. Apply now!",
            "xyz@ybl has requested money Rs 300 from you. Collect request on BHIM.",
        ]
        for message in messages {
            #expect(BankMessageParser.parse(message) == nil, "parsed: \(message)")
        }
    }

    @Test("a genuine alert that says 'never share your OTP' still parses")
    func otpWarningInGenuineAlert() {
        let sms = "Rs.450.00 debited from A/c XX1234 to SWIGGY. Never share your OTP with anyone."
        #expect(BankMessageParser.parse(sms)?.amount == 450)
    }

    @Test("a promotional footer does not hide a completed transaction")
    func promoFooterAfterGenuineAlert() {
        let mail = "Rs.120.00 has been debited from account **1234 to VPA xyz@ybl. Get a pre-approved loan, apply now!"
        #expect(BankMessageParser.parse(mail)?.amount == 120)
    }

    // MARK: - Email phrasing

    @Test("HDFC UPI email with 'reference number is'")
    func hdfcUpiEmail() {
        let mail = """
        Dear Customer, Rs.120.00 has been debited from account **1234 to VPA xyz@ybl on \
        10-12-26. Your UPI transaction reference number is 1234567890.
        """
        let result = BankMessageParser.parse(mail)
        #expect(result?.amount == 120)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.merchantRaw == "xyz@ybl")
        // Regression: the reference was once read as the word "NUMBER".
        #expect(result?.reference == "1234567890")
    }

    @Test("HDFC card email 'thank you for using'")
    func hdfcCardEmail() {
        let mail = """
        Thank you for using your HDFC Bank Credit Card ending 1234 for Rs 1,250.00 at \
        AMAZON on 10-12-2026 18:20:15.
        """
        let result = BankMessageParser.parse(mail)
        #expect(result?.amount == 1250)
        #expect(result?.direction == .debit)
        #expect(result?.accountLast4 == "1234")
        #expect(result?.merchant == "Amazon")
    }

    @Test("ICICI card email 'has been used for' with 'Info:' payee and month-first date")
    func iciciCardEmail() {
        let mail = """
        Your ICICI Bank Credit Card XX1234 has been used for a transaction of INR 1,250.00 \
        on Dec 10, 2026 at 06:20:15. Info: AMAZON.
        """
        let result = BankMessageParser.parse(mail)
        #expect(result?.amount == 1250)
        #expect(result?.direction == .debit)
        #expect(result?.merchant == "Amazon")
        #expect(result?.date != nil)
    }

    @Test("a reference must contain digits")
    func referenceNeedsDigits() {
        #expect(BankMessageParser.parse("Rs.10 debited. Reference number is pending")?.reference == nil)
    }
}
