import Foundation
import SwiftData
import Testing
@testable import Tula

@Suite("Stored receipt flag and EMI index")
@MainActor
struct DerivedFieldsTests {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @Test("setReceipt keeps hasReceipt in step with the data")
    func setReceiptMirrorsData() {
        let expense = Expense(amount: 10)
        #expect(!expense.hasReceipt)
        expense.setReceipt(Data([1, 2, 3]))
        #expect(expense.hasReceipt)
        #expect(expense.receiptImageData != nil)
        expense.setReceipt(nil)
        #expect(!expense.hasReceipt)
        #expect(expense.receiptImageData == nil)
    }

    @Test("receipt backfill flags only rows that have data, and runs once")
    func receiptBackfill() throws {
        let container = try container()
        let context = ModelContext(container)
        let withPhoto = Expense(amount: 1)
        withPhoto.receiptImageData = Data([9]) // as saved before the flag existed
        let without = Expense(amount: 2)
        context.insert(withPhoto)
        context.insert(without)
        try context.save()

        let defaults = try #require(UserDefaults(suiteName: "DerivedFieldsTests.\(UUID())"))
        ExpenseDerivedFields.backfillIfNeeded(in: context, defaults: defaults)
        #expect(withPhoto.hasReceipt)
        #expect(!without.hasReceipt)
        #expect(defaults.bool(forKey: ExpenseDerivedFields.doneKey))

        // Done flag set: a second launch leaves rows alone.
        let late = Expense(amount: 3)
        late.receiptImageData = Data([7])
        context.insert(late)
        try context.save()
        ExpenseDerivedFields.backfillIfNeeded(in: context, defaults: defaults)
        #expect(!late.hasReceipt)
    }

    @Test("installment indices equal the old count, ties included")
    func indicesMatchOldCount() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let dates = [5, 1, 3, 3, 9, 1].map { base.addingTimeInterval(Double($0) * 86_400) }
        let old = dates.map { date in dates.filter { $0 <= date }.count }
        #expect(ExpenseDerivedFields.installmentIndices(for: dates) == old)
        #expect(ExpenseDerivedFields.installmentIndices(for: []) == [])
    }

    @Test("stored EMI index equals the computed one, for new and backfilled rows")
    func storedEqualsComputed() throws {
        let container = try container()
        let context = ModelContext(container)
        let start = Calendar.current.date(byAdding: .month, value: -4, to: .now) ?? .now
        let rule = RecurringRule(name: "Phone EMI", amount: 5000, kind: .expense, dayOfMonth: 1, startDate: start)
        rule.isEMI = true
        rule.installmentTotal = 6
        rule.notify = false
        context.insert(rule)
        try context.save()
        RecurringEngine.generateMissing(in: context)

        let expenses = try context.fetch(FetchDescriptor<Expense>())
        #expect(!expenses.isEmpty)
        for expense in expenses {
            let rule = try #require(expense.recurringRule)
            #expect(expense.emiInstallment == expense.computedEMIInstallment(in: rule))
        }

        // Rows from before the field: backfill reproduces the computed value.
        for expense in expenses { expense.emiInstallment = nil }
        try context.save()
        #expect(ExpenseDerivedFields.backfillEMIInstallments(in: context))
        for expense in expenses {
            let rule = try #require(expense.recurringRule)
            #expect(expense.emiInstallment == expense.computedEMIInstallment(in: rule))
        }
    }
}

@Suite("Activity search matcher")
@MainActor
struct ActivitySearchTests {
    private struct Sample {
        let expense: Expense
        let itemTerms: [[String]]
    }

    /// The pre-change view logic, kept here as the oracle.
    private func oldMatches(_ sample: Sample, query: String) -> (matched: Bool, itemOnly: Bool, items: Int) {
        let e = sample.expense
        let amount = Double(query)
        var bill = false
        if let m = e.merchant?.lowercased(), FuzzyMatcher.searchContains(m, query: query) { bill = true }
        else if let n = e.note?.lowercased(), FuzzyMatcher.searchContains(n, query: query) { bill = true }
        else if let c = e.category?.name.lowercased(), FuzzyMatcher.searchContains(c, query: query) { bill = true }
        else if let a = e.account?.name.lowercased(), FuzzyMatcher.searchContains(a, query: query) { bill = true }
        else if let amount, abs(e.amount - amount) < 0.01 { bill = true }
        let items = sample.itemTerms.filter { terms in terms.contains { FuzzyMatcher.searchContains($0, query: query) } }.count
        return (bill || items > 0, !bill && items > 0, items)
    }

    @Test("matches the old filter on sample data")
    func equalsOldFilter() throws {
        let container = try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let food = Category(name: "Food", iconKey: "fork.knife", colorHex: "#FF0000")
        let hdfc = Account(name: "HDFC Card", kind: .creditCard)
        context.insert(food)
        context.insert(hdfc)
        let samples = [
            Sample(expense: Expense(amount: 250, merchant: "Swiggy", note: "Dinner", category: food, account: hdfc), itemTerms: [["biryani", "food"]]),
            Sample(expense: Expense(amount: 99.5, merchant: "BigBasket", note: nil), itemTerms: [["milk", "dairy"], ["curd", "dairy"]]),
            Sample(expense: Expense(amount: 1200, merchant: "Uber"), itemTerms: []),
            Sample(expense: Expense(amount: 40, merchant: nil, note: "Chai with Milk"), itemTerms: []),
        ]
        samples.forEach { context.insert($0.expense) }
        try context.save()

        let docs = samples.map { sample in
            let e = sample.expense
            return ActivitySearch.Doc(
                id: e.persistentModelID,
                merchant: e.merchant?.lowercased(),
                note: e.note?.lowercased(),
                category: e.category?.name.lowercased(),
                account: e.account?.name.lowercased(),
                amount: e.amount,
                items: sample.itemTerms.map { ActivitySearch.Item(name: $0[0].capitalized, quantity: 1, price: nil, terms: $0) }
            )
        }

        for raw in ["milk", " Swiggy ", "food", "hdfc", "250", "99.5", "dairy", "uber", "zzz", "biryni"] {
            let query = ActivitySearch.normalize(raw)
            let result = ActivitySearch.run(docs: docs, query: query)
            for sample in samples {
                let id = sample.expense.persistentModelID
                let old = oldMatches(sample, query: query)
                #expect(result.matched.contains(id) == old.matched, "\(raw)")
                #expect(result.itemOnly.contains(id) == old.itemOnly, "\(raw)")
                #expect((result.items[id]?.count ?? 0) == old.items, "\(raw)")
            }
        }
        #expect(ActivitySearch.run(docs: docs, query: "").matched.isEmpty)
    }
}
