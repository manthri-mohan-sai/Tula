import Foundation
import Testing
@testable import Tula

@MainActor
@Suite("Places, cards and shops")
struct PlacesAndCardsTests {
    private let categories = SeedData.defaultCategories.map { Category(name: $0.name, iconKey: $0.icon, colorHex: $0.color) }
    private let sbi = Account(name: "SBI", kind: .bank)

    private func entry(_ text: String, savedShops: [String] = []) -> ParsedEntry {
        EntryParser(accounts: [sbi], categories: categories, merchantRules: [], defaultAccount: sbi, savedShops: savedShops).parse(text)
    }

    private func reasons(_ entry: ParsedEntry) -> [String] { if case .review(let r) = entry.disposition { r } else { [] } }

    @Test("a card Tula doesn't have is asked about, never bought", arguments: [
        "lunch 220 using Mayur card", "lunch 220 using Mayur card at Mayur club", "220 for lunch with zeta card", "coffee 220 on amex",
    ])
    func unknownCard(text: String) {
        let read = entry(text)
        #expect(read.drafts.map(\.amount.value) == [220] && read.drafts.first?.items.count == 1)
        #expect(reasons(read).first?.hasSuffix("Which account?") == true)
    }

    @Test("a card that is bought stays a thing", arguments: ["greeting card 50", "sim card 200", "spent 500 on gift card", "birthday card 80"])
    func boughtCard(text: String) { #expect(reasons(entry(text)).isEmpty && entry(text).drafts.first?.items.first?.name.hasSuffix("card") == true) }

    @Test("the whole sentence: one question, about the card")
    func mayur() {
        let read = entry("55 for dinner parcel and 650 for new year meals coupon of which 350 for non veg and 300 for veg and 220 for lunch this afternoon using Mayur card at Mayur club")
        #expect(read.drafts.reduce(0) { $0 + $1.amount.value } == 925)
        #expect(read.drafts.allSatisfy { $0.merchant.value == "Mayur Club" })
        #expect(reasons(read) == ["No Mayur card in Tula. Which account?"])
    }

    @Test("an extra before the price may be inside it", arguments: [("veg roll with 50 extra cheese 120", 120.0, 170.0), ("burger with 40 extra patty 180", 180, 220)])
    func extras(text: String, price: Double, other: Double) {
        let read = entry(text)
        #expect(read.drafts.map(\.amount.value) == [price] && read.drafts.first?.amountChoices.contains(other) == true && !reasons(read).isEmpty)
    }

    @Test("a plan's days are not a second purchase")
    func plan() {
        #expect(entry("jio 299 plan 28").drafts.map(\.amount.value) == [299])
        #expect(entry("jio plan 299 airtel plan 399").drafts.map(\.amount.value) == [299, 399])
    }

    @Test("a remembered shop of one word is known where a shop's name fits")
    func oneWordShop() {
        func shop(_ text: String) -> String? { entry(text, savedShops: ["vijetha", "snacks", "party"]).drafts.first?.merchant.value }
        #expect(shop("vijetha 500") == "Vijetha" && shop("milk 60 vijetha") == "Vijetha")
        #expect(shop("200 for vijetha") == nil)
        #expect(shop("snacks 80") == nil && shop("party 900") == nil)
        #expect(shop("vijetha 500 at Ratnadeep") == "Ratnadeep")
    }
}
