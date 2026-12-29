import Foundation
import SwiftData

/// Resolves which of the user's accounts a transaction belongs to.
///
/// The one ladder for bank alerts, the share sheet and receipt scans.
///
/// XCODE TARGET MEMBERSHIP: Tula + TulaShare.
enum AccountMatcher {

    /// Confidence in the match, so callers can decide whether to trust it or
    /// flag the expense for review.
    enum Match: Equatable {
        /// Masked digits matched exactly. Effectively certain.
        case exact(Account)
        /// Partial digits plus a name hint, or a strong name-word score.
        case probable(Account)
        /// Nothing matched; caller should fall back to a default.
        case none

        var account: Account? {
            switch self {
            case .exact(let account), .probable(let account): return account
            case .none: return nil
            }
        }

        var isConfident: Bool {
            if case .exact = self { return true }
            return false
        }
    }

    /// Words too common to identify an account. "HDFC Bank Card" and "HDFC
    /// Savings" share two of three tokens, so scoring on them picks the wrong
    /// one about half the time.
    private static let genericWords: Set<String> = [
        "bank", "card", "credit", "debit", "cash", "wallet",
        "account", "savings", "current", "the", "my", "upi",
        // Shared by several bank names; `BankNames` tells those apart.
        "state", "india", "indian", "national", "union", "central",
    ]

    /// Which account paid, from what a receipt or payment screenshot shows.
    ///
    /// - Parameters:
    ///   - last4: digits the AI read, if any.
    ///   - paymentMode: how it was paid, as the AI or the rules read it.
    ///   - text: the receipt's own text. Its account numbers are used only when
    ///     they belong to one of `accounts`, so a payee's number can't match.
    static func matchReceipt(
        accounts: [Account],
        last4: String?,
        paymentMode: String?,
        text: String?
    ) -> Match {
        let active = accounts.filter { !$0.isArchived }
        let payer = PayerText(text ?? "")

        for digits in [last4].compactMap({ $0 }) + payer.accountNumbers where digits.count == 4 {
            if let hit = active.first(where: { $0.last4Digits?.count == 4 && $0.last4Digits == digits }) {
                return .exact(hit)
            }
        }
        // "State Bank of India 1234": no mask, but the bank's name is beside it.
        for line in payer.linesEndingInFourDigits {
            if let hit = active.first(where: {
                $0.last4Digits == line.digits && nameScore(of: $0, in: line.text.lowercased()) > 0
            }) {
                return .exact(hit)
            }
        }

        let hint = [paymentMode, payer.payerLines].compactMap { $0 }.joined(separator: "\n")
        // Cards are often printed with their last two digits only.
        var endings = payer.cardEndings
        if let last4, (2...3).contains(last4.count) {
            endings.insert(.init(digits: last4, near: hint, isLabelled: true), at: 0)
        }
        for ending in endings {
            if let hit = account(for: ending, among: active) { return .probable(hit) }
        }
        return match(accounts: active, last4: last4, hint: hint)
    }

    /// Two or three digits fit an account by chance far more often than four,
    /// so they need the account's name beside them, or a card label and no
    /// other account that fits.
    private static func account(for ending: PayerText.CardEnding, among accounts: [Account]) -> Account? {
        let near = ending.near.lowercased()
        let fitting = accounts.filter { ($0.last4Digits?.count ?? 0) >= 2 && $0.last4Digits?.hasSuffix(ending.digits) == true }
        if let named = fitting.max(by: { nameScore(of: $0, in: near) < nameScore(of: $1, in: near) }),
           nameScore(of: named, in: near) > 0 {
            return named
        }
        guard ending.isLabelled, fitting.count == 1, let only = fitting.first else { return nil }
        // An HDFC card ending 43 isn't the ICICI card ending 43.
        let printed = BankNames.banks(in: near), own = BankNames.banks(in: only.name)
        return printed.isEmpty || own.isEmpty || !printed.isDisjoint(with: own) ? only : nil
    }

    /// The account to start from when the receipt doesn't say: the one last
    /// used at this merchant, else the one last used for anything, else the
    /// first. Private expenses and vault accounts are never consulted.
    static func usualAccount(merchant: String?, among accounts: [Account], in context: ModelContext) -> Account? {
        let offered = accounts.filter { !$0.isArchived && !$0.isVault }
        return lastAccount(at: merchant, among: offered, in: context)
            ?? lastAccount(at: nil, among: offered, in: context)
            ?? offered.first
    }

    /// Account of the newest expense the user entered, at `merchant` when
    /// given. Looks at the last few hundred only: the share extension has
    /// little memory, and older habits say little about today.
    static func lastAccount(at merchant: String?, among accounts: [Account], in context: ModelContext) -> Account? {
        let name = merchant?.trimmingCharacters(in: .whitespacesAndNewlines)
        if name?.isEmpty == true { return nil }
        var recent = FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        recent.fetchLimit = 300
        for expense in (try? context.fetch(recent)) ?? [] {
            // Recurring entries and imports say nothing about today's choice.
            guard expense.source != .recurring, expense.source != .imported, !expense.isPrivate else { continue }
            if let name {
                let other = expense.merchant?.trimmingCharacters(in: .whitespacesAndNewlines)
                guard other?.localizedCaseInsensitiveCompare(name) == .orderedSame else { continue }
            }
            guard expense.category?.isPrivate != true, let used = expense.account,
                  let account = accounts.first(where: { $0.id == used.id }) else { continue }
            return account
        }
        return nil
    }

    /// - Parameters:
    ///   - last4: masked digits from the message, if any.
    ///   - hint: free text that may name the account — for SMS, the whole
    ///     message, which usually contains the issuer name.
    static func match(
        accounts: [Account],
        last4: String?,
        hint: String?
    ) -> Match {
        let active = accounts.filter { !$0.isArchived }
        guard !active.isEmpty else { return .none }

        // Strategy 1 — exact masked-digit match. Strongest signal available.
        if let last4, last4.count == 4 {
            let hit = active.first { account in
                guard let digits = account.last4Digits, digits.count >= 4 else { return false }
                return digits.suffix(4) == last4
            }
            if let hit { return .exact(hit) }
        }

        let hintLower = hint?.lowercased() ?? ""

        // Strategy 2 — partial digits plus a name word. Neither alone is
        // enough; together they are.
        if let last4, last4.count >= 2, last4.count < 4, !hintLower.isEmpty {
            for account in active {
                guard let digits = account.last4Digits, digits.count >= 2 else { continue }
                guard digits.hasSuffix(last4) else { continue }
                if nameScore(of: account, in: hintLower) > 0 {
                    return .probable(account)
                }
            }
        }

        // Strategy 3 — name-word scoring against the hint.
        guard !hintLower.isEmpty else { return .none }
        var best: Account?
        var bestScore = 0
        for account in active {
            var score = nameScore(of: account, in: hintLower)
            if let last4, last4.count >= 2,
               let digits = account.last4Digits,
               digits.hasSuffix(last4) {
                score += 2
            }
            if score > bestScore {
                bestScore = score
                best = account
            }
        }
        if let best { return .probable(best) }
        return .none
    }

    /// How strongly `hint` (lowercased) names the account, by its bank or its
    /// own words. The bank counts double: it says more than a shared word.
    private static func nameScore(of account: Account, in hint: String) -> Int {
        let sameBank = !BankNames.banks(in: account.name).isDisjoint(with: BankNames.banks(in: hint))
        return distinctiveWords(in: account.name).filter { hint.contains($0) }.count + (sameBank ? 2 : 0)
    }

    private static func distinctiveWords(in name: String) -> [String] {
        name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !genericWords.contains($0) }
    }
}

/// Banks people name one way and receipts another: "SBI" is "State Bank Of India".
nonisolated enum BankNames {

    private static let names: [(bank: String, phrases: [String])] = [
        ("sbi", ["state bank of india", "sbi"]),
        ("hdfc", ["hdfc"]),
        ("icici", ["icici"]),
        ("axis", ["axis bank", "axis"]),
        ("kotak", ["kotak mahindra", "kotak"]),
        ("pnb", ["punjab national bank", "pnb"]),
        ("bob", ["bank of baroda", "bob"]),
        ("boi", ["bank of india", "boi"]),
        ("union", ["union bank of india", "union bank", "ubi"]),
        ("central", ["central bank of india", "cbi"]),
        ("canara", ["canara"]),
        ("indian", ["indian bank"]),
        ("iob", ["indian overseas bank", "iob"]),
        ("idfc", ["idfc first", "idfc"]),
        ("indusind", ["indusind"]),
        ("yes", ["yes bank"]),
        ("idbi", ["idbi"]),
        ("uco", ["uco bank", "uco"]),
        ("federal", ["federal bank"]),
        ("rbl", ["rbl"]),
        ("maharashtra", ["bank of maharashtra"]),
        ("sib", ["south indian bank"]),
        ("kvb", ["karur vysya", "kvb"]),
        ("au", ["au small finance", "au bank"]),
        ("sc", ["standard chartered"]),
        ("amex", ["american express", "amex"]),
        ("hsbc", ["hsbc"]),
    ]

    /// Longest first: "State Bank of India" must not also read as "Bank of India".
    private static let phrases: [(phrase: String, bank: String)] = names
        .flatMap { entry in entry.phrases.map { (phrase: $0, bank: entry.bank) } }
        .sorted { $0.phrase.count > $1.phrase.count }

    static func banks(in text: String) -> Set<String> {
        // Single spaces around every word, so phrases match whole words only.
        var rest = " " + text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ") + " "
        var found: Set<String> = []
        for entry in phrases where rest.contains(" \(entry.phrase) ") {
            found.insert(entry.bank)
            rest = rest.replacingOccurrences(of: " \(entry.phrase) ", with: " | ")
        }
        return found
    }
}

/// The parts of a receipt's text that say which account paid.
nonisolated struct PayerText {
    /// Last four digits of masked account and card numbers, the payer's first.
    /// Numbers under a payee label ("Credited to") are left out.
    private(set) var accountNumbers: [String] = []
    /// Lines that name what paid ("Debited account", then the bank under it).
    private(set) var payerLines = ""
    private(set) var linesEndingInFourDigits: [(text: String, digits: String)] = []

    /// A masked number showing only its last two or three digits ("XX43").
    struct CardEnding {
        let digits: String
        /// The text around it, which may name the account.
        let near: String
        /// Printed as a card or account number, or under a payer label. A
        /// masked phone number isn't.
        let isLabelled: Bool
    }
    /// The payer's first, like `accountNumbers`.
    private(set) var cardEndings: [CardEnding] = []

    private enum Role { case payer, payee, unknown }

    /// Apps put a label above its value, up to this many lines.
    private static let linesUnderLabel = 2

    private static let payerLabel = #"\bdebited\b|\bpaid\s+(?:from|using|via|with|by)\b|\bpayment\s+(?:method|mode)\b|\bfrom\b"#
    private static let payeeLabel = #"^\W*to\b|\bpaid\s+to\b|\bcredited\b|\breceived\s+by\b|\bbeneficiary\b|\bpayee\b"#
    private static let maskedNumbers = [
        #"(?<![a-z])(?:[x*×•●]{2,}[\s-]?|[.·…]{2,}\s?)(\d{4})(?!\d|[.,]\d)"#,
        #"\b(?:a/c|ac|acct|account|card)\b\s*(?:no\.?|number)?\s*[:.]?\s*[x*]*(\d{4})(?!\d|[.,]\d)"#,
        #"\bending\s+(?:with\s+|in\s+)?(\d{4})(?!\d|[.,]\d)"#,
    ]

    private static let cardLabel = #"\b(?:a/c|acct|account|card|visa|rupay|mastercard)\b"#
    /// No dots here, unlike above: menus print "Tea.....43".
    private static let maskedEndings = [
        #"(?<![a-z])(?:[x*×•●]{2,}-?|[*•●]{2,}\s)(\d{2,3})(?!\d|[.,:/]\d)"#,
        #"\b(?:a/c|ac|acct|account|card)\b\s*(?:no\.?|number)?\s*[:.]?\s*[x*](\d{2,3})(?!\d|[.,:/]\d)"#,
        #"\bending\s+(?:with\s+|in\s+)?(\d{2,3})(?!\d|[.,:/]\d)"#,
    ]

    init(_ text: String) {
        var payerEndings: [CardEnding] = []
        var otherEndings: [CardEnding] = []
        var previous = ""
        var payerNumbers: [String] = []
        var otherNumbers: [String] = []
        var payer: [String] = []
        var role = Role.unknown
        var linesLeft = 0

        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            if Self.has(Self.payerLabel, in: trimmed) {
                role = .payer
                linesLeft = Self.linesUnderLabel
            } else if Self.has(Self.payeeLabel, in: trimmed) {
                role = .payee
                linesLeft = Self.linesUnderLabel
            } else if linesLeft > 0 {
                linesLeft -= 1
            } else {
                role = .unknown
            }

            // The bank or card name is often on the line above its number.
            let near = previous + "\n" + trimmed
            previous = trimmed
            guard role != .payee else { continue }
            let endings = Self.maskedEndings.flatMap { Self.captures($0, in: trimmed) }
            let numbers = Self.maskedNumbers.flatMap { Self.captures($0, in: trimmed) }
            if role == .payer {
                payer.append(trimmed)
                payerNumbers += numbers
                payerEndings += endings.map { CardEnding(digits: $0, near: near, isLabelled: true) }
            } else {
                otherNumbers += numbers
                let isLabelled = Self.has(Self.cardLabel, in: near)
                otherEndings += endings.map { CardEnding(digits: $0, near: near, isLabelled: isLabelled) }
            }
            if let digits = Self.captures(#"(?<![\d.,/:-])(\d{4})$"#, in: trimmed).first {
                linesEndingInFourDigits.append((trimmed, digits))
            }
        }
        accountNumbers = payerNumbers + otherNumbers
        cardEndings = payerEndings + otherEndings
        payerLines = payer.joined(separator: "\n")
    }

    private static func has(_ pattern: String, in line: String) -> Bool {
        line.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func captures(_ pattern: String, in line: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: line, range: NSRange(line.startIndex..., in: line)).compactMap {
            Range($0.range(at: 1), in: line).map { String(line[$0]) }
        }
    }
}
