import Foundation
import SwiftData

/// The writes behind the review queue, shared by the queue screen and the
/// "what was this?" notification so both learn the same way.
///
/// Every write returns a `ReviewUndo` that puts things back exactly,
/// including any merchant rule the write taught.
@MainActor
enum ReviewActions {

    /// Categorises `expenses`. When they share a payee that can carry a rule
    /// and none covers it yet, learns `payee → category` and applies it to
    /// every other uncategorised expense from that payee — accepted ones
    /// included, which is why acceptance never sets a category.
    static func assign(_ category: Category,
                       to expenses: [Expense],
                       payee: ReviewCounterparty?,
                       in context: ModelContext) -> ReviewUndo {
        var undo = ReviewUndo()
        for expense in expenses where expense.category == nil {
            undo.recordCategorised(expense)
            expense.category = category
        }

        if let payee, payee.canLearnRule, !hasRule(covering: payee, in: context) {
            let rule = MerchantRule(pattern: payee.key, category: category, isUserDefined: true)
            context.insert(rule)
            undo.learnedRule = rule
            for expense in uncategorised(from: payee, in: context) {
                undo.recordCategorised(expense)
                expense.category = category
            }
        }
        context.safeSave()
        return undo
    }

    /// Leaves `expenses` uncategorised and out of the queue. They already
    /// count in totals; this only stops them asking.
    static func accept(_ expenses: [Expense], in context: ModelContext) -> ReviewUndo {
        var undo = ReviewUndo()
        let now = Date.now
        for expense in expenses where expense.needsReview {
            undo.accepted.append(expense)
            expense.reviewedAt = now
        }
        context.safeSave()
        return undo
    }

    /// "Not an expense": a self-transfer, a card bill paid by UPI, a refund
    /// the parser read as a debit. Removed, with a snapshot for Undo.
    static func discard(_ expenses: [Expense], in context: ModelContext) -> ReviewUndo {
        var undo = ReviewUndo()
        for expense in expenses {
            undo.discarded.append(DiscardedExpense(expense))
            context.delete(expense)
        }
        context.safeSave()
        return undo
    }

    /// Moves payments to a person onto a lend & borrow ledger: lent to them
    /// (`.principal` on `.lent`) or paying back what was borrowed
    /// (`.repayment` on `.borrowed`). They stop being spending.
    static func moveToLedger(_ expenses: [Expense], person: String,
                             direction: DebtDirection, kind: DebtEntryKind,
                             in context: ModelContext) throws -> ReviewUndo {
        var undo = ReviewUndo()
        for expense in expenses {
            let snapshot = DiscardedExpense(expense)
            let originalAmount = expense.amount
            let entry = try DebtLedger.convert(expense, to: direction, kind: kind,
                                               person: person, in: context)
            undo.ledgerEntries.append(entry)
            if expense.isDeleted {
                undo.discarded.append(snapshot)
            } else {
                undo.reducedAmounts.append((expense, originalAmount))
            }
        }
        return undo
    }

    // MARK: - Rules

    private static func hasRule(covering payee: ReviewCounterparty,
                                in context: ModelContext) -> Bool {
        let rules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        return rules.contains { !$0.pattern.isEmpty && payee.key.contains($0.pattern) }
    }

    private static func uncategorised(from payee: ReviewCounterparty,
                                      in context: ModelContext) -> [Expense] {
        let descriptor = FetchDescriptor<Expense>(predicate: #Predicate { $0.category == nil })
        let candidates = (try? context.fetch(descriptor)) ?? []
        return candidates.filter { ReviewCounterparty(merchant: $0.merchant)?.key == payee.key }
    }
}

// MARK: - Undo

/// Enough state to reverse one review write.
@MainActor
struct ReviewUndo {
    fileprivate(set) var categorised: [Expense] = []
    fileprivate(set) var accepted: [Expense] = []
    fileprivate(set) var discarded: [DiscardedExpense] = []
    fileprivate(set) var learnedRule: MerchantRule?
    fileprivate(set) var ledgerEntries: [DebtEntry] = []
    /// Expenses a repayment only partly absorbed, with their original amounts.
    fileprivate(set) var reducedAmounts: [(expense: Expense, amount: Double)] = []

    var isEmpty: Bool {
        categorised.isEmpty && accepted.isEmpty && discarded.isEmpty
            && learnedRule == nil && ledgerEntries.isEmpty
    }

    fileprivate mutating func recordCategorised(_ expense: Expense) {
        guard !categorised.contains(where: { $0 === expense }) else { return }
        categorised.append(expense)
    }

    func revert(in context: ModelContext) {
        for expense in categorised where !expense.isDeleted {
            expense.category = nil
        }
        for expense in accepted where !expense.isDeleted {
            expense.reviewedAt = nil
        }
        for entry in ledgerEntries where !entry.isDeleted {
            DebtLedger.delete(entry, in: context)
        }
        for reduced in reducedAmounts where !reduced.expense.isDeleted {
            reduced.expense.amount = reduced.amount
        }
        for snapshot in discarded {
            snapshot.restore(in: context)
        }
        if let learnedRule, !learnedRule.isDeleted {
            context.delete(learnedRule)
        }
        context.safeSave()
    }
}

/// A deleted expense, kept just long enough for Undo.
@MainActor
struct DiscardedExpense {
    private let amount: Double
    private let date: Date
    private let merchant: String?
    private let note: String?
    private let source: ExpenseSource
    private let rawInput: String?
    private let tax: Double?
    private let discount: Double?
    private let isPrivate: Bool
    private let receiptImageData: Data?
    private let createdAt: Date
    private let reviewedAt: Date?
    private let category: Category?
    private let account: Account?
    private let recurringRule: RecurringRule?
    private let items: [(name: String, price: Double?)]

    init(_ expense: Expense) {
        amount = expense.amount
        date = expense.date
        merchant = expense.merchant
        note = expense.note
        source = expense.source
        rawInput = expense.rawInput
        tax = expense.tax
        discount = expense.discount
        isPrivate = expense.isPrivate
        receiptImageData = expense.receiptImageData
        createdAt = expense.createdAt
        reviewedAt = expense.reviewedAt
        category = expense.category
        account = expense.account
        recurringRule = expense.recurringRule
        items = expense.items.map { ($0.name, $0.price) }
    }

    func restore(in context: ModelContext) {
        let expense = Expense(amount: amount, date: date, merchant: merchant, note: note,
                              source: source, category: category, account: account)
        expense.rawInput = rawInput
        expense.tax = tax
        expense.discount = discount
        expense.isPrivate = isPrivate
        expense.receiptImageData = receiptImageData
        expense.createdAt = createdAt
        expense.reviewedAt = reviewedAt
        expense.recurringRule = recurringRule
        context.insert(expense)
        expense.items = items.map { LineItem(name: $0.name, price: $0.price) }
    }
}
