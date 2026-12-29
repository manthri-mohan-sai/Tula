import Foundation
import Testing
@testable import Tula

@Suite("Notification plan")
struct NotificationPlanTests {
    private let start = Date(timeIntervalSince1970: 1_798_426_800)

    private func at(_ days: Double) -> Date { start.addingTimeInterval(days * 86_400) }

    private func items(_ kind: PlannedNotification.Kind, _ name: String, days: [Double], ranked: Bool = false) -> [PlannedNotification] {
        days.enumerated().map { index, day in
            PlannedNotification(id: "tula.\(name).\(index)", kind: kind, fireAt: at(day), title: name, body: "",
                                rank: ranked ? index : 0)
        }
    }

    private func notices(_ count: Int, day: Double = 1, autoLogged: Bool = false, isPrivate: Bool = false) -> [RecurringNotice] {
        (0..<count).map {
            RecurringNotice(ruleID: UUID(), name: "Item \($0)", amount: "₹10", due: at(day),
                            isPrivate: isPrivate && $0 == 0, autoLogged: autoLogged)
        }
    }

    private func planned(_ notices: [RecurringNotice], detail: NotificationDetail = .show) -> [PlannedNotification] {
        NotificationPlan.recurring(notices, confirmCategoryID: "confirm", detail: detail)
    }

    // MARK: Fitting

    @Test("a crowd of everything stays under the limit and keeps the check-ins")
    func fits() {
        let recurring = (0..<20).flatMap { rule in
            items(.recurring, "confirm.\(rule)", days: (0..<14).map { Double($0) + Double(rule) / 100 }, ranked: true)
        }
        let checkIns = (0..<5).flatMap { items(.checkIn, "checkin.\($0)", days: (0..<7).map { Double($0) + 0.5 }) }
        let bills = (0..<10).flatMap { items(.bill, "bill.\($0)", days: [3, 5, 6]) }
        let all = recurring + checkIns + bills + items(.renewal, "renewal", days: [20, 40, 60, 80, 100])
        for others in [0, 10, 22, 30, 40, 52] {
            let chosen = NotificationPlan.select(all, others: others)
            #expect(chosen.count + others <= max(54, others + 12))
            #expect(chosen.count + others <= 64)
            #expect(chosen.count { $0.kind == .checkIn } >= 12)
        }
    }

    @Test("one monthly item no longer takes the queue from tomorrow's milk")
    func monthlyItemLeavesRoom() {
        let netflix = items(.recurring, "confirm.netflix", days: (1...60).map { Double($0) * 30 }, ranked: true)
        let milk = items(.checkIn, "checkin.milk", days: (0..<7).map { Double($0) + 0.3 })
        let chosen = NotificationPlan.select(netflix + milk, others: 18)
        #expect(chosen.count { $0.kind == .checkIn } == 7)
        #expect(chosen.count + 18 <= 54)
    }

    @Test("a daily item can't crowd out rent due next week")
    func dailyLeavesRoomForMonthly() {
        let daily = (0..<6).flatMap { items(.recurring, "confirm.d\($0)", days: (0..<14).map { Double($0) + Double($0) / 100 }, ranked: true) }
        let rent = items(.recurring, "confirm.rent", days: [2.5], ranked: true)
        #expect(NotificationPlan.select(daily + rent, others: 0).contains { $0.id == "tula.confirm.rent.0" })
        let one = items(.recurring, "confirm.one", days: (0..<14).map(Double.init), ranked: true)
        let later = items(.recurring, "confirm.later", days: [25], ranked: true)
        #expect(NotificationPlan.select(one + later, others: 48).contains { $0.id == "tula.confirm.later.0" })
    }

    @Test("spare slots go to whatever is soonest")
    func spareSlots() {
        let milk = (0..<5).flatMap { items(.checkIn, "checkin.\($0)", days: (0..<7).map(Double.init)) }
        #expect(NotificationPlan.select(milk, others: 0).count == 32)
    }

    // MARK: Grouping

    @Test("two at the same time stay separate with their buttons; three become one")
    func grouping() throws {
        let two = planned(notices(2))
        #expect(two.count == 2)
        #expect(two.allSatisfy { $0.categoryID == "confirm" && $0.due != nil })

        let three = try #require(planned(notices(3)).first)
        #expect(planned(notices(3)).count == 1)
        #expect(three.title == "3 items due today")
        #expect(three.body == "Item 0, Item 1 and Item 2. Tap to review.")
        #expect(three.categoryID.isEmpty)
        #expect(three.info["route"] == NotificationPlan.recurringGroupRoute)
        #expect(planned(notices(6)).first?.body == "Item 0, Item 1, Item 2 and 3 more. Tap to review.")
    }

    @Test("questions and auto-logged notes never share a group")
    func groupsByType() {
        #expect(planned(notices(2) + notices(2, autoLogged: true)).count == 4)
        #expect(Set(planned(notices(3) + notices(3, autoLogged: true)).map(\.title)) == ["3 items due today", "3 items added today"])
    }

    @Test("a private item, or hidden details, keeps names and amounts out")
    func privacy() {
        for text in [planned(notices(3, isPrivate: true)), planned(notices(3), detail: .hide), planned(notices(1, isPrivate: true))] {
            #expect(text.allSatisfy { !($0.title + $0.body).contains("Item") && !$0.body.contains("₹") })
        }
    }

    // MARK: Changes

    private func pending(_ planned: [PlannedNotification]) -> [String: String?] {
        Dictionary(uniqueKeysWithValues: planned.map { ($0.id, Optional($0.fingerprint)) })
    }

    @Test("an unchanged plan touches nothing; a changed amount replaces in place")
    func diff() {
        let before = planned(notices(2))
        let same = NotificationPlan.changes(from: pending(before), to: before)
        #expect(same.remove.isEmpty && same.add.isEmpty)

        var after = before
        after[0].body = "₹20 · Did you have this?"
        let changed = NotificationPlan.changes(from: pending(before), to: after)
        #expect(changed.remove.isEmpty)
        #expect(changed.add.map(\.id) == [after[0].id])
    }

    @Test("logging one of three early swaps the group for two singles")
    func groupShrinks() {
        let three = notices(3)
        let changes = NotificationPlan.changes(from: pending(planned(three)), to: planned(Array(three.dropFirst())))
        #expect(changes.remove.count == 1)
        #expect(changes.add.count == 2)
        #expect(Set(changes.remove).isDisjoint(with: changes.add.map(\.id)))
    }

    @Test("requests from older versions are replaced or removed; others are left alone")
    func legacy() {
        let keep = planned(notices(1))
        let old: [String: String?] = [keep[0].id: nil, "tula.confirm.gone-1": nil, "tula.daily.reminder.2026-12-28": nil]
        let changes = NotificationPlan.changes(from: old, to: keep)
        #expect(changes.remove == ["tula.confirm.gone-1"])
        #expect(changes.add == keep)
    }
}
