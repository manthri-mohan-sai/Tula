import Foundation
import SwiftData
import Testing
@testable import Tula

@MainActor
@Suite("Share sheet: text")
struct SharedTextReviewTests {
    private let container: ModelContainer
    private let now = Date(timeIntervalSince1970: 1_798_696_800)

    init() throws {
        container = try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        for category in SeedData.defaultCategories { context.insert(Category(name: category.name, iconKey: category.icon, colorHex: category.color)) }
        context.insert(Account(name: "HDFC Bank", kind: .bank))
        try context.save()
    }

    private func review(_ text: String) -> SharedTextReview { SharedTextReview(text: text, context: ModelContext(container), now: now) }
    private var saved: [Expense] { get throws { try ModelContext(container).fetch(FetchDescriptor<Expense>()) } }

    @Test("every expense is listed, one can be removed, and one save takes the rest")
    func several() throws {
        let review = review("paid the plumber 800 and bought a tap for 350 from sri lakshmi hardware")
        #expect(review.rows.map(\.draft.amount) == [800, 350])
        #expect(review.readyTotal == 1150)
        review.remove(review.rows[1].id)
        try review.saveReady()
        #expect(try saved.map(\.amount) == [800])
        #expect(review.rows.isEmpty)
    }

    @Test("one in doubt stays behind until it is confirmed")
    func doubt() throws {
        let review = review("Airtel bill for 9876543210: Current charges ₹499, GST ₹89.82, Amount due ₹588.82 by 12 Jan.")
        #expect(review.rows.count == 1)
        #expect(review.ready.isEmpty && review.waitingCount == 1)
        try review.saveReady()
        #expect(try saved.isEmpty)
        review.confirm(review.rows[0].id)
        try review.saveReady()
        #expect(try saved.map(\.amount) == [588.82])
    }

    @Test("no clear amount: nothing is filled in until the person picks one, and the pick is on record")
    func picking() throws {
        let review = review("Flipkart: your order for a rice cooker (OD33129876) worth Rs.1899 is confirmed. You saved Rs.901")
        let row = try #require(review.rows.first)
        #expect(row.draft.amount == 0 && row.draft.amountChoices == [1899] && !row.isReady)
        review.setAmount(1899, for: row.id)
        #expect(review.rows[0].isReady)
        try review.saveReady()
        #expect(try saved.first?.amountSource == "document.typed.changed")
    }

    @Test("correcting the amount doesn't answer a different question")
    func otherQuestion() throws {
        let review = review("CRED: payment of ₹15,240 towards your HDFC credit card ending 1120 was successful. Ref CR8812")
        review.setAmount(15_000, for: review.rows[0].id)
        #expect(!review.rows[0].isReady)
    }

    @Test("sharing the same message twice asks, and each expense on its own")
    func twice() throws {
        let text = "paid the plumber 800 and bought a tap for 350 from sri lakshmi hardware"
        let first = review(text)
        first.remove(first.rows[1].id)
        try first.saveReady()
        let second = review(text)
        #expect(second.rows.map(\.isReady) == [false, true])
        second.confirm(second.rows[0].id)
        #expect(second.rows[0].isReady)
    }

    @Test("a payment with the same bank reference is recognised in other words")
    func sameReference() throws {
        try review("Rs.450.00 debited from A/c XX1234 to SWIGGY. UPI Ref 556677889900").saveReady()
        #expect(try saved.count == 1)
        #expect(review("Paid Rs.450 to Swiggy. UPI Ref 556677889900").ready.isEmpty)
        #expect(!review("Paid Rs.450 to Swiggy. UPI Ref 112233445566").ready.isEmpty)
    }

    @Test("an offer has nothing to save, but can still be added by hand; an unreadable payment starts that way")
    func byHand() {
        let offer = review("MEGA SALE! Flat 60% off. Shirts from ₹399. Use code NEW200. Shop now!")
        #expect(offer.rows.isEmpty && offer.notice != nil)
        offer.addByHand()
        offer.setAmount(399, for: offer.rows[0].id)
        #expect(offer.ready.count == 1)
        let unread = review("Your a/c XX4471 was debited. Ref 636512998712. Call us if this wasn't you")
        #expect(unread.rows.count == 1 && unread.ready.isEmpty && unread.notice != nil)
    }

    @Test("added anyway, it starts from what the message says, and waits for a yes")
    func anyway() throws {
        let one = review("Your Zomato order #7712 was cancelled by the restaurant. ₹412 will be refunded to your original payment method.")
        #expect(one.rows.isEmpty)
        one.addAnyway()
        #expect(one.rows[0].draft.amount == 412 && one.rows[0].draft.merchant == "Zomato" && one.ready.isEmpty && one.notice == nil)
        one.confirm(one.rows[0].id)
        #expect(one.ready.count == 1)

        let several = review("Estimate for painting 2BHK: labour ₹18,000, material ₹22,500, total ₹40,500. Work starts after confirmation.")
        several.addAnyway()
        #expect(several.rows[0].draft.amount == 0 && several.rows[0].draft.amountChoices.contains(40_500) && several.ready.isEmpty)

        let none = review("see you at the party")
        none.addAnyway()
        #expect(none.rows[0].draft.amount == 0 && none.rows[0].question != nil)
    }

    @Test("a link has no amount in it")
    func link() { #expect(review("https://shop.example/item/7781?price=499").rows.isEmpty) }

    @Test("AI can only offer one of the message's figures, and nothing is saved until it is picked")
    func suggestion() async throws {
        let text = "Flipkart: your order for a rice cooker (OD33129876) worth Rs.1899 is confirmed. You saved Rs.901"
        let review = review(text)
        await review.suggestAmount { _ in 5000 }
        #expect(review.rows[0].suggested == nil)
        await review.suggestAmount { _ in 1899 }
        #expect(review.rows[0].suggested == 1899 && review.rows[0].draft.amount == 0 && review.ready.isEmpty)
        review.setAmount(1899, for: review.rows[0].id)
        try review.saveReady()
        #expect(try saved.first?.amountSource == "document.ai")
    }

    @Test("an answer that comes after the person has typed is dropped, and a clear amount is never asked about")
    func lateSuggestion() async {
        let typed = review("Flipkart: your order for a rice cooker (OD33129876) worth Rs.1899 is confirmed. You saved Rs.901")
        await typed.suggestAmount { _ in
            typed.setAmount(1700, for: typed.rows[0].id)
            return 1899
        }
        #expect(typed.rows[0].draft.amount == 1700 && typed.rows[0].isReady)
        var asked = false
        for text in ["Order #7781 Amount paid: ₹499", "Your a/c XX4471 was debited. Ref 636512998712", "bought milk"] {
            await review(text).suggestAmount { _ in asked = true; return nil }
        }
        #expect(!asked)
    }

    @Test("amounts said in words can be shared too; text without any has nothing to add")
    func inWords() {
        #expect(review("paid two hundred for milk").ready.map(\.draft.amount) == [200])
        #expect(review("see you at the party").rows.isEmpty)
    }

    @Test("the message is kept with the expense")
    func original() throws {
        try review("450 at Swiggy").saveReady()
        #expect(try saved.first?.rawInput == "450 at Swiggy")
        #expect(try saved.first?.amountSource == "words.spoken")
    }
}
