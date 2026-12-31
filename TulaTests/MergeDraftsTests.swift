import Foundation
import Testing
@testable import Tula

@MainActor @Suite("Merging expenses before saving")
struct MergeDraftsTests {
    private let accounts = [Account(name: "Savings", kind: .bank), Account(name: "Cash", kind: .cash)]
    private let categories = SeedData.defaultCategories.map { Category(name: $0.name, iconKey: $0.icon, colorHex: $0.color) }

    private var interpreter: ExpenseInterpreter {
        ExpenseInterpreter(accounts: accounts, categories: categories, merchantRules: [], defaultAccount: accounts[0], savedShops: [])
    }

    private func draft(_ text: String) throws -> ExpenseDraft { try #require(interpreter.read(text).drafts.first) }

    @Test("the amounts are added and each expense becomes a priced item")
    func adds() throws {
        let one = try draft("milk 60").merged(with: draft("bread 40"), interpreter: interpreter)
        #expect(one.amount == 100)
        #expect(one.items.map(\.name) == ["milk", "bread"])
        #expect(one.items.map(\.linePrice) == [60, 40])
        #expect(one.category?.name == "Groceries")
        #expect(one.question == nil)
    }

    @Test("a list keeps its own prices")
    func keepsPrices() throws {
        let dinner = try draft("900 meal with 400 biryani and 300 starters")
        let one = dinner.merged(with: try draft("tea 50"), interpreter: interpreter)
        #expect(one.amount == 950)
        #expect(one.items.map(\.linePrice) == [nil, 400, 300, 50])
    }

    @Test("the only shop is kept, and of two shops the first is marked for a look")
    func shops() throws {
        let plain = try draft("milk 60"), udupi = try draft("tea 20 at Udupi"), lakshmi = try draft("dosa 80 at Lakshmi")
        #expect(plain.merged(with: udupi, interpreter: interpreter).merchant == "Udupi")
        let both = udupi.merged(with: lakshmi, interpreter: interpreter)
        #expect(both.merchant == "Udupi")
        #expect(both.confidence.merchant == .medium)
    }

    @Test("an account that was said beats the usual one")
    func account() throws {
        let one = try draft("milk 60").merged(with: draft("bread 40 cash"), interpreter: interpreter)
        #expect(one.account?.name == "Cash")
    }

    @Test("an unanswered question stays, and its answers are for the whole")
    func question() throws {
        let party = try draft("Spent 1200 for dinner of which 600 for meals, 200 for drinks, 300 for mojito, 200 for tip")
        let one = party.merged(with: try draft("tea 50"), interpreter: interpreter)
        #expect(one.amount == 1250)
        #expect(one.question != nil)
        #expect(one.amountChoices == [1350])
    }

    @Test("two doubtful amounts: every total is offered, and no price is made up")
    func twoQuestions() throws {
        var milk = try draft("milk 60"), tea = try draft("tea 15")
        (milk.question, milk.amountChoices) = ("60 or 16?", [16])
        (tea.question, tea.amountChoices) = ("15 or 50?", [50])
        let one = milk.merged(with: tea, interpreter: interpreter)
        #expect(one.question == "60 or 16? 15 or 50?")
        #expect(one.amountChoices == [110, 31, 66])
        #expect(one.items.allSatisfy { $0.linePrice == nil })
    }

    @Test("two days ask which one, and choosing a date answers it")
    func days() throws {
        var one = try draft("tea 20").merged(with: draft("chips 60 yesterday"), interpreter: interpreter)
        #expect(one.amount == 80 && one.question != nil)
        one.settle(amount: 85)
        #expect(one.question != nil)
        one.answer(.date)
        #expect(one.question == nil)
    }

    @Test("the account and the day are both asked, whatever is answered first")
    func accountAndDay() throws {
        let tea = try draft("tea 20").merged(with: draft("chips 60 yesterday"), interpreter: interpreter)
        var one = tea.merged(with: try draft("milk 60 using canara"), interpreter: interpreter)
        one.answer(.date)
        #expect(one.question?.localizedCaseInsensitiveContains("canara") == true)
        one.settle(amount: 150)
        #expect(one.question?.localizedCaseInsensitiveContains("canara") == true)
        one.answer(.account)
        #expect(one.question == nil)
    }

    @Test("editing the items doesn't answer a question about the account")
    func itemsAndAccount() throws {
        var party = try draft("Spent 1200 for dinner of which 600 for meals, 200 for drinks, 300 for mojito, 200 for tip using canara")
        var items = party.items
        items[1].linePrice = 500
        party.replaceItems(items, interpreter: interpreter)
        #expect(party.question?.localizedCaseInsensitiveContains("canara") == true)
        #expect(party.amount == 1200)
    }

    @Test("a new amount doesn't answer a question about the account")
    func accountQuestion() throws {
        var milk = try draft("milk 60 using canara")
        #expect(milk.question != nil)
        milk.settle(amount: 65)
        #expect(milk.question != nil)
        milk.answer(.account)
        #expect(milk.question == nil)
    }

    @Test("a category the person picked is kept")
    func picked() throws {
        var milk = try draft("milk 60")
        let shopping = try #require(categories.first { $0.name == "Shopping" })
        milk.pick(shopping)
        #expect(try draft("bread 40").merged(with: milk, interpreter: interpreter).category === shopping)
    }

    @Test("the amount follows edited items only while they explain it")
    func editedItems() throws {
        var one = try draft("milk 60").merged(with: draft("bread 40"), interpreter: interpreter)
        one.replaceItems(one.items + [ItemDraft(name: "eggs", linePrice: 50)], interpreter: interpreter)
        #expect(one.amount == 150)

        var petrol = try draft("petrol 500")
        petrol.replaceItems([ItemDraft(name: "petrol", linePrice: 450)], interpreter: interpreter)
        #expect(petrol.amount == 500)
    }

    @Test("correcting the items settles the question about their sum")
    func settles() throws {
        var party = try draft("Spent 1200 for dinner of which 600 for meals, 200 for drinks, 300 for mojito, 200 for tip")
        var items = party.items
        items[1].linePrice = 500
        party.replaceItems(items, interpreter: interpreter)
        #expect(party.amount == 1200)
        #expect(party.question == nil)
        #expect(party.amountChoices.isEmpty)
    }
}
