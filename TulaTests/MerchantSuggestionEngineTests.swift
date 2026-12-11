import Foundation
import Testing
@testable import Tula

@MainActor
@Suite("MerchantSuggestionEngine")
struct MerchantSuggestionEngineTests {

    private let calendar = TestCalendar.utc
    /// Fixed "now" for every case in this suite (midday, so every entry
    /// below sits in the same time-of-day bucket unless stated).
    private let now = TestCalendar.day(2026, 12, 10)

    private let food = UUID()
    private let groceries = UUID()
    private let transport = UUID()
    private let card = UUID()
    private let cash = UUID()

    private func daysAgo(_ days: Int) -> Date {
        calendar.date(byAdding: .day, value: -days, to: now) ?? now
    }

    private func entry(
        _ merchant: String,
        daysAgo days: Int = 1,
        amount: Double = 100,
        category: UUID? = nil,
        account: UUID? = nil,
        note: String? = nil
    ) -> MerchantSuggestionEngine.HistoryEntry {
        MerchantSuggestionEngine.HistoryEntry(
            merchant: merchant,
            categoryID: category,
            accountID: account,
            amount: amount,
            date: daysAgo(days),
            note: note
        )
    }

    private func engine(
        _ history: [MerchantSuggestionEngine.HistoryEntry],
        rules: [MerchantSuggestionEngine.RuleEntry] = []
    ) -> MerchantSuggestionEngine {
        MerchantSuggestionEngine(history: history, rules: rules, now: now, calendar: calendar)
    }

    // MARK: - Canonicalisation

    @Test("should merge case, spacing and punctuation variants into one merchant")
    func mergesSpellingVariants() {
        let sut = engine([
            entry("Swiggy", daysAgo: 1),
            entry("Swiggy", daysAgo: 2),
            entry("SWIGGY", daysAgo: 3),
            entry("swiggy ", daysAgo: 4),
            entry("  Swiggy.", daysAgo: 5),
        ])

        #expect(sut.profiles.count == 1)
        let profile = sut.profiles.first
        #expect(profile?.visitCount == 5)
        #expect(profile?.displayName == "Swiggy")
    }

    @Test("should strip bank-alert noise without losing the merchant name")
    func stripsBankAlertNoise() {
        #expect(MerchantSuggestionEngine.canonicalKey("UPI-SWIGGY-4821093371") == "swiggy")
        #expect(MerchantSuggestionEngine.canonicalKey("swiggy@ybl") == "swiggy")
        #expect(MerchantSuggestionEngine.canonicalKey("VPA swiggy@axisbank") == "swiggy")
        #expect(MerchantSuggestionEngine.canonicalKey("Swiggy Pvt Ltd") == "swiggy")
        #expect(MerchantSuggestionEngine.canonicalKey("Café Coffee Day") == "cafecoffeeday")
        #expect(MerchantSuggestionEngine.canonicalKey("D-Mart") == MerchantSuggestionEngine.canonicalKey("DMart"))
        #expect(MerchantSuggestionEngine.canonicalKey("Levi's") == MerchantSuggestionEngine.canonicalKey("Levis"))
    }

    @Test("should keep short numbers and lone noise words that are part of a name")
    func conservativeNoiseStripping() {
        #expect(MerchantSuggestionEngine.canonicalKey("Cafe 1947") == "cafe1947")
        #expect(MerchantSuggestionEngine.canonicalKey("7 Eleven") == "7eleven")
        #expect(MerchantSuggestionEngine.canonicalKey("UPI") == "upi")
        #expect(MerchantSuggestionEngine.canonicalKey("  ...  ") == "")
    }

    @Test("should prefer a clean spelling over a raw bank-alert spelling for display")
    func displayPrefersCleanSpelling() {
        let sut = engine([
            entry("UPI-SWIGGY-4821093371", daysAgo: 1),
            entry("UPI-SWIGGY-4821093371", daysAgo: 2),
            entry("Swiggy", daysAgo: 3),
        ])

        #expect(sut.profiles.count == 1)
        #expect(sut.profiles.first?.displayName == "Swiggy")
    }

    // MARK: - Prefix matching

    @Test("should match a prefix of any word, ranking start-of-name matches first")
    func prefixOnAnyWord() {
        let sut = engine([
            entry("Swiggy Instamart", daysAgo: 1),
            entry("Instamart", daysAgo: 20),
            entry("Zomato", daysAgo: 1),
        ])

        let names = sut.suggestions(matching: "insta", amount: nil).map(\.displayName)

        // "Instamart" starts with the text, so it outranks the fresher
        // "Swiggy Instamart" that only matches on its second word.
        #expect(names == ["Instamart", "Swiggy Instamart"])
    }

    @Test("should ignore case and accents in the typed text")
    func typedTextIsCanonicalised() {
        let sut = engine([entry("Café Coffee Day")])

        #expect(sut.suggestions(matching: "CAFE", amount: nil).map(\.displayName) == ["Café Coffee Day"])
        #expect(sut.suggestions(matching: "coffee d", amount: nil).map(\.displayName) == ["Café Coffee Day"])
    }

    @Test("should return nothing when no merchant matches the typed text")
    func noMatch() {
        let sut = engine([entry("Swiggy"), entry("Zomato")])

        #expect(sut.suggestions(matching: "xyz", amount: nil).isEmpty)
    }

    @Test("should cap results at the requested limit")
    func respectsLimit() {
        let sut = engine((1...10).map { entry("Shop \($0)", daysAgo: $0) })

        #expect(sut.suggestions(matching: "shop", amount: nil).count == MerchantSuggestionEngine.defaultLimit)
        #expect(sut.suggestions(matching: "shop", amount: nil, limit: 2).count == 2)
    }

    // MARK: - Frecency

    @Test("should rank recent visits above an equal number of old visits")
    func frecencyFavoursRecency() {
        let sut = engine([
            entry("Old Haunt", daysAgo: 120),
            entry("Old Haunt", daysAgo: 121),
            entry("New Place", daysAgo: 1),
            entry("New Place", daysAgo: 2),
        ])

        let names = sut.suggestions(matching: "", amount: nil).map(\.displayName)

        #expect(names == ["New Place", "Old Haunt"])
    }

    @Test("should let frequency outweigh a single slightly fresher visit")
    func frecencyFavoursFrequency() {
        let regular = (1...6).map { entry("Mayur Mess", daysAgo: $0 + 1) }
        let sut = engine(regular + [entry("Mall Food Court", daysAgo: 0)])

        #expect(sut.suggestions(matching: "m", amount: nil).first?.displayName == "Mayur Mess")
    }

    // MARK: - Amount

    @Test("should put merchants paid this exact amount first when nothing is typed")
    func exactAmountFirst() {
        let sut = engine([
            entry("Swiggy", daysAgo: 1, amount: 120),
            entry("Swiggy", daysAgo: 2, amount: 120),
            entry("Swiggy", daysAgo: 3, amount: 120),
            entry("Barber", daysAgo: 40, amount: 350, note: "Haircut"),
        ])

        let results = sut.suggestions(matching: "", amount: 350)

        #expect(results.map(\.displayName) == ["Barber", "Swiggy"])
        #expect(results.first?.isExactAmountMatch == true)
        #expect(results.first?.note == "Haircut")
        #expect(results.last?.isExactAmountMatch == false)
        #expect(results.last?.note == nil)
    }

    @Test("should boost an exact-amount merchant among equally good text matches")
    func amountBoostsTextMatches() {
        let sut = engine([
            entry("Starbucks", daysAgo: 1, amount: 400),
            entry("Starbucks", daysAgo: 2, amount: 400),
            entry("Star Bazaar", daysAgo: 30, amount: 250),
        ])

        #expect(sut.suggestions(matching: "star", amount: nil).first?.displayName == "Starbucks")
        #expect(sut.suggestions(matching: "star", amount: 250).first?.displayName == "Star Bazaar")
    }

    @Test("should report typical amounts most common first")
    func typicalAmounts() {
        let sut = engine([
            entry("Auto", daysAgo: 1, amount: 50),
            entry("Auto", daysAgo: 2, amount: 80),
            entry("Auto", daysAgo: 3, amount: 80),
        ])

        #expect(sut.profile(forMerchant: "auto")?.typicalAmounts == [80, 50])
    }

    // MARK: - Category and account

    @Test("should use the most-used category, breaking ties by recency")
    func modeCategory() {
        let sut = engine([
            entry("BigBasket", daysAgo: 1, category: groceries),
            entry("BigBasket", daysAgo: 2, category: food),
            entry("BigBasket", daysAgo: 3, category: food),
            entry("BigBasket", daysAgo: 4, category: nil),
            entry("Corner Store", daysAgo: 5, category: food),
            entry("Corner Store", daysAgo: 1, category: groceries),
        ])

        #expect(sut.suggestions(matching: "bigb", amount: nil).first?.categoryID == food)
        #expect(sut.suggestions(matching: "bigb", amount: nil).first?.categorySource == .history)
        // 1–1 tie: the more recent visit wins.
        #expect(sut.profile(forMerchant: "corner store")?.modeCategoryID == groceries)
    }

    @Test("should prefer a matching merchant rule over the history category")
    func ruleBeatsHistory() {
        let rules = [MerchantSuggestionEngine.RuleEntry(pattern: "swiggy", categoryID: food, isUserDefined: false)]
        let sut = engine(
            [entry("Swiggy", daysAgo: 1, category: groceries), entry("Swiggy", daysAgo: 2, category: groceries)],
            rules: rules
        )

        let suggestion = sut.suggestions(matching: "swi", amount: nil).first

        #expect(suggestion?.categoryID == food)
        #expect(suggestion?.categorySource == .rule)
    }

    @Test("should prefer a user rule over a shipped default rule")
    func userRuleBeatsDefault() {
        let rules = [
            MerchantSuggestionEngine.RuleEntry(pattern: "uber", categoryID: transport, isUserDefined: false),
            MerchantSuggestionEngine.RuleEntry(pattern: "uber eats", categoryID: food, isUserDefined: true),
        ]
        let sut = engine([entry("Uber Eats")], rules: rules)

        #expect(sut.suggestions(matching: "uber", amount: nil).first?.categoryID == food)
        #expect(sut.predictedCategoryID(forMerchant: "Uber Eats") == food)
        #expect(sut.predictedCategoryID(forMerchant: "Uber") == transport)
    }

    @Test("should skip rules without a category and fall back to history")
    func ruleWithoutCategoryIsIgnored() {
        let rules = [MerchantSuggestionEngine.RuleEntry(pattern: "dmart", categoryID: nil, isUserDefined: true)]
        let sut = engine([entry("DMart", category: groceries)], rules: rules)

        #expect(sut.predictedCategoryID(forMerchant: "dmart") == groceries)
        #expect(sut.predictedCategoryID(forMerchant: "unknown shop") == nil)
    }

    @Test("should suggest the most-used account")
    func modeAccount() {
        let sut = engine([
            entry("Petrol Pump", daysAgo: 1, account: cash),
            entry("Petrol Pump", daysAgo: 2, account: card),
            entry("Petrol Pump", daysAgo: 3, account: card),
        ])

        #expect(sut.suggestions(matching: "petrol", amount: nil).first?.accountID == card)
    }

    // MARK: - Identity

    @Test("should use the canonical key as a stable suggestion id")
    func stableIDs() {
        let sut = engine([entry("Swiggy"), entry("SWIGGY ")])

        let byText = sut.suggestions(matching: "sw", amount: nil).first?.id
        let byAmount = sut.suggestions(matching: "", amount: 100).first?.id

        #expect(byText == "swiggy")
        #expect(byAmount == "swiggy")
    }
}
