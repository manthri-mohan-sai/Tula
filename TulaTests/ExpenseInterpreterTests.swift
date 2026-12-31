import Foundation
import Testing
@testable import Tula

/// What the text and voice parser must never get wrong, plus the entries that must ask.
@MainActor
@Suite("Expense interpreter")
struct ExpenseInterpreterTests {
    private let cash = Account(name: "Cash", kind: .cash)
    private let hdfc = Account(name: "HDFC Bank", kind: .bank)
    private let axis = Account(name: "Axis Credit Card", kind: .creditCard)
    private let categories = SeedData.defaultCategories.map { Category(name: $0.name, iconKey: $0.icon, colorHex: $0.color) }
    /// Wednesday 30 December 2026, 16:30, in the device's own time zone, which the parser also uses.
    private let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 16, minute: 30))!

    private func read(_ text: String, alternatives: [String] = [], savedShops: [String] = []) -> ExpenseReading {
        ExpenseInterpreter(accounts: [cash, hdfc, axis], categories: categories, merchantRules: [], defaultAccount: hdfc, referenceDate: now, savedShops: savedShops)
            .read(text, alternatives: alternatives)
    }
    private func amounts(_ text: String) -> [Double] { read(text).drafts.map(\.amount) }

    @Test("one figure is read whole", arguments: [
        ("₹1,25,000 for laptop", 125_000), ("1,840.50 groceries", 1840.5), ("1.5 lakh rent", 150_000), ("5k for shoes", 5000),
        ("two fifty five for juice", 255), ("nine ninety nine for headphones", 999), ("one and a half lakh for gold", 150_000),
        ("100 rupees 50 paise for tea", 100.5), ("dedh sau rupaye chai", 150), ("dhai hazaar ka recharge", 2500),
        ("saade teen sau ka biryani", 350), ("Rs. 349 recharge", 349),
    ] as [(String, Double)])
    func wholeFigure(text: String, amount: Double) { #expect(amounts(text) == [amount]) }

    @Test("a count, weight, date or time is never the price", arguments: [
        ("3 coffees 450 at Starbucks", 450), ("bought 2 kg tomatoes for 80 rupees", 80), ("dinner at 9 pm 800", 800), ("3 days ago petrol 500", 500),
        ("amul butter 500 g 285", 285), ("prepaid 28 days 299", 299), ("iphone 15 cover 499", 499), ("lunch with 3 friends 1200", 1200),
    ] as [(String, Double)])
    func notThePrice(text: String, amount: Double) { #expect(amounts(text) == [amount]) }

    @Test("several expenses, with or without separators")
    func several() {
        #expect(amounts("milk 60 petrol 500 haircut 200") == [60, 500, 200])
        #expect(amounts("chai 20 aur auto 30") == [20, 30])
        #expect(amounts("auto 60, lunch 150 and chai 20") == [60, 150, 20])
        let two = read("500 petrol using Axis and 200 parking from cash").drafts
        #expect(two.map { $0.account?.name } == ["Axis Credit Card", "Cash"])
    }

    @Test("one shop with a list is one bill, each item with its own price")
    func bill() {
        let bill = read("idli 40 and dosa 60 at Udupi").drafts
        #expect(bill.count == 1)
        #expect(bill.first?.amount == 100)
        #expect(bill.first?.items.map(\.linePrice) == [40, 60])
        #expect(amounts("450 at DMart, milk 60, rice 390") == [450])
    }

    @Test("accounts match by name, never by the sound of an item or person")
    func accounts() {
        #expect(read("curd 40").drafts.first?.account === hdfc)
        #expect(read("paid 300 for cake").drafts.first?.account === hdfc)
        #expect(read("lunch 300 cash").drafts.first?.account === cash)
    }

    @Test("dates and times", arguments: [("uber 320 on 25th december", 25), ("lunch 300 yesterday", 29), ("rent 15000 on monday", 28), ("kal 300 ka khana", 29)])
    func dates(text: String, day: Int) {
        let draft = read(text).drafts.first
        #expect(draft.map { Calendar.current.component(.day, from: $0.date) } == day)
        #expect(read("chai 20 at 5 pm yesterday").drafts.first?.merchant == nil)
    }

    @Test("a clear entry has no question", arguments: ["chai 20", "450 at Swiggy", "petrol 500 using Axis", "milk 60 bread 40", "paid 2000 to Suresh"])
    func clear(text: String) { #expect(read(text).question == nil) }

    @Test("doubt, lending and income are never saved unseen", arguments: [
        "50 or 15 for tea", "between 200 and 300 for cab", "toll 85 twice", "dinner 900 split with Asha", "lent two thousand to Ravi",
        "got salary 60000", "transfer 5000 to savings", "withdrew 2000 from atm", "need to pay rent 12000",
    ])
    func asks(text: String) { #expect(read(text).question != nil) }

    @Test("a number in a shop's name is never money", arguments: [
        ("7-Eleven 250", 250, "7 Eleven"), ("seven eleven 250", 250, "7 Eleven"), ("snacks 180 at 7 Eleven", 180, "7 Eleven"), ("99 Pancakes 450", 450, "99 Pancakes"),
        ("340 at 24/7", 340, "24/7"), ("lunch 860 at 1947 restaurant", 860, "1947 Restaurant"), ("haircut 500 at Studio 11", 500, "Studio 11"),
        ("200 Parson's Cafe", 200, "Parson's Cafe"),
    ] as [(String, Double, String)])
    func numberedShops(text: String, amount: Double, shop: String) {
        #expect(amounts(text) == [amount])
        #expect(read(text).drafts.first?.merchant == shop)
    }

    @Test("who or what it was for is a note, not an item")
    func purpose() {
        let gift = read("gift for Sunitha 500").drafts.first
        #expect(gift?.items.map(\.name) == ["gift"])
        #expect(gift?.note == "For Sunitha")
        #expect(read("500 for petrol").drafts.first?.items.map(\.name) == ["petrol"])
    }

    @Test("items of one main category are one bill, without a shop")
    func oneCategory() {
        let reading = read("milk 60 bread 40 eggs 90")
        #expect(reading.drafts.map(\.amount) == [190])
        #expect(reading.drafts.first?.items.map(\.linePrice) == [60, 40, 90])
        #expect(reading.drafts.first?.category?.name == "Groceries")
        #expect(reading.question == nil)
        #expect(reading.alternative.map(\.amount) == [60, 40, 90])
        // Different subcategories of Groceries still go together.
        #expect(amounts("rice 300 milk 60 onions 40") == [400])
        #expect(amounts("sabzi 120 doodh 56 anda 84") == [260])
        #expect(amounts("milk 100 bread 40 eggs 60") == [200])
        // The parts already add up to the first figure: never the sum of everything.
        #expect(read("medical shop 415, dolo 35 cough syrup 380").drafts.first?.amount == 415)
    }

    @Test("and stay separate when they can't be one bill", arguments: [
        ("auto 60 lunch 150", 2), ("breakfast 80 lunch 150 dinner 200", 3), ("rent 12000 maid 2500", 2), ("milk 60 yesterday, bread 40 today", 2),
        ("milk 60 from cash and bread 40 using Axis", 2), ("milk 60 bread 40 petrol 500", 3),
    ] as [(String, Int)])
    func staySeparate(text: String, count: Int) { #expect(read(text).drafts.count == count) }

    @Test("a stated total with its shop at the end is one bill")
    func totalFirst() {
        let bill = read("total 300 idli 120 vada 180 at Udupi").drafts
        #expect(bill.map(\.amount) == [300])
        #expect(bill.first?.merchant == "Udupi")
    }

    @Test("a correction replaces the figure before it")
    func corrections() {
        #expect(amounts("350 swiggy no sorry 450") == [450])
        #expect(amounts("milk 60, bread 40 scratch that") == [60])
        #expect(amounts("milk 60 bread 40, no, bread 50") == [110])
        #expect(read("chai 20 no samosa 30").question != nil)
    }

    @Test("fifteen against fifty asks and offers both")
    func alternatives() {
        let reading = read("chai fifteen rupees", alternatives: ["chai fifty rupees"])
        #expect(reading.question != nil)
        #expect(reading.drafts.first?.amount == 15)
        #expect(reading.drafts.first?.amountChoices == [50])
        #expect(read("chai fifteen rupees", alternatives: ["chai 15 rupees"]).question == nil)
    }

    @Test("6x alone could be anything, so it stays as said", arguments: ["spent 47 on 6x at Vijaya Super Market using HDFC", "6 x 47", "6x yesterday 47", "6x and milk 47"])
    func loneCount(text: String) {
        let reading = read(text)
        #expect(reading.drafts.count == 1)
        #expect(reading.drafts.first?.amount == 47)
        #expect(reading.drafts.first?.items.first?.name == "6x")
        #expect(reading.drafts.first?.items.contains { $0.name.contains("egg") } == false)
    }

    @Test("money not spent yet is asked about, and \"I'll\" is not a shop", arguments: ["I'll pay 500 parso", "I’ll pay 500 kal", "we'll pay rent 5000 parso"])
    func notYet(text: String) {
        let reading = read(text)
        #expect(reading.question != nil)
        #expect(reading.drafts.first?.merchant == nil)
    }

    @Test("Parson's Cafe is a shop, not a day", arguments: ["50 at Parson's Cafe", "50 at Parsons Cafe yesterday"])
    func parson(text: String) {
        let draft = read(text).drafts.first
        #expect(draft?.merchant?.hasPrefix("Parson") == true)
        #expect(draft?.amount == 50)
    }

    @Test("\"7 items\" is how many, not how much", arguments: ["7 items, Rs 432", "7 items 432 at Blinkit"])
    func itemCount(text: String) { #expect(read(text).drafts.map(\.amount) == [432]) }

    @Test("rubai is rupees, not something bought")
    func rubai() {
        #expect(read("chai 50 rubai").drafts.first?.items.map(\.name) == ["chai"])
        #expect(read("50 rubai").drafts.first?.items.isEmpty == true)
    }

    @Test("a figure is needed: a count alone is not an amount", arguments: ["6x", "6x bread", "2x coffee at DMart", "12x dolls", "6x 500ml bottles"])
    func noAmount(text: String) { #expect(read(text).drafts.isEmpty) }

    @Test("a count stuck to its item, or written with an x", arguments: [
        ("spent 47 on 6eggs at Vijaya Super Market using HDFC", "eggs", 6), ("6 x milk 120", "milk", 6), ("6x dolls 200", "dolls", 6),
        ("six x bread 80", "bread", 6), ("6x bread 80", "bread", 6), ("6x 500ml bottles 120", "500ml bottles", 6), ("2dosas 120 at Udupi", "dosas", 2),
    ] as [(String, String, Double)])
    func gluedCounts(text: String, item: String, count: Double) {
        let entry = EntryParser(accounts: [cash, hdfc, axis], categories: categories, merchantRules: [], defaultAccount: hdfc, referenceDate: now, savedShops: []).parse(text)
        #expect(entry.drafts.count == 1)
        #expect(entry.drafts.first?.items.map(\.name) == [item])
        #expect(entry.drafts.first?.items.first?.quantity == count)
    }

    @Test("names that start with a number stay whole", arguments: ["7up 40", "3roses 120", "2bhk rent 20000"])
    func numberedNames(text: String) { #expect(read(text).drafts.count == 1 && read(text).question == nil) }

    @Test("the last word says what was bought, not the first one", arguments: [
        ("spent 1020 for BP and sugar medicines using HDFC", "Health", 1), ("sugar and BP tablets 300", "Health", 1), ("sugar medicines 500", "Health", 1),
        ("sugar test 250", "Health", 1), ("rice cooker 2500", "Shopping", 1), ("tea kettle 1500", "Shopping", 1),
        ("sugar 50", "Groceries", 1), ("sugar-free biscuits 90", "Groceries", 1), ("sugar medicine 220", "Health", 1), ("rice cooker 1899", "Shopping", 1), ("sugar and tea powder 200", "Groceries", 2), ("egg tray 180", "Groceries", 1), ("train ticket 620", "Transport", 1), ("rice bag 1500", "Groceries", 1), ("school bag 900", "Shopping", 1), ("chicken biryani 250", "Food", 1),
    ] as [(String, String, Int)])
    func compounds(text: String, category: String, items: Int) {
        let drafts = read(text).drafts
        #expect(drafts.count == 1)
        #expect(drafts.first?.category?.name == category)
        #expect(drafts.first?.items.count == items)
    }

    @Test("words that point to two categories offer both", arguments: [
        ("milk and medicines 400", ["Groceries", "Health"]), ("butter chicken 300", ["Groceries", "Food"]),
        ("milk 60", []), ("ginger tea 20", []), ("toor dal 180", []), ("milk and bread 90", []), ("chicken biryani 250", []), ("BP and sugar medicines 1020", []),
    ] as [(String, [String])])
    func categoryDoubt(text: String, choices: [String]) {
        let draft = read(text).drafts.first
        #expect(Set(draft?.categoryChoices.map(\.name) ?? []) == Set(choices))
        #expect((draft?.confidence.category == .low) == !choices.isEmpty)
        // Doubt about the category never stops a save.
        #expect(read(text).question == nil)
    }

    @Test("a category picked once for an item is used from then on")
    func rememberedItem() throws {
        let food = try #require(categories.first { $0.name == "Food" }), transport = try #require(categories.first { $0.name == "Transport" })
        let rules = [ItemRule(pattern: "butter chicken", categoryID: food.id, subcategory: nil), ItemRule(pattern: "engine oil", categoryID: transport.id, subcategory: nil),
                     ItemRule(pattern: "curd", categoryID: UUID(), subcategory: nil)]
        func draft(_ text: String) -> ExpenseDraft? {
            ExpenseInterpreter(accounts: [cash, hdfc, axis], categories: categories, merchantRules: [], defaultAccount: hdfc, itemRules: rules, referenceDate: now, savedShops: []).interpret(text).first
        }
        #expect(draft("butter chicken 300")?.category === food)
        #expect(draft("butter chicken 300")?.categoryChoices.isEmpty == true)
        #expect(draft("butter chicken 300")?.confidence.category == .high)
        #expect(draft("Engine Oil 600")?.category === transport)
        #expect(draft("coconut oil 200")?.category?.name == "Groceries")
        // The picked category is gone: back to the lists.
        #expect(draft("curd 40")?.category?.name == "Groceries")
    }

    @Test("weights stay in the item's name, counts become its quantity")
    func lineItems() {
        let onion = LineItem(ItemDraft(name: "onion", quantity: 2, unit: "kg", linePrice: 80))
        #expect(onion.name == "Onion 2 kg" && onion.quantity == 1 && onion.price == 80)
        let coffee = LineItem(ItemDraft(name: "coffees", quantity: 3, linePrice: 450))
        #expect(coffee.name == "Coffees" && coffee.quantity == 3)
    }

    @Test("what someone did at a shop ends its name and starts the item", arguments: [
        ("Spent ₹480 at organic cream buying pulpy orange ice cream", "Organic Cream", ["pulpy orange ice cream"]),
        ("Spent ₹480 at organic cream for buying pulpy orange ice cream", "Organic Cream", ["pulpy orange ice cream"]),
        ("spent 480 at organic cream eating ice cream", "Organic Cream", ["ice cream"]),
        ("spent 480 at organic cream bought ice cream", "Organic Cream", ["ice cream"]),
        ("at organic cream i had ice cream 480", "Organic Cream", ["ice cream"]),
        ("spent 480 at dmart buying milk", "Dmart", ["milk"]),
        ("spent 480 buying milk at ratnadeep", "Ratnadeep", ["milk"]),
        ("paid 480 at sri sai stores getting phone repaired", "Sri Sai Stores", ["phone repaired"]),
        ("spent 480 at Buying House", "Buying House", []),
    ] as [(String, String, [String])])
    func boughtAtShop(text: String, shop: String, items: [String]) throws {
        let drafts = ExpenseInterpreter(accounts: [hdfc], categories: categories, merchantRules: [], defaultAccount: hdfc, referenceDate: now, savedShops: []).interpret(text)
        let draft = try #require(drafts.first)
        #expect(drafts.count == 1 && draft.amount == 480)
        #expect(draft.merchant == shop)
        #expect(draft.items.map(\.name) == items)
    }

    @Test("a shop name that was read wrong once isn't kept as a name", arguments: [
        ("organic cream buying pulpy orange ice cream", false), ("dmart bought milk", false),
        ("organic cream", true), ("buying house", true), ("sri sai stores", true),
    ])
    func learnedNames(name: String, isName: Bool) {
        #expect(EntryParser(accounts: [], categories: [], merchantRules: [], defaultAccount: nil).readsAsName(name) == isName)
    }

    @Test("a part is inside the amount before it, never added to it", arguments: [
        ("spent 1200 on dinner, 700 of it was drinks", [1200]), ("groceries 900 out of which 400 was for rice", [900]),
        ("650 for meals coupon of which 350 for non veg and 300 for veg", [650]),
        ("900 ka khana jisme 400 ka biryani aur 500 ka chicken", [900]), ("groceries 900 usme se 400 ka chawal", [900]),
        ("650 meals ki andulo 350 non veg ki 300 veg ki", [650]), ("sappadu 650 adhula 350 non veg 300 veg", [650]),
        ("spent 1200 on dinner, 700 of it was drinks and 80 for auto", [1200, 80]),
    ] as [(String, [Double])])
    func parts(text: String, expected: [Double]) {
        let reading = read(text)
        #expect(reading.drafts.map(\.amount) == expected)
        #expect(reading.question == nil)
    }

    @Test("the parts stop where they fill the amount, and what follows is its own expense")
    func partsEnd() throws {
        let drafts = read("55 for dinner parcel and 650 for new year meals coupon of which 350 for non veg and 300 for veg and 220 for lunch at Mayur club").drafts
        #expect(drafts.reduce(0) { $0 + $1.amount } == 925)
        #expect(drafts.allSatisfy { $0.merchant == "Mayur Club" })
        let items = drafts.flatMap(\.items)
        #expect(items.contains { $0.name == "new year meals coupon" && $0.linePrice == nil })
        #expect(items.contains { $0.name == "non veg" && $0.linePrice == 350 })
    }

    @Test("one joining word decides: inside the amount, or on top of it", arguments: [
        ("1200 dinner, 700 of it was drinks", 1200), ("1200 dinner including 700 drinks", 1200), ("1200 dinner with 700 drinks", 1200),
        ("1200 dinner plus 700 drinks", 1900), ("1200 dinner, 700 drinks extra", 1900), ("900 dinner, then 220 lunch", 1120),
        ("900 meal with 400 biryani and 300 starters", 900), ("decoration 5000 with 2000 flowers and 1500 lights", 5000),
        ("lunch at Nagarjuna 780 including 70 parcel charges", 780), ("dinner 900 with 20 friends", 900),
    ] as [(String, Double)])
    func insideOrOnTop(text: String, total: Double) {
        #expect(amounts(text).reduce(0, +) == total)
        #expect(read(text).question == nil)
    }

    @Test("what the parts don't cover is left open, not made up")
    func unitemised() throws {
        let draft = try #require(read("900 meal with 400 biryani and 300 starters").drafts.first)
        #expect(draft.items.map(\.name) == ["meal", "biryani", "starters"])
        #expect(draft.items.map(\.linePrice) == [nil, 400, 300])
    }

    @Test("when it isn't clear what is inside, it asks", arguments: [
        "spent 1200 on dinner, 700 of it was drinks and 200 for starters", "100 for snacks of which 350 for tea",
        "900 meal with 400 biryani and 700 drinks", "650 for meals of which 350 for non veg and 220 for lunch",
        "650 for meals, 350 non veg and 300 veg",
    ])
    func unclearParts(text: String) { #expect(read(text).question != nil) }

    @Test("a list of parts is never added to its total, and it asks when the two disagree", arguments: [
        ("Spend 1200 for dinner party, of which 600 for meals, 200 is for the drinks, 300 is for mojito, 200 is for the tip.", 1300),
        ("spent 1200 for dinner of which 600 for meals, 200 for drinks and 300 for mojito", 1100),
        ("1500 trip of which 500 for petrol, 300 for food and 200 for tolls", 1000),
    ] as [(String, Double)])
    func partsThatDoNotAddUp(text: String, sum: Double) throws {
        let reading = read(text), draft = try #require(reading.drafts.first)
        #expect(reading.drafts.count == 1)
        #expect(draft.amountChoices == [sum])
        #expect(reading.question?.hasPrefix("Items add up to") == true)
    }

    @Test("another expense that happens to fill the total is asked about, not swallowed", arguments: [
        ("Dinner 900 with 400 biryani. Petrol 500", 1400), ("movie 800 with 300 popcorn, parking 100, dinner 400", 1300),
        ("dinner 900 with 400 biryani 200 starters. petrol 300", 1200),
    ] as [(String, Double)])
    func filledByChance(text: String, withIt: Double) throws {
        let reading = read(text)
        #expect(reading.question != nil)
        #expect(try #require(reading.drafts.first).amountChoices.contains(withIt))
    }

    @Test("a list of parts that adds up needs no question")
    func partsThatAddUp() {
        let reading = read("Spend 1200 for dinner party, of which 500 for meals, 200 is for the drinks, 300 is for mojito, 200 is for the tip.")
        #expect(reading.drafts.map(\.amount) == [1200])
        #expect(reading.drafts.first?.items.compactMap(\.linePrice) == [500, 200, 300, 200])
        #expect(reading.question == nil)
    }

    @Test("a second part after a comma asks before it counts on top", arguments: [
        "2000 shopping of which 1500 for shoes, 700 for shirt", "1200 dinner of which 600 for meals, 200 is for drinks", "should I spend 1200 on shoes",
    ])
    func commaPart(text: String) { #expect(read(text).question != nil) }

    @Test("a place is not a part")
    func notAPart() { #expect(amounts("biryani 300 tea 20 in that hotel").reduce(0, +) == 320) }

    // MARK: Shops remembered from saved expenses. The sentence comes first; memory only helps where it is silent.

    private static let mayur = "55 for dinner parcel and 650 for new year meals coupon of which 350 for non veg and 300 for veg and 220 for lunch at Mayur club"

    @Test("nothing remembered", arguments: [
        ("200 at Lakshmi", "Lakshmi"), ("200 for dinner at Mayur Club", "Mayur Club"), ("200 for dinner", nil),
        ("200 on groceries at Reliance", "Reliance"), ("200 for Lakshmi", nil), (mayur, "Mayur Club"),
    ] as [(String, String?)])
    func noMemory(text: String, shop: String?) { #expect(read(text).drafts.allSatisfy { $0.merchant == shop }) }

    @Test("things saved as shops by mistake don't change what the sentence says", arguments: [
        "Dinner Parcel", "New Year Meals", "Year Meals", "New Year Meals Coupon", "Meals Coupon", "Non Veg", "Lunch", "Mayur Card",
    ])
    func wrongMemory(shop: String) {
        let clean = read(Self.mayur).drafts, drafts = read(Self.mayur, savedShops: [shop]).drafts
        #expect(drafts == clean || drafts.map(\.amount) == clean.map(\.amount) && drafts.map(\.merchant) == clean.map(\.merchant)
            && drafts.map { $0.items.map(\.name) } == clean.map { $0.items.map(\.name) })
        #expect(read("55 for dinner parcel", savedShops: ["Dinner Parcel"]).drafts.map(\.merchant) == [nil])
    }

    @Test("real shops are known again, whatever they are called", arguments: [
        ("200 at lakshmi", "Lakshmi"), ("200 for sri balaji stores", "Sri Balaji Stores"),
        ("200 for organic cream", "Organic Cream"), ("200 for dinner at Lakshmi", "Lakshmi"), ("300 for milk at organic cream", "Organic Cream"),
    ])
    func rightMemory(text: String, shop: String) {
        #expect(read(text, savedShops: ["lakshmi", "sri balaji stores", "organic cream"]).drafts.map(\.merchant) == [shop])
    }

    @Test("one word after \"for\" could be a person, a thing or a shop: left blank, also when it was saved before")
    func oneWord() { #expect(read("200 for Lakshmi", savedShops: ["lakshmi"]).drafts.map(\.merchant) == [nil]) }
}
