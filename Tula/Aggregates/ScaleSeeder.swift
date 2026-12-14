//
//  ScaleSeeder.swift
//  Tula
//
//  Debug only. Fills the store with years of realistic history so
//  performance can be checked at the size a long-time user reaches.
//  Enable with the launch argument `-TulaSeedScale 5000` (Edit Scheme ›
//  Run › Arguments). Tops up to that many expenses; never runs in Release.
//

#if DEBUG
import Foundation
import SwiftData

@MainActor
enum ScaleSeeder {
    static func runIfRequested(in context: ModelContext) {
        let target = UserDefaults.standard.integer(forKey: "TulaSeedScale")
        guard target > 0 else { return }
        let existing = (try? context.fetchCount(FetchDescriptor<Expense>())) ?? 0
        guard existing < target else { return }

        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let accounts = ((try? context.fetch(FetchDescriptor<Account>())) ?? []).filter { !$0.isVault }
        guard !categories.isEmpty else { return }

        let merchants = ["Swiggy", "Zomato", "BigBasket", "DMart", "Uber", "Ola", "Amazon",
                         "Flipkart", "Reliance Fresh", "Apollo Pharmacy", "Indian Oil",
                         "Airtel", "Jio", "Myntra", "Starbucks", "Chai Point", "IRCTC",
                         "BookMyShow", "Netflix", "Local kirana"]
        var generator = SystemRandomNumberGenerator()
        let now = Date.now
        let span: TimeInterval = 2 * 365 * 86_400
        for i in 0..<(target - existing) {
            let date = now.addingTimeInterval(-Double.random(in: 0...span, using: &generator))
            let expense = Expense(
                amount: (Double.random(in: 40...4_000, using: &generator)).rounded(),
                date: date,
                merchant: merchants[i % merchants.count],
                note: i % 7 == 0 ? "seeded" : nil,
                category: categories[i % categories.count],
                account: accounts.isEmpty ? nil : accounts[i % accounts.count]
            )
            context.insert(expense)
            if i % 500 == 499 { try? context.save() }
        }
        try? context.save()
    }
}
#endif
