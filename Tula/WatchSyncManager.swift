import Foundation
import SwiftData
import WatchConnectivity

/// iPhone side of the Apple Watch bridge.
///
/// **Outbound** — every `WidgetRefresh.refresh` call (app foreground, every
/// save path, share-extension Darwin ping) also pushes a `WatchSnapshot`
/// through `updateApplicationContext`. Latest-value semantics mean the
/// watch always wakes up to the current day's numbers, even if it was
/// asleep for a dozen refreshes.
///
/// **Inbound** — the watch sends `WatchLogRequest`s and
/// `WatchDeleteRequest`s. When the phone is reachable they arrive via
/// `sendMessage` and get an immediate reply; when it isn't, they queue
/// through `transferUserInfo` and arrive whenever the system next delivers.
/// Both paths funnel into `process(_:)`, which commits through
/// `ExpenseWriter` so the watch gets the same learning, widget and
/// reminder side effects as every other surface.
///
/// WatchConnectivity is only available to the main app process, which is
/// why this lives in the Tula target alone and hooks into `WidgetRefresh`
/// via a closure rather than being called from the shared file.
final class WatchSyncManager: NSObject {

    static let shared = WatchSyncManager()

    private var activated = false

    private var session: WCSession? {
        WCSession.isSupported() ? WCSession.default : nil
    }

    // MARK: - Lifecycle

    /// Idempotent. Call once at app launch.
    func activate() {
        guard let session, !activated else { return }
        activated = true
        session.delegate = self
        session.activate()
    }

    // MARK: - Outbound

    /// Builds a snapshot from `context` and pushes it to the watch. Silent
    /// no-op when there's no paired watch with Tula installed.
    func pushSnapshot(using context: ModelContext) {
        guard let session,
              session.activationState == .activated,
              session.isPaired,
              session.isWatchAppInstalled else { return }
        let snapshot = Self.buildSnapshot(using: context)
        guard let data = WatchSyncCodec.encode(snapshot) else { return }
        try? session.updateApplicationContext([WatchSyncKeys.snapshot: data])
        pushComplicationIfNeeded(snapshot, data: data, session: session)
    }

    // MARK: - Complication

    private static let complicationFingerprintKey = "watchComplicationFingerprint"

    /// Wakes the watch app in the background so the watch-face complication
    /// updates without the user opening anything. The system budgets about
    /// 50 of these a day, so only spend one when a number the face actually
    /// shows has changed — not on every foreground or no-op refresh.
    private func pushComplicationIfNeeded(_ snapshot: WatchSnapshot, data: Data, session: WCSession) {
        guard session.isComplicationEnabled,
              session.remainingComplicationUserInfoTransfers > 0 else { return }

        let day = Calendar.current.startOfDay(for: snapshot.generatedAt).timeIntervalSince1970
        let fingerprint = "\(day)|\(snapshot.todayTotal)|\(snapshot.monthTotal)"
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: Self.complicationFingerprintKey) != fingerprint else { return }

        defaults.set(fingerprint, forKey: Self.complicationFingerprintKey)
        session.transferCurrentComplicationUserInfo([WatchSyncKeys.snapshot: data])
    }

    /// Opens the shared store and pushes. Used from delegate callbacks
    /// where no context is in hand.
    private func pushSnapshotFromStore() {
        guard let container = RecurringConfirmationHandler.sharedContainer() else { return }
        pushSnapshot(using: ModelContext(container))
    }

    // MARK: - Snapshot builder

    static func buildSnapshot(using context: ModelContext) -> WatchSnapshot {
        let calendar = Calendar.current
        let now = Date.now
        let dayStart = calendar.startOfDay(for: now)
        let monthStart = calendar.dateInterval(of: .month, for: now)?.start ?? dayStart
        let trailStart = calendar.date(byAdding: .day, value: -6, to: dayStart) ?? dayStart
        // Early in the month the 7-day trail reaches back into last month,
        // so fetch from whichever boundary is earlier.
        let fetchStart = min(monthStart, trailStart)

        let expenseFetch = FetchDescriptor<Expense>(
            predicate: #Predicate { $0.date >= fetchStart },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        // Like the widget, the watch has no unlock: private and vault spend
        // is left out entirely, totals included.
        let scope = PrivacyScope.make(in: context)
        let expenses = ((try? context.fetch(expenseFetch)) ?? []).filter { !scope.isPrivate($0) }

        let monthTotal = expenses
            .filter { calendar.isDate($0.date, equalTo: now, toGranularity: .month) }
            .reduce(0) { $0 + $1.spendAmount }

        var dailyTotals = Array(repeating: 0.0, count: 7)
        for expense in expenses {
            let start = calendar.startOfDay(for: expense.date)
            guard let daysAgo = calendar.dateComponents([.day], from: start, to: dayStart).day,
                  (0..<7).contains(daysAgo) else { continue }
            dailyTotals[6 - daysAgo] += expense.spendAmount
        }

        let todayExpenses = expenses.filter { calendar.isDate($0.date, inSameDayAs: now) }
        let todayTotal = todayExpenses.reduce(0) { $0 + $1.spendAmount }
        let todaySplit = PrivacyFilter.split(todayExpenses, revealed: false) { scope.isPrivate($0) }
        let todayEntries = todaySplit.visible
            .prefix(25)
            .map { expense in
                WatchSnapshot.Entry(
                    id: expense.id,
                    amount: expense.amount,
                    title: expense.merchant
                        ?? expense.category?.name
                        ?? expense.items.first?.name
                        ?? "Expense",
                    colorHex: expense.category?.colorHex ?? "#D97706",
                    iconKey: expense.category?.iconKey ?? "indianrupeesign.circle",
                    date: expense.date
                )
            }

        let categoryFetch = FetchDescriptor<Category>(
            predicate: #Predicate { $0.isArchived == false },
            sortBy: [SortDescriptor(\.sortOrder)]
        )
        let categories = ((try? context.fetch(categoryFetch)) ?? [])
            .filter { !$0.isPrivate }
            .prefix(16)
            .map { WatchSnapshot.Chip(id: $0.id, name: $0.name, colorHex: $0.colorHex, iconKey: $0.iconKey) }

        let accountFetch = FetchDescriptor<Account>(
            predicate: #Predicate { $0.isArchived == false },
            sortBy: [SortDescriptor(\.sortOrder)]
        )
        let activeAccounts = ((try? context.fetch(accountFetch)) ?? []).filter { !$0.isVault }
        let accounts = activeAccounts
            .map { WatchSnapshot.Chip(id: $0.id, name: $0.name, colorHex: $0.colorHex, iconKey: $0.iconKey) }

        let currencyCode = UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"

        return WatchSnapshot(
            currencyCode: currencyCode,
            todayTotal: todayTotal,
            monthTotal: monthTotal,
            dailyTotals: dailyTotals,
            todayExpenses: Array(todayEntries),
            categories: Array(categories),
            accounts: accounts,
            defaultAccountID: resolveDefaultAccount(from: activeAccounts)?.id,
            processedRequestIDs: processedRequestIDs,
            generatedAt: now,
            hideNumbers: PrivacyDisplay.shared.hideNumbers,
            privateTodayTotal: PrivacyFilter.aggregate(todaySplit.hidden, amount: \.spendAmount).total
        )
    }

    /// Last account used, falling back to the first active one. Mirrors
    /// `HomeView.defaultAccount` and the notification/Siri handlers.
    private static func resolveDefaultAccount(from accounts: [Account]) -> Account? {
        let active = accounts.filter { !$0.isArchived }
        let stored = UserDefaults.standard.string(forKey: "lastUsedAccountID") ?? ""
        if !stored.isEmpty, let uuid = UUID(uuidString: stored),
           let match = active.first(where: { $0.id == uuid }) {
            return match
        }
        return active.first
    }

    // MARK: - Inbound: message routing

    /// Handles everything a watch payload can carry and returns the reply.
    /// Shared by the interactive (`sendMessage`) and queued
    /// (`transferUserInfo`) channels. A queued request has nobody waiting for the reply, and the watch has already
    /// shown it as saved, so when it couldn't be logged the phone says so.
    private func process(_ payload: [String: Any], canReply: Bool = true) -> [String: Any] {
        var reply: [String: Any] = [:]
        var response: WatchLogResponse?

        if let data = payload[WatchSyncKeys.logRequest] as? Data,
           let request = WatchSyncCodec.decode(WatchLogRequest.self, from: data) {
            response = handle(request)
            if !canReply, response?.success == false {
                let said = request.text ?? request.amount.map { Currency.format($0, code: "INR") } ?? "Expense"
                Task { await QuickLogNotificationHandler.notifyNotLogged(said, why: "You said this on your Watch, but Tula wasn't sure about it. Tap to add it.") }
                // Takes the row off the watch, which would otherwise count it for good.
                Self.markProcessed(request.id)
            }
        } else if let data = payload[WatchSyncKeys.deleteRequest] as? Data,
                  let request = WatchSyncCodec.decode(WatchDeleteRequest.self, from: data) {
            response = handle(request)
        }

        if let response, let data = WatchSyncCodec.encode(response) {
            reply[WatchSyncKeys.logResponse] = data
        }

        // A bare refresh ask, or a dedup/failure response with no snapshot
        // attached: include the current snapshot so the watch reconciles.
        let wantsRefresh = payload[WatchSyncKeys.refreshRequest] != nil
        if wantsRefresh || response?.snapshot == nil,
           let container = RecurringConfirmationHandler.sharedContainer() {
            let snapshot = Self.buildSnapshot(using: ModelContext(container))
            if let data = WatchSyncCodec.encode(snapshot) {
                reply[WatchSyncKeys.snapshot] = data
            }
        }
        return reply
    }

    // MARK: - Inbound: log

    /// Commits a watch request. Idempotent on `request.id`: a request that
    /// raced between the interactive and queued channels is logged once.
    private func handle(_ request: WatchLogRequest) -> WatchLogResponse {
        if Self.processedRequestIDs.contains(request.id) {
            return WatchLogResponse(requestID: request.id, success: true,
                                    message: "Already logged", snapshot: nil)
        }

        guard let container = RecurringConfirmationHandler.sharedContainer() else {
            return failure(request.id, "Couldn't open your data on iPhone.")
        }
        let context = ModelContext(container)

        let accounts = (try? context.fetch(FetchDescriptor<Account>())) ?? []
        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let active = accounts.filter { !$0.isArchived }

        let account = request.accountID.flatMap { id in active.first { $0.id == id } }
            ?? Self.resolveDefaultAccount(from: active)
        guard let account else {
            return failure(request.id, "Add an account in Tula on iPhone first.")
        }
        let category = request.categoryID.flatMap { id in categories.first { $0.id == id } }

        var created: [Expense] = []
        let text = request.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !text.isEmpty {
            switch UnseenEntry.read(text, account: account, category: category, saidAt: request.date, in: context) {
            case .other(let message, let isLogged):
                guard isLogged else { return failure(request.id, message) }
                Self.markProcessed(request.id)
                return WatchLogResponse(requestID: request.id, success: true, message: message, snapshot: Self.buildSnapshot(using: context))
            case .expenses(let entry):
                // No review card on the watch, so an entry in doubt isn't saved.
                if let question = entry.question { return failure(request.id, "Not logged. \(question) Add it on iPhone.") }
                created = entry.save(.watch, in: context)
            }
        } else if let amount = request.amount, amount > 0 {
            let expense = Expense(
                amount: amount,
                date: request.date,
                source: .watch,
                category: category,
                account: account
            )
            created = ExpenseWriter.commit(built: [expense], in: context)
        }

        guard !created.isEmpty else {
            return failure(request.id, "Nothing to log.")
        }

        Self.markProcessed(request.id)
        UsageCounter.count(.addWatch)
        UserDefaults.standard.set(account.id.uuidString, forKey: "lastUsedAccountID")

        let total = created.reduce(0) { $0 + $1.amount }
        let formatted = Currency.format(total, code: account.currencyCode)
        let label = created.first?.category?.name ?? created.first?.merchant
        let message = label.map { "Logged \(formatted) · \($0)" } ?? "Logged \(formatted)"

        return WatchLogResponse(
            requestID: request.id,
            success: true,
            message: message,
            snapshot: Self.buildSnapshot(using: context)
        )
    }

    // MARK: - Inbound: delete

    /// Deletes an expense the user swiped away on the watch. Goes through
    /// `ExpenseWriter.revert` so widgets (and, via the hook, the watch
    /// context) refresh exactly like an in-app undo.
    private func handle(_ request: WatchDeleteRequest) -> WatchLogResponse {
        if Self.processedRequestIDs.contains(request.id) {
            return WatchLogResponse(requestID: request.id, success: true,
                                    message: "Already deleted", snapshot: nil)
        }

        guard let container = RecurringConfirmationHandler.sharedContainer() else {
            return failure(request.id, "Couldn't open your data on iPhone.")
        }
        let context = ModelContext(container)

        let targetID = request.expenseID
        let fetch = FetchDescriptor<Expense>(predicate: #Predicate { $0.id == targetID })
        guard let expense = (try? context.fetch(fetch))?.first else {
            // Already gone (deleted on the phone first). Still a success
            // from the watch's point of view.
            Self.markProcessed(request.id)
            return WatchLogResponse(requestID: request.id, success: true,
                                    message: "Already deleted",
                                    snapshot: Self.buildSnapshot(using: context))
        }

        let formatted = Currency.format(expense.amount, code: expense.account?.currencyCode ?? "INR")
        ExpenseWriter.revert([expense], in: context)
        Self.markProcessed(request.id)

        return WatchLogResponse(
            requestID: request.id,
            success: true,
            message: "Deleted \(formatted)",
            snapshot: Self.buildSnapshot(using: context)
        )
    }

    private func failure(_ requestID: UUID, _ message: String) -> WatchLogResponse {
        WatchLogResponse(requestID: requestID, success: false, message: message, snapshot: nil)
    }

    // MARK: - Dedup ledger

    private static let processedKey = "watchProcessedRequestIDs"

    private static var processedRequestIDs: [UUID] {
        (UserDefaults.standard.stringArray(forKey: processedKey) ?? [])
            .compactMap(UUID.init(uuidString:))
    }

    private static func markProcessed(_ id: UUID) {
        var ids = UserDefaults.standard.stringArray(forKey: processedKey) ?? []
        ids.append(id.uuidString)
        if ids.count > 50 { ids.removeFirst(ids.count - 50) }
        UserDefaults.standard.set(ids, forKey: processedKey)
    }
}

// MARK: - WCSessionDelegate

extension WatchSyncManager: WCSessionDelegate {

    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        guard activationState == .activated else { return }
        // Seed a freshly installed watch app so it isn't empty on first open.
        Task { @MainActor in
            self.pushSnapshotFromStore()
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // Required after the user switches watches.
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            self.pushSnapshotFromStore()
        }
    }

    /// Interactive channel — phone is reachable, the watch waits for a reply.
    nonisolated func session(_ session: WCSession,
                             didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        let payload = Self.dataOnly(message)
        Task { @MainActor in
            replyHandler(self.process(payload))
        }
    }

    /// Fire-and-forget interactive message (no reply expected).
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let payload = Self.dataOnly(message)
        Task { @MainActor in
            _ = self.process(payload, canReply: false)
        }
    }

    /// Background queue — delivered whenever the system gets around to it,
    /// including when the watch app logged while the phone was unreachable.
    /// `process` commits and the resulting `WidgetRefresh` pushes a fresh
    /// context, which is how the watch's pending row clears.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let payload = Self.dataOnly(userInfo)
        Task { @MainActor in
            _ = self.process(payload, canReply: false)
            self.pushSnapshotFromStore()
        }
    }

    /// Keeps only the `Data`/`Bool` values we understand so the dictionary
    /// crossing into the main-actor task is made of Sendable types.
    private nonisolated static func dataOnly(_ message: [String: Any]) -> [String: Any] {
        var out: [String: Any] = [:]
        for key in [WatchSyncKeys.logRequest, WatchSyncKeys.deleteRequest] {
            if let data = message[key] as? Data { out[key] = data }
        }
        if message[WatchSyncKeys.refreshRequest] != nil { out[WatchSyncKeys.refreshRequest] = true }
        return out
    }
}
