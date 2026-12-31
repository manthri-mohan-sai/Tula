import Foundation

/// What a piece of text is, which decides the one reader that may take an amount from it. Decided before any reader
/// runs, so readers never compete over a figure.
enum TextKind: String, CaseIterable {
    /// A bank or payment app reporting that money moved.
    case payment
    /// An order, bill, ticket or invoice: many figures, one of them the total.
    case document
    /// Someone's own words.
    case words
    /// An offer, a refund, a cancelled or failed payment, a quotation, or no money at all.
    case notSpending

    init(_ text: String) {
        let evidence = TextEvidence(text)
        if evidence.didNotHappen { self = .notSpending }
        else if evidence.hasPaymentTrace { self = .payment }
        else if evidence.hasDocumentLabel { self = .document }
        else if evidence.isOffer { self = .notSpending }
        else { self = .words }
    }
}

/// The signs `TextKind` goes by. Each asks what a sender of that kind has to write, not who the sender is.
struct TextEvidence {
    private let message: String, text: String

    init(_ message: String) {
        self.message = message
        text = message.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    func matches(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }

    /// The money didn't leave, came back, or hasn't been agreed yet.
    var didNotHappen: Bool {
        matches(#"\b(?:has been|was|is|been) (?:cancelled|canceled|declined|rejected)\b|\b(?:payment|transaction|txn)\b.{0,60}\b(?:failed|declined|unsuccessful)\b"#)
            || matches(#"\brefund of\b|\bwill be (?:refunded|credited)\b|\b(?:is|has been|been) (?:credited|refunded) (?:with|to)\b|\bcredited to your\b"#)
            || matches(#"\b(?:quotation|quote|estimate)\b"#)
            || matches(#"\brequested (?:rs|inr|₹|money)|\b(?:is|as) your otp\b|\botp(?:\s*:| is| for)\s"#)
            || BankMessageParser.looksLikeBankAlert(message) && BankMessageParser.isNonTransactional(text)
    }

    /// A completed payment, with something only a payment system adds: a masked account, a reference, a UPI address.
    var hasPaymentTrace: Bool {
        // What the bank message automation goes by, so an alert is an alert everywhere in Tula.
        if BankMessageParser.looksLikeBankAlert(message) { return true }
        let moved = matches(#"\b(?:debited|spent|paid|sent|transferred|payment of|transaction of|completed)\b"#)
        let trace = matches(#"\b(?:a/c|acct?|account|card)\b.{0,24}?(?:[x*]+\s?\d{3,4}|ending(?: in| with)? \d{4})|\b[x*]{2,}\s?\d{3,4}\b"#)
            || matches(#"\b(?:upi ref|upi transaction|utr|txn id|transaction id|ref(?:erence)?(?: no)?)\b[^a-z0-9]{0,3}[a-z]{0,4}\d{4,}"#)
            || matches(#"\b[\w.\-]+@[a-z]{3,}\b"#) || matches(#"\b(?:wallet|avl|available)? ?bal(?:ance)?\b"#)
        return moved && trace
    }

    /// The total line, or a numbered order, bill or booking.
    var hasDocumentLabel: Bool {
        matches(#"\b(?:sub ?total|total|amount|amt|fare|payable|premium)\b(?: [a-z]+){0,2}[ :=\-]*(?:rs|inr|₹)?[ .:]*\d"#)
            // "electricity bill 1840" is a price: a short bare number is only an order's when it is called one.
            || matches(#"\b(?:order|invoice|bill|booking|receipt|pnr|policy)\b(?: (?:id|no|number)\b\.? ?[#:]?|\.? ?[#:]| (?!\d{1,5}\b(?![\-/]))) ?(?=[a-z0-9\-/]*\d)[a-z0-9\-/]{4,}"#)
            || matches(#"\byour (?:\w+ ){0,3}(?:order|booking|ride|trip|bill)\b"#)
            || matches(#"\b(?:order|booking|ride|trip|payment) (?:placed|confirmed|completed|delivered|received)\b|\breceived your payment\b"#)
    }

    /// Asks the reader to buy rather than reporting that they did. A coupon someone paid for is a purchase, so only
    /// one that is being offered counts, and nothing does once the text says the money was spent.
    var isOffer: Bool {
        guard !matches(#"^(?:just )?(?:spent|paid|bought)\b|\b(?:i|we) (?:just )?(?:spent|paid|bought|got|gave)\b"#) else { return false }
        return matches(#"\b(?:use|apply|claim|redeem|your|get|with) (?:\w+ ){0,3}coupons?\b|\bcoupons? (?:code|worth|valid|inside)\b"#)
            || matches(#"\b(?:promo code|use code|shop now|apply now|hurry|expires|limited (?:stock|period|time)|pre-?approved|flat \d+% off|at just)\b"#)
    }
}
