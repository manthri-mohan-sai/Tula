//
//  NotificationPrivacy.swift
//  Tula
//
//  Every notification that would show an amount, merchant, category or bill
//  name passes through here. With App lock or Hide numbers on, or when the
//  item is private, it says only what kind of thing happened.
//

import Foundation
import UserNotifications

nonisolated enum NotificationPrivacy {
    nonisolated enum Kind: Sendable {
        case expense, budget, summary, bill, report
    }

    static func genericText(for kind: Kind) -> (title: String, body: String) {
        switch kind {
        case .expense: return ("Tula", "New expense added")
        case .budget: return ("Tula", "Budget update")
        case .summary: return ("Tula", "Your spending summary is ready")
        case .bill: return ("Tula", "Bill reminder")
        case .report: return ("Tula", "Your monthly report is ready")
        }
    }

    /// Pure decision: whether the detailed text may be shown.
    static func mustBeGeneric(containsPrivate: Bool, hideNumbers: Bool, lockOn: Bool) -> Bool {
        containsPrivate || hideNumbers || lockOn
    }

    static func resolve(title: String, body: String, kind: Kind, containsPrivate: Bool,
                        hideNumbers: Bool, lockOn: Bool) -> (title: String, body: String) {
        mustBeGeneric(containsPrivate: containsPrivate, hideNumbers: hideNumbers, lockOn: lockOn)
            ? genericText(for: kind)
            : (title, body)
    }

    /// Rewrites `content` in place from the current settings.
    static func apply(to content: UNMutableNotificationContent, kind: Kind, containsPrivate: Bool = false) {
        guard mustBeGeneric(containsPrivate: containsPrivate,
                            hideNumbers: PrivacyDisplay.shared.hideNumbers,
                            lockOn: PrivacySettings.lockMode.isOn) else { return }
        let text = genericText(for: kind)
        content.title = text.title
        content.subtitle = ""
        content.body = text.body
    }

    /// Lock-screen placeholder when the user hides previews.
    static let hiddenPreviewPlaceholder = "Tula"
}
