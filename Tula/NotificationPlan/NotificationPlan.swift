//
//  NotificationPlan.swift
//  Tula
//
//  iOS holds 64 pending notifications per app and silently drops the rest;
//  in practice the last ones added survive, not the soonest. So check-ins,
//  recurring items, bills and renewals share one plan that always fits. Pure:
//  candidates in, the ones to queue out. `NotificationPlanner` applies it.
//

import Foundation

nonisolated struct PlannedNotification: Equatable, Sendable {
    nonisolated enum Kind: Sendable {
        case checkIn, bill, recurring, renewal
    }

    var id: String
    var kind: Kind
    var fireAt: Date
    var title: String
    var body: String
    var categoryID = ""
    var threadID = ""
    var info: [String: String] = [:]
    /// The occurrence a recurring notification asks about.
    var due: Date?
    /// How many of the same item's occurrences come before this one.
    var rank = 0

    /// Changes whenever a pending copy of this notification is out of date.
    var fingerprint: String {
        ([title, body, categoryID, threadID, String(Int(fireAt.timeIntervalSince1970))]
            + info.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
            .joined(separator: "\u{1F}")
    }
}

/// One occurrence of a recurring item that notifies.
nonisolated struct RecurringNotice: Equatable, Sendable {
    var ruleID: UUID
    var name: String
    var amount: String
    var due: Date
    var isBill = false
    var isPrivate = false
    /// Tula logs it by itself, so there's nothing to answer.
    var autoLogged = false
    /// The amount varies, so it is asked for before anything is logged.
    var asksAmount = false
    var rank = 0
}

nonisolated enum NotificationPlan {
    /// Leaves ten of the 64 free for whatever is scheduled between plans.
    static let capacity = 54
    /// Kept for what isn't planned here: a week of log reminders and of
    /// summaries, the monthly report, nudges, follow-ups.
    static let reserved = 22
    /// Even when follow-ups overrun `reserved`, this much is planned.
    static let minimum = 12
    /// Each kind's own share, most important first. Spare slots go to
    /// whatever comes soonest.
    static let shares: [(kind: PlannedNotification.Kind, slots: Int)] = [
        (.checkIn, 12), (.bill, 8), (.recurring, 10), (.renewal, 2),
    ]
    /// Within a share, one daily item can't crowd out next week's rent.
    static let sharePerItem = 7
    /// Recurring items due in the same minute become one notification from here.
    static let groupFrom = 3

    static let recurringPrefix = "tula.confirm."
    static let recurringGroupRoute = "recurringGroup"
    /// "Paid", which asks how much, and "Skip", for items and bills whose amount varies.
    static let askAmountCategoryID = "tula.recurring.askAmount"
    static let amountVaries = "Amount varies"
    /// Pending requests with these prefixes belong to the plan alone.
    static let ownedPrefixes = ["tula.checkin.", recurringPrefix, "tula.bill.", "tula.renewal."]

    static func owns(_ id: String) -> Bool { ownedPrefixes.contains { id.hasPrefix($0) } }

    // MARK: Choosing

    /// The candidates to queue, soonest first, given `others` pending requests outside the plan.
    static func select(_ candidates: [PlannedNotification], others: Int) -> [PlannedNotification] {
        var seen: Set<String> = []
        let sorted = candidates
            .sorted { $0.fireAt != $1.fireAt ? $0.fireAt < $1.fireAt : $0.id < $1.id }
            .filter { seen.insert($0.id).inserted }
        let budget = max(minimum, capacity - max(others, reserved))
        var chosen: Set<String> = []
        for share in shares {
            let eligible = sorted.filter { $0.kind == share.kind && $0.rank < sharePerItem }
            for planned in eligible.prefix(min(share.slots, budget - chosen.count)) { chosen.insert(planned.id) }
        }
        for planned in sorted where chosen.count < budget { chosen.insert(planned.id) }
        return sorted.filter { chosen.contains($0.id) }
    }

    /// What to change so `pending` (id to fingerprint; nil from versions before the
    /// plan) matches `planned`. The two never share an id, so a removal that iOS
    /// carries out late can't delete a request that was just added.
    static func changes(from pending: [String: String?], to planned: [PlannedNotification])
        -> (remove: [String], add: [PlannedNotification]) {
        let wanted = Set(planned.map(\.id))
        return (
            pending.keys.filter { owns($0) && !wanted.contains($0) }.sorted(),
            planned.filter { pending[$0.id].flatMap { $0 } != $0.fingerprint }
        )
    }

    // MARK: Recurring

    /// One notification per occurrence, or one for all when three or more of
    /// a kind are due in the same minute (items without a time all come at 9:00).
    static func recurring(_ notices: [RecurringNotice], confirmCategoryID: String,
                          detail: NotificationDetail) -> [PlannedNotification] {
        struct Slot: Hashable { var minute: Int; var autoLogged: Bool }
        let slots = Dictionary(grouping: notices) {
            Slot(minute: Int($0.due.timeIntervalSince1970 / 60), autoLogged: $0.autoLogged)
        }
        return slots.values.flatMap { slot in
            slot.count >= groupFrom
                ? [group(slot, detail: detail)]
                : slot.map { single($0, confirmCategoryID: confirmCategoryID, detail: detail) }
        }
    }

    static func recurringID(_ ruleID: UUID, due: Date) -> String {
        "\(recurringPrefix)\(ruleID.uuidString)-\(Int(due.timeIntervalSince1970))"
    }

    private static func single(_ notice: RecurringNotice, confirmCategoryID: String,
                               detail: NotificationDetail) -> PlannedNotification {
        let line = notice.autoLogged ? "Added to today's spending"
            : notice.asksAmount ? "Have you paid it?"
            : notice.isBill ? "Due — tap to log payment" : "Did you have this?"
        let text = NotificationPrivacy.resolve(title: notice.name, body: "\(notice.amount) · \(line)",
                                               kind: notice.isBill ? .bill : .expense,
                                               containsPrivate: notice.isPrivate, detail: detail)
        return PlannedNotification(
            id: recurringID(notice.ruleID, due: notice.due), kind: .recurring, fireAt: notice.due,
            title: text.title, body: text.body,
            categoryID: notice.autoLogged ? "" : notice.asksAmount ? askAmountCategoryID : confirmCategoryID,
            info: ["ruleID": notice.ruleID.uuidString, "ruleName": notice.name],
            due: notice.due, rank: notice.rank
        )
    }

    private static func group(_ notices: [RecurringNotice], detail: NotificationDetail) -> PlannedNotification {
        let sorted = notices.sorted { ($0.name, $0.ruleID.uuidString) < ($1.name, $1.ruleID.uuidString) }
        let first = sorted[0]
        let text = NotificationPrivacy.resolve(
            title: first.autoLogged ? "\(sorted.count) items added today" : "\(sorted.count) items due today",
            body: names(sorted.map(\.name)) + (first.autoLogged ? "." : ". Tap to review."),
            kind: .expense, containsPrivate: sorted.contains(where: \.isPrivate), detail: detail
        )
        return PlannedNotification(
            id: "\(recurringPrefix)group.\(first.autoLogged ? "added" : "due").\(Int(first.due.timeIntervalSince1970 / 60))",
            kind: .recurring, fireAt: first.due, title: text.title, body: text.body,
            info: ["route": recurringGroupRoute], rank: sorted.map(\.rank).min() ?? 0
        )
    }

    /// "Netflix, Rent and SIP", or "Netflix, Rent, SIP and 3 more".
    static func names(_ all: [String]) -> String {
        guard all.count > 3 else {
            return all.count < 2 ? all.joined() : all.dropLast().joined(separator: ", ") + " and " + all[all.count - 1]
        }
        return all.prefix(3).joined(separator: ", ") + " and \(all.count - 3) more"
    }
}
