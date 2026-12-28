import Foundation
import SwiftData
import Testing
@testable import Tula

@Suite("Recurring occurrences: one record each")
struct RecurringRaceTests {

    private func container() throws -> ModelContainer {
        try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func expenseIDs(_ container: ModelContainer) throws -> [UUID] {
        try ModelContext(container).fetch(FetchDescriptor<Expense>()).map(\.id)
    }

    @Test("two passes at once log each occurrence once")
    func concurrentPassesDontDuplicate() async throws {
        let container = try container()
        let setup = ModelContext(container)
        let start = Calendar.current.date(byAdding: .month, value: -4, to: .now) ?? .now
        let rule = RecurringRule(name: "Rent", amount: 1000, kind: .expense, dayOfMonth: 1, startDate: start)
        rule.notify = false
        setup.insert(rule)
        try setup.save()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask { RecurringEngine.generateMissing(in: ModelContext(container)) }
            }
        }

        let ids = try expenseIDs(container)
        #expect(!ids.isEmpty)
        #expect(Set(ids).count == ids.count)
    }

    @Test("clean-up keeps one copy, the one with a receipt")
    func removesSharedIDs() throws {
        let container = try container()
        let context = ModelContext(container)
        let id = UUID()
        let plain = Expense(amount: 50)
        plain.id = id
        let withReceipt = Expense(amount: 50)
        withReceipt.id = id
        withReceipt.receiptImageData = Data([1, 2, 3])
        context.insert(plain)
        context.insert(withReceipt)
        context.insert(Expense(amount: 20))
        try context.save()

        let removed = DuplicateRecords.removeSharedIDs(in: container)

        #expect(removed == 1)
        let left = try ModelContext(container).fetch(FetchDescriptor<Expense>())
        #expect(left.count == 2)
        #expect(left.first { $0.id == id }?.receiptImageData != nil)
    }
}
