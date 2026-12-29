import Foundation
import SwiftData
import Testing
@testable import Tula

@Suite("EMI renumbering after edits")
@MainActor
struct EMIRenumberTests {
    private func makePlan() throws -> (ModelContainer, PersistentIdentifier) {
        let container = try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let start = Calendar.current.date(byAdding: .month, value: -5, to: .now) ?? .now
        let rule = RecurringRule(name: "Laptop EMI", amount: 4000, kind: .expense, dayOfMonth: 1, startDate: start)
        rule.isEMI = true
        rule.installmentTotal = 12
        rule.notify = false
        context.insert(rule)
        try context.save()
        RecurringEngine.generateMissing(in: context)
        try context.save()
        return (container, rule.persistentModelID)
    }

    /// Fresh context per step, as the observer does, so reads come from the saved store.
    private func payments(_ container: ModelContainer) throws -> [Expense] {
        try ModelContext(container).fetch(FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.date)]))
    }

    private func reconcile(_ changes: EMISaveChanges, _ container: ModelContainer,
                           planOf: inout [PersistentIdentifier: PersistentIdentifier]) throws -> Bool {
        let context = ModelContext(container)
        let changed = try #require(EMINumbering.reconcile(changes, in: context, planOf: &planOf))
        if changed { try context.save() }
        return changed
    }

    private func expectMatchesOldFormula(_ container: ModelContainer) throws {
        for expense in try payments(container) {
            let rule = try #require(expense.recurringRule)
            #expect(expense.emiInstallment == expense.computedEMIInstallment(in: rule))
        }
    }

    @Test("deleting a middle payment shifts the later ones down")
    func deleteMiddle() throws {
        let (container, _) = try makePlan()
        var planOf: [PersistentIdentifier: PersistentIdentifier] = [:]
        _ = try reconcile(.everything, container, planOf: &planOf)
        let before = try payments(container)
        try #require(before.count >= 4)
        #expect(before.map(\.emiInstallment) == Array(1...before.count).map(Optional.some))

        let context = ModelContext(container)
        let victimID = before[1].persistentModelID
        let victim = try #require(context.fetch(FetchDescriptor<Expense>()).first { $0.persistentModelID == victimID })
        context.delete(victim)
        try context.save()

        #expect(try reconcile(EMISaveChanges(expenses: [], deletedExpenses: [victimID], rules: []), container, planOf: &planOf))
        let after = try payments(container)
        #expect(after.count == before.count - 1)
        #expect(after.map(\.emiInstallment) == Array(1...after.count).map(Optional.some))
        try expectMatchesOldFormula(container)
    }

    @Test("a back-dated payment takes number 1 and shifts the rest up")
    func backDatedInsert() throws {
        let (container, ruleID) = try makePlan()
        var planOf: [PersistentIdentifier: PersistentIdentifier] = [:]
        _ = try reconcile(.everything, container, planOf: &planOf)
        let countBefore = try payments(container).count

        let context = ModelContext(container)
        let rule = try #require(context.fetch(FetchDescriptor<RecurringRule>()).first { $0.persistentModelID == ruleID })
        let firstDate = try #require(try payments(container).first?.date)
        let early = Expense(amount: 4000, date: firstDate.addingTimeInterval(-10 * 86_400))
        early.recurringRule = rule
        context.insert(early)
        try context.save()

        #expect(try reconcile(EMISaveChanges(expenses: [early.persistentModelID], deletedExpenses: [], rules: []), container, planOf: &planOf))
        let after = try payments(container)
        #expect(after.count == countBefore + 1)
        #expect(after.first?.persistentModelID == early.persistentModelID)
        #expect(after.map(\.emiInstallment) == Array(1...after.count).map(Optional.some))
        try expectMatchesOldFormula(container)
    }

    @Test("moving a payment's date past another swaps their numbers")
    func dateEdit() throws {
        let (container, _) = try makePlan()
        var planOf: [PersistentIdentifier: PersistentIdentifier] = [:]
        _ = try reconcile(.everything, container, planOf: &planOf)
        let before = try payments(container)
        try #require(before.count >= 3)

        let context = ModelContext(container)
        let firstID = before[0].persistentModelID
        let first = try #require(context.fetch(FetchDescriptor<Expense>()).first { $0.persistentModelID == firstID })
        first.date = before[1].date.addingTimeInterval(86_400)
        try context.save()

        #expect(try reconcile(EMISaveChanges(expenses: [firstID], deletedExpenses: [], rules: []), container, planOf: &planOf))
        #expect(try payments(container).first { $0.persistentModelID == firstID }?.emiInstallment == 2)
        try expectMatchesOldFormula(container)
    }

    @Test("unrelated saves change nothing")
    func unrelatedSave() throws {
        let (container, _) = try makePlan()
        var planOf: [PersistentIdentifier: PersistentIdentifier] = [:]
        _ = try reconcile(.everything, container, planOf: &planOf)

        let context = ModelContext(container)
        let coffee = Expense(amount: 120, merchant: "Blue Tokai")
        context.insert(coffee)
        try context.save()
        let coffeeID = coffee.persistentModelID
        #expect(try !reconcile(EMISaveChanges(expenses: [coffeeID], deletedExpenses: [], rules: []), container, planOf: &planOf))

        context.delete(coffee)
        try context.save()
        #expect(try !reconcile(EMISaveChanges(expenses: [], deletedExpenses: [coffeeID], rules: []), container, planOf: &planOf))
        // Already right: a second full pass writes nothing.
        #expect(try !reconcile(.everything, container, planOf: &planOf))
    }
}

@Suite("Activity search sees renames")
@MainActor
struct ActivitySearchRenameTests {
    @Test("renaming a category changes the token and the results")
    func renameCategory() throws {
        let container = try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let category = Category(name: "Food", iconKey: "fork.knife", colorHex: "#FF0000")
        let account = Account(name: "HDFC Card", kind: .creditCard)
        let expense = Expense(amount: 250, merchant: "Swiggy", category: category, account: account)
        context.insert(category)
        context.insert(account)
        context.insert(expense)
        try context.save()

        func token() -> Int {
            ActivitySearch.namesToken(categories: [(category.id, category.name)], accounts: [(account.id, account.name)])
        }
        func docs() -> [ActivitySearch.Doc] {
            [ActivitySearch.Doc(id: expense.persistentModelID, merchant: expense.merchant?.lowercased(),
                                note: nil, category: expense.category?.name.lowercased(),
                                account: expense.account?.name.lowercased(), amount: expense.amount, items: [])]
        }

        let before = token()
        let oldDocs = docs()
        #expect(ActivitySearch.run(docs: oldDocs, query: ActivitySearch.normalize("food")).matched.contains(expense.persistentModelID))

        category.name = "Eating Out"
        try context.save()
        #expect(token() != before, "rename must change the docs key so search rebuilds")

        let newDocs = docs()
        #expect(ActivitySearch.run(docs: newDocs, query: ActivitySearch.normalize("eating")).matched.contains(expense.persistentModelID))
        #expect(!ActivitySearch.run(docs: newDocs, query: ActivitySearch.normalize("food")).matched.contains(expense.persistentModelID))

        account.name = "Axis Card"
        #expect(token() != before)
    }
}
