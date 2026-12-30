import Foundation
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

    @Test("a quantity in an older name moves into its own field")
    func quantityFromName() {
        let item = EditableItem(name: "Milk 1L ×2", price: 60)
        #expect(item.name == "Milk 1L")
        #expect(item.quantity == 2)
        #expect(EditableItem(name: "Tata Salt x 3", price: nil).quantity == 3)
        #expect(EditableItem(name: "Box 2x", price: nil).name == "Box 2x")
        #expect(EditableItem(name: "Milk ×2", price: 60, quantity: 4).quantity == 4)
    }

    @Test("changing the quantity scales the line total by the unit price")
    func quantityScalesTotal() {
        let item = EditableItem(name: "Milk", price: 60, quantity: 2)
        #expect(item.withQuantity(3).priceText == "90")
        #expect(item.withQuantity(1).priceText == "30")
        #expect(item.withQuantity(0).quantity == 1)
        #expect(EditableItem(name: "Chai", price: nil).withQuantity(2).priceText == "")
    }

    @Test("items, tax and discount add up to the expense")
    func tallyMatches() {
        let rows = [EditableItem(name: "A", price: 901), EditableItem(name: "B", price: nil)]
        let tally = ItemsTally.of(rows, tax: 92, discount: 0, expense: 993)
        #expect(tally?.matches == true)
        #expect(ItemsTally.of(rows, tax: 0, discount: 0, expense: 993)?.gap == 92)
        // The lines were printed after the discount: counting it again would leave ₹50 unexplained.
        #expect(ItemsTally.of(rows, tax: 92, discount: 50, expense: 993)?.matches == true)
        // No reading of the bill adds up, so the gap is as printed.
        #expect(ItemsTally.of(rows, tax: 92, discount: 50, expense: 1500)?.gap == 557)
    }

    @Test("no prices, nothing to check")
    func tallyNeedsPrices() {
        #expect(ItemsTally.of([EditableItem(name: "Chai", price: nil)], tax: 0, discount: 0, expense: 40) == nil)
    }
}

@Suite("Long receipt pages")
struct ReceiptStripsTests {

    @Test("cuts land on the blank rows nearest the even split")
    func cutsOnBlankRows() {
        // 120 rows of print with blank gaps at 38-41 and 81-83.
        var ink = Array(repeating: 30, count: 120)
        for row in 38...41 { ink[row] = 0 }
        for row in 81...83 { ink[row] = 0 }
        #expect(ReceiptStrips.cuts(rowInk: ink, pieces: 3) == [39, 82])
    }

    @Test("with no blank row nearby, the faintest row is used")
    func cutsOnFaintestRow() {
        var ink = Array(repeating: 30, count: 100)
        ink[47] = 4
        #expect(ReceiptStrips.cuts(rowInk: ink, pieces: 2) == [47])
    }

    @Test("2 pieces at least, 3 at most")
    func pieceCount() {
        #expect(ReceiptStrips.pieceCount(height: 2300, width: 1000) == 2)
        #expect(ReceiptStrips.pieceCount(height: 5000, width: 1000) == 3)
        #expect(ReceiptStrips.pieceCount(height: 9000, width: 1000) == 3)
    }
}
