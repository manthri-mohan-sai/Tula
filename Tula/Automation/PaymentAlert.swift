import Foundation

/// What one alert says about a payment, to tell whether another alert is about the same one. A bank often writes twice,
/// by SMS and by mail, in different words and sometimes hours apart. Leaving out a real payment is worse than
/// logging one twice, so whatever the two contradict each other on makes them two payments.
struct PaymentAlert {
    let amount: Double
    let last4: String?
    let merchant: String?
    /// The merchant is an address or a code, which says nothing about the name the other alert may use.
    let isMerchantCode: Bool
    let reference: String?
    /// When it was paid, as far as the alert says.
    let paidAt: Date?
    let statesTime: Bool
    let receivedAt: Date
    /// The message without its figures: the same for every alert one sender writes.
    let wording: String

    private static let together: TimeInterval = 30 * 60
    private static let clockDrift: TimeInterval = 10 * 60

    init(_ message: String, _ transaction: BankTransaction, receivedAt: Date) {
        amount = transaction.amount
        last4 = transaction.accountLast4
        merchant = transaction.merchant
        isMerchantCode = transaction.merchantRaw.map { $0.contains("@") || BankMessageParser.isOpaqueMerchantCode($0) } ?? false
        reference = transaction.reference
        paidAt = BankMessageParser.statedDate(in: message)
        statesTime = BankMessageParser.statesTime(message)
        self.receivedAt = receivedAt
        wording = message.lowercased().filter(\.isLetter)
    }

    /// A payment that came from a statement, before its alert did.
    /// - Parameter text: what the bank wrote beside it.
    func isAbout(imported text: String, amount: Double, date: Date, merchant: String?, last4: String?) -> Bool {
        let row = Narration(text, isIncoming: false, isCard: false)
        if let number = StatementMatcher.bankNumber(reference), let other = StatementMatcher.bankNumber(row.reference) { return number == other }
        guard abs(amount - self.amount) < 0.01, !differs(last4, self.last4), Calendar.current.isDate(date, inSameDayAs: paidAt ?? receivedAt) else { return false }
        return namesAgree(self.merchant, isMerchantCode, row.merchant, false) || namesAgree(self.merchant, isMerchantCode, merchant, false)
    }

    func isSamePayment(as other: PaymentAlert) -> Bool {
        if let reference, let otherReference = other.reference {
            if reference == otherReference { return true }
            // A bank's own number for a payment has 12 digits, and two of those are two payments.
            if Self.isBankNumber(reference), Self.isBankNumber(otherReference) { return false }
        }
        guard abs(amount - other.amount) < 0.01, !differs(last4, other.last4) else { return false }

        let cameTogether = abs(receivedAt.timeIntervalSince(other.receivedAt)) <= Self.together
        if let paidAt, let otherPaidAt = other.paidAt {
            guard Calendar.current.isDate(paidAt, inSameDayAs: otherPaidAt) else { return false }
            if statesTime, other.statesTime {
                var drift = abs(paidAt.timeIntervalSince(otherPaidAt))
                // Some mails write 6:20 for 18:20.
                if cameTogether { drift = min(drift, abs(drift - 12 * 60 * 60)) }
                return drift <= Self.clockDrift && namesAgree(with: other)
            }
        }
        guard namesAgree(with: other) else { return false }
        if cameTogether { return true }
        // Hours apart, only a second sender can mean the same payment, and everything has to match.
        return wording != other.wording && paidAt != nil && other.paidAt != nil
            && last4 != nil && other.last4 != nil && merchant != nil && other.merchant != nil
    }

    private func differs(_ a: String?, _ b: String?) -> Bool { a != nil && b != nil && a != b }

    /// "Swiggy" and "Swiggy Instamart" agree; so does a name with nothing, or with a code.
    private func namesAgree(with other: PaymentAlert) -> Bool {
        namesAgree(merchant, isMerchantCode, other.merchant, other.isMerchantCode)
    }

    private func namesAgree(_ merchant: String?, _ isCode: Bool, _ otherMerchant: String?, _ isOtherCode: Bool) -> Bool {
        guard let merchant, let otherMerchant else { return true }
        let a = merchant.lowercased().filter { $0.isLetter || $0.isNumber }, b = otherMerchant.lowercased().filter { $0.isLetter || $0.isNumber }
        return a.contains(b) || b.contains(a) || isCode != isOtherCode
    }

    private static func isBankNumber(_ reference: String) -> Bool { reference.count == 12 && reference.allSatisfy(\.isNumber) }
}
