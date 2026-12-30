import Foundation
import SwiftData
import Testing
@testable import Tula

/// The Objective-C runtime has a `Category` too.
private typealias Category = Tula.Category

@MainActor
@Suite("Seed · default categories")
struct SeedCategoryTests {

    private func context() throws -> ModelContext {
        let schema = Schema([
            Account.self, Category.self, Expense.self, Transfer.self,
            RecurringRule.self, MerchantRule.self, Budget.self,
            BalanceAdjustment.self, LineItem.self, Debt.self, DebtEntry.self,
        ])
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        return ModelContext(container)
    }

    @Test("stable ids match Android's (same SHA-256 recipe)")
    func stableIDs() {
        #expect(SeedData.stableCategoryID("Fuel").uuidString.lowercased() == "b548300a-c25c-548e-bf15-fdaa58cbb494")
        #expect(SeedData.stableCategoryID("food") == SeedData.stableCategoryID("Food"))
    }

    @Test("the defaults include the new categories, with no duplicate names")
    func defaults() {
        let names = SeedData.defaultCategories.map(\.name)
        for name in ["Fuel", "Subscriptions", "Insurance", "Gifts & Donations"] { #expect(names.contains(name)) }
        #expect(Set(names).count == names.count)
    }

    @Test("the defaults are alphabetical, with Other last")
    func alphabetical() {
        let names = SeedData.defaultCategories.map(\.name)
        #expect(names.last == "Other")
        let rest = Array(names.dropLast())
        #expect(rest == rest.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    @Test("an existing install gets the new categories once, and petrol moves to Fuel")
    func migration() throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: SeedData.categoriesVersionKey)
        defer { defaults.set(saved, forKey: SeedData.categoriesVersionKey) }
        defaults.removeObject(forKey: SeedData.categoriesVersionKey)

        let ctx = try context()
        let transport = Category(name: "Transport", iconKey: "car.fill", colorHex: "#339AF0", sortOrder: 0)
        let insurance = Category(name: "insurance", iconKey: "shield", colorHex: "#000000", sortOrder: 1)
        ctx.insert(transport)
        ctx.insert(insurance)
        ctx.insert(MerchantRule(pattern: "petrol", category: transport, isUserDefined: false))
        ctx.insert(MerchantRule(pattern: "my pump", category: transport, isUserDefined: true))
        try ctx.save()

        SeedData.installMissingDefaultMerchantRules(into: ctx)

        let names = try ctx.fetch(FetchDescriptor<Category>()).map(\.name)
        #expect(names.contains("Fuel"))
        #expect(names.filter { $0.lowercased() == "insurance" }.count == 1)
        let rules = try ctx.fetch(FetchDescriptor<MerchantRule>())
        #expect(rules.first { $0.pattern == "petrol" }?.category?.name == "Fuel")
        #expect(rules.first { $0.pattern == "my pump" }?.category?.name == "Transport")

        // Deleted by the user: not brought back on the next launch.
        if let fuel = try ctx.fetch(FetchDescriptor<Category>()).first(where: { $0.name == "Fuel" }) { ctx.delete(fuel) }
        try ctx.save()
        SeedData.installMissingDefaultCategories(into: ctx)
        #expect(!(try ctx.fetch(FetchDescriptor<Category>()).map(\.name).contains("Fuel")))
    }
}
