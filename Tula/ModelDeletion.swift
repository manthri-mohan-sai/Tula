import Foundation
import SwiftData

/// Deletes that leave no dangling links behind.
///
/// `RecurringRule`, `MerchantRule` and `Budget` point at `Account` and `Category` one way, with no
/// inverse, so SwiftData doesn't clear those links when the target is deleted. The next read of
/// `rule.account` or `budget.category` then faults on a row that's gone and crashes. Every delete
/// of an account, category or recurring rule goes through here.
@MainActor
enum ModelDeletion {
    static func delete(_ account: Account, in context: ModelContext) {
        let target = account.persistentModelID
        for rule in all(RecurringRule.self, in: context) {
            if rule.account?.persistentModelID == target { rule.account = nil }
            if rule.fromAccount?.persistentModelID == target { rule.fromAccount = nil }
            if rule.toAccount?.persistentModelID == target { rule.toAccount = nil }
        }
        for rule in all(MerchantRule.self, in: context) where rule.account?.persistentModelID == target {
            rule.account = nil
        }
        // Refunds that came into it keep counting as received, just not into any account.
        let accountID: UUID? = account.id
        let refunded = FetchDescriptor<Expense>(predicate: #Predicate { $0.reimbursedToAccountID == accountID })
        for expense in (try? context.fetch(refunded)) ?? [] { expense.reimbursedToAccountID = nil }
        context.delete(account)
    }

    static func delete(_ category: Category, in context: ModelContext) {
        let target = category.persistentModelID
        // A category budget without its category would turn into an Overall budget; drop it instead.
        for budget in all(Budget.self, in: context) where budget.category?.persistentModelID == target {
            context.delete(budget)
        }
        for rule in all(RecurringRule.self, in: context) where rule.category?.persistentModelID == target {
            rule.category = nil
        }
        for rule in all(MerchantRule.self, in: context) where rule.category?.persistentModelID == target {
            rule.category = nil
        }
        context.delete(category)
    }

    static func delete(_ rule: RecurringRule, in context: ModelContext) {
        // Pending confirmations would still fire for a deleted rule.
        NotificationManager.cancelConfirmations(for: rule.id)
        context.delete(rule)
    }

    private static func all<T: PersistentModel>(_ type: T.Type, in context: ModelContext) -> [T] {
        (try? context.fetch(FetchDescriptor<T>())) ?? []
    }
}

extension PersistentModel {
    /// Deleted, pending or saved. A view can redraw from its model's deletion before the query
    /// listing it drops the row, and reading a deleted model's attributes traps.
    var isGone: Bool { isDeleted || modelContext == nil }
}
