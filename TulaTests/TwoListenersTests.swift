import Foundation
import Testing
@testable import Tula

/// What two speech engines wrote for the same recordings, from the first voice test on a real iPhone.
@MainActor
@Suite("Two engines, one entry")
struct TwoListenersTests {
    private let categories = SeedData.defaultCategories.map { Category(name: $0.name, iconKey: $0.icon, colorHex: $0.color) }
    private let sbi = Account(name: "SBI", kind: .bank), card = Account(name: "Flipkart Axis", kind: .creditCard)

    private func hear(_ general: String, _ named: String? = nil) -> ParsedEntry {
        EntryParser(accounts: [sbi, card], categories: categories, merchantRules: [], defaultAccount: sbi, savedShops: [])
            .parse(hypotheses: [general] + (named.map { [$0] } ?? []), spoken: true)
    }

    private func asks(_ e: ParsedEntry) -> Bool { if case .review = e.disposition { true } else { false } }

    @Test("they hear different money: it asks", arguments: [
        ("Lunch 220 at Mayur Club.", "Lunch 228 May club"), ("T 15 and Samosa 13.", "T5 Samosa 30"), ("X 90 and curve 35", "X 19 and code 35"),
    ])
    func disagree(general: String, named: String) { #expect(asks(hear(general, named))) }

    @Test("they agree on the money: it is saved", arguments: [
        ("Milk 60 and bread 40", "Milk 60 bread, 40", 100.0), ("Spent 1250 on groceries at D Mart.", "Spend 1250 on grocery at DMart", 1250),
        ("Auto 80?", "Auto 80", 80), ("Paid 350 for haircut.", "Pay 350 for haircut", 350), ("Medicine 415 from Apollo.", "Medicine 415 from Apollo", 415),
        ("Vegetables 170 yesterday?", "Vegetables, 170 yesterday", 170), ("Recharge 299.", "Recharge 299", 299),
    ])
    func agree(general: String, named: String, total: Double) {
        let read = hear(general, named)
        #expect(!asks(read) && read.drafts.reduce(0) { $0 + $1.amount.value } == total)
    }

    @Test("a card or shop only the second one got right is taken over")
    func names() {
        let petrol = hear("Petrol 500 using SPI.", "Petrol 500 using SBI")
        #expect(petrol.drafts.first?.account.confidence == .high && petrol.drafts.first?.items.map(\.name) == ["petrol"])
        let dinner = hear("Dinner 850 at Paradise using Great Card.", "Dinner 850 at Paradise using credit Card")
        #expect(dinner.drafts.first?.account.value === card && !asks(dinner))
        #expect(hear("Biryani 280 from Sugi.", "Biriyani 280 from Swiggy").drafts.first?.merchant.value == "Swiggy")
    }

    @Test("the second one lost part of the entry at a pause: no question, and the card is still taken")
    func lostPart() {
        let read = hear("Petrol 500 using SPI, milk 60.", "Petrol 500 using SBI")
        #expect(!asks(read) && read.drafts.map(\.amount.value) == [500, 60])
        #expect(read.drafts.first?.account.value === sbi && read.drafts.first?.items.map(\.name) == ["petrol"])
        #expect(asks(hear("Petrol 500 using SBI", "Petrol 500 using SBI milk 60")))
    }

    @Test("the text shown has the names it was read with")
    func shownText() {
        let reading = ExpenseInterpreter(accounts: [sbi], categories: categories, merchantRules: [], defaultAccount: nil, savedShops: ["mayur club"])
            .read("Lunch 220 at Myer Club. Petrol 500 using SPI, milk 60.", alternatives: ["Lunch 220 at Mayur club petrol 500 using SBI milk 60"], spoken: true)
        #expect(reading.text == "Lunch 220 at Mayur Club. Petrol 500 using SBI, milk 60.")
        #expect(reading.drafts.first?.merchant == "Mayur Club")
    }

    @Test("a shop that shares its name with a card is still a shop")
    func shopLikeCard() {
        let mayur = Account(name: "Mayur Card", kind: .wallet)
        let read = EntryParser(accounts: [sbi, mayur], categories: categories, merchantRules: [], defaultAccount: sbi, savedShops: []).parse("lunch 220 at Mayur club")
        #expect(read.drafts.first?.merchant.value == "Mayur Club" && read.drafts.first?.items.map(\.name) == ["lunch"])
    }

    @Test("quote marks from pasted text don't stay in a shop's name")
    func cleanName() { #expect(UserLearningEngine.cleanName("mayur club”,") == "mayur club") }

    @Test("a known shop that sounds different is not taken")
    func otherShop() { #expect(hear("Lunch 280 from Ravi", "Lunch 280 from Rapido").drafts.first?.merchant.value == "Ravi") }

    @Test("a small word that became the last digit", arguments: [("554 shoes repair.", 554.0, 550.0), ("Lunch 228 May club", 228, 220)])
    func swallowed(text: String, shown: Double, other: Double) {
        let draft = hear(text, text).drafts.first
        #expect(draft?.amount.value == shown && draft?.amountChoices == [other] && draft?.amount.question != nil)
    }

    @Test("ordinary figures that end in 4 or 8 don't ask", arguments: [
        "bread 44", "milk 68 bread 40", "petrol 508 using SBI", "554 for shoes", "lunch 228 at Mayur club", "28 rupees chai",
    ])
    func ordinary(text: String) { #expect(!asks(hear(text))) }

    @Test("typed text is taken as written")
    func typed() {
        let parser = EntryParser(accounts: [], categories: categories, merchantRules: [], defaultAccount: nil, savedShops: [])
        #expect(!asks(parser.parse("554 shoes repair")))
    }
}
