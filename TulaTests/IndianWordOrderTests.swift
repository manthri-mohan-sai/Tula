import Foundation
import Testing
@testable import Tula

/// Hindi, Telugu and Tamil put the small word after the noun, sometimes joined to it.
@MainActor
@Suite("Hindi, Telugu and Tamil word order")
struct IndianWordOrderTests {
    private let categories = SeedData.defaultCategories.map { Category(name: $0.name, iconKey: $0.icon, colorHex: $0.color) }
    private let sbi = Account(name: "SBI", kind: .bank), cash = Account(name: "Cash", kind: .cash)

    private func entry(_ text: String) -> ParsedEntry {
        EntryParser(accounts: [sbi, cash], categories: categories, merchantRules: [], defaultAccount: cash, savedShops: []).parse(text)
    }

    @Test("the word after a shop says it is the shop", arguments: [
        ("Apollo se dawai 120", "Apollo", ["dawai"]), ("dawai Apollo se 120", "Apollo", ["dawai"]),
        ("Vijetha lo sarukulu 500", "Vijetha", ["sarukulu"]), ("Ratnadeep nunchi paalu 60 konnanu", "Ratnadeep", ["paalu"]),
        ("Swiggylo biryani 280", "Swiggy", ["biryani"]), ("Swiggy-lo biryani 280", "Swiggy", ["biryani"]),
        ("Saravana Bhavan la idli 80", "Saravana Bhavan", ["idli"]), ("Murugan kitta kaikari 120", "Murugan", ["kaikari"]),
    ] as [(String, String, [String])])
    func shops(text: String, shop: String, items: [String]) {
        let drafts = entry(text).drafts
        #expect(drafts.map(\.merchant.value) == [shop] && drafts.first?.items.map(\.name) == items)
    }

    @Test("a kind of place is where, not a shop's name", arguments: [
        ("club lo lunch 220", "At club", "lunch"), ("clublo lunch 220", "At club", "lunch"), ("club-lo lunch 220", "At club", "lunch"),
        ("hotel mein khana 250", "At hotel", "khana"), ("kadaila paal 30 vanginen", "At kadai", "paal"),
    ])
    func plainPlaces(text: String, note: String, item: String) {
        let draft = entry(text).drafts.first
        #expect(draft?.merchant.value == nil && draft?.note == note && draft?.items.map(\.name) == [item])
    }

    @Test("what it was paid with", arguments: ["sbi tho petrol 500", "SBI card tho 500 petrol", "sbitho petrol 500", "sbi se petrol 500 dala"])
    func paidWith(text: String) {
        let draft = entry(text).drafts.first
        #expect(draft?.account.value === sbi && draft?.items.map(\.name) == ["petrol"])
    }

    @Test("a card Tula doesn't have is asked about here too", arguments: ["Mayur card tho lunch 220", "Mayur card se 220 lunch"])
    func unknownCard(text: String) {
        #expect(entry(text).drafts.first?.account.question?.text == "No Mayur card in Tula. Which account?")
    }

    @Test("who got it, or what it was for: the verb and the noun decide", arguments: [
        ("Raju ki 500 ichanu", "Raju", []), ("Raju ko 500 diye", "Raju", []), ("petrol ki 500 ichanu", nil, ["petrol"]),
        ("auto wale ko 80 diye", nil, ["auto"]), ("auto vadiki 80 ichanu", nil, ["auto"]), ("lunch ki 120 ayyindi", nil, ["lunch"]),
    ] as [(String, String?, [String])])
    func toWhomOrForWhat(text: String, payee: String?, items: [String]) {
        let drafts = entry(text).drafts
        #expect(drafts.map(\.merchant.value) == [payee] && drafts.first?.items.map(\.name) == items)
    }

    @Test("a shop said last covers the list, as in English")
    func shopLast() {
        let drafts = entry("paalu 60 perugu 40 Ratnadeep lo").drafts
        #expect(drafts.map(\.amount.value) == [100] && drafts.first?.merchant.value == "Ratnadeep")
    }

    @Test("ordinary words that end the same way stay whole", arguments: ["masala 60", "chocolate 60", "cola 60", "raspberry pi 60"])
    func wholeWords(text: String) {
        #expect(entry(text).drafts.first?.items.map(\.name) == [text.replacingOccurrences(of: " 60", with: "")])
    }

    @Test("no merchant is made up from a word that isn't a name", arguments: ["raste mein chai 20", "train mein chai 20", "doodh pe 50", "Auto se office 80"])
    func noGuess(text: String) { #expect(entry(text).drafts.map(\.merchant.value) == [nil]) }
}
