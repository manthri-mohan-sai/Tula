import Testing
@testable import Tula

@Suite("Items · keyword sorting")
struct ItemTaxonomyTests {
    private let have = ["Groceries", "Food", "Shopping", "Personal Care", "Health"]

    private func sort(_ name: String, bill: String) -> String? {
        ItemTaxonomy.classify(name, billCategory: bill, available: have).map { "\($0.category) › \($0.subcategory)" }
    }

    @Test("clothing words from real bills")
    func clothing() {
        #expect(sort("WESTERN URBAN SWEATER HEAVY", bill: "Shopping") == "Shopping › Clothing")
        #expect(sort("WESTERN DENIM BOTTOM PANTS", bill: "Shopping") == "Shopping › Clothing")
        #expect(sort("Women's Lingeri Brief Singles", bill: "Shopping") == "Shopping › Clothing")
    }

    @Test("a repair outranks the gadget it fixes")
    func repair() {
        #expect(sort("Repairing Apple Watch battery", bill: "Shopping") == "Shopping › Repairs & Service")
        #expect(sort("Apple Watch", bill: "Shopping") == "Shopping › Electronics")
    }

    @Test("plurals match their singular keyword")
    func plurals() {
        #expect(sort("ZUDIO ACCESSORIES TRAVEL BAGS", bill: "Shopping") == "Shopping › Accessories")
        #expect(sort("AA batteries", bill: "Shopping") == "Shopping › Electronics")
        #expect(sort("Garbage bags", bill: "Groceries") == "Groceries › Household & Cleaning")
    }

    @Test("nothing in the bill's category falls back to a department")
    func fallback() {
        #expect(sort("Milk", bill: "Food") == "Groceries › Dairy & Eggs")
        #expect(sort("milkshake", bill: "Food") == "Food › Beverages")
    }

    @Test("restaurant dishes sort within Food")
    func restaurant() {
        #expect(sort("KIWI COOLER", bill: "Food") == "Food › Beverages")
        #expect(sort("Spaghetti Aglio Olio", bill: "Food") == "Food › Meals")
        #expect(sort("Risotto Al Pollo (ALFREDO)", bill: "Food") == "Food › Meals")
        #expect(sort("La Fetta Al Gamberi", bill: "Food") == "Food › Meals")
        #expect(sort("Tiramisu", bill: "Food") == "Food › Desserts")
        #expect(sort("Cheesecake (BISCOFF)", bill: "Food") == "Food › Desserts")
        #expect(sort("Tartufo", bill: "Food") == "Food › Desserts")
    }

    @Test("restaurant words don't move grocery items")
    func groceriesStay() {
        #expect(sort("pasta 500g", bill: "Groceries") == "Groceries › Packaged Food")
        #expect(sort("Kiwi 3 pcs", bill: "Groceries") == "Groceries › Fruits & Vegetables")
    }

    @Test("singular forms")
    func singular() {
        #expect(ItemTaxonomy.singular("bags") == "bag")
        #expect(ItemTaxonomy.singular("batteries") == "battery")
        #expect(ItemTaxonomy.singular("boxes") == "box")
        #expect(ItemTaxonomy.singular("tomatoes") == "tomato")
        #expect(ItemTaxonomy.singular("glass") == "glass")
        #expect(ItemTaxonomy.singular("bus") == "bus")
    }
}
