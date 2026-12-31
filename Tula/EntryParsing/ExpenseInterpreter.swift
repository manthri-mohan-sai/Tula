import Foundation

/// The one entry point for text and voice: quick log, voice, Siri, Watch, notification reply, catch-up, onboarding.
/// On-device and deterministic. `EntryParser` does the reading; this turns the result into the drafts the app edits.
struct ExpenseInterpreter {
    let accounts: [Account]
    let categories: [Category]
    let merchantRules: [MerchantRule]
    let defaultAccount: Account?

    /// What the person picked for an item before, here or on a receipt.
    var itemRules: [ItemRule] = []

    /// Anchor for "yesterday" and the like. Catch-up sets it to the day being filled in.
    var referenceDate: Date = .now

    /// See `EntryParser.savedShops`. Tests pass their own, so they don't depend on the phone they run on.
    var savedShops = UserLearningEngine.savedMerchants

    func interpret(_ text: String) -> [ExpenseDraft] { read(text).drafts }

    /// - Parameters:
    ///   - alternatives: what else was heard. One that hears different money raises a question.
    ///   - spoken: the text came from the microphone, where "550 for shoes" can turn into "554 shoes".
    func read(_ text: String, alternatives: [String] = [], spoken: Bool = false) -> ExpenseReading {
        let parser = EntryParser(
            accounts: accounts, categories: categories, merchantRules: merchantRules, defaultAccount: defaultAccount,
            referenceDate: referenceDate, knownMerchants: merchantRules.filter(\.isUserDefined).map(\.pattern),
            savedShops: savedShops, rememberedItems: rememberedItems
        )
        let entry = parser.parse(hypotheses: [text] + alternatives, spoken: spoken)
        let heard = alternatives.reduce(text, parser.withKnownNames)

        var reading = ExpenseReading(text: heard, drafts: entry.drafts.map { draft($0, heard) }, alternative: entry.alternative.map { draft($0, heard) })
        if case .review(let reasons) = entry.disposition { reading.question = reasons.first }
        if let note = entry.note, !reading.drafts.isEmpty { reading.drafts[0].question = note }
        return reading
    }

    /// The category for what was bought and where, and the others it could be.
    func category(items: [String], merchant: String?) -> (field: ParsedField<Category?>, choices: [Category]) {
        CategoryReader(categories: categories.filter { !$0.isArchived }, rules: merchantRules, remembered: rememberedItems)
            .read(items: items, shop: merchant.flatMap { $0.isEmpty ? nil : $0 })
    }

    var rememberedItems: [String: Category] {
        let active = Dictionary(categories.filter { !$0.isArchived }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let picked = itemRules.compactMap { rule in rule.categoryID.flatMap { active[$0] }.map { (CategoryReader.rememberedKey(rule.pattern), $0) } }
        return Dictionary(picked, uniquingKeysWith: { first, _ in first })
    }

    private func draft(_ entry: EntryDraft, _ text: String) -> ExpenseDraft {
        let assumed = entry.account.confidence == .low && entry.account.question == nil
        let others = [entry.date.question, entry.account.question].compactMap { $0 }
        return ExpenseDraft(
            amount: entry.amount.value,
            date: entry.date.value,
            merchant: entry.merchant.value.map(UserLearningEngine.cleanName),
            note: entry.note,
            items: entry.items,
            category: entry.category.value,
            account: entry.account.value,
            rawInput: text,
            confidence: ParseConfidence(amount: entry.amount.confidence, merchant: entry.merchant.confidence, category: entry.category.confidence,
                                        account: assumed && entry.account.value != nil ? .medium : entry.account.confidence),
            question: (entry.amount.question ?? others.first)?.text
                ?? (entry.groupingUnsure ? "One bill or separate expenses?" : nil),
            amountChoices: entry.amountChoices, categoryChoices: entry.categoryChoices,
            otherQuestions: others)
    }
}

struct ExpenseReading {
    /// What was read: the text as it came, with any names the other engine heard better.
    var text = ""
    var drafts: [ExpenseDraft]
    /// The other whole reading, when two figures could be one expense or two.
    var alternative: [ExpenseDraft] = []
    /// Why this must be shown before saving. Nil when it may be saved unseen (Siri, Watch, notification reply).
    var question: String? = nil
}
