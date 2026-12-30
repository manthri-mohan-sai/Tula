import Foundation

/// The one entry point for text and voice: quick log, voice, Siri, Watch, notification reply, catch-up, onboarding.
/// On-device and deterministic. `EntryParser` does the reading; this turns the result into the drafts the app edits.
struct ExpenseInterpreter {
    let accounts: [Account]
    let categories: [Category]
    let merchantRules: [MerchantRule]
    let defaultAccount: Account?

    /// Anchor for "yesterday" and the like. Catch-up sets it to the day being filled in.
    var referenceDate: Date = .now

    func interpret(_ text: String) -> [ExpenseDraft] { read(text).drafts }

    /// - Parameter alternatives: the recogniser's other transcripts. One that hears different money raises a question.
    func read(_ text: String, alternatives: [String] = []) -> ExpenseReading {
        let entry = EntryParser(
            accounts: accounts, categories: categories, merchantRules: merchantRules, defaultAccount: defaultAccount,
            referenceDate: referenceDate, knownMerchants: merchantRules.filter(\.isUserDefined).map(\.pattern)
        ).parse(hypotheses: [text] + alternatives)

        var reading = ExpenseReading(drafts: entry.drafts.map { draft($0, text) }, alternative: entry.alternative.map { draft($0, text) })
        if case .review(let reasons) = entry.disposition { reading.question = reasons.first }
        if let note = entry.note, !reading.drafts.isEmpty { reading.drafts[0].question = note }
        return reading
    }

    private func draft(_ entry: EntryDraft, _ text: String) -> ExpenseDraft {
        let assumed = entry.account.confidence == .low && entry.account.question == nil
        return ExpenseDraft(
            amount: entry.amount.value,
            date: entry.date.value,
            merchant: entry.merchant.value,
            note: entry.note,
            items: entry.items,
            category: entry.category.value,
            account: entry.account.value,
            rawInput: text,
            confidence: ParseConfidence(amount: entry.amount.confidence, merchant: entry.merchant.confidence, category: entry.category.confidence,
                                        account: assumed && entry.account.value != nil ? .medium : entry.account.confidence),
            question: (entry.amount.question ?? entry.date.question ?? entry.account.question)?.text
                ?? (entry.groupingUnsure ? "One bill or separate expenses?" : nil),
            amountChoices: entry.amountChoices)
    }
}

struct ExpenseReading {
    var drafts: [ExpenseDraft]
    /// The other whole reading, when two figures could be one expense or two.
    var alternative: [ExpenseDraft] = []
    /// Why this must be shown before saving. Nil when it may be saved unseen (Siri, Watch, notification reply).
    var question: String? = nil
}
