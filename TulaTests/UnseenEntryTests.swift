import Foundation
import SwiftData
import Testing
@testable import Tula

/// Siri, the Watch and the Lock Screen reply: nobody sees these before they are saved.
@MainActor
@Suite("Logged unseen")
struct UnseenEntryTests {
    private let context: ModelContext
    private let account = Account(name: "HDFC Bank", kind: .bank)

    init() throws {
        context = ModelContext(try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        for category in SeedData.defaultCategories { context.insert(Category(name: category.name, iconKey: category.icon, colorHex: category.color)) }
        context.insert(account)
        try context.save()
    }

    private func read(_ text: String, category: Tula.Category? = nil, saidAt: Date = .now) -> UnseenEntry? {
        guard case .expenses(let entry) = UnseenEntry.read(text, account: account, category: category, saidAt: saidAt, in: context) else { return nil }
        return entry
    }

    @Test("someone's own words are read as that, whatever they look like", arguments: [
        ("two fifty for chai", [250]), ("dhai sau ka dosa", [250]), ("electricity bill 1840", [1840]), ("lunch 250 and auto 80", [250, 80]),
        ("milk 60 bread 40 total 100", [100]),
    ] as [(String, [Double])])
    func ownWords(text: String, amounts: [Double]) throws {
        let entry = try #require(read(text))
        #expect(entry.drafts.map(\.amount) == amounts)
        #expect(entry.question == nil)
    }

    @Test("a shop's message passed on by a shortcut is not saved unseen unless both readings agree", arguments: [
        "Tata 1mg: Order PO612-887 confirmed. Telma 40 (30 tabs) and Shelcal 500. MRP 512, you pay 431.",
        "Get a Pixel 9 at just Rs 49,999 with bank offers. Limited stock!",
    ])
    func messages(text: String) throws {
        let entry = try #require(read(text))
        #expect(entry.question != nil)
    }

    @Test("a card's last digits are never an amount")
    func cardDigits() throws {
        let reading = TextReader(interpreter: ExpenseInterpreter(accounts: [account], categories: [], merchantRules: [], defaultAccount: account))
            .readOwnWords("1200 at Croma card ending 4321")
        #expect(reading.drafts.map(\.amount) == [1200])
        #expect(reading.drafts.first?.question != nil)
    }

    @Test("said on the Watch yesterday, received today: it was spent yesterday")
    func saidEarlier() throws {
        let yesterday = Date.now.addingTimeInterval(-86_400)
        let entry = try #require(read("chai 20", saidAt: yesterday))
        #expect(entry.drafts.map(\.date) == [yesterday])
    }

    @Test("a category the person tapped beats the one the words suggest, and isn't asked about")
    func tappedCategory() throws {
        let travel = try #require(try context.fetch(FetchDescriptor<Tula.Category>()).first { $0.name == "Travel" })
        let entry = try #require(read("petrol 500", category: travel))
        let saved = entry.save(.watch, in: context)
        #expect(saved.map(\.category?.name) == ["Travel"])
        #expect(try context.fetch(FetchDescriptor<EnrichmentTask>()).isEmpty)
    }

    @Test("saving keeps the words and says where the amount came from")
    func saved() throws {
        let entry = try #require(read("450 at Swiggy"))
        let expense = try #require(entry.save(.siri, in: context).first)
        #expect(expense.rawInput == "450 at Swiggy")
        #expect(expense.amountSource == "words.spoken")
        #expect(expense.source == .siri)
    }

    @Test("nothing to log is said, not saved")
    func nothing() {
        guard case .other(_, let isLogged) = UnseenEntry.read("milk and bread", account: account, in: context) else { Issue.record("read as an expense"); return }
        #expect(!isLogged)
    }
}
