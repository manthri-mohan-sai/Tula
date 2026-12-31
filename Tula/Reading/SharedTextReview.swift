import Foundation
import Observation
import SwiftData

/// The expenses found in shared text, on their way through the share sheet. Each can be corrected, confirmed or
/// removed, and saving takes only the ones nobody doubts.
@MainActor
@Observable
final class SharedTextReview {
    struct Row: Identifiable {
        let id = UUID()
        var draft: ExpenseDraft
        /// As it was read, to tell a correction from a confirmation later.
        let readAmount: Double
        /// When the same message was added before.
        var addedBefore: Date?
        var isConfirmed = false
        /// The figure AI pointed at. Only offered: the amount stays empty until the person picks one.
        var suggested: Double?

        var question: String? {
            if isConfirmed { return nil }
            if let addedBefore { return "Already added on \(addedBefore.formatted(.dateTime.day().month(.abbreviated))). Add it again?" }
            return draft.question
        }
        var isReady: Bool { draft.isValid && question == nil }
    }

    private(set) var rows: [Row] = []
    private(set) var alternative: [ExpenseDraft] = []
    private(set) var notice: String?
    let accounts: [Account]
    let categories: [Category]

    @ObservationIgnored private let text: String
    @ObservationIgnored private let kind: TextKind
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let interpreter: ExpenseInterpreter

    /// The extension can't unlock anything, so vault accounts and private categories, shops and expenses aren't used.
    init(text: String, context: ModelContext, now: Date = .now) {
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.context = context
        func all<T: PersistentModel>(_ type: T.Type) -> [T] { (try? context.fetch(FetchDescriptor<T>())) ?? [] }
        let accounts = all(Account.self).filter { !$0.isArchived && !$0.isVault }.sorted { ($0.sortOrder, $0.createdAt) < ($1.sortOrder, $1.createdAt) }
        let categories = all(Category.self).filter { !$0.isArchived && !$0.isPrivate }.sorted { $0.sortOrder < $1.sortOrder }
        let rules = all(MerchantRule.self).filter { !$0.isPrivate && $0.category?.isPrivate != true }
        self.accounts = accounts
        self.categories = categories
        interpreter = ExpenseInterpreter(accounts: accounts, categories: categories, merchantRules: rules,
                                         defaultAccount: AccountMatcher.usualAccount(merchant: nil, among: accounts, in: context),
                                         itemRules: all(ItemRule.self), referenceDate: now)

        let reading = TextReader(interpreter: interpreter).read(self.text)
        kind = reading.kind
        notice = reading.notice
        rows = reading.drafts.map(row)
        alternative = reading.alternative
        // A payment nobody could read still happened: the person types it.
        if rows.isEmpty, kind != .notSpending { addByHand() }
    }

    // MARK: Changing

    /// Turned down as not a payment, but the person knows better: filled in with what the message says, to be checked.
    func addAnyway() {
        rows.append(row(TextReader(interpreter: interpreter).readAnyway(text)))
        notice = nil
    }

    func addByHand() {
        let blank = ExpenseDraft(amount: 0, date: interpreter.referenceDate, account: interpreter.defaultAccount, rawInput: text,
                                 confidence: ParseConfidence(amount: .low, merchant: .low, category: .low, account: .medium))
        rows.append(Row(draft: blank, readAmount: 0))
    }

    func remove(_ id: Row.ID) { rows.removeAll { $0.id == id } }

    func confirm(_ id: Row.ID) { change(id) { $0.isConfirmed = true } }

    func setAmount(_ amount: Double, for id: Row.ID) {
        change(id) { row in
            // Only a question about the amount is answered by one.
            if row.draft.amount == 0 || !row.draft.amountChoices.isEmpty { row.draft.settle(amount: amount) } else { row.draft.amount = amount }
            row.addedBefore = addedBefore(row.draft)
        }
    }

    func edit(_ id: Row.ID, _ body: (inout ExpenseDraft) -> Void) { change(id) { body(&$0.draft) } }

    /// For an order or bill without a clear amount, asks AI which of its figures was paid. The person still chooses.
    func suggestAmount(ask: @MainActor (AmountQuestion) async -> Double?) async {
        guard kind == .document, let row = rows.first, rows.count == 1, row.draft.amount == 0, let question = AmountQuestion(text),
              let amount = await ask(question), question.amounts.contains(amount) else { return }
        change(row.id) { row in
            // Typed or picked while AI was reading.
            guard row.draft.amount == 0, row.draft.question != nil else { return }
            row.suggested = amount
            // Added at the end, so nothing moves under a finger about to tap.
            if !row.draft.amountChoices.contains(amount) { row.draft.amountChoices.append(amount) }
            row.draft.question = "Which amount did you pay? AI suggests \(Currency.format(amount, code: row.draft.account?.currencyCode ?? "INR"))."
        }
    }

    /// "One bill or separate expenses?" is answered by choosing one.
    func switchReading() {
        let shown = rows.map(\.draft)
        rows = alternative.map { draft in
            var draft = draft
            draft.question = nil
            return row(draft)
        }
        alternative = shown
    }

    private func change(_ id: Row.ID, _ body: (inout Row) -> Void) {
        guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
        body(&rows[i])
    }

    private func row(_ draft: ExpenseDraft) -> Row {
        var draft = draft
        // The message doesn't say how it was paid: what is usual at this shop beats what is usual anywhere.
        if draft.confidence.account < .high, let shop = draft.merchant, draft.account === interpreter.defaultAccount {
            draft.account = AccountMatcher.usualAccount(merchant: shop, among: accounts, in: context) ?? draft.account
        }
        return Row(draft: draft, readAmount: draft.amount, addedBefore: addedBefore(draft))
    }

    /// The same amount from the same message, or with the same bank reference.
    private func addedBefore(_ draft: ExpenseDraft) -> Date? {
        let amount = draft.amount
        guard amount > 0, let same = try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.amount == amount })) else { return nil }
        let reference = BankMessageParser.extractReference(from: text), scope = PrivacyScope.make(in: context)
        return same.filter { expense in
            guard let raw = expense.rawInput, !scope.isPrivate(expense) else { return false }
            return raw == text || reference != nil && BankMessageParser.extractReference(from: raw) == reference
        }.map(\.createdAt).max()
    }

    // MARK: Saving

    var ready: [Row] { rows.filter(\.isReady) }
    var readyTotal: Double { ready.reduce(0) { $0 + $1.draft.amount } }
    var waitingCount: Int { rows.count - ready.count }

    /// "document.total", "document.total.changed", "document.ai"
    private func amountSource(of row: Row) -> String {
        if row.suggested == row.draft.amount { return "\(kind.rawValue).ai" }
        let source = "\(kind.rawValue).\(row.draft.amountEvidence?.role.rawValue ?? "typed")"
        return row.draft.amount == row.readAmount ? source : source + ".changed"
    }

    /// Saves the ready ones together, and leaves the rest on screen.
    func saveReady() throws {
        let saving = ready
        for row in saving {
            let expense = Expense(row.draft, source: .nlp)
            expense.amountSource = amountSource(of: row)
            context.insert(expense)
            ItemRules.learn(from: row.draft, in: context)
            EnrichmentQueue.add(expense, from: row.draft, meaning: interpreter.meaning, in: context)
        }
        try context.save()
        let saved = Set(saving.map(\.id))
        rows.removeAll { saved.contains($0.id) }
        alternative = []
    }
}
