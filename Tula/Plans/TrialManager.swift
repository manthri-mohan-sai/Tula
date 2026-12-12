//
//  TrialManager.swift
//  Tula
//
//  14-day reverse trial (CONTRACT.md `startTrial`): requested once,
//  silently, after the first anonymous sign-in; retried on the next launch
//  if the device was offline; never prompted. Also owns the trial/promo
//  ending reminder (local notification two days before) and the last-day
//  sheet.
//

import Foundation
import UIKit
import DeviceCheck
import UserNotifications

/// Device signals sent with `startTrial` / `redeemCode`.
enum DeviceIdentity {
    /// Base64 DeviceCheck token, or nil where DeviceCheck is unsupported
    /// (simulator). DEBUG builds send a placeholder there together with the
    /// `development` flag so a debug backend can accept it.
    static func deviceCheckToken() async -> String? {
        if DCDevice.current.isSupported,
           let token = try? await DCDevice.current.generateToken() {
            return token.base64EncodedString()
        }
        #if DEBUG
        return "debug-simulator-token"
        #else
        return nil
        #endif
    }

    static var installId: String {
        UIDevice.current.identifierForVendor?.uuidString ?? "unknown"
    }
}

/// A trial or promo that is ending (or just ended).
struct GrantEnding: Identifiable, Equatable {
    let endsAt: Date
    let isPromo: Bool
    var id: Date { endsAt }
}

nonisolated enum TrialEndingPolicy {
    static let reminderLead: TimeInterval = 2 * 24 * 60 * 60
    static let sheetWindowBefore: TimeInterval = 24 * 60 * 60
    static let sheetWindowAfter: TimeInterval = 2 * 24 * 60 * 60

    /// The last-day sheet shows once per grant: during its final 24 hours,
    /// or within two days after it lapsed (first open after expiry), and
    /// never when the user already has a store subscription.
    static func shouldPresentSheet(endsAt: Date, now: Date, alreadyShownFor: Date?, hasStorePlan: Bool) -> Bool {
        guard !hasStorePlan, alreadyShownFor != endsAt else { return false }
        return now >= endsAt.addingTimeInterval(-sheetWindowBefore)
            && now < endsAt.addingTimeInterval(sheetWindowAfter)
    }

    static func reminderDate(endsAt: Date) -> Date {
        endsAt.addingTimeInterval(-reminderLead)
    }
}

@MainActor
final class TrialManager {
    static let shared = TrialManager()

    private enum Keys {
        static let startResolved = "plans.trialStartResolved"
        static let lastGrantEnd = "plans.lastGrantEnd"
        static let lastGrantIsPromo = "plans.lastGrantIsPromo"
        static let sheetShownFor = "plans.trialEndingSheetShownFor"
    }

    static let reminderID = "tula.plan.grantEnding"

    private let defaults = UserDefaults.standard

    private init() {}

    // MARK: Start

    /// Calls `startTrial` once per install. A definitive server answer
    /// (granted, already used, integrity failed) ends the attempts; network
    /// failures leave it for the next launch.
    func startIfNeeded(backend: TulaBackend, store: EntitlementsStore) async {
        guard backend.isConfigured, !defaults.bool(forKey: Keys.startResolved) else { return }
        let known = store.current
        if store.hasServerData, known.trial.used || !known.trial.eligible || known.plan > .free {
            defaults.set(true, forKey: Keys.startResolved)
            return
        }
        guard let token = await DeviceIdentity.deviceCheckToken() else {
            defaults.set(true, forKey: Keys.startResolved)
            return
        }
        do {
            let granted = try await backend.startTrial(deviceToken: token, installId: DeviceIdentity.installId)
            store.accept(granted)
            defaults.set(true, forKey: Keys.startResolved)
        } catch let error as BackendError {
            switch error {
            case .failedPrecondition, .permissionDenied, .alreadyExists, .invalidArgument:
                defaults.set(true, forKey: Keys.startResolved)
                await store.refresh()
            default:
                break // offline / transient: retry next launch
            }
        } catch {
            // Unknown failure: retry next launch.
        }
    }

    var hasResolvedStart: Bool { defaults.bool(forKey: Keys.startResolved) }

    // MARK: Ending

    /// Remembers the active grant end (it disappears from the entitlements
    /// once the grant lapses) and keeps the reminder notification in sync.
    func track(_ entitlements: Entitlements, hasStorePlan: Bool, upgradePrice: String) {
        if let end = entitlements.timeBoxedGrantEnd {
            defaults.set(end.timeIntervalSince1970, forKey: Keys.lastGrantEnd)
            defaults.set(entitlements.source == .promo, forKey: Keys.lastGrantIsPromo)
            scheduleReminder(endsAt: end, isPromo: entitlements.source == .promo,
                             hasStorePlan: hasStorePlan, upgradePrice: upgradePrice)
        } else {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.reminderID])
        }
    }

    func pendingSheet(hasStorePlan: Bool, now: Date = .now) -> GrantEnding? {
        let raw = defaults.double(forKey: Keys.lastGrantEnd)
        guard raw > 0 else { return nil }
        let end = Date(timeIntervalSince1970: raw)
        let shownRaw = defaults.double(forKey: Keys.sheetShownFor)
        let shown = shownRaw > 0 ? Date(timeIntervalSince1970: shownRaw) : nil
        guard TrialEndingPolicy.shouldPresentSheet(endsAt: end, now: now,
                                                   alreadyShownFor: shown,
                                                   hasStorePlan: hasStorePlan) else { return nil }
        return GrantEnding(endsAt: end, isPromo: defaults.bool(forKey: Keys.lastGrantIsPromo))
    }

    func markSheetShown(_ ending: GrantEnding) {
        defaults.set(ending.endsAt.timeIntervalSince1970, forKey: Keys.sheetShownFor)
    }

    private func scheduleReminder(endsAt: Date, isPromo: Bool, hasStorePlan: Bool, upgradePrice: String) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.reminderID])
        guard !hasStorePlan else { return }
        let fireAt = TrialEndingPolicy.reminderDate(endsAt: endsAt)
        let interval = fireAt.timeIntervalSinceNow
        guard interval > 60 else { return }

        let weekday = endsAt.formatted(.dateTime.weekday(.wide))
        let content = UNMutableNotificationContent()
        content.title = isPromo ? "Your Tula Pro access ends \(weekday)" : "Your Pro trial ends \(weekday)"
        content.body = "Keep Tula AI for \(upgradePrice) — or stay on Free. Nothing is lost."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        center.add(UNNotificationRequest(identifier: Self.reminderID, content: content, trigger: trigger))
    }
}
