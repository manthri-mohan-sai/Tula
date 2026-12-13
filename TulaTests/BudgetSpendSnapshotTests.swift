import Foundation
import Testing
@testable import Tula

/// Budgets screen numbers from the spending index: must match
/// `Budget.spent(in:)` rules exactly.
@Suite("Budget spend snapshot")
struct BudgetSpendSnapshotTests {
    private let food = UUID()
    private let travel = UUID()
    private let month = DateInterval(start: Date(timeIntervalSince1970: 1_764_547_200), duration: 31 * 86_400) // 1 Dec 2025 UTC
    private var lastMonth: DateInterval {
        DateInterval(start: month.start.addingTimeInterval(-30 * 86_400), duration: 30 * 86_400)
    }

    private func record(_ amount: Double, day: Double, category: UUID?, vault: Bool = false,
                        isPrivate: Bool = false) -> ExpenseRecord {
        ExpenseRecord(id: UUID(), amount: amount, date: month.start.addingTimeInterval(day * 86_400),
                      categoryID: category, accountID: nil, merchant: nil,
                      isPrivate: isPrivate, inVault: vault)
    }

    private func spec(_ id: UUID = UUID(), category: UUID?, vault: Bool = false) -> BudgetSpec {
        BudgetSpec(id: id, categoryID: category, isVault: vault, start: month.start, end: month.end)
    }

    private func make(_ records: [ExpenseRecord], _ specs: [BudgetSpec], revealed: Bool = false) -> BudgetSpendSnapshot {
        BudgetSpendSnapshot.make(records: records, inputs: .init(
            specs: specs, month: month, lastMonth: lastMonth, revealed: revealed))
    }

    @Test("should count only the budget's category inside its window")
    func categoryWindow() {
        let foodBudget = spec(category: food)
        let snapshot = make([
            record(100, day: 1, category: food),
            record(50, day: 2, category: travel),
            record(70, day: -3, category: food),   // last month
            record(30, day: 40, category: food),   // next month
        ], [foodBudget])
        #expect(snapshot.spentByBudget[foodBudget.id] == 100)
        #expect(snapshot.monthTotal == 150)
        #expect(snapshot.lastMonthTotal == 70)
    }

    @Test("should count everything for Overall, private spend included")
    func overall() {
        let overall = spec(category: nil)
        let snapshot = make([
            record(100, day: 1, category: food),
            record(40, day: 1, category: nil, isPrivate: true),
        ], [overall])
        #expect(snapshot.spentByBudget[overall.id] == 140)
    }

    @Test("should count only vault spend for a vault budget")
    func vault() {
        let vaultBudget = spec(category: nil, vault: true)
        let snapshot = make([
            record(100, day: 1, category: food),
            record(60, day: 1, category: food, vault: true),
        ], [vaultBudget])
        #expect(snapshot.spentByBudget[vaultBudget.id] == 60)
    }

    @Test("should report zero, not missing, for a budget with no spend")
    func emptyBudget() {
        let travelBudget = spec(category: travel)
        #expect(make([record(10, day: 1, category: food)], [travelBudget]).spentByBudget[travelBudget.id] == 0)
    }

    @Test("should group hidden spend under the private label for the top line")
    func topHidden() {
        let snapshot = make([
            record(500, day: 1, category: food, isPrivate: true),
            record(100, day: 1, category: travel),
        ], [])
        #expect(snapshot.top?.key == .hidden)
        #expect(snapshot.top?.amount == 500)
        let revealed = make([
            record(500, day: 1, category: food, isPrivate: true),
            record(100, day: 1, category: travel),
        ], [], revealed: true)
        #expect(revealed.top?.key == .category(food))
    }
}
