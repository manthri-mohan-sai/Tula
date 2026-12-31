import Foundation

// MARK: - Expense Draft
//
// Mutable staging value used by every "review before save" surface (voice
// overlay, quick-log). Holds parsed data WITHOUT touching SwiftData — the real
// `Expense` is created only when the user commits, so Discard/Start Over leave
// no trace in the store.

/// Editable, non-persistent representation of a parsed expense plus the
/// confidence the parser assigned to each field.
struct ExpenseDraft: Equatable {
    var amount: Double
    var date: Date
    var merchant: String?
    var note: String?
    /// Individual purchased items ("apples", "tomatoes", "ginger garlic paste").
    var items: [ItemDraft] = []
    var category: Category?
    var account: Account?
    var rawInput: String
    var confidence: ParseConfidence
    /// What the parser is unsure about. Shown on every review surface; an entry with one is never saved unseen.
    var question: String? = nil
    /// Other amounts it could be, best first.
    var amountChoices: [Double] = []
    /// What the amount was read from. Nil when nothing says which figure it is.
    var amountEvidence: AmountEvidence? = nil
    /// Categories it could be, likeliest first. Empty when there is no doubt.
    var categoryChoices: [Category] = []
    /// The person chose the category, so it is worth remembering.
    var categoryPicked = false
    /// What is asked about the account and the date. They wait behind a question about the amount, and answering that one
    /// doesn't answer them.
    var otherQuestions: [EntryQuestion] = []
    var waitingQuestion: String? { otherQuestions.isEmpty ? nil : otherQuestions.map(\.text).joined(separator: " ") }

    mutating func pick(_ category: Category) {
        self.category = category
        confidence.category = .high
        categoryChoices = []
        categoryPicked = true
    }

    /// The person has said what the amount is.
    mutating func settle(amount: Double) {
        self.amount = amount
        if items.count == 1, items[0].linePrice != nil { items[0].linePrice = amount }
        confidence.amount = .high
        amountChoices = []
        question = waitingQuestion
    }

    /// The person has chosen the account, or the date.
    mutating func answer(_ kind: EntryQuestion.Kind) {
        let answered = otherQuestions.filter { $0.kind == kind }
        guard !answered.isEmpty else { return }
        otherQuestions.removeAll { $0.kind == kind }
        let left = answered.reduce(question ?? "") { $0.replacingOccurrences(of: $1.text, with: "") }
            .split(separator: " ").joined(separator: " ")
        question = left.isEmpty ? waitingQuestion : left
    }

    static func == (lhs: ExpenseDraft, rhs: ExpenseDraft) -> Bool {
        lhs.amount == rhs.amount &&
        lhs.date == rhs.date &&
        lhs.merchant == rhs.merchant &&
        lhs.note == rhs.note &&
        lhs.items == rhs.items &&
        lhs.category?.id == rhs.category?.id &&
        lhs.account?.id == rhs.account?.id &&
        lhs.confidence == rhs.confidence &&
        lhs.question == rhs.question &&
        lhs.amountChoices == rhs.amountChoices &&
        lhs.amountEvidence == rhs.amountEvidence &&
        lhs.categoryChoices.map(\.id) == rhs.categoryChoices.map(\.id) &&
        lhs.categoryPicked == rhs.categoryPicked &&
        lhs.otherQuestions == rhs.otherQuestions
    }

    var isValid: Bool { AmountLimits.isAcceptable(amount) && account != nil }
}
