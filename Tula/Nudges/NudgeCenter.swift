//
//  NudgeCenter.swift
//  Tula
//
//  Gathers the facts for `NudgeEngine` and keeps at most one nudge scheduled.
//  Runs with every notification refresh (each save, foreground and background
//  wake), so the pending text always matches the current data.
//

import Foundation
import SwiftData
import UserNotifications

@MainActor
enum NudgeCenter {
    static let toneKey = "nudgeTone"
    private static let categoryID = "tula.nudge"
    private static let fewerActionID = "tula.nudge.fewer"
    private static let requestID = "tula.nudge.next"
    private static let stateKey = "nudges.state.v1"
    private static let allowedKey = "nudges.notificationsAllowed"

    static var tone: NudgeTone {
        NudgeTone(rawValue: UserDefaults.standard.string(forKey: toneKey) ?? "") ?? .playful
    }

    // MARK: - Scheduling

    static func refresh(using context: ModelContext, now: Date = .now) {
        Task { await updateAllowed() }
        var state = loadState()
        state.settle(now: now)
        state.planned = schedule(using: context, state: state, now: now)
        if state.planned == nil {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [requestID])
        }
        save(state)
    }

    /// Schedules the next nudge, replacing any pending one. Nil when there is nothing worth saying.
    private static func schedule(using context: ModelContext, state: NudgeState, now: Date) -> NudgeState.Sent? {
        // With details or numbers hidden a nudge has nothing left to say.
        guard tone != .essentials,
              UserDefaults.standard.bool(forKey: allowedKey),
              !NotificationPrivacy.mustBeGeneric(containsPrivate: false),
              !PrivacyDisplay.shared.hideNumbers,
              let fireAt = NudgeEngine.nextSlot(after: now),
              state.hasRoom(at: fireAt),
              let candidate = NudgeEngine.pick(facts(using: context, fireAt: fireAt), state: state, now: now, fireAt: fireAt),
              let line = NudgeLines.pick(for: candidate, tone: tone, history: state.history)
        else { return nil }

        let code = UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let text = line.filled(with: candidate) { Currency.format((Double($0) / 100).rounded(), code: code) }
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        content.sound = .default
        content.categoryIdentifier = categoryID
        content.threadIdentifier = categoryID
        content.userInfo = ["nudgeKind": candidate.kind.rawValue, "nudgeKey": candidate.key]

        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fireAt)
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: requestID, content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        )) { _ in }
        return NudgeState.Sent(kind: candidate.kind, key: candidate.key, lineID: line.id, at: fireAt)
    }

    /// Permission can only be read asynchronously, so the last known answer
    /// is stored for the next refresh. Without it, nudges iOS never showed
    /// would count as ignored.
    static func updateAllowed() async {
        let status = await NotificationManager.currentStatus()
        UserDefaults.standard.set(status == .authorized || status == .provisional, forKey: allowedKey)
    }

    // MARK: - Facts

    private static func facts(using context: ModelContext, fireAt: Date) -> NudgeFacts {
        let calendar = Calendar.current
        let month = calendar.dateInterval(of: .month, for: fireAt)?.start ?? fireAt
        let lastMonth = calendar.date(byAdding: .month, value: -1, to: month) ?? month
        let start = min(lastMonth, fireAt.addingTimeInterval(-35 * 86_400))
        let expenses = (try? context.fetch(FetchDescriptor<Expense>(
            predicate: #Predicate { $0.date >= start && $0.date <= fireAt }
        ))) ?? []
        let scope = PrivacyScope.make(in: context)

        return NudgeFacts(
            spends: expenses.map { spend($0, scope: scope) },
            noSpendDays: NoSpendDayStore(raw: UserDefaults.standard.string(forKey: "noSpendDaysRaw") ?? "").keys,
            budget: budget(using: context, expenses: expenses, fireAt: fireAt),
            prices: prices(in: expenses, scope: scope)
        )
    }

    private static func spend(_ expense: Expense, scope: PrivacyScope) -> NudgeSpend {
        let payee = ReviewCounterparty(merchant: expense.merchant)
        return NudgeSpend(
            date: expense.date,
            paise: Int((expense.spendAmount * 100).rounded()),
            category: expense.category?.name.lowercased(),
            merchant: payee?.kind == .merchant ? payee?.title : nil,
            isPrivate: scope.isPrivate(expense),
            isRecurring: expense.recurringRule != nil
        )
    }

    private static func budget(using context: ModelContext, expenses: [Expense], fireAt: Date) -> NudgeBudget? {
        let budgets = (try? context.fetch(FetchDescriptor<Budget>())) ?? []
        guard let overall = budgets.first(where: {
            $0.isActive && !$0.isVault && $0.category == nil && $0.period == .monthly && $0.amount > 0
        }) else { return nil }
        let spent = overall.spent(in: expenses, now: fireAt)
        return NudgeBudget(leftPaise: Int(((overall.amount - spent) * 100).rounded()),
                           spentFraction: overall.progress(spent: spent),
                           elapsedFraction: overall.elapsedFraction(now: fireAt))
    }

    /// Item prices are a Plus feature, as in Price memory.
    private static func prices(in expenses: [Expense], scope: PrivacyScope) -> [NudgePrice] {
        guard EntitlementsStore.shared.access(.receiptItems).isGranted else { return [] }
        let inputs = expenses.flatMap { expense -> [PriceMemory.Input] in
            guard let category = expense.category,
                  NudgeRules.priceCategories.contains(category.name.lowercased()),
                  !scope.isPrivate(expense) else { return [] }
            // An item filed elsewhere (medicine on a grocery bill) stays out.
            return expense.items
                .filter { $0.categoryID == nil || $0.categoryID == category.id }
                .map { PriceMemory.Input(name: $0.name, price: $0.price, quantity: $0.quantity,
                                         date: expense.date, merchant: expense.merchant) }
        }
        return PriceMemory.points(inputs).map {
            NudgePrice(key: $0.key, name: $0.name, date: $0.date, merchant: $0.merchant, paise: $0.unit)
        }
    }

    // MARK: - Actions

    static func notificationCategories() -> [UNNotificationCategory] {
        [UNNotificationCategory(
            identifier: categoryID,
            actions: [UNNotificationAction(identifier: fewerActionID, title: "Fewer like this", options: [])],
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: NotificationPrivacy.hiddenPreviewPlaceholder,
            options: []
        )]
    }

    static func handles(categoryID id: String) -> Bool { id == categoryID }

    static func handle(_ response: UNNotificationResponse) {
        let info = response.notification.request.content.userInfo
        guard let kind = (info["nudgeKind"] as? String).flatMap(NudgeKind.init),
              let key = info["nudgeKey"] as? String else { return }
        var state = loadState()
        state.settle(now: .now)
        switch response.actionIdentifier {
        case fewerActionID:
            state.sendFewer(kind, now: .now)
        case UNNotificationDefaultActionIdentifier:
            state.recordTap(kind: kind, key: key)
            if let url = URL(string: kind == .weekend ? "tula://budgets" : "tula://stats") {
                QuickActionRouter.open(url)
            }
        default:
            break
        }
        save(state)
    }

    // MARK: - Storage

    private static func loadState() -> NudgeState {
        UserDefaults.standard.data(forKey: stateKey)
            .flatMap { try? JSONDecoder().decode(NudgeState.self, from: $0) } ?? NudgeState()
    }

    private static func save(_ state: NudgeState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        UserDefaults.standard.set(data, forKey: stateKey)
    }
}
