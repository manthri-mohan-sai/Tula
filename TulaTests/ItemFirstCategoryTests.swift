import Foundation
import Testing
@testable import Tula

/// The category follows what was bought, not the shop's name.
@Suite("Item-first category")
struct ItemFirstCategoryTests {
    private let food = Category(name: "Food", iconKey: "fork.knife", colorHex: "#E57373")
    private let groceries = Category(name: "Groceries", iconKey: "cart.fill", colorHex: "#81C784")
    private let shopping = Category(name: "Shopping", iconKey: "tag.fill", colorHex: "#BA68C8")
    private let bills = Category(name: "Bills & Utilities", iconKey: "bolt.fill", colorHex: "#FFD54F")

    private func interpret(_ text: String) -> ExpenseDraft? {
        ExpenseInterpreter(accounts: [], categories: [food, groceries, shopping, bills],
                           merchantRules: [], defaultAccount: nil)
            .interpret(text).first
    }

    @Test("a gadget repair at a 'Garden Store' is Shopping, and asks to be confirmed")
    func gadgetRepairAtGardenStore() {
        let draft = interpret("spent 3200 for repairing apple watch battery at dhaba garden store")
        #expect(draft?.category === shopping)
        // "Dhaba" in the shop's name points at Food: a conflict, so not high confidence.
        #expect(draft?.confidence.category == .low)
        #expect(draft?.confidence.needsReview == true)
    }

    @Test("without an item marker the gadget words still beat the shop's name")
    func gadgetRepairWithoutMarker() {
        #expect(interpret("repairing apple watch battery 3200 at dhaba garden store")?.category === shopping)
    }

    @Test("'Stores' in a shop's name doesn't make a phone repair Groceries")
    func phoneRepairAtStores() {
        let draft = interpret("3200 for phone screen repair at sri sai stores")
        #expect(draft?.category === shopping)
        #expect(draft?.category !== groceries)
    }

    @Test("vegetables at the same shop are Groceries")
    func vegetablesAtGardenStore() {
        #expect(interpret("500 for vegetables at dhaba garden store")?.category === groceries)
    }

    @Test("generic shop words don't score in keyword hints")
    func hintIgnoresGenericShopWords() {
        let hit = CategoryHint.matchCategory(text: "dhaba garden store",
                                             categories: [(groceries, groceries.iconKey), (shopping, shopping.iconKey)])
        #expect(hit == nil)
    }
}
