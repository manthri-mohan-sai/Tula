import Foundation
import Testing
@testable import Tula

/// A corrected sentence may fix words. It must never change money.
@MainActor
@Suite("Misheard entries")
struct EntryRepairTests {
    private let cash = Account(name: "Cash", kind: .cash)
    private let sbi = Account(name: "SBI", kind: .bank)
    private let hdfc = Account(name: "HDFC Bank", kind: .bank)
    private let categories = SeedData.defaultCategories.map { Category(name: $0.name, iconKey: $0.icon, colorHex: $0.color) }
    private let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 16, minute: 30))!

    private var interpreter: ExpenseInterpreter {
        ExpenseInterpreter(accounts: [cash, sbi, hdfc], categories: categories, merchantRules: [], defaultAccount: hdfc, referenceDate: now)
    }
    private func repaired(_ heard: String, _ fixed: String) -> ExpenseReading? {
        interpreter.repaired(fixed, for: heard, interpreter.read(heard))
    }

    @Test("asks only about things nobody sells", arguments: [
        ("spent 47 on 6 aches at Vijaya Super Market using SBI", 1), ("milk 60 bread 40", 0), ("swiggy 450", 0), ("petrol 500", 0),
        ("spent 47 on 6x at Vijaya Super Market", 1), ("6 aches 47 and milk 30", 1),
    ] as [(String, Int)])
    func unknownItems(text: String, count: Int) {
        #expect(interpreter.unknownItems(in: interpreter.read(text)).count == count)
    }

    @Test("a better word is taken, and the entry keeps what was heard")
    func takesFix() throws {
        let heard = "spent 47 on 6 aches at Vijaya Super Market using SBI"
        let fixed = try #require(repaired(heard, "spent 47 on 6 eggs at Vijaya Super Market using SBI"))
        #expect(fixed.drafts.first?.items.first?.name == "eggs")
        #expect(fixed.drafts.first?.items.first?.quantity == 6)
        #expect(fixed.drafts.first?.amount == 47)
        #expect(fixed.drafts.first?.account === sbi)
        #expect(fixed.drafts.first?.category?.name == "Groceries")
        #expect(fixed.drafts.first?.rawInput == heard)
        #expect(repaired("spent 47 on six aches", "spent 47 on 6 eggs") != nil)
    }

    @Test("a changed figure, day, account, item count or sentence is thrown away", arguments: [
        "spent 74 on 6 eggs using SBI", "spent 47 on 12 eggs using SBI", "spent 47 on eggs using SBI", "spent 47 on 6 eggs using HDFC",
        "spent 47 on 6 eggs using SBI yesterday", "spent 47 on 6 eggs and 2 milk using SBI", "spent 47 on 6 eggs milk bread butter curd using SBI",
        "Sure! Here is the corrected sentence: 47 6 eggs", "spent 47 on 6 ashes using SBI", "", "spent 47 on 6 aches using SBI",
    ])
    func refuses(text: String) { #expect(repaired("spent 47 on 6 aches using SBI", text) == nil) }

    @Test("a fix for an item never renames the shop")
    func shopStays() {
        #expect(repaired("pioneer 180 at Pioneer Stores", "paneer 180 at Paneer Stores") == nil)
        #expect(repaired("pioneer 180 at DMart", "paneer 180 at DMart")?.drafts.first?.merchant == "Dmart")
    }

    @Test("a saved fix is reused without asking, and an odd word that was right is left alone")
    func remembers() throws {
        let suite = "EntryRepairTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let memory = EntryRepairMemory(defaults: defaults)

        #expect(memory.fix("12 aches 90") == nil)
        memory.learn(heard: "spent 47 on 6 aches at DMart", fixed: "spent 47 on 6 eggs at DMart")
        #expect(memory.fix("12 aches 90") == "12 eggs 90")
        #expect(memory.fix("headaches 90") == nil)
        // Figures and one-letter words are never remembered.
        memory.learn(heard: "tea 15", fixed: "tea 50")
        memory.learn(heard: "6x 47", fixed: "6 eggs 47")
        #expect(memory.fix("tea 15") == nil)
        #expect(memory.fix("x 47") == nil)

        memory.markFine(["puja samagri"])
        #expect(memory.isFine("puja samagri"))
        #expect(!memory.isFine("aches"))
    }
}
