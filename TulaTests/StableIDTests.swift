import Foundation
import Testing
@testable import Tula

/// The same vectors are asserted on Android (StableIdTest), so both platforms derive identical ids.
struct StableIDTests {
    @Test func category() {
        #expect(StableID.category("Fuel").uuidString.lowercased() == "b548300a-c25c-548e-bf15-fdaa58cbb494")
    }

    @Test func merchantRule() {
        #expect(StableID.merchantRule("swiggy").uuidString.lowercased() == "25e6d7d6-b047-5d7a-bc47-c67fc31a47fa")
    }

    @Test func occurrenceUsesTheLocalCalendarDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9)))
        let rule = try #require(UUID(uuidString: "3F2B8C1E-0000-4000-8000-000000000001"))
        #expect(StableID.occurrence(ruleID: rule, scheduled: date).uuidString.lowercased() == "7fcce942-d9fa-5577-84b7-1df6a174bfcb")
    }
}
