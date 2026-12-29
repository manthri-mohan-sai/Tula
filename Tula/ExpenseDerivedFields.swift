import Foundation
import SwiftData

/// One-time launch backfill for fields that cache values rows used to derive on every render:
/// `Expense.hasReceipt` (avoids faulting external-storage receipt data) and
/// `Expense.emiInstallment` (avoids walking `generatedExpenses` per row).
/// New rows get both at write time; this only fixes rows saved before the fields existed.
enum ExpenseDerivedFields {
    nonisolated static let doneKey = "derivedFields.v1"
    nonisolated private static let batchSize = 500

    /// Runs on a background context. Marks itself done only after both passes finish,
    /// so an interrupted launch resumes next time; each pass skips rows already filled.
    nonisolated static func backfillIfNeeded(in context: ModelContext, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: doneKey) else { return }
        guard backfillReceiptFlags(in: context), backfillEMIInstallments(in: context) else { return }
        defaults.set(true, forKey: doneKey)
    }

    /// Returns false if a fetch or save failed, so the job retries next launch.
    nonisolated static func backfillReceiptFlags(in context: ModelContext) -> Bool {
        var descriptor = FetchDescriptor<Expense>(
            predicate: #Predicate { $0.receiptImageData != nil && $0.hasReceipt == false }
        )
        descriptor.fetchLimit = batchSize
        while true {
            guard let batch = try? context.fetch(descriptor) else { return false }
            if batch.isEmpty { return true }
            for expense in batch { expense.hasReceipt = true }
            do { try context.save() } catch { return false }
            // Saved rows no longer match the predicate; a short batch means we're done.
            if batch.count < batchSize { return true }
        }
    }

    nonisolated static func backfillEMIInstallments(in context: ModelContext) -> Bool {
        guard let rules = try? context.fetch(FetchDescriptor<RecurringRule>()) else { return false }
        var changed = false
        for rule in rules {
            let total = RecurringRule.emiInstallmentTotal(isEMI: rule.isEMI, installmentTotal: rule.installmentTotal, note: rule.note)
            guard total > 0 else { continue }
            let expenses = rule.generatedExpenses
            guard expenses.contains(where: { $0.emiInstallment == nil }) else { continue }
            let indices = installmentIndices(for: expenses.map(\.date))
            for (expense, index) in zip(expenses, indices) where expense.emiInstallment == nil {
                expense.emiInstallment = index
                changed = true
            }
        }
        guard changed else { return true }
        do { try context.save() } catch { return false }
        return true
    }

    // MARK: Renumbering

    nonisolated static func isEMIRule(_ rule: RecurringRule) -> Bool {
        RecurringRule.emiInstallmentTotal(isEMI: rule.isEMI, installmentTotal: rule.installmentTotal, note: rule.note) > 0
    }

    /// Rewrites the rule's stored instalment numbers so each equals the old computed count
    /// (payments on or before its date, ties sharing a number). Writes only values that differ,
    /// so an unchanged plan causes no save. Returns true if anything changed.
    /// Reads `generatedExpenses` as stored, so call it on a context that sees the saved state.
    @discardableResult
    nonisolated static func renumberEMI(_ rule: RecurringRule) -> Bool {
        guard isEMIRule(rule) else { return false }
        let expenses = rule.generatedExpenses
        let indices = installmentIndices(for: expenses.map(\.date))
        var changed = false
        for (expense, index) in zip(expenses, indices) where expense.emiInstallment != index {
            expense.emiInstallment = index
            changed = true
        }
        return changed
    }

    /// Renumbers the given rules, skipping ids that no longer exist. Nil if the fetch failed.
    nonisolated static func renumberEMI(ruleIDs: Set<PersistentIdentifier>, in context: ModelContext) -> Bool? {
        guard !ruleIDs.isEmpty else { return false }
        let ids = Array(ruleIDs)
        guard let rules = try? context.fetch(FetchDescriptor<RecurringRule>(
            predicate: #Predicate { ids.contains($0.persistentModelID) }
        )) else { return nil }
        return rules.reduce(false) { renumberEMI($1) || $0 }
    }

    /// Renumbers every EMI plan. Nil if the fetch failed.
    nonisolated static func renumberAllEMI(in context: ModelContext) -> Bool? {
        guard let rules = try? context.fetch(FetchDescriptor<RecurringRule>()) else { return nil }
        return rules.reduce(false) { renumberEMI($1) || $0 }
    }

    /// For each date, how many dates in the set are on or before it — the same count
    /// `Expense.computedEMIInstallment` gives, so ties share an index exactly as before.
    /// O(n log n) instead of the old O(n²) per-plan filter.
    nonisolated static func installmentIndices(for dates: [Date]) -> [Int] {
        let sorted = dates.sorted()
        return dates.map { upperBound(of: $0, in: sorted) }
    }

    /// Count of elements `<= value` in an ascending array.
    nonisolated private static func upperBound(of value: Date, in sorted: [Date]) -> Int {
        var low = 0, high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid] <= value { low = mid + 1 } else { high = mid }
        }
        return low
    }
}
