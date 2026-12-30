import Foundation

/// Where an amount came from: the role its label gives it, and the words themselves, so any amount can be checked
/// against the message it was read from.
struct AmountEvidence: Equatable {
    enum Role: String {
        case paid, total, due
        /// The one amount in the message, with nothing else it could be.
        case onlyAmount
        /// A bank's or payment app's own report.
        case bankReport
        /// The person's own words.
        case spoken
    }
    let role: Role
    /// "Amount paid: ₹499"
    let excerpt: String
}

/// A figure in an order, bill or invoice, with the part it plays there. The part comes from the label written beside
/// it; a figure without one is never taken for the total.
struct MoneyFigure: Equatable {
    enum Role: CaseIterable {
        case paid, total, due
        case price, subtotal, mrp, discount, tax, fee
        /// Money from before this bill: arrears, the last payment, a wallet's balance.
        case earlier
        case reference
        case unlabelled
    }
    let value: Double
    let role: Role
    /// Written with ₹, Rs or INR.
    let isMarked: Bool
    let excerpt: String

    /// What each part is called. The words closest to the figure decide, and of those the longest: "total MRP" is an
    /// MRP, "total amount" a total.
    private static let labels: [(Role, NSRegularExpression)] = [
        (.paid, #"(?:amount|amt|total|net|you|you've|fully) (?:paid|collected|charged|received|debited)|paid|payment of"#),
        (.total, #"total(?: (?:amount|amt|bill|cost))?|(?:grand|order|bill|invoice|final|net) (?:total|amount|amt|value)"#),
        (.due, #"(?:net |total )?(?:amount |amt )?(?:payable|due)|(?:to|you|please) pay(?: on delivery| now)?|premium|net demand|demand"#),
        (.price, #"price|fare|cost|worth|value|amount|amt|recharge"#),
        (.subtotal, #"sub ?-?total|item total|items total|basket value|cart value|base fare|(?:current|energy|fixed) charges"#),
        (.mrp, #"(?:total )?mrp|list price|original price"#),
        (.discount, #"discount(?: on mrp)?|sav(?:ed|ings?)|off|coupon(?: \w+)?(?: applied)?|promo|cashback|exchange|refund"#),
        (.tax, #"[cs]?gst|igst|tax(?:es)?|vat|cess"#),
        (.fee, #"fees?|charges?|tip|delivery|handling|packing|packaging|shipping"#),
        (.earlier, #"previous (?:balance|due|bill)|arrears|payment received|last payment|opening balance|advance|(?:wallet |available |avl )?bal(?:ance)?"#),
        (.reference, #"(?:order|invoice|bill|booking|receipt|ref(?:erence)?|txn|transaction|pnr|policy|consumer|customer|account|card|phone|mobile|id|number)(?: (?:id|no|number))?|no"#),
    ].map { ($0, try! NSRegularExpression(pattern: #"\b(?:"# + $1 + #")\b"#, options: .caseInsensitive)) }

    /// A figure standing alone: not part of a code, a masked number, a date, a time, a rate or a measure.
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\d.,/:*#])(?:(rs\.?|inr|₹)\s*)?(\d{1,3}(?:,\d{2,3})+|\d+)(\.\d{1,2})?(?![\p{L}\d/:%*]|[.,]\d|-[\p{L}\d]| ?%)"#,
        options: .caseInsensitive)

    static func all(in text: String) -> [MoneyFigure] {
        let ns = text as NSString
        var previousEnd = 0
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let before = ns.substring(with: NSRange(location: previousEnd, length: match.range.location - previousEnd))
            let isMarked = match.range(at: 1).location != NSNotFound
            let digits = ns.substring(with: match.range(at: 2)).replacingOccurrences(of: ",", with: "")
            // "+91 98765 43210", "4512345678": numbers this long are not written without a mark when they are money.
            guard isMarked || digits.count <= 7 && !isMeasure(followedBy: ns.substring(from: match.range.location + match.range.length)), !before.hasSuffix("-") || before.hasSuffix(" -") else { return nil }
            previousEnd = match.range.location + match.range.length
            let fraction = match.range(at: 3).location == NSNotFound ? "" : ns.substring(with: match.range(at: 3))
            guard let value = Double(digits + fraction) else { return nil }
            let label = nearestLabel(before)
            var role = role(of: label)
            if role == .reference, isMarked { role = .unlabelled }
            return MoneyFigure(value: value, role: role, isMarked: isMarked,
                               excerpt: (label + ns.substring(with: match.range)).trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// "9 mins", "7 items", "14.2 kg"
    private static func isMeasure(followedBy rest: String) -> Bool {
        guard rest.first == " " else { return false }
        return ParserLexicon.standard.units[rest.dropFirst().prefix { $0.isLetter }.lowercased()] != nil
    }

    /// The words that belong to the figure: back to the last break, or the line above when the figure starts its line.
    private static func nearestLabel(_ before: String) -> String {
        let marks = CharacterSet(charactersIn: " \t:=-–(").union(.init(charactersIn: "₹"))
        let clauses = before.replacingOccurrences(of: #"\.\s|[|;,+\n]|\s-\s"#, with: "\u{1}", options: .regularExpression).components(separatedBy: "\u{1}")
        if let last = clauses.last, !last.trimmingCharacters(in: marks).isEmpty { return last }
        guard before.trimmingCharacters(in: .init(charactersIn: " \t:=-–(")).hasSuffix("\n") else { return "" }
        return clauses.last { !$0.trimmingCharacters(in: marks).isEmpty }.map { $0 + " " } ?? ""
    }

    private static func role(of label: String) -> Role {
        let whole = NSRange(location: 0, length: (label as NSString).length)
        let found = labels.flatMap { role, regex in regex.matches(in: label, range: whole).map { (role: role, range: $0.range) } }
        guard let best = found.max(by: { ($0.range.upperBound, $0.range.length) < ($1.range.upperBound, $1.range.length) }) else { return .unlabelled }
        // "Order Farmhouse Medium 459": a label three words back is about something else.
        let after = (label as NSString).substring(from: best.range.upperBound).split { !$0.isLetter && !$0.isNumber }
        return after.count <= 2 ? best.role : .unlabelled
    }
}

/// The amount of an order, bill or invoice: only a figure whose label says it is one, or the only money mentioned.
struct DocumentAmount: Equatable {
    var value: Double?
    var evidence: AmountEvidence?
    /// What to ask when the message doesn't settle it, with the figures it could be, likeliest first.
    var question: String?
    var choices: [Double] = []

    init(_ text: String) {
        let figures = MoneyFigure.all(in: text).filter { $0.value > 0 }
        func values(_ roles: MoneyFigure.Role...) -> [MoneyFigure] {
            roles.flatMap { role in figures.filter { $0.role == role } }.reduce(into: []) { kept, f in if !kept.contains(where: { $0.value == f.value }) { kept.append(f) } }
        }
        let final = values(.paid, .total, .due)
        if final.count == 1 {
            let isDue = figures.filter { $0.value == final[0].value }.allSatisfy { ![.paid, .total].contains($0.role) }
            value = final[0].value
            evidence = AmountEvidence(role: isDue ? .due : final[0].role == .paid ? .paid : .total, excerpt: final[0].excerpt)
            if isDue { question = "Not paid yet? Log it anyway?" }
            return
        }
        let open = values(.price, .unlabelled).filter { $0.isMarked || $0.role == .price }
        if final.isEmpty, open.count == 1, values(.discount, .tax, .fee, .subtotal, .mrp, .earlier).isEmpty {
            value = open[0].value
            evidence = AmountEvidence(role: .onlyAmount, excerpt: open[0].excerpt)
            return
        }
        choices = Array((final + (final.isEmpty ? open + values(.subtotal, .mrp) : [])).map(\.value).prefix(4))
        question = choices.isEmpty ? "How much was it?" : "Which amount did you pay?"
    }
}
