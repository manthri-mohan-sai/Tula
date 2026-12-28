import Foundation
import UserNotifications

/// The optional "follow up" nudge on a ledger. One pending request per
/// ledger, replaced on every change and removed once it settles. Tula only
/// reminds the user; it never contacts the other person.
@MainActor
enum DebtReminders {

    static func reschedule(for debt: Debt) {
        cancel(for: debt)
        guard let date = debt.remindAt, date > .now, !debt.isSettled else { return }

        let code = UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let amount = Currency.format(debt.outstanding, code: code)
        let content = UNMutableNotificationContent()
        switch debt.direction {
        case .lent:
            content.title = "Follow up with \(PersonName(debt.person).shown)"
            content.body = "\(PersonName(debt.person).shown) still owes you \(amount)."
        case .borrowed:
            content.title = "Pay back \(PersonName(debt.person).shown)"
            content.body = "You still owe \(PersonName(debt.person).shown) \(amount)."
        }
        content.sound = .default
        NotificationPrivacy.apply(to: content, kind: .expense, containsPrivate: debt.touchesVault)

        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        let request = UNNotificationRequest(identifier: requestID(for: debt.id),
                                            content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

    static func cancel(for debt: Debt) {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [requestID(for: debt.id)])
    }

    private static func requestID(for debtID: UUID) -> String {
        "tula.debt.remind.\(debtID.uuidString)"
    }
}
