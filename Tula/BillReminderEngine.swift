import Foundation
import SwiftData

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

    /// Each bill's coming reminders at 9:00: some days before, the day before and on the day. A bill whose amount varies has no
    /// other question on the day, so that one comes at the time chosen for it.
    static func notifications(for rules: [RecurringRule], now: Date, calendar: Calendar = .current) -> [PlannedNotification] {
        let currencyCode = UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let scope = PrivacyScopeStore.load()

        return rules.filter { $0.isBill && !$0.isPaused }.flatMap { rule -> [PlannedNotification] in
            guard let dueDate = RecurringEngine.reminderDate(for: rule, now: now) else { return [] }
            // "Notify me" off: only the due-day reminder; a missed bill costs money.
            let offsets = rule.notify ? Set([0, 1, max(rule.reminderDaysBefore, 1)]) : [0]
            let amount = rule.asksAmount ? NotificationPlan.amountVaries : Currency.format(rule.amount, code: currencyCode)

            return offsets.compactMap { offset in
                guard let day = calendar.date(byAdding: .day, value: -offset, to: calendar.startOfDay(for: dueDate)),
                      let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day),
                      case let fireAt = offset == 0 && rule.asksAmount && rule.hasSpecificTime ? dueDate : morning,
                      fireAt > now
                else { return nil }
                let copy = switch offset {
                case 0: (title: "\(rule.name) is due today", body: "\(amount) · \(rule.asksAmount ? "Have you paid it?" : "Tap to mark as paid.")")
                case 1: (title: "\(rule.name) due tomorrow", body: "\(amount) · Don't forget to pay.")
                default: (title: "\(rule.name) due in \(offset) days", body: "\(amount) · Heads up on your upcoming bill.")
                }
                let text = NotificationPrivacy.resolve(title: copy.title, body: copy.body, kind: .bill,
                                                       containsPrivate: scope.isPrivate(rule),
                                                       detail: PrivacySettings.notificationDetail)
                return PlannedNotification(
                    id: "\(billPrefix)\(rule.id.uuidString)-\(offset)", kind: .bill, fireAt: fireAt,
                    title: text.title, body: text.body, categoryID: rule.asksAmount ? NotificationPlan.askAmountCategoryID : NotificationManager.billCategoryID,
                    info: ["ruleID": rule.id.uuidString, "type": "bill"],
                    due: rule.asksAmount ? dueDate : nil
                )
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
