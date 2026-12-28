import Foundation
import SwiftData

/// A typed or spoken lend/borrow sentence: "lent 2000 to Ravi",
/// "Ravi paid back 500", "borrowed 1.5k from Anil via HDFC".
nonisolated struct DebtPhrase: Equatable {
    enum Action: Equatable {
        case lend, borrow, repaidToMe, repaidByMe
    }

    var action: Action
    var amount: Double
    var person: String
    /// Whatever followed "from/via/using …" after the name, for account matching.
    var accountHint: String?

    var direction: DebtDirection {
        switch action {
        case .lend, .repaidToMe: return .lent
        case .borrow, .repaidByMe: return .borrowed
        }
    }

    var kind: DebtEntryKind {
        switch action {
        case .lend, .borrow: return .principal
        case .repaidToMe, .repaidByMe: return .repayment
        }
    }

    /// "Lent to Ravi", "Ravi paid back" — for previews and confirmations.
    var summary: String {
        switch action {
        case .lend: return "Lent to \(person)"
        case .borrow: return "Borrowed from \(person)"
        case .repaidToMe: return "\(person) paid back"
        case .repaidByMe: return "Paid back \(person)"
        }
    }
}

/// Recognises lend/borrow sentences so free-text entry can record them
/// instead of logging "lent 2000 to ravi" as a ₹2,000 expense.
///
/// Anchored, whole-sentence patterns only: anything that isn't clearly one
/// of these shapes falls through to the normal expense interpreter.
nonisolated enum DebtPhraseParser {

    private static let amount = #"(?:rs\.?|inr|₹)?\s*(\d[\d,]*(?:\.\d{1,2})?)\s*(k|thousand|lakh|lakhs|l)?"#
    private static let name = #"([a-z][a-z .']{0,40}?)"#
    private static let tail = #"(?:\s+(?:from|via|using|through|by|on|in)\s+([a-z0-9][a-z0-9 ]{1,30}?))?\s*$"#

    /// Each shape names whether the amount comes before the person. The
    /// amount pattern holds two groups (figure, multiplier) and the account
    /// hint is always the last group.
    private static let shapes: [(pattern: String, action: DebtPhrase.Action, amountFirst: Bool)] = [
        (#"^(?:i\s+)?(?:lent|loaned|lend)\s+"# + amount + #"\s+to\s+"# + name + tail, .lend, true),
        (#"^(?:i\s+)?(?:lent|loaned|lend)\s+"# + name + #"\s+"# + amount + tail, .lend, false),
        (#"^(?:i\s+)?borrowed\s+"# + amount + #"\s+from\s+"# + name + tail, .borrow, true),
        (#"^"# + name + #"\s+(?:paid\s+(?:me\s+)?back|returned|repaid|gave\s+back)\s+(?:me\s+)?"# + amount + tail, .repaidToMe, false),
        (#"^(?:got|received)\s+"# + amount + #"\s+back\s+from\s+"# + name + tail, .repaidToMe, true),
        (#"^(?:i\s+)?(?:paid\s+back|returned|repaid|gave\s+back)\s+"# + amount + #"\s+to\s+"# + name + tail, .repaidByMe, true),
        (#"^(?:i\s+)?(?:paid\s+back|repaid)\s+"# + name + #"\s+"# + amount + tail, .repaidByMe, false),
    ]

    private static let regexes: [NSRegularExpression?] = shapes.map {
        try? NSRegularExpression(pattern: $0.pattern)
    }

    private static let notNames: Set<String> = [
        "i", "we", "you", "him", "her", "them", "me", "someone", "somebody", "it",
        "back", "the", "a", "atm", "bank",
    ]

    static func parse(_ text: String) -> DebtPhrase? {
        let normalized = text.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !normalized.isEmpty else { return nil }
        let ns = normalized as NSString

        for (index, shape) in shapes.enumerated() {
            guard let regex = regexes[index],
                  let match = regex.firstMatch(in: normalized, range: NSRange(location: 0, length: ns.length))
            else { continue }

            func group(_ index: Int) -> String? {
                let range = match.range(at: index)
                guard range.location != NSNotFound else { return nil }
                return ns.substring(with: range)
            }

            let figureIndex = shape.amountFirst ? 1 : 2
            let multiplierIndex = figureIndex + 1
            let nameIndex = shape.amountFirst ? 3 : 1
            let hintIndex = match.numberOfRanges - 1

            guard let figure = group(figureIndex)?.replacingOccurrences(of: ",", with: ""),
                  let base = Double(figure),
                  let rawName = group(nameIndex)?.trimmingCharacters(in: CharacterSet(charactersIn: " .'"))
            else { continue }

            let value = base * multiplier(group(multiplierIndex))
            guard AmountLimits.isAcceptable(value),
                  !rawName.isEmpty, !notNames.contains(rawName),
                  rawName.contains(where: \.isLetter)
            else { continue }

            let person = rawName.split(separator: " ").map { $0.capitalized }.joined(separator: " ")
            return DebtPhrase(action: shape.action, amount: value, person: person,
                              accountHint: group(hintIndex).flatMap { $0.isEmpty ? nil : $0 })
        }
        return nil
    }

    private static func multiplier(_ suffix: String?) -> Double {
        switch suffix {
        case "k", "thousand": return 1_000
        case "lakh", "lakhs", "l": return 100_000
        default: return 1
        }
    }
}

extension DebtLedger {
    /// Records a parsed sentence. Returns the confirmation line to show.
    ///
    /// A repayment needs an open ledger to land on; without one it is
    /// refused rather than guessed, since recording it would invent a debt
    /// running the other way.
    @discardableResult
    static func record(_ phrase: DebtPhrase, account: Account?, rawInput: String,
                       in context: ModelContext) throws -> String {
        let code = account?.currencyCode
            ?? UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let ledgers = (try? context.fetch(FetchDescriptor<Debt>())) ?? []
        switch phrase.kind {
        case .principal:
            let person = try storedName(phrase.person, among: ledgers.map(\.person)) ?? phrase.person
            try addPrincipal(person: person, direction: phrase.direction,
                             amount: phrase.amount, account: account,
                             rawInput: rawInput, in: context)
        case .repayment:
            let open = ledgers.filter { $0.direction == phrase.direction && !$0.isSettled }
            let person = try storedName(phrase.person, among: open.map(\.person)) ?? phrase.person
            guard let debt = ledger(for: person, direction: phrase.direction, in: context)
                ?? bestOpenMatch(for: phrase.person, direction: phrase.direction, in: context),
                  !debt.isSettled
            else { throw PhraseError.noOpenLedger(phrase.person, phrase.direction) }
            try addRepayment(on: debt, amount: phrase.amount, account: account,
                             rawInput: rawInput, in: context)
        case .writeOff:
            break
        }
        return "\(phrase.summary) · \(Currency.format(phrase.amount, code: code))"
    }

    /// Nil when nobody by that name is known. Two Kirans can't be guessed between, so that throws.
    private static func storedName(_ spoken: String, among names: [String]) throws -> String? {
        switch PersonName.match(spoken, among: names) {
        case .one(let name): return name
        case .none: return nil
        case .several(let names): throw PhraseError.severalPeople(spoken, names)
        }
    }

    enum PhraseError: LocalizedError {
        case noOpenLedger(String, DebtDirection)
        case severalPeople(String, [String])

        var errorDescription: String? {
            switch self {
            case .severalPeople(let person, let names):
                let people = names.map { PersonName($0).shown }
                return "You know more than one \(person): \(people.joined(separator: ", ")). Say the nickname, or pick them in Lend & Borrow."
            case .noOpenLedger(let person, .lent): return "\(person) doesn't owe you anything in Tula."
            case .noOpenLedger(let person, .borrowed): return "You don't owe \(person) anything in Tula."
            }
        }
    }
}
