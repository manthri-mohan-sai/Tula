import Testing
@testable import Tula

@Suite("Items field")
struct ItemsFieldTests {

    @Test("an old receipt note moves into items")
    func legacyReceiptNote() {
        let items = ExpenseItemParser.legacyItems("Masala Dosa ₹80 · Idli ₹40 · Sambar ₹20 (Total ₹140)")
        #expect(items?.map(\.name) == ["Masala Dosa", "Idli", "Sambar"])
        #expect(items?.map(\.price) == [80, 40, 20])
    }

    @Test("a long list's 'and N more' line doesn't block the move")
    func legacyCountLine() {
        let note = "A ₹1 · B ₹2 · C ₹3 · D ₹4 · E ₹5 · and 3 more items (Total ₹40)"
        #expect(ExpenseItemParser.legacyItems(note)?.count == 5)
    }

    @Test("freehand notes stay notes")
    func freehandUntouched() {
        #expect(ExpenseItemParser.legacyItems("Lunch 200") == nil)
        #expect(ExpenseItemParser.legacyItems("Dinner with Ravi · split later") == nil)
        #expect(ExpenseItemParser.legacyItems("Milk ₹30 · bread") == nil)
        #expect(ExpenseItemParser.legacyItems(nil) == nil)
    }

    @Test("prices round-trip as typed and blank means none")
    func editablePrices() {
        #expect(EditableItem(name: "Tea", price: 60).priceText == "60")
        #expect(EditableItem(name: "Tea", price: 60.5).priceText == "60.5")
        #expect(EditableItem(name: "Tea", price: nil).price == nil)
        #expect(EditableItem(name: "Tea", priceText: "1,250").price == 1250)
        #expect(EditableItem(name: "Tea", priceText: "abc").price == nil)
    }

    @Test("receipt quantity folds into the name")
    func receiptQuantity() {
        let item = EditableItem(receiptName: "Milk 1L", price: 60, quantity: 2)
        #expect(item.name == "Milk 1L ×2")
        #expect(item.price == 60)
    }

    @Test("items, tax and discount add up to the expense")
    func tallyMatches() {
        let rows = [EditableItem(name: "A", price: 901), EditableItem(name: "B", price: nil)]
        let tally = ItemsTally.of(rows, tax: 92, discount: 0, expense: 993)
        #expect(tally?.matches == true)
        #expect(ItemsTally.of(rows, tax: 0, discount: 0, expense: 993)?.gap == 92)
        #expect(ItemsTally.of(rows, tax: 92, discount: 50, expense: 993)?.gap == 50)
    }

    @Test("no prices, nothing to check")
    func tallyNeedsPrices() {
        #expect(ItemsTally.of([EditableItem(name: "Chai", price: nil)], tax: 0, discount: 0, expense: 40) == nil)
    }
}
