import Foundation
import Observation
import WatchConnectivity
import WatchKit

/// Watch side of the iPhone bridge. Owns the latest `WatchSnapshot`, the
/// optimistic queues of logs and deletes awaiting phone confirmation, and
/// the WCSession.
///
/// **Reading** — the phone pushes snapshots through the application
/// context. `receivedApplicationContext` is persisted by the system, so
/// even a cold launch with the phone out of range shows the last known
/// numbers. We additionally mirror into the App Group so the first frame
/// doesn't flash empty and the complication can read it.
///
/// **Writing** — `log(_:)` and `delete(entryID:)` update the UI
/// immediately, then send. Reachable phone: `sendMessage` with a reply that
/// carries a fresh snapshot. Unreachable: `transferUserInfo`, which the
/// system queues and delivers later. The phone records which request IDs
/// it committed in every snapshot, which is how pending state gets cleared
/// on either path.
@Observable
final class WatchSessionStore: NSObject {

    static let shared = WatchSessionStore()

    private(set) var snapshot: WatchSnapshot
    private(set) var pending: [WatchLogRequest]
    private(set) var pendingDeletes: [WatchDeleteRequest]
    private(set) var isReachable = false
    private(set) var isCompanionInstalled = true

    /// Outcome of the most recent log / delete, shown under the Log button
    /// on the root view. Carrying the kind (not just a string) lets the UI
    /// style a failure differently from a confirmation.
    enum Status: Equatable {
        /// The iPhone committed the request.
        case success(String)
        /// The iPhone rejected the request (e.g. couldn't parse dictation).
        case error(String)
        /// Saved on the watch; will be delivered when the iPhone is reachable.
        case queued(String)

        var message: String {
            switch self {
            case .success(let m), .error(let m), .queued(let m): return m
            }
        }

        var isError: Bool {
            if case .error = self { return true }
            return false
        }
    }

    /// Transient confirmation / error line. Cleared automatically a few
    /// seconds after it's set.
    private(set) var status: Status?

    /// Number of logs and deletes still waiting for the iPhone.
    var waitingCount: Int { pending.count + pendingDeletes.count }

    private static let pendingKey = "watch.pending.v1"
    private static let pendingDeletesKey = "watch.pendingDeletes.v1"

    override init() {
        let defaults = UserDefaults.standard
        // The snapshot lives in the App Group so the complication can read
        // it; the pending queues are UI-only and stay in standard defaults.
        snapshot = WatchSharedStorage.read()
        pending = defaults.data(forKey: Self.pendingKey)
            .flatMap { WatchSyncCodec.decode([WatchLogRequest].self, from: $0) } ?? []
        pendingDeletes = defaults.data(forKey: Self.pendingDeletesKey)
            .flatMap { WatchSyncCodec.decode([WatchDeleteRequest].self, from: $0) } ?? []
        super.init()
    }

    // MARK: - Lifecycle

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Asks the phone for a fresh snapshot if it's reachable. Cheap; called
    /// on every appearance of the root view.
    func requestRefresh() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else { return }
        session.sendMessage([WatchSyncKeys.refreshRequest: true], replyHandler: { [weak self] reply in
            let data = reply[WatchSyncKeys.snapshot] as? Data
            Task { @MainActor in
                self?.applySnapshotData(data)
            }
        }, errorHandler: nil)
    }

    // MARK: - Logging

    /// Optimistically records the request and sends it to the phone.
    func log(_ request: WatchLogRequest) {
        pending.append(request)
        persistQueues()
        WKInterfaceDevice.current().play(.click)
        guard let data = WatchSyncCodec.encode(request) else { return }
        send([WatchSyncKeys.logRequest: data])
    }

    // MARK: - Deleting

    /// Swipe-to-delete. A row that hasn't reached the phone yet is simply
    /// withdrawn (and its queued transfer cancelled); a committed row turns
    /// into a delete request the phone applies through `ExpenseWriter`.
    func delete(entryID: UUID) {
        WKInterfaceDevice.current().play(.click)

        if let index = pending.firstIndex(where: { $0.id == entryID }) {
            pending.remove(at: index)
            cancelQueuedTransfer(requestID: entryID)
            persistQueues()
            return
        }

        guard snapshot.todayExpenses.contains(where: { $0.id == entryID }) else { return }
        let request = WatchDeleteRequest(expenseID: entryID)
        pendingDeletes.append(request)
        persistQueues()
        guard let data = WatchSyncCodec.encode(request) else { return }
        send([WatchSyncKeys.deleteRequest: data])
    }

    /// Drops a not-yet-delivered log transfer so the phone never sees it.
    private func cancelQueuedTransfer(requestID: UUID) {
        for transfer in WCSession.default.outstandingUserInfoTransfers {
            guard let data = transfer.userInfo[WatchSyncKeys.logRequest] as? Data,
                  let request = WatchSyncCodec.decode(WatchLogRequest.self, from: data),
                  request.id == requestID else { continue }
            transfer.cancel()
        }
    }

    // MARK: - Transport

    private func send(_ payload: [String: Any]) {
        let session = WCSession.default

        guard session.activationState == .activated else {
            session.transferUserInfo(payload)
            return
        }

        if session.isReachable {
            session.sendMessage(payload, replyHandler: { [weak self] reply in
                let responseData = reply[WatchSyncKeys.logResponse] as? Data
                let snapshotData = reply[WatchSyncKeys.snapshot] as? Data
                Task { @MainActor in
                    self?.applyResponseData(responseData)
                    self?.applySnapshotData(snapshotData)
                }
            }, errorHandler: { [weak self] _ in
                // Reachability flipped mid-flight. Hand it to the queue; the
                // phone dedups on request ID if the message did land.
                session.transferUserInfo(payload)
                Task { @MainActor in
                    self?.setStatus(.queued("Saved · will sync to iPhone"))
                }
            })
        } else {
            session.transferUserInfo(payload)
            setStatus(.queued("Saved · will sync to iPhone"))
        }
    }

    // MARK: - Derived display state

    var pendingIDs: Set<UUID> { Set(pending.map(\.id)) }

    private var pendingDeleteExpenseIDs: Set<UUID> { Set(pendingDeletes.map(\.expenseID)) }

    /// Today's rows: optimistic pending entries on top, swiped-away rows
    /// hidden until the phone confirms.
    var displayedToday: [WatchSnapshot.Entry] {
        let deletes = pendingDeleteExpenseIDs
        return pending.map(entry(for:))
            + snapshot.todayExpenses.filter { !deletes.contains($0.id) }
    }

    var displayedTodayTotal: Double {
        let deletes = pendingDeleteExpenseIDs
        let removed = snapshot.todayExpenses
            .filter { deletes.contains($0.id) }
            .reduce(0) { $0 + $1.amount }
        let added = pending.reduce(0) { $0 + estimatedAmount(of: $1) }
        return max(0, snapshot.todayTotal - removed + added)
    }

    var displayedMonthTotal: Double {
        max(0, snapshot.monthTotal - snapshot.todayTotal + displayedTodayTotal)
    }

    var displayedDailyTotals: [Double] {
        var totals = snapshot.dailyTotals
        if totals.count == 7 {
            totals[6] = displayedTodayTotal
        }
        return totals
    }

    private func entry(for request: WatchLogRequest) -> WatchSnapshot.Entry {
        let chip = request.categoryID.flatMap { id in snapshot.categories.first { $0.id == id } }
        let title = request.text?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nonEmpty ?? chip?.name ?? "Expense"
        return WatchSnapshot.Entry(
            id: request.id,
            amount: estimatedAmount(of: request),
            title: title,
            colorHex: chip?.colorHex ?? "#D97706",
            iconKey: chip?.iconKey ?? "clock",
            date: request.date
        )
    }

    /// For dictated text we don't know the parsed amount until the phone
    /// replies; show the first number in the text as a best guess.
    private func estimatedAmount(of request: WatchLogRequest) -> Double {
        if let amount = request.amount { return amount }
        guard let text = request.text else { return 0 }
        let digits = text.replacingOccurrences(of: ",", with: "")
        let scanner = Scanner(string: digits)
        scanner.charactersToBeSkipped = CharacterSet.decimalDigits.inverted
        return scanner.scanDouble() ?? 0
    }

    // MARK: - Applying inbound data

    private func applySnapshotData(_ data: Data?) {
        guard let data,
              let incoming = WatchSyncCodec.decode(WatchSnapshot.self, from: data) else { return }
        apply(incoming)
    }

    private func applyResponseData(_ data: Data?) {
        guard let data,
              let response = WatchSyncCodec.decode(WatchLogResponse.self, from: data) else { return }
        pending.removeAll { $0.id == response.requestID }
        pendingDeletes.removeAll { $0.id == response.requestID }
        persistQueues()
        if let incoming = response.snapshot {
            apply(incoming)
        }
        WKInterfaceDevice.current().play(response.success ? .success : .failure)
        setStatus(response.success ? .success(response.message) : .error(response.message))
    }

    private func apply(_ incoming: WatchSnapshot) {
        // Ignore stale contexts that can arrive out of order after a reply.
        guard incoming.generatedAt >= snapshot.generatedAt else { return }
        snapshot = incoming
        // Hide numbers is read by `Currency` on the watch and complication
        // from the watch's App Group; set it before the reload below.
        PrivacyDisplay.shared.hideNumbers = incoming.hideNumbers ?? false
        // Persists for the next cold launch and reloads the complication.
        WatchSharedStorage.write(incoming)
        let processed = Set(incoming.processedRequestIDs)
        if !processed.isEmpty {
            pending.removeAll { processed.contains($0.id) }
            pendingDeletes.removeAll { processed.contains($0.id) }
            persistQueues()
        }
    }

    private func persistQueues() {
        let defaults = UserDefaults.standard
        if let data = WatchSyncCodec.encode(pending) {
            defaults.set(data, forKey: Self.pendingKey)
        }
        if let data = WatchSyncCodec.encode(pendingDeletes) {
            defaults.set(data, forKey: Self.pendingDeletesKey)
        }
    }

    private var statusClearTask: Task<Void, Never>?

    private func setStatus(_ newStatus: Status) {
        status = newStatus
        statusClearTask?.cancel()
        // Errors linger a little longer so they can actually be read.
        let lifetime: Duration = newStatus.isError ? .seconds(8) : .seconds(4)
        statusClearTask = Task { @MainActor in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            status = nil
        }
    }
}

// MARK: - WCSessionDelegate

extension WatchSessionStore: WCSessionDelegate {

    nonisolated func session(_ session: WCSession,
                             activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        guard activationState == .activated else { return }
        let contextData = session.receivedApplicationContext[WatchSyncKeys.snapshot] as? Data
        let reachable = session.isReachable
        let installed = session.isCompanionAppInstalled
        Task { @MainActor in
            self.isReachable = reachable
            self.isCompanionInstalled = installed
            self.applySnapshotData(contextData)
            self.requestRefresh()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.isReachable = reachable
            if reachable { self.requestRefresh() }
        }
    }

    nonisolated func sessionCompanionAppInstalledDidChange(_ session: WCSession) {
        let installed = session.isCompanionAppInstalled
        Task { @MainActor in
            self.isCompanionInstalled = installed
        }
    }

    nonisolated func session(_ session: WCSession,
                             didReceiveApplicationContext applicationContext: [String: Any]) {
        let data = applicationContext[WatchSyncKeys.snapshot] as? Data
        Task { @MainActor in
            self.applySnapshotData(data)
        }
    }

    /// Complication pushes (`transferCurrentComplicationUserInfo`) land
    /// here. The system wakes the app in the background to deliver them,
    /// so writing to the App Group and reloading WidgetKit from `apply`
    /// is what keeps the watch face current while the app is closed.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let data = userInfo[WatchSyncKeys.snapshot] as? Data
        Task { @MainActor in
            self.applySnapshotData(data)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let snapshotData = message[WatchSyncKeys.snapshot] as? Data
        let responseData = message[WatchSyncKeys.logResponse] as? Data
        Task { @MainActor in
            self.applySnapshotData(snapshotData)
            self.applyResponseData(responseData)
        }
    }
}

// MARK: - Helpers

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
