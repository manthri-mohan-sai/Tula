import Foundation
import Testing
@testable import Tula

/// Every screen's snapshot must stay fast at the size a long-time user
/// reaches. 10,000 records is several years of heavy use. Generous bounds
/// (Debug build, CI simulators); a regression to quadratic work blows past
/// them by orders of magnitude.
@Suite("Snapshots at scale")
struct SnapshotScaleTests {
    private static let records: [ExpenseRecord] = {
        let categories = (0..<12).map { _ in UUID() }
        let accounts = (0..<5).map { _ in UUID() }
        let now = Date.now
        return (0..<10_000).map { i in
            ExpenseRecord(
                id: UUID(),
                amount: Double(40 + (i * 37) % 4_000),
                date: now.addingTimeInterval(-Double(i) * 6_300),
                categoryID: i % 9 == 0 ? nil : categories[i % categories.count],
                accountID: accounts[i % accounts.count],
                merchant: "Merchant \(i % 300)",
                isPrivate: i % 50 == 0,
                inVault: false
            )
        }
    }()

    /// The fastest of three: hundreds of tests run beside this one, and a stalled phone isn't slow code.
    private func seconds(_ work: () -> Void) -> Double {
        let elapsed = (0..<3).map { _ in ContinuousClock().measure(work) }.min() ?? .zero
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    @Test("should build the Home snapshot for 10,000 expenses quickly")
    func home() {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let month = cal.dateInterval(of: .month, for: .now)!
        let inputs = HomeSnapshot.Inputs(today: today, month: month, lastMonthComparable: nil,
                                         revealed: false, noSpendDays: [])
        var snapshot = HomeSnapshot()
        let time = seconds { snapshot = HomeSnapshot.make(records: Self.records, inputs: inputs) }
        #expect(snapshot.recentIDs.count == HomeSnapshot.recentLimit)
        #expect(time < 0.5)
    }

    @Test("should build the Accounts snapshot for 10,000 expenses quickly")
    func accounts() {
        let month = Calendar.current.dateInterval(of: .month, for: .now)!
        var snapshot = AccountsSnapshot()
        let time = seconds {
            snapshot = AccountsSnapshot.make(records: Self.records, inputs: .init(month: month, previousMonthToDate: month, previousMonth: month, revealed: false))
        }
        #expect(snapshot.expenseTotal.count == 5)
        #expect(time < 0.5)
    }

    @Test("should build the Budgets snapshot for 10,000 expenses and 20 budgets quickly")
    func budgets() {
        let month = Calendar.current.dateInterval(of: .month, for: .now)!
        let specs = (0..<20).map { _ in
            BudgetSpec(id: UUID(), categoryID: UUID(), isVault: false, start: month.start, end: month.end)
        }
        let inputs = BudgetSpendSnapshot.Inputs(specs: specs, month: month, lastMonth: month, revealed: false)
        let time = seconds { _ = BudgetSpendSnapshot.make(records: Self.records, inputs: inputs) }
        #expect(time < 0.5)
    }
}
