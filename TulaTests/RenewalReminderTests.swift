import Foundation
import Testing
@testable import Tula

@Suite("Renewal reminders")
struct RenewalReminderTests {

    @Test("with no choice made, the type's rule applies")
    func ruleWhenNotChosen() {
        #expect(RenewalRules.offsets(kind: .insurance, cover: .vehicle, chosen: nil) == [-30, -7, -1])
        #expect(RenewalRules.offsets(kind: .document, cover: nil, chosen: nil) == [-60, -14])
    }

    @Test("a choice replaces the rule's reminders before the end")
    func choiceReplacesRule() {
        #expect(Set(RenewalRules.offsets(kind: .insurance, cover: .vehicle, chosen: [30, 7])) == [-30, -7])
        #expect(RenewalRules.offsets(kind: .membership, cover: nil, chosen: [14, 14]) == [-14])
    }

    @Test("the grace-period reminder follows the type, and goes when every reminder is off")
    func gracePeriod() {
        #expect(Set(RenewalRules.offsets(kind: .insurance, cover: .health, chosen: [7])) == [-7, 25])
        #expect(RenewalRules.offsets(kind: .insurance, cover: .health, chosen: []).isEmpty)
        #expect(RenewalRules.offsets(kind: .insurance, cover: .vehicle, chosen: [7]) == [-7])
    }

    @Test("defaults are at most two and all on the form's menu")
    func defaultsFitTheMenu() {
        for kind in RenewalKind.allCases {
            let defaults = RenewalRules.defaultChoices(kind: kind)
            #expect(defaults.count <= 2)
            #expect(defaults.allSatisfy(RenewalRules.reminderChoices.contains))
        }
    }

    @Test("a chosen reminder already in the past is left out")
    func pastChoiceIsDropped() throws {
        let calendar = Calendar.current
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12)))
        let end = try #require(calendar.date(byAdding: .day, value: 20, to: now))
        let offsets = RenewalRules.reminders(kind: .membership, cover: nil, endDate: end, chosen: [30, 7],
                                             now: now, calendar: calendar).map(\.offset)
        #expect(offsets == [-7])
    }
}
