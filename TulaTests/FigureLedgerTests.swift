import Foundation
import Testing
@testable import Tula

/// Every figure said is an amount, a count, a measure, part of a name or a question. None may go missing.
@MainActor
@Suite("Every figure has a job")
struct FigureLedgerTests {
    private let categories = SeedData.defaultCategories.map { Category(name: $0.name, iconKey: $0.icon, colorHex: $0.color) }

    private func entry(_ text: String) -> ParsedEntry {
        EntryParser(accounts: [], categories: categories, merchantRules: [], defaultAccount: nil, savedShops: []).parse(text)
    }

    private func asks(_ entry: ParsedEntry) -> Bool { if case .review = entry.disposition { true } else { false } }

    @Test("a figure with no place in the reading is asked about", arguments: ["dinner 1200 for 4 of us with 100 tip"])
    func lost(_ text: String) { #expect(asks(entry(text))) }

    @Test("said as words, it is asked about the same way")
    func words() { #expect(asks(entry("dinner twelve hundred for four of us with hundred tip"))) }

    @Test("a figure that describes needs no question", arguments: [
        "recharge 799 for 84 days", "15 km auto 230", "bought iphone 15 for 79999", "room 1200 per night 3 nights", "3 coffees 150 each",
        "metro token 40", "lunch with 3 friends 1200", "120 at 7 Eleven for chips",
    ])
    func described(_ text: String) {
        let read = entry(text)
        #expect(!asks(read) && read.drafts.count == 1)
    }

    @Test("each amount stays with its own things")
    func ownPrice() {
        let read = entry("200 for bread and butter and 300 for petrol")
        #expect(read.drafts.map(\.amount.value) == [200, 300])
        #expect(read.drafts.first?.items.map(\.name) == ["bread", "butter"])
    }

    @Test("a list that turns after its first figure may be a breakdown", arguments: [
        "trip 900, 400 hotel and 300 cab", "paid 900 for zorbing 400 plinko and 300 wibble",
    ])
    func breakdown(_ text: String) {
        let read = entry(text)
        #expect(asks(read))
        #expect(read.alternative.map(\.amount.value) == [900])
    }

    @Test("a list in one order is a list") func list() {
        let read = entry("rent 9000, maid 2000, cab 300")
        #expect(!asks(read) && read.drafts.map(\.amount.value) == [9000, 2000, 300])
    }

    @Test("a tiny figure in front of its noun may be a count", arguments: ["onions 2kg 80 and 1 coconut", "grocery 640 4 bags", "paid 500 to raju token 77"])
    func counts(_ text: String) { #expect(asks(entry(text))) }

    @Test("a tiny price stays a price", arguments: ["milk 60 bread 5", "chai 20 and ₹5 biscuit"])
    func tinyPrices(_ text: String) { #expect(!asks(entry(text))) }
}
