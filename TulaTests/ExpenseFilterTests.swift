import Foundation
import Testing
@testable import Tula

@Suite("Expense filters")
struct ExpenseFilterTests {
    private let food = Category(name: "Food", iconKey: "fork.knife", colorHex: "#FF0000")

    @Test("amount bounds are inclusive and open when nil")
    func amount() {
        var filter = ExpenseFilter()
        filter.minAmount = 100
        filter.maxAmount = 500
        #expect(filter.matches(Expense(amount: 100)))
        #expect(filter.matches(Expense(amount: 500)))
        #expect(!filter.matches(Expense(amount: 99)))
        #expect(!filter.matches(Expense(amount: 501)))
        filter.maxAmount = nil
        #expect(filter.matches(Expense(amount: 10_000)))
        #expect(filter.amountLabel(currencyCode: "INR") != nil)
    }

    @Test("uncategorised is ORed with the chosen categories")
    func uncategorised() {
        var filter = ExpenseFilter()
        filter.categoryIDs = [food.id]
        filter.includeUncategorized = true
        #expect(filter.matches(Expense(amount: 1, category: food)))
        #expect(filter.matches(Expense(amount: 1)))
        filter.includeUncategorized = false
        #expect(!filter.matches(Expense(amount: 1)))
    }

    @Test("added-by groups sources the way people think of them")
    func addedBy() {
        var filter = ExpenseFilter()
        filter.addedBy = [.bankAlert]
        #expect(filter.matches(Expense(amount: 1, source: .automation)))
        #expect(!filter.matches(Expense(amount: 1, source: .manual)))
        #expect(ExpenseFilter.AddedBy(.nlp) == .typed)
        #expect(ExpenseFilter.AddedBy(.siri) == .voice)
        #expect(filter.usesPaidFilters)
    }

    @Test("receipt filter needs a stored photo")
    func receipt() {
        var filter = ExpenseFilter()
        filter.hasReceipt = true
        let withPhoto = Expense(amount: 1)
        withPhoto.receiptImageData = Data([1])
        #expect(filter.matches(withPhoto))
        #expect(!filter.matches(Expense(amount: 1)))
    }

    @Test("an empty filter narrows nothing")
    func empty() {
        #expect(!ExpenseFilter().hasAnyFilter)
        var filter = ExpenseFilter()
        filter.hasReceipt = true
        #expect(filter.hasAnyFilter)
    }
}
