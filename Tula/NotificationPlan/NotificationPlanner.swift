//
//  NotificationPlanner.swift
//  Tula
//
//  The only place that queues or removes check-in, recurring, bill and renewal
//  notifications. Anything that changes one of them saves, then calls
//  `requestPlan()`; the plan is worked out again from the store. Cancelling
//  one by hand isn't needed: what's no longer due isn't in the next plan.
//

import Foundation
import os
import SwiftData
import UserNotifications

@MainActor
enum NotificationPlanner {
    private static let logger = Logger(subsystem: "com.app.Tula", category: "NotificationPlanner")
    private static let fingerprintKey = "plan"
    private static var container: ModelContainer?
    private static var running: Task<Void, Never>?
    /// Something changed since the current pass read the store, so it goes round again.
    private static var isStale = false

    /// The app's own container; background wakes without one open their own.
    static func use(_ container: ModelContainer) { self.container = container }

    /// Plans shortly, folding several changes into one pass. Call after saving.
    nonisolated static func requestPlan() {
        Task { @MainActor in start(after: .milliseconds(300)) }
    }

    /// Plans now and returns when it's done, for background wakes that iOS
    /// suspends as soon as they report completion.
    static func planNow() async {
        start(after: .zero)
        await running?.value
    }

    /// One pass at a time: each `await` inside a pass would otherwise let
    /// another one interleave and bring back a day that was just marked.
    private static func start(after delay: Duration) {
        isStale = true
        guard running == nil else { return }
        running = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            while isStale {
                isStale = false
                await pass()
            }
            running = nil
        }
    }

    // MARK: - One pass

    private static func pass() async {
        if container == nil { container = RecurringConfirmationHandler.sharedContainer() }
        guard let container else { return }
        let status = await NotificationManager.currentStatus()
        let isAllowed = status == .authorized || status == .provisional || status == .ephemeral
        // Walks every rule's schedule, which is too slow for the main thread.
        let notices = isAllowed
            ? await Task.detached { RecurringEngine.upcomingNotices(in: ModelContext(container)) }.value
            : []
        let pending = await pendingFingerprints()

        // No suspension from here to `apply`: what's read is what's queued.
        let planned = isAllowed
            ? NotificationPlan.select(candidates(notices: notices, in: ModelContext(container)),
                                      others: pending.keys.count { !NotificationPlan.owns($0) })
            : []
        apply(NotificationPlan.changes(from: pending, to: planned))
        await reportMissing(planned)
    }

    private static func candidates(notices: [RecurringNotice], in context: ModelContext) -> [PlannedNotification] {
        let now = Date.now
        let suppliers = (try? context.fetch(FetchDescriptor<Supplier>())) ?? []
        let bills = (try? context.fetch(FetchDescriptor<RecurringRule>(predicate: #Predicate { $0.isBill == true }))) ?? []
        let renewals = (try? context.fetch(FetchDescriptor<Renewal>())) ?? []
        return suppliers.flatMap { DeliveryCheckIns.notifications(for: $0, from: now) }
            + BillReminderEngine.notifications(for: bills, now: now)
            + NotificationPlan.recurring(notices, confirmCategoryID: NotificationManager.confirmCategoryID,
                                         detail: PrivacySettings.notificationDetail)
            + renewals.flatMap { RenewalNotifications.notifications(for: $0, now: now) }
    }

    private static func pendingFingerprints() async -> [String: String?] {
        let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
        return Dictionary(requests.map { ($0.identifier, $0.content.userInfo[fingerprintKey] as? String) },
                          uniquingKeysWith: { first, _ in first })
    }

    private static func apply(_ changes: (remove: [String], add: [PlannedNotification])) {
        let center = UNUserNotificationCenter.current()
        if !changes.remove.isEmpty { center.removePendingNotificationRequests(withIdentifiers: changes.remove) }
        // Soonest last: if iOS ever does drop some, it drops the oldest added.
        for planned in changes.add.reversed() { center.add(request(for: planned)) }
    }

    static func request(for planned: PlannedNotification) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = planned.title
        content.body = planned.body
        content.sound = .default
        content.categoryIdentifier = planned.categoryID
        content.threadIdentifier = planned.threadID
        var info: [String: Any] = planned.info
        info[fingerprintKey] = planned.fingerprint
        if let due = planned.due { info["dueDate"] = due.timeIntervalSince1970 }
        content.userInfo = info
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: planned.fireAt)
        return UNNotificationRequest(identifier: planned.id, content: content,
                                     trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
    }

    /// iOS drops requests over its limit without an error; this is the only sign.
    private static func reportMissing(_ planned: [PlannedNotification]) async {
        let pending = await pendingFingerprints()
        let soon = Date.now.addingTimeInterval(60)
        let missing = planned.filter { $0.fireAt > soon && pending[$0.id] == nil }.map(\.id)
        if missing.isEmpty {
            logger.info("Planned \(planned.count) of \(pending.count) pending")
        } else {
            logger.error("\(missing.count) planned but not pending, \(pending.count) pending in all: \(missing.joined(separator: ", "), privacy: .public)")
        }
    }
}
