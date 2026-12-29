//
//  DeliveryCheckIns.swift
//  Tula
//
//  "Did the milk come?" a quarter hour after its time, or at the end of its
//  window. Two buttons on the Lock Screen mark the day without opening the
//  app; a day already marked is never asked about.
//

import Foundation
import SwiftData
import UserNotifications

@MainActor
enum DeliveryCheckIns {
    static let deliveryCategoryID = "tula.delivery.checkin"
    static let serviceCategoryID = "tula.service.checkin"
    static let cameActionID = "tula.checkin.came"
    static let missedActionID = "tula.checkin.missed"
    private static let identifierPrefix = "tula.checkin."
    /// Days ahead to plan; `NotificationPlan` keeps the soonest that fit.
    static let daysAhead = 7

    static func handles(categoryID id: String) -> Bool {
        id == deliveryCategoryID || id == serviceCategoryID
    }

    /// Registered by `NotificationManager.registerCategories()`. No
    /// `.foreground`: an answer saves without opening the app.
    static func notificationCategories() -> [UNNotificationCategory] {
        func category(_ id: String, came: String, missed: String) -> UNNotificationCategory {
            UNNotificationCategory(
                identifier: id,
                actions: [
                    UNNotificationAction(identifier: cameActionID, title: came, options: []),
                    UNNotificationAction(identifier: missedActionID, title: missed, options: []),
                ],
                intentIdentifiers: [],
                hiddenPreviewsBodyPlaceholder: NotificationPrivacy.hiddenPreviewPlaceholder,
                options: []
            )
        }
        return [
            category(deliveryCategoryID, came: "Came", missed: "Didn't come"),
            category(serviceCategoryID, came: "Present", missed: "On leave"),
        ]
    }

    // MARK: - Scheduling

    /// The moments to ask over the next `days` days: scheduled days whose
    /// check-in time is still ahead of `now` and that nobody has marked.
    static func checkInDates(for supplier: Supplier, from now: Date, days: Int = daysAhead,
                             calendar: Calendar = .current) -> [Date] {
        guard let minute = supplier.checkInMinute, !supplier.isPaused else { return [] }
        let today = calendar.startOfDay(for: now)
        return (0..<days).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: today),
                  supplier.isScheduled(day), !supplier.isMarked(day),
                  let at = calendar.date(byAdding: .minute, value: minute, to: day),
                  at > now
            else { return nil }
            return at
        }
    }

    static func notifications(for supplier: Supplier, from now: Date) -> [PlannedNotification] {
        let isGeneric = NotificationPrivacy.mustBeGeneric(containsPrivate: false)
        return checkInDates(for: supplier, from: now).map { date in
            let dayKey = DayKey.string(from: date)
            return PlannedNotification(
                id: "\(identifierPrefix)\(supplier.id.uuidString).\(dayKey)", kind: .checkIn, fireAt: date,
                title: isGeneric ? "Tula" : title(supplier),
                body: isGeneric ? (supplier.isService ? "Did they come today?" : "Did today's delivery come?") : dueLine(supplier),
                categoryID: supplier.isService ? serviceCategoryID : deliveryCategoryID,
                threadID: "tula.checkin",
                info: ["supplierID": supplier.id.uuidString, "day": dayKey]
            )
        }
    }

    private static func title(_ supplier: Supplier) -> String {
        supplier.isService ? "Is \(supplier.name) here today?" : "Did the \(supplier.shortTitle.lowercased()) come?"
    }

    /// "Usually 8:00 AM" or "Due 9:00–10:00 AM".
    private static func dueLine(_ supplier: Supplier) -> String {
        switch supplier.timingValue {
        case .fixed: return "Usually \(clock(supplier.fixedTime ?? 0))"
        case .window: return "Due \(clock(supplier.windowStart ?? 0))–\(clock(supplier.windowEnd ?? 0))"
        case .varies: return ""
        }
    }

    /// Minutes from midnight in the user's clock style.
    nonisolated static func clock(_ minutes: Int) -> String {
        let day = Calendar.current.startOfDay(for: .now)
        let date = Calendar.current.date(byAdding: .minute, value: minutes, to: day) ?? day
        return date.formatted(date: .omitted, time: .shortened)
    }

    // MARK: - Answers

    /// Marks the day from a Lock Screen button. A plain tap only opens the app.
    static func handle(_ response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        guard action == cameActionID || action == missedActionID else { return }
        let info = response.notification.request.content.userInfo
        guard let idString = info["supplierID"] as? String,
              let supplierID = UUID(uuidString: idString),
              let day = (info["day"] as? String).flatMap({ DayKey.date(from: $0) }),
              let container = RecurringConfirmationHandler.sharedContainer()
        else { return }

        let context = ModelContext(container)
        let fetch = FetchDescriptor<Supplier>(predicate: #Predicate { $0.id == supplierID })
        // Deleted since, or already marked in the app: the later answer wins.
        guard let supplier = (try? context.fetch(fetch))?.first, !supplier.isMarked(day) else { return }
        DeliveryBook.apply(to: supplier, days: [day], in: context) {
            $0.setQuantity(action == cameActionID ? max(1, $0.usualQuantity(on: day)) : 0, on: day)
        }
        await NotificationPlanner.planNow()
    }
}
