import Foundation
import SwiftData
import Testing
@testable import Tula

@MainActor @Suite("What's owed for deliveries")
struct DeliveryDuesTests {
    private let context: ModelContext

    init() throws {
        context = ModelContext(try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
    }

    private func day(_ d: Int) throws -> Date { try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: d))) }

    /// Milk at ₹35 a day, put on a Pay Later account from the 27th: ₹175 by the 31st.
    private func addMilk(on tab: Account) throws -> Supplier {
        let milk = Supplier(name: "Lakshmi", item: "Milk", price: 35)
        milk.startDate = try day(27)
        milk.accountID = tab.id
        milk.loggedFrom = "2026-12-27"
        context.insert(milk)
        for d in 27...31 { try spend(35, "Lakshmi", on: tab, day: d) }
        return milk
    }

    private func spend(_ amount: Double, _ merchant: String, on account: Account, day d: Int) throws {
        context.insert(Expense(amount: amount, date: try day(d), merchant: merchant, note: nil, source: .manual, category: nil, account: account))
    }

    private func addTab() -> Account {
        let tab = Account(name: "Milk", kind: .creditCard)
        context.insert(tab)
        return tab
    }

    @Test("days put on a Pay Later account are owed until that account is paid")
    func onTab() throws {
        let tab = addTab(), milk = try addMilk(on: tab)
        let water = Supplier(name: "Ramesh Water", item: "Can", price: 40)
        water.weekdaysMask = 0
        water.startDate = try day(1)
        water.setQuantity(1, on: try day(20))

        var dues = DeliveryDues([milk, water], accounts: [tab], today: try day(31))
        #expect(dues.total == 215)
        #expect(dues.label(for: milk, month: 175, code: "INR") == "Not paid yet")
        #expect(dues.label(for: water, month: 40, code: "INR") == "Settle")

        context.insert(Transfer(amount: 100, fromAccount: nil, toAccount: tab, date: try day(31), kind: .cardBillPayment))
        try context.save()
        dues = DeliveryDues([milk], accounts: [tab], today: try day(31))
        #expect(dues.total == 75)
        #expect(dues.label(for: milk, month: 175, code: "INR").hasSuffix("left to pay"))

        context.insert(Transfer(amount: 75, fromAccount: nil, toAccount: tab, date: try day(31), kind: .cardBillPayment))
        try context.save()
        dues = DeliveryDues([milk], accounts: [tab], today: try day(31))
        #expect(dues.total == 0 && dues.label(for: milk, month: 175, code: "INR") == "Paid")
    }

    @Test("other things bought on the account aren't owed for deliveries")
    func sharedTab() throws {
        let tab = addTab(), milk = try addMilk(on: tab)
        try spend(2_000, "Shoe shop", on: tab, day: 30)
        try context.save()
        #expect(DeliveryDues([milk], accounts: [tab], today: try day(31)).total == 175)
    }
}
