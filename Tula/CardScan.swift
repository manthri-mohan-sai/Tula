import Foundation

// MARK: - Card scan
//
// Reads a payment card through the camera and keeps only what an account
// needs: the last 4 digits, the network, the issuing bank and whether it's a
// credit card. The full card number lives in a local variable for one frame
// and is never stored, logged or sent anywhere.

nonisolated enum CardNetwork: String, Sendable, CaseIterable {
    case visa, mastercard, rupay, amex, diners, discover

    var displayName: String {
        switch self {
        case .visa: "Visa"
        case .mastercard: "Mastercard"
        case .rupay: "RuPay"
        case .amex: "Amex"
        case .diners: "Diners Club"
        case .discover: "Discover"
        }
    }

    /// From the card's leading digits (IIN). Indian `60`, `65`, `81`, `82` and
    /// `508` ranges are RuPay.
    static func of(_ digits: String) -> CardNetwork? {
        func starts(_ prefixes: [String]) -> Bool { prefixes.contains { digits.hasPrefix($0) } }
        func inRange(_ length: Int, _ range: ClosedRange<Int>) -> Bool {
            guard digits.count >= length, let n = Int(digits.prefix(length)) else { return false }
            return range.contains(n)
        }
        if starts(["34", "37"]) { return .amex }
        if starts(["4"]) { return .visa }
        if inRange(2, 51...55) || inRange(4, 2221...2720) { return .mastercard }
        if starts(["6011"]) { return .discover }
        if starts(["60", "65", "81", "82", "508"]) { return .rupay }
        if starts(["36", "38", "39"]) || inRange(3, 300...305) { return .diners }
        return nil
    }
}

/// A bank Tula can name from the text printed on a card.
nonisolated struct CardIssuer: Sendable, Equatable {
    let name: String
    /// Lowercased words or phrases, matched on word boundaries.
    let keywords: [String]
    let colorHex: String

    /// More specific names come first ("state bank of india" before "bank of india").
    static let known: [CardIssuer] = [
        CardIssuer(name: "HDFC Bank", keywords: ["hdfc", "hdfcbank", "regalia", "infinia", "moneyback", "tata neu"], colorHex: "#004C8F"),
        CardIssuer(name: "ICICI Bank", keywords: ["icici", "icicibank", "rubyx", "sapphiro", "coral", "amazon pay"], colorHex: "#AE282E"),
        CardIssuer(name: "SBI", keywords: ["sbi", "sbi card", "state bank of india", "state bank", "sbicard", "onlinesbi", "simplyclick", "simplysave"], colorHex: "#22409A"),
        CardIssuer(name: "Axis Bank", keywords: ["axis", "axis bank", "axisbank", "magnus", "atlas"], colorHex: "#97144D"),
        CardIssuer(name: "Kotak", keywords: ["kotak", "kotakbank", "kotak811"], colorHex: "#ED1C24"),
        CardIssuer(name: "IDFC FIRST", keywords: ["idfc", "idfcfirstbank", "idfcfirst"], colorHex: "#9C1D26"),
        CardIssuer(name: "IndusInd", keywords: ["indusind", "indusindbank"], colorHex: "#98272A"),
        CardIssuer(name: "Yes Bank", keywords: ["yes bank", "yesbank"], colorHex: "#00518F"),
        CardIssuer(name: "RBL Bank", keywords: ["rbl", "rblbank"], colorHex: "#21409A"),
        CardIssuer(name: "AU Bank", keywords: ["au bank", "au small finance", "aubank", "au small finance bank"], colorHex: "#6C2C91"),
        CardIssuer(name: "Federal Bank", keywords: ["federal bank", "federalbank"], colorHex: "#F7A800"),
        CardIssuer(name: "IDBI Bank", keywords: ["idbi", "idbibank"], colorHex: "#00836C"),
        CardIssuer(name: "Bank of Baroda", keywords: ["bank of baroda", "bob financial", "bobcard", "bankofbaroda"], colorHex: "#F15A29"),
        CardIssuer(name: "PNB", keywords: ["punjab national bank", "pnb", "pnbindia"], colorHex: "#A20A3A"),
        CardIssuer(name: "Canara Bank", keywords: ["canara", "canarabank"], colorHex: "#0091D5"),
        CardIssuer(name: "Union Bank", keywords: ["union bank", "unionbankofindia", "union bank of india"], colorHex: "#E31E24"),
        CardIssuer(name: "Indian Bank", keywords: ["indian bank", "indianbank"], colorHex: "#1D4E9A"),
        CardIssuer(name: "Bank of India", keywords: ["bank of india", "bankofindia"], colorHex: "#F58220"),
        CardIssuer(name: "Standard Chartered", keywords: ["standard chartered", "sc com", "standardchartered"], colorHex: "#0072AA"),
        CardIssuer(name: "HSBC", keywords: ["hsbc"], colorHex: "#DB0011"),
        CardIssuer(name: "Citi", keywords: ["citi", "citibank"], colorHex: "#003B70"),
        CardIssuer(name: "American Express", keywords: ["american express", "americanexpress", "amex"], colorHex: "#2E77BB"),
        CardIssuer(name: "OneCard", keywords: ["onecard"], colorHex: "#1C1C1E"),
    ]
}

/// What one look at a card side turned up. No full number in here, by design.
nonisolated struct CardReading: Sendable, Equatable {
    var last4: String?
    var network: CardNetwork?
    var issuer: CardIssuer?
    /// From the words "credit" / "debit" when printed.
    var isCredit: Bool?
    /// The number was read whole on one line, the strongest kind of read.
    var fromOneLine = false
}

nonisolated enum CardTextReader {

    /// Reads one frame's text lines, given in reading order (top to bottom,
    /// then left to right). A number on one line wins; only then are groups
    /// joined across lines (stacked numbers on vertical cards), which keeps a
    /// stray year or phone fragment on another line from being glued on.
    static func read(_ lines: [String]) -> CardReading {
        let text = lines.joined(separator: " ")
        let words = normalizedWords(text)
        var reading = CardReading(issuer: issuer(in: words), isCredit: creditOrDebit(in: words))
        let oneLine = lines.lazy.compactMap(cardNumber(in:)).first
        reading.fromOneLine = oneLine != nil
        if let number = oneLine ?? cardNumber(in: text) {
            reading.last4 = String(number.suffix(4))
            reading.network = CardNetwork.of(number)
            // Amex issues its own cards.
            if reading.network == .amex, reading.issuer == nil {
                reading.issuer = CardIssuer.known.first { $0.name == "American Express" }
            }
        }
        return reading
    }

    /// A card number passing the Luhn check, rebuilt from digit groups in
    /// reading order: 16 digits in groups of 4 (or 8/12 when OCR merges
    /// groups), or Amex's 15 as 4-6-5. Embossed numbers usually arrive as one
    /// line; flat-printed ones often arrive as separate groups with wide gaps,
    /// so separators and line breaks between groups don't matter. Common OCR
    /// slips inside digit groups (O→0, I/l→1, S→5, B→8) are corrected first.
    static func cardNumber(in text: String) -> String? {
        let groups = digitGroups(in: text)
        for start in groups.indices {
            var joined = ""
            var lengths: [Int] = []
            for group in groups[start...] {
                joined += group
                lengths.append(group.count)
                if joined.count > 16 { break }
                if isCardShape(lengths), luhn(joined) { return joined }
            }
        }
        return nil
    }

    /// 16 as groups that are each a multiple of 4; 15 as Amex 4-6-5 or merged forms.
    static func isCardShape(_ lengths: [Int]) -> Bool {
        let total = lengths.reduce(0, +)
        if total == 16 { return lengths.allSatisfy { $0 % 4 == 0 } }
        if total == 15 { return [[15], [4, 6, 5], [10, 5], [4, 11]].contains(lengths) }
        return false
    }

    /// Runs of digits in reading order, after fixing look-alike letters inside
    /// runs that are already (nearly) all digits, so names and words are left alone.
    static func digitGroups(in text: String) -> [String] {
        let map: [Character: Character] = [
            "O": "0", "o": "0", "D": "0", "U": "0", "I": "1", "l": "1", "i": "1", "|": "1", "Z": "2", "z": "2",
            "A": "4", "S": "5", "s": "5", "G": "6", "b": "6", "T": "7", "B": "8", "g": "9", "q": "9",
        ]
        var groups: [String] = []
        var run = ""
        func flush() {
            guard !run.isEmpty else { return }
            let digits = run.filter(\.isNumber).count
            let fixed = run.count >= 4 && digits >= run.count - 1 ? String(run.map { map[$0] ?? $0 }) : run
            // The fixed run can still hold letters (a word); keep only its digit runs.
            groups += fixed.split(whereSeparator: { !$0.isNumber }).map(String.init)
            run = ""
        }
        for ch in text {
            if ch.isLetter || ch.isNumber || ch == "|" { run.append(ch) } else { flush() }
        }
        flush()
        return groups
    }

    static func luhn(_ digits: String) -> Bool {
        var sum = 0
        for (i, ch) in digits.reversed().enumerated() {
            guard var d = ch.wholeNumberValue else { return false }
            if i % 2 == 1 { d *= 2; if d > 9 { d -= 9 } }
            sum += d
        }
        return sum % 10 == 0
    }

    static func issuer(in words: String) -> CardIssuer? {
        CardIssuer.known.first { issuer in issuer.keywords.contains { words.contains(" \($0) ") } }
    }

    static func creditOrDebit(in words: String) -> Bool? {
        if words.contains(" credit ") { return true }
        if words.contains(" debit ") { return false }
        return nil
    }

    /// Lowercased letters and digits only, single-spaced, padded with spaces
    /// so phrases match on word boundaries.
    private static func normalizedWords(_ text: String) -> String {
        let mapped = text.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " }
        return " " + String(mapped).split(separator: " ").joined(separator: " ") + " "
    }
}

/// Builds one answer from many camera frames, across both sides of the card.
/// A number read whole on one line counts at once (the Luhn check already
/// rejects a misread digit); one pieced together across lines counts once the
/// same last 4 and network are read on `confirmations` frames.
nonisolated struct CardScanAccumulator: Sendable {
    var confirmations = 2
    private(set) var result = CardReading()
    private var candidate: (last4: String, network: CardNetwork?)?
    private var seen = 0

    var isComplete: Bool { result.last4 != nil }
    /// Something worth filling even without the number.
    var hasAnything: Bool { result.issuer != nil || result.isCredit != nil || result.last4 != nil }

    mutating func add(_ reading: CardReading) {
        if result.issuer == nil { result.issuer = reading.issuer }
        if result.isCredit == nil { result.isCredit = reading.isCredit }
        guard result.last4 == nil, let last4 = reading.last4 else { return }
        if let candidate, candidate.last4 == last4, candidate.network == reading.network {
            seen += 1
        } else {
            candidate = (last4, reading.network)
            seen = 1
        }
        if seen >= confirmations || reading.fromOneLine {
            result.last4 = last4
            result.network = reading.network
        }
    }

    /// The other side is coming up: an unconfirmed number from this side is
    /// dropped, what was read for sure is kept.
    mutating func flipped() {
        candidate = nil
        seen = 0
    }
}

extension CardReading {
    /// "HDFC Bank Credit Card", "Visa Debit Card", "ICICI Bank".
    nonisolated func suggestedName(isCreditAccount: Bool) -> String? {
        let brand = issuer?.name ?? network?.displayName
        guard let brand else { return nil }
        if isCreditAccount { return "\(brand) Credit Card" }
        return issuer != nil ? brand : "\(brand) Debit Card"
    }
}
