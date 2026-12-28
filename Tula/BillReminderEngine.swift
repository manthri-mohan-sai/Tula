import Foundation
import SwiftData
import UserNotifications

/// Schedules advance-warning notifications for bill-type recurring rules.
/// Bills get reminders at `reminderDaysBefore`, 1 day before, and on the
/// due date itself. Overdue bills get an additional nudge.
enum BillReminderEngine {

    private static let billPrefix = "tula.bill."

    // MARK: - Due date computation

    /// The bill's oldest unpaid due day, at the start of that day. Same schedule as
    /// the engine that logs it, so the badge and "Paid" always mean the same bill.
    static func nextBillDueDate(for rule: RecurringRule, now: Date = .now) -> Date? {
        guard rule.isBill else { return nil }
        return RecurringEngine.pendingDate(for: rule, now: now).map { Calendar.current.startOfDay(for: $0) }
    }

    /// Days until the next bill due date. Negative means overdue.
    static func daysUntilDue(for rule: RecurringRule, now: Date = .now) -> Int? {
        guard let dueDate = nextBillDueDate(for: rule, now: now) else { return nil }
        let calendar = Calendar.current
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                       to: calendar.startOfDay(for: dueDate)).day
    }

    /// Whether this bill is overdue (past due date, not yet paid).
    static func isOverdue(for rule: RecurringRule, now: Date = .now) -> Bool {
        guard let days = daysUntilDue(for: rule, now: now) else { return false }
        return days < 0
    }

    /// Human-readable countdown string for a bill.
    static func countdownLabel(for rule: RecurringRule, now: Date = .now) -> String {
        guard let days = daysUntilDue(for: rule, now: now) else { return "" }
        if days < -1 { return "Overdue by \(abs(days)) days" }
        if days == -1 { return "Overdue by 1 day" }
        if days == 0 { return "Due today" }
        if days == 1 { return "Due tomorrow" }
        return "Due in \(days) days"
    }

    /// Color for the countdown badge.
    static func countdownColor(for rule: RecurringRule, now: Date = .now) -> CountdownUrgency {
        guard let days = daysUntilDue(for: rule, now: now) else { return .normal }
        if days < 0 { return .overdue }
        if days <= 1 { return .urgent }
        if days <= 3 { return .warning }
        return .normal
    }

    enum CountdownUrgency {
        case normal   // green — >3 days
        case warning  // amber — 1-3 days
        case urgent   // red — due today/tomorrow
        case overdue  // red — past due
    }

    // MARK: - Notification scheduling

    /// Schedule bill reminder notifications for all active bill rules.
    /// Called on app launch and whenever bill rules change.
    static func scheduleBillReminders(rules: [RecurringRule]) {
        // Cancel all existing bill notifications first
        cancelAllBillNotifications()

        let calendar = Calendar.current
        let now = Date.now
        let currencyCode = UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let scope = PrivacyScopeStore.load()

        for rule in rules where rule.isBill && !rule.isPaused {
            guard let dueDate = RecurringEngine.reminderDate(for: rule, now: now) else { continue }
            let dueStart = calendar.startOfDay(for: dueDate)

            // Schedule reminders: N days before, 1 day before, and on due day
            let reminderOffsets: [Int] = {
                // "Notify me" off: only the due-day reminder; a missed bill costs money.
                guard rule.notify else { return [0] }
                var offsets = [0, 1]  // Due day and 1 day before
                if rule.reminderDaysBefore > 1 {
                    offsets.append(rule.reminderDaysBefore)
                }
                return Array(Set(offsets)).sorted(by: >)  // Deduplicate and sort
            }()

            for offset in reminderOffsets {
                guard let reminderDate = calendar.date(byAdding: .day, value: -offset, to: dueStart) else { continue }
                // Don't schedule past notifications
                guard reminderDate > now else { continue }

                let content = UNMutableNotificationContent()
                content.sound = .default
                content.categoryIdentifier = NotificationManager.billCategoryID

                let amountStr = Currency.format(rule.amount, code: currencyCode)

                if offset == 0 {
                    content.title = "\(rule.name) is due today"
                    content.body = "\(amountStr) · Tap to mark as paid."
                } else if offset == 1 {
                    content.title = "\(rule.name) due tomorrow"
                    content.body = "\(amountStr) · Don't forget to pay."
                } else {
                    content.title = "\(rule.name) due in \(offset) days"
                    content.body = "\(amountStr) · Heads up on your upcoming bill."
                }

                NotificationPrivacy.apply(to: content, kind: .bill, containsPrivate: scope.isPrivate(rule))

                content.userInfo = [
                    "ruleID": rule.id.uuidString,
                    "type": "bill"
                ]

                // Schedule at 9 AM on the reminder day
                var comps = calendar.dateComponents([.year, .month, .day], from: reminderDate)
                comps.hour = 9
                comps.minute = 0

                let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
                let id = "\(billPrefix)\(rule.id.uuidString)-\(offset)"
                let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)
                UNUserNotificationCenter.current().add(request) { _ in }
            }
        }
    }

    /// Cancel all pending bill notification requests.
    static func cancelAllBillNotifications() {
        UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
            let ids = requests.filter { $0.identifier.hasPrefix(billPrefix) }.map(\.identifier)
            if !ids.isEmpty {
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
            }
        }
    }

    /// Cancel pending bill notifications for a specific rule.
    /// Called when a bill is skipped or paused so its reminders stop firing.
    static func cancelBillNotifications(for ruleID: UUID) {
        let prefix = "\(billPrefix)\(ruleID.uuidString)"
        UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
            let ids = requests.filter { $0.identifier.hasPrefix(prefix) }.map(\.identifier)
            if !ids.isEmpty {
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
            }
        }
    }

    /// "Pay Now" on a reminder: logs the due bill, dated now. A reminder left over from a
    /// bill already paid in the app does nothing, rather than paying the next one.
    @MainActor
    static func markAsPaid(rule: RecurringRule, in context: ModelContext) {
        guard let due = RecurringEngine.pendingDate(for: rule),
              let days = daysUntilDue(for: rule), days <= maxReminderDays else { return }
        RecurringEngine.logOccurrence(rule: rule, due: due, paidOn: .now, in: context)
        context.safeSave()
        WidgetRefresh.refresh(using: context)
        NotificationManager.refreshDailyReminder(using: context)
    }

    /// The form's longest "Remind N days before".
    private static let maxReminderDays = 14
}
