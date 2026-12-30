import Foundation
import SwiftData

/// An expense logged where there is no card to check it on: Siri, the Watch and the Lock Screen reply. All three go
/// through here, so they agree on what may be saved unseen. AI is only asked about the category, after saving.
@MainActor
struct UnseenEntry {
    enum Outcome {
        /// Expenses to save, once `question` (if any) is answered.
        case expenses(UnseenEntry)
        /// It was a bank alert or a loan, which has its own place, or there was nothing to log.
        case other(message: String, isLogged: Bool)
    }

    let drafts: [ExpenseDraft]
    /// What isn't certain. With one, nothing is saved until the person says yes.
    let question: String?
    private let meaning: ItemMeaning

    /// - Parameters:
    ///   - account: where the money comes from when the words don't say.
    ///   - category: one the person tapped, which beats anything read from the words.
    ///   - saidAt: when it was said, which for the Watch can be hours before it arrives.
    static func read(_ text: String, account: Account?, category: Category? = nil, saidAt: Date = .now, in context: ModelContext) -> Outcome {
        // A bank alert has figures that are balances and phone numbers; its own parser knows which is which.
        if let alert = TransactionLogger.logIfBankAlert(message: text) { return .other(message: alert.spoken, isLogged: alert.isLogged) }

        func all<T: PersistentModel>(_ type: T.Type) -> [T] { (try? context.fetch(FetchDescriptor<T>())) ?? [] }
        let accounts = all(Account.self)

        // "Lent 2000 to Ravi" is lending, not a ₹2,000 expense.
        if let phrase = DebtPhraseParser.parse(text) {
            let named = phrase.accountHint.flatMap { AccountMatcher.match(accounts: accounts, last4: nil, hint: $0).account }
            do {
                return .other(message: try DebtLedger.record(phrase, account: named ?? account, rawInput: text, in: context), isLogged: true)
            } catch {
                return .other(message: error.localizedDescription, isLogged: false)
            }
        }

        let interpreter = ExpenseInterpreter(accounts: accounts, categories: all(Category.self), merchantRules: all(MerchantRule.self),
                                             defaultAccount: account, itemRules: all(ItemRule.self), referenceDate: min(saidAt, .now))
        let found = TextReader(interpreter: interpreter).readOwnWords(text).drafts
        var drafts = found.filter(\.isValid)
        guard !drafts.isEmpty else {
            return .other(message: account == nil ? "Add an account in Tula first." : "I couldn't find an amount in that. Try “450 at Swiggy”.", isLogged: false)
        }
        if let category { for i in drafts.indices { drafts[i].pick(category) } }
        return .expenses(UnseenEntry(drafts: drafts, question: found.lazy.compactMap(\.question).first, meaning: interpreter.meaning))
    }

    /// Saves them together, with what is left to ask about their categories.
    @discardableResult
    func save(_ source: ExpenseSource, in context: ModelContext) -> [Expense] {
        let expenses = drafts.map { draft in
            let expense = Expense(draft, source: source)
            expense.amountSource = question == nil ? "words.spoken" : "words.spoken.confirmed"
            EnrichmentQueue.add(expense, from: draft, meaning: meaning, in: context)
            return expense
        }
        return ExpenseWriter.commit(built: expenses, in: context)
    }
}
