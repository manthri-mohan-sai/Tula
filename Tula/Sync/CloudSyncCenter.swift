//
//  CloudSyncCenter.swift
//  Tula
//
//  Encrypted sync across devices (Pro, beta; contract v2.8). Local changes are
//  found through SwiftData history (author "sync" marks this file's own
//  writes so they're never pushed back), recorded in a small ledger with the
//  time they were seen, pushed as encrypted records, and remote records are
//  pulled and applied in dependency order. Newest modifiedAt wins; ties keep
//  the local copy. Record format: docs/DATA_MODEL.md (the backup DTOs).
//
//  Sync belongs to the account it was turned on for: signing out or into
//  another account pauses it, signing back in resumes it. Losing Pro pauses
//  it, getting Pro back resumes it. Nothing is deleted either way.
//

import Foundation
import SwiftData
import os

nonisolated enum EnableSyncResult: Equatable, Sendable {
    /// `merged` is set when this phone's data was merged in.
    case enabled(merged: SyncMergeSummary?)
    /// Another device already syncs this account: ask whether to merge or replace.
    case needsJoinChoice
    case failed(String)
}

/// Joining an account another device already syncs.
nonisolated enum SyncJoinMode: Sendable {
    /// Keep this phone's data and fold in what's the same (recommended).
    case merge
    /// Take the synced data; this phone's data goes.
    case replace
}

/// Why a turned-on sync isn't running right now.
nonisolated enum SyncPause: Equatable, Sendable {
    case none, plan, otherAccount, signedOut, service
}

@MainActor
@Observable
final class CloudSyncCenter {
    static let shared = CloudSyncCenter()
    static let author = "sync"

    private(set) var isEnabled: Bool
    private(set) var isSyncing = false
    private(set) var lastSyncedAt: Date?
    private(set) var needsPassphrase = false
    private(set) var lastError: String?
    /// Records the last sync couldn't decrypt (wrong key or damaged).
    private(set) var unreadable = 0
    private(set) var serviceOff = false

    private let keychain = KeychainStore(service: "com.app.Tula.sync")
    private let defaults = UserDefaults.standard
    private var ledger: SyncLedger
    private var pendingSync: Task<Void, Never>?
    /// When the waiting sync is due; nil when none is waiting.
    private var waitingUntil: ContinuousClock.Instant?
    /// A sync was asked for while one was running; run again when it ends.
    private var resyncRequested = false
    private var container: ModelContainer?
    private var listener: SyncListener?

    private enum Keys {
        static let enabled = "sync.enabled"
        /// The account sync was turned on for; another account never gets this phone's data.
        static let uid = "sync.uid"
        static let lastSynced = "sync.lastSyncedAt"
        static let lastPulled = "sync.lastPulled"
        static let deviceID = "sync.deviceID"
        static let historyToken = "sync.historyToken"
        static let dataKey = "dataKey"
        static let keyID = "keyID"
    }

    private init() {
        isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled)
        lastSyncedAt = UserDefaults.standard.object(forKey: Keys.lastSynced) as? Date
        ledger = SyncLedger.load()
    }

    var canUse: Bool {
        AppServices.shared.account.isSignedIn
            && EntitlementsStore.shared.access(.cloudSync) == .granted
            && FirestoreSyncRemote.isAvailable
    }

    private var uid: String? {
        let account = AppServices.shared.account
        return account.isSignedIn ? account.uid : nil
    }

    private var boundUID: String? { defaults.string(forKey: Keys.uid) }

    /// The bound account and data key, for receipt downloads, ZIPs and removing
    /// cloud copies; these work after Pro ends too.
    var receiptAccess: (uid: String, key: Data)? {
        guard isEnabled, let uid, uid == boundUID, let (_, key) = dataKey else { return nil }
        return (uid, key)
    }

    /// Marks expenses changed so their records push again (receipt refs).
    func markChanged(expenseIDs: [String]) {
        guard !expenseIDs.isEmpty else { return }
        let now = Self.millis(Date())
        for id in expenseIDs { ledger.touch(id: id.lowercased(), type: "expense", at: now, deleted: false) }
        ledger.save()
        if let container { scheduleSoon(container: container) }
    }

    var pause: SyncPause {
        guard isEnabled else { return .none }
        guard let uid else { return .signedOut }
        if boundUID != uid { return .otherAccount }
        if EntitlementsStore.shared.access(.cloudSync) != .granted { return .plan }
        if serviceOff { return .service }
        return .none
    }

    private var deviceID: String {
        if let id = defaults.string(forKey: Keys.deviceID) { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: Keys.deviceID)
        return id
    }

    private var dataKey: (id: String, key: Data)? {
        guard let key = keychain.data(for: Keys.dataKey),
              let id = keychain.data(for: Keys.keyID).flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        return (id, key)
    }

    private func storeDataKey(id: String, key: Data) {
        keychain.set(key, for: Keys.dataKey)
        keychain.set(Data(id.utf8), for: Keys.keyID)
    }

    // MARK: On / off

    func enable(passphrase: String, join: SyncJoinMode? = nil, container: ModelContainer) async -> EnableSyncResult {
        guard let uid, canUse else { return .failed("Sync across devices needs Pro and a signed-in account.") }
        self.container = container
        var merged: SyncMergeSummary?
        do {
            guard await FirestoreSyncRemote.isServiceEnabled() else { return .failed(Self.serviceOffMessage) }
            await AppServices.shared.refreshEntitlements(force: true)
            let existing = try await FirestoreSyncRemote.getKey(uid: uid)
            let resuming = boundUID == uid
            if existing != nil && join == nil && !resuming { return .needsJoinChoice }
            let context = syncContext(container)
            if let existing, resuming {
                storeDataKey(id: existing.keyId, key: try SyncCrypto.unwrap(existing, passphrase: passphrase))
            } else if let existing {
                resetState()
                let key = try SyncCrypto.unwrap(existing, passphrase: passphrase)
                storeDataKey(id: existing.keyId, key: key)
                if join == .merge {
                    merged = try await merge(uid: uid, keyID: existing.keyId, key: key, context: context)
                } else {
                    try wipeLocal(in: context)
                }
                refreshSurfaces(context)
            } else {
                resetState()
                let key = SyncCrypto.newDataKey()
                let wrapped = try SyncCrypto.wrap(key, passphrase: passphrase)
                try await FirestoreSyncRemote.putKey(uid: uid, key: wrapped)
                storeDataKey(id: wrapped.keyId, key: key)
                seedLedger(from: context)
            }
            if !resuming { markHistoryCaughtUp(context) }
            isEnabled = true
            defaults.set(true, forKey: Keys.enabled)
            defaults.set(uid, forKey: Keys.uid)
            needsPassphrase = false
            lastError = nil
        } catch {
            return .failed(error.localizedDescription)
        }
        await sync(container: container)
        attachListener()
        return .enabled(merged: merged)
    }

    /// Re-locks the data key with `newPassphrase`, keeping its id, so every
    /// device keeps syncing. No-op when sync is off on this phone.
    func changePassphrase(to newPassphrase: String) async throws {
        guard isEnabled, let uid, uid == boundUID, let (keyID, key) = dataKey else { return }
        try await FirestoreSyncRemote.putKey(uid: uid, key: SyncCrypto.wrap(key, passphrase: newPassphrase, keyId: keyID))
    }

    /// Plan or account changed: resume a paused sync as soon as it may run.
    func accountOrPlanChanged() {
        guard isEnabled, let container else { return }
        if pause == .none {
            Task { await sync(container: container); attachListener() }
        } else {
            detachListener()
        }
    }

    /// After the key changed on another device.
    func unlock(passphrase: String, container: ModelContainer) async -> Bool {
        guard let uid else { return false }
        do {
            guard let key = try await FirestoreSyncRemote.getKey(uid: uid) else { return false }
            storeDataKey(id: key.keyId, key: try SyncCrypto.unwrap(key, passphrase: passphrase))
            needsPassphrase = false
            await sync(container: container)
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Stops syncing on this phone; data here and in the cloud stays.
    func disable() {
        detachListener()
        isEnabled = false
        defaults.set(false, forKey: Keys.enabled)
        defaults.removeObject(forKey: Keys.uid)
        unreadable = 0
        resetState()
        needsPassphrase = false
        lastError = nil
    }

    private func resetState() {
        keychain.remove(Keys.dataKey)
        keychain.remove(Keys.keyID)
        defaults.removeObject(forKey: Keys.lastPulled)
        defaults.removeObject(forKey: Keys.historyToken)
        ledger = SyncLedger()
        ledger.save()
    }

    /// Local edits: sync a little after the burst settles.
    /// Local edits: sync shortly after the first one, carrying any made in between.
    func scheduleSoon(container: ModelContainer) {
        guard isEnabled else { return }
        self.container = container
        schedule(after: Self.editDelay, container: container)
    }

    /// Gathers a burst of edits into one push.
    private static let editDelay: Duration = .seconds(3)
    /// Gathers a burst of listener rings into one pull.
    private static let remoteDelay: Duration = .milliseconds(500)

    /// The soonest request wins: a later one never pushes a waiting sync back,
    /// so steady editing still syncs every few seconds and a local edit can't
    /// hold up a pull another device asked for. A running sync is never cancelled.
    private func schedule(after delay: Duration, container: ModelContainer) {
        let due = ContinuousClock.now.advanced(by: delay)
        if let waiting = waitingUntil {
            guard due < waiting else { return }
            pendingSync?.cancel()
        }
        waitingUntil = due
        pendingSync = Task {
            try? await Task.sleep(until: due, clock: .continuous)
            guard !Task.isCancelled else { return }
            if waitingUntil == due { waitingUntil = nil }
            await sync(container: container)
        }
    }

    // MARK: Sync

    func sync(container: ModelContainer) async {
        self.container = container
        if isEnabled {
            let serviceOn = await FirestoreSyncRemote.isServiceEnabled()
            serviceOff = !serviceOn
        }
        guard isEnabled, pause == .none, FirestoreSyncRemote.isAvailable, let uid else { return }
        guard !isSyncing else {
            resyncRequested = true
            return
        }
        isSyncing = true
        lastError = nil
        defer {
            isSyncing = false
            if resyncRequested {
                resyncRequested = false
                schedule(after: .zero, container: container)
            }
        }
        var step = "key"
        do {
            guard let (keyID, key) = dataKey,
                  let serverKey = try await FirestoreSyncRemote.getKey(uid: uid), serverKey.keyId == keyID else {
                needsPassphrase = true
                return
            }
            let context = syncContext(container)
            step = "reading changes"
            try ingestHistory(context)
            step = "receipt photos"
            // Photos first: each uploaded one marks its expense changed, so this push carries the ref.
            let changedExpenses = ledger.pending.filter { $0.1.type == "expense" }.map { ($0.0, $0.1.deleted) }
            let touched = await ReceiptSyncCenter.shared.syncPending(uid: uid, key: key, context: context, changed: changedExpenses)
            if !touched.isEmpty {
                let now = Self.millis(Date())
                for id in touched { ledger.touch(id: id, type: "expense", at: now, deleted: false) }
                ledger.save()
            }
            step = "uploading"
            try await push(uid: uid, keyID: keyID, key: key, context: context)
            step = "downloading"
            unreadable = try await pull(uid: uid, keyID: keyID, key: key, context: context)
            pruneHistory(context)
            let now = Date()
            lastSyncedAt = now
            defaults.set(now, forKey: Keys.lastSynced)
        } catch {
            // A refused write after a plan change: the lease is gone. Refresh
            // the plan; the section shows the pause instead of an error.
            if (error as NSError).domain == "FIRFirestoreErrorDomain", (error as NSError).code == 7 {
                await AppServices.shared.refreshEntitlements(force: true)
                if pause != .none { return }
            }
            Self.log.error("Sync failed while \(step, privacy: .public): \(String(describing: error), privacy: .public)")
            lastError = "Couldn't finish syncing (\(step)). Tula will try again."
        }
    }

    // MARK: Live updates

    /// While Tula is open: a one-document listener on the newest record, so
    /// another device's write triggers a pull within seconds. Costs one read
    /// per remote change and holds a single snapshot in memory.
    func attachListener() {
        guard listener == nil, isEnabled, pause == .none, let uid, container != nil else { return }
        let me = deviceID
        listener = FirestoreSyncRemote.watchNewest(uid: uid) { [weak self] device, serverTime in
            Task { @MainActor in
                guard let self, device != me,
                      serverTime > Int64(self.defaults.integer(forKey: Keys.lastPulled)),
                      let container = self.container else { return }
                self.schedule(after: Self.remoteDelay, container: container)
            }
        }
    }

    func detachListener() {
        listener?.remove()
        listener = nil
    }

    private func syncContext(_ container: ModelContainer) -> ModelContext {
        let context = ModelContext(container)
        context.author = Self.author
        context.autosaveEnabled = false
        return context
    }

    // MARK: Local changes (history)

    private func ingestHistory(_ context: ModelContext) throws {
        var descriptor = HistoryDescriptor<DefaultHistoryTransaction>()
        if let token = loadToken() {
            descriptor.predicate = #Predicate { $0.token > token }
        }
        let transactions: [DefaultHistoryTransaction]
        do {
            transactions = try context.fetchHistory(descriptor)
        } catch {
            // The saved token's transaction is gone (pruned, or cleared by a
            // restore): everything still in history is newer than it.
            transactions = try context.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>())
        }
        let now = Self.millis(Date())
        for transaction in transactions {
            defer { saveToken(transaction.token) }
            guard transaction.author != Self.author else { continue }
            for change in transaction.changes {
                guard let (type, id, deleted) = describe(change, in: context) else { continue }
                ledger.touch(id: id, type: type, at: now, deleted: deleted)
            }
        }
        ledger.save()
    }

    /// (type, lowercase id, deleted) for a history change; children map to their parent.
    private func describe(_ change: HistoryChange, in context: ModelContext) -> (String, String, Bool)? {
        switch change {
        case .delete(let d as DefaultHistoryDelete<Account>): return Self.deleted("account", d.tombstone[\.id])
        case .delete(let d as DefaultHistoryDelete<Category>): return Self.deleted("category", d.tombstone[\.id])
        case .delete(let d as DefaultHistoryDelete<Expense>): return Self.deleted("expense", d.tombstone[\.id])
        case .delete(let d as DefaultHistoryDelete<Transfer>): return Self.deleted("transfer", d.tombstone[\.id])
        case .delete(let d as DefaultHistoryDelete<BalanceAdjustment>): return Self.deleted("balanceAdjustment", d.tombstone[\.id])
        case .delete(let d as DefaultHistoryDelete<RecurringRule>): return Self.deleted("recurringRule", d.tombstone[\.id])
        case .delete(let d as DefaultHistoryDelete<MerchantRule>): return Self.deleted("merchantRule", d.tombstone[\.id])
        case .delete(let d as DefaultHistoryDelete<Budget>): return Self.deleted("budget", d.tombstone[\.id])
        case .delete(let d as DefaultHistoryDelete<Debt>): return Self.deleted("debt", d.tombstone[\.id])
        case .delete:
            return nil   // line items and debt entries: their parent's update carries the change
        case .insert(let i):
            return live(i.changedPersistentIdentifier, in: context)
        case .update(let u):
            return live(u.changedPersistentIdentifier, in: context)
        @unknown default:
            return nil
        }
    }

    /// A tombstone's preserved id comes back type-erased (`any Sendable`).
    private static func deleted(_ type: String, _ value: Any?) -> (String, String, Bool)? {
        (value as? UUID).map { (type, $0.uuidString.lowercased(), true) }
    }

    /// Fetches by identifier rather than `model(for:)`, which hands back a
    /// fault that crashes on access if the row was deleted since.
    private func live(_ pid: PersistentIdentifier, in context: ModelContext) -> (String, String, Bool)? {
        func first<T: PersistentModel>(_ type: T.Type) -> T? {
            var d = FetchDescriptor<T>(predicate: #Predicate { $0.persistentModelID == pid })
            d.fetchLimit = 1
            return try? context.fetch(d).first
        }
        func row(_ type: String, _ id: UUID?) -> (String, String, Bool)? { id.map { (type, $0.uuidString.lowercased(), false) } }
        switch pid.entityName {
        case "Account": return row("account", first(Account.self)?.id)
        case "Category": return row("category", first(Category.self)?.id)
        case "Expense": return row("expense", first(Expense.self)?.id)
        case "LineItem": return row("expense", first(LineItem.self)?.expense?.id)
        case "Transfer": return row("transfer", first(Transfer.self)?.id)
        case "BalanceAdjustment": return row("balanceAdjustment", first(BalanceAdjustment.self)?.id)
        case "RecurringRule": return row("recurringRule", first(RecurringRule.self)?.id)
        case "MerchantRule": return row("merchantRule", first(MerchantRule.self)?.id)
        case "Budget": return row("budget", first(Budget.self)?.id)
        case "Debt": return row("debt", first(Debt.self)?.id)
        case "DebtEntry": return row("debt", first(DebtEntry.self)?.debt?.id)
        default: return nil
        }
    }

    /// First device: every existing record is a change to upload.
    private func seedLedger(from context: ModelContext) {
        let now = Self.millis(Date())
        func add<T: PersistentModel>(_ type: T.Type, _ name: String, _ id: (T) -> UUID) {
            for m in (try? context.fetch(FetchDescriptor<T>())) ?? [] {
                ledger.touch(id: id(m).uuidString.lowercased(), type: name, at: now, deleted: false)
            }
        }
        add(Account.self, "account") { $0.id }
        add(Category.self, "category") { $0.id }
        add(RecurringRule.self, "recurringRule") { $0.id }
        add(MerchantRule.self, "merchantRule") { $0.id }
        add(Expense.self, "expense") { $0.id }
        add(Transfer.self, "transfer") { $0.id }
        add(BalanceAdjustment.self, "balanceAdjustment") { $0.id }
        add(Budget.self, "budget") { $0.id }
        add(Debt.self, "debt") { $0.id }
        ledger.save()
    }

    /// History is only needed until it's in the ledger; drop what's been read.
    private func pruneHistory(_ context: ModelContext) {
        guard let token = loadToken() else { return }
        var descriptor = HistoryDescriptor<DefaultHistoryTransaction>()
        // Strictly before: the saved token's own transaction must stay, or
        // the next fetch after it fails as expired.
        descriptor.predicate = #Predicate { $0.token < token }
        try? context.deleteHistory(descriptor)
    }

    private func markHistoryCaughtUp(_ context: ModelContext) {
        let all = (try? context.fetchHistory(HistoryDescriptor<DefaultHistoryTransaction>())) ?? []
        if let last = all.last { saveToken(last.token) }
    }

    private func loadToken() -> DefaultHistoryToken? {
        defaults.data(forKey: Keys.historyToken).flatMap { try? JSONDecoder().decode(DefaultHistoryToken.self, from: $0) }
    }

    private func saveToken(_ token: DefaultHistoryToken) {
        if let data = try? JSONEncoder().encode(token) { defaults.set(data, forKey: Keys.historyToken) }
    }

    // MARK: Push

    private func push(uid: String, keyID: String, key: Data, context: ModelContext) async throws {
        let pending = ledger.pending
        guard !pending.isEmpty else { return }
        var records: [RemoteSyncRecord] = []
        for (id, entry) in pending {
            let json = entry.deleted ? nil : try SyncRecordCodec.encode(type: entry.type, id: id, in: context)
            let envelope = try SyncRecordCodec.envelope(type: entry.type, record: json)
            records.append(RemoteSyncRecord(
                id: id, keyId: keyID, body: try SyncCrypto.sealRecord(envelope, dataKey: key, uid: uid, id: id),
                modifiedAt: entry.modifiedAt, deleted: entry.deleted || json == nil, device: deviceID))
        }
        try await FirestoreSyncRemote.push(uid: uid, records: records)
        for (id, entry) in pending { ledger.markSynced(id: id, at: entry.modifiedAt) }
        ledger.save()
    }

    // MARK: Pull

    /// Applies remote changes; returns how many couldn't be decrypted.
    private func pull(uid: String, keyID: String, key: Data, context: ModelContext) async throws -> Int {
        var cursor = Int64(defaults.integer(forKey: Keys.lastPulled))
        let remote = try await FirestoreSyncRemote.pull(uid: uid, since: cursor)
        var staged: [(type: String, id: String, record: Data?, modifiedAt: Int64)] = []
        var unreadable = 0
        for r in remote {
            cursor = max(cursor, r.serverTime)
            guard r.device != deviceID else { continue }
            guard r.keyId == keyID,
                  let body = SyncCrypto.openRecord(r.body, dataKey: key, uid: uid, id: r.id),
                  let (type, record) = SyncRecordCodec.parseEnvelope(body) else { unreadable += 1; continue }
            if let mine = ledger.entries[r.id]?.modifiedAt, mine >= r.modifiedAt { continue }
            staged.append((type, r.id, r.deleted ? nil : record, r.modifiedAt))
        }
        if !staged.isEmpty {
            // Parents before children so references resolve within one pull.
            let order = ["account", "category", "recurringRule", "merchantRule", "budget",
                         "expense", "transfer", "balanceAdjustment", "debt"]
            let sorted = staged.sorted { (order.firstIndex(of: $0.type) ?? 99) < (order.firstIndex(of: $1.type) ?? 99) }
            for item in sorted {
                if let record = item.record {
                    try SyncRecordCodec.apply(type: item.type, json: record, in: context)
                } else {
                    try SyncRecordCodec.delete(type: item.type, id: item.id, in: context)
                }
            }
            try context.save()
            for item in staged {
                ledger.touch(id: item.id, type: item.type, at: item.modifiedAt, deleted: item.record == nil)
                ledger.markSynced(id: item.id, at: item.modifiedAt)
            }
            ledger.save()
            refreshSurfaces(context)
        }
        defaults.set(Int(cursor), forKey: Keys.lastPulled)
        return unreadable
    }

    /// Records written by sync didn't go through ExpenseWriter, so the
    /// widgets (and the watch, via WidgetRefresh) are told here.
    private func refreshSurfaces(_ context: ModelContext) {
        WidgetRefresh.refresh(using: context, upcomingRecurrings: buildUpcomingRecurrings(in: context))
    }

    // MARK: Merge

    /// Joins an account another device already syncs without losing this
    /// phone's data: synced records are applied, local duplicates of them fold
    /// in (references moved, receipt photo kept), and everything else here is
    /// left in the ledger for the next push. See SyncMergePlanner.
    private func merge(uid: String, keyID: String, key: Data, context: ModelContext) async throws -> SyncMergeSummary {
        var cursor: Int64 = 0
        var unreadable = 0
        var opened: [(record: RemoteSyncRecord, type: String, json: Data?)] = []
        for r in try await FirestoreSyncRemote.pull(uid: uid, since: 0) {
            cursor = max(cursor, r.serverTime)
            guard r.keyId == keyID,
                  let body = SyncCrypto.openRecord(r.body, dataKey: key, uid: uid, id: r.id),
                  let (type, record) = SyncRecordCodec.parseEnvelope(body) else { unreadable += 1; continue }
            opened.append((r, type, r.deleted ? nil : record))
        }
        let remoteLive = opened.compactMap { o in
            o.json.flatMap(Self.object).map { SyncMergeRecord(type: o.type, id: o.record.id, json: $0) }
        }
        let mine = try localRecords(context)
        let plan = SyncMergePlanner.plan(local: mine, remote: remoteLive)

        let rank = { (type: String) in SyncMergePlanner.order.firstIndex(of: type) ?? 99 }
        for o in opened.sorted(by: { rank($0.type) < rank($1.type) }) {
            if let json = o.json {
                try SyncRecordCodec.apply(type: o.type, json: json, in: context)
            } else {
                try SyncRecordCodec.delete(type: o.type, id: o.record.id, in: context)
            }
        }
        try context.save()
        for r in plan.enriched + plan.rewrites {
            try SyncRecordCodec.apply(type: r.type, json: JSONSerialization.data(withJSONObject: r.json), in: context)
        }
        // Children were moved above, so the duplicate parents can go.
        for d in plan.duplicates {
            if d.type == "expense" { adoptReceipt(from: d.localID, to: d.remoteID, in: context) }
            try SyncRecordCodec.delete(type: d.type, id: d.localID, in: context)
        }
        try context.save()

        // Everything here is pending, then synced records that weren't changed
        // above are marked in sync so they aren't uploaded back.
        seedLedger(from: context)
        let enrichedIDs = Set(plan.enriched.map { $0.id.lowercased() })
        for o in opened where !enrichedIDs.contains(o.record.id.lowercased()) {
            ledger.markSynced(id: o.record.id.lowercased(), at: o.record.modifiedAt)
        }
        ledger.save()
        defaults.set(Int(cursor), forKey: Keys.lastPulled)
        self.unreadable = unreadable
        return SyncMergeSummary(matched: plan.duplicates.count, uploaded: mine.count - plan.duplicates.count,
                                downloaded: remoteLive.count)
    }

    /// Every record here in the shared data model.
    private func localRecords(_ context: ModelContext) throws -> [SyncMergeRecord] {
        var out: [SyncMergeRecord] = []
        func add<T: PersistentModel>(_ type: T.Type, _ name: String, _ id: (T) -> UUID) throws {
            for m in try context.fetch(FetchDescriptor<T>()) {
                let key = id(m).uuidString.lowercased()
                if let data = try SyncRecordCodec.encode(type: name, id: key, in: context), let json = Self.object(data) {
                    out.append(SyncMergeRecord(type: name, id: key, json: json))
                }
            }
        }
        try add(Account.self, "account") { $0.id }
        try add(Category.self, "category") { $0.id }
        try add(RecurringRule.self, "recurringRule") { $0.id }
        try add(MerchantRule.self, "merchantRule") { $0.id }
        try add(Budget.self, "budget") { $0.id }
        try add(Expense.self, "expense") { $0.id }
        try add(Transfer.self, "transfer") { $0.id }
        try add(BalanceAdjustment.self, "balanceAdjustment") { $0.id }
        try add(Debt.self, "debt") { $0.id }
        return out
    }

    /// Receipt photos never sync: a duplicate hands its photo to the synced expense.
    private func adoptReceipt(from localID: String, to remoteID: String, in context: ModelContext) {
        guard let fromID = UUID(uuidString: localID), let toID = UUID(uuidString: remoteID) else { return }
        func expense(_ id: UUID) -> Expense? {
            var d = FetchDescriptor<Expense>(predicate: #Predicate { $0.id == id })
            d.fetchLimit = 1
            return try? context.fetch(d).first
        }
        guard !ReceiptSyncCenter.shared.hasCloudPhoto(toID), let from = expense(fromID), let photo = from.receiptImageData,
              let to = expense(toID), to.receiptImageData == nil else { return }
        to.receiptImageData = photo
    }

    nonisolated private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Joining another device's account: remove this phone's records outright,
    /// written as "sync" so nothing is pushed as a delete.
    private func wipeLocal(in context: ModelContext) throws {
        // Row by row, not `delete(model:)`: a batch delete can't nullify the
        // inverse relationships (DebtEntry.account and friends) and fails.
        func purge<T: PersistentModel>(_ type: T.Type) throws {
            for model in try context.fetch(FetchDescriptor<T>()) { context.delete(model) }
        }
        try purge(DebtEntry.self)
        try purge(LineItem.self)
        try purge(Debt.self)
        try purge(Expense.self)
        try purge(Transfer.self)
        try purge(BalanceAdjustment.self)
        try purge(Budget.self)
        try purge(RecurringRule.self)
        try purge(MerchantRule.self)
        try purge(Category.self)
        try purge(Account.self)
        try context.save()
    }

    static let serviceOffMessage = "Sync is switched off on Tula's servers for now. Your data is safe; try again later."

    private static let log = Logger(subsystem: "com.app.tula", category: "sync")

    nonisolated static func millis(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }
}

// MARK: - Ledger

/// Per record: its type, when this phone last saw it change, and the time it
/// was last pushed or pulled. Pending = changed since then.
nonisolated struct SyncLedger: Codable, Sendable {
    struct Entry: Codable, Sendable {
        var type: String
        var modifiedAt: Int64
        var deleted: Bool
        var syncedAt: Int64?
    }

    var entries: [String: Entry] = [:]

    var pending: [(String, Entry)] {
        entries.filter { $0.value.syncedAt != $0.value.modifiedAt }.map { ($0.key, $0.value) }
    }

    /// Records a change seen at `at`, always moving modifiedAt forward so it
    /// differs from the last synced time even within the same millisecond.
    mutating func touch(id: String, type: String, at: Int64, deleted: Bool) {
        let old = entries[id]
        let next = old.map { max(at, $0.modifiedAt + 1) } ?? at
        entries[id] = Entry(type: type, modifiedAt: next, deleted: deleted, syncedAt: old?.syncedAt)
    }

    mutating func markSynced(id: String, at: Int64) {
        entries[id]?.syncedAt = at
        entries[id]?.modifiedAt = at
    }

    private static var url: URL {
        URL.applicationSupportDirectory.appending(path: "sync-ledger.json")
    }

    static func load() -> SyncLedger {
        (try? JSONDecoder().decode(SyncLedger.self, from: Data(contentsOf: url))) ?? SyncLedger()
    }

    func save() {
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
