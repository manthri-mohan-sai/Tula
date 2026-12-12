import Foundation
import SwiftUI
import Testing
@testable import Tula

@Suite("Home tips")
struct InsightPolicyTests {
    private func insight(_ kind: InsightKind, priority: Int = 3) -> Insight {
        Insight(id: "x", kind: kind, title: "t", detail: "d", icon: "star", color: .green, priority: priority)
    }

    @Test("reassurance never reaches Home; problems and suggestions do")
    func actionable() {
        #expect(!insight(.budgetPacing, priority: 2).isActionableOnHome)
        #expect(insight(.budgetPacing, priority: 4).isActionableOnHome)
        #expect(insight(.budgetPacing, priority: 5).isActionableOnHome)
        #expect(!insight(.streak).isActionableOnHome)
        #expect(!insight(.youSaved).isActionableOnHome)
        #expect(insight(.cardDue).isActionableOnHome)
        #expect(insight(.recurringSuggestion).isActionableOnHome)
    }

    @Test("pattern tips wait three weeks; a card due date does not")
    func history() {
        let now = TestCalendar.day(2026, 12, 22)
        #expect(!InsightPolicy.hasHistory(firstExpense: TestCalendar.day(2026, 12, 2), now: now, calendar: TestCalendar.utc))
        #expect(InsightPolicy.hasHistory(firstExpense: TestCalendar.day(2026, 12, 1), now: now, calendar: TestCalendar.utc))
        #expect(!insight(.cardDue).needsHistory)
        #expect(insight(.categoryAlert).needsHistory)
    }
}
