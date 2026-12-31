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
import UIKit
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
    /// Writes under this author aren't pushed (see ingestHistory). Nonisolated so background
    /// contexts (duplicate clean-up) can use it.
    nonisolated static let author = "sync"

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
    /// Record ids by SwiftData identifier, for deletes whose tombstone comes back empty.
    private var idMap = SyncIDMap.load()
    /// History held a delete that couldn't be named; the ledger is compared with the store.
    private var unnamedDeletes = false
    private var pendingSync: Task<Void, Never>?
    /// When the waiting sync is due; nil when none is waiting.
    private var waitingUntil: ContinuousClock.Instant?
    /// A sync was asked for while one was running; run again when it ends.
    private var resyncRequested = false
    /// The server's key matched ours since the app came forward. Checked once per
    /// foreground and again whenever a record arrives under another key, not on
    /// every sync: that read cost two per edit (one on each phone).
    private var keyVerified = false
    private var container: ModelContainer?
    private var listener: SyncListener?

    private enum Keys {
        static let enabled = "sync.enabled"
        /// The account sync was turned on for; another account never gets this phone's data.
        static let uid = "sync.uid"
        static let lastSynced = "sync.lastSyncedAt"
        /// Epoch microseconds. Earlier versions kept milliseconds under `lastPulledMillis`.
        static let lastPulled = "sync.lastPulledMicros"
        static let lastPulledMillis = "sync.lastPulled"
        static let deviceID = "sync.deviceID"
        static let deviceVendor = "sync.deviceVendor"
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

    /// A synced setting changed on this phone: the next history read queues it.
    func settingsChanged() {
        if let container { scheduleSoon(container: container) }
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

    /// Per install and per device. UserDefaults come back with a device backup,
    /// so an iPad restored from the iPhone's backup would share its id and skip
    /// every record the iPhone writes as its own; the vendor id differs there.
    private var deviceID: String {
        let vendor = UIDevice.current.identifierForVendor?.uuidString
        if let id = defaults.string(forKey: Keys.deviceID),
           vendor == nil || defaults.string(forKey: Keys.deviceVendor) == vendor { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: Keys.deviceID)
        defaults.set(vendor, forKey: Keys.deviceVendor)
        return id
    }

    private var dataKey: (id: String, key: Data)? {
        guard let key = keychain.data(for: Keys.dataKey),
              let id = keychain.data(for: Keys.keyID).flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        return (id, key)
    }

    /// ×1000 turns the old millisecond cursor into the same boundary.
    private var lastPulled: Int64 {
        if let micros = defaults.object(forKey: Keys.lastPulled) as? Int64 { return micros }
        return Int64(defaults.integer(forKey: Keys.lastPulledMillis)) * 1000
    }

    private func setLastPulled(_ micros: Int64) {
        defaults.set(micros, forKey: Keys.lastPulled)
        defaults.removeObject(forKey: Keys.lastPulledMillis)
    }

    private func storeDataKey(id: String, key: Data) {
        keychain.set(key, for: Keys.dataKey)
        keychain.set(Data(id.utf8), for: Keys.keyID)
    }

    // MARK: On / off

    /// `restored`: a backup was just restored here, so a merge keeps whichever
    /// copy of a record is newer instead of always taking the synced one.
    func enable(passphrase: String, join: SyncJoinMode? = nil, restored: RestoredBackup? = nil,
                container: ModelContainer) async -> EnableSyncResult {
        guard let uid, canUse else { return .failed("Sync across devices needs Pro and a signed-in account.") }
        self.container = container
        var merged: SyncMergeSummary?
        do {
            guard await FirestoreSyncRemote.isServiceEnabled() else { return .failed(Self.serviceOffMessage) }
            await AppServices.shared.refreshEntitlements(force: true)
            let existing = try await FirestoreSyncRemote.getKey(uid: uid)
            let resuming = boundUID == uid
            if existing != nil && join == nil && !resuming { return .needsJoinChoice }
            if existing == nil && restored != nil { return .failed("This account doesn't sync any more.") }
            let context = syncContext(container)
            if let existing, resuming {
                storeDataKey(id: existing.keyId, key: try SyncCrypto.unwrap(existing, passphrase: passphrase))
            } else if let existing {
                let key = try SyncCrypto.unwrap(existing, passphrase: passphrase)
                if restored == nil {
                    resetState()
                } else {
                    // Keep the history token and ledger: they hold what was edited here since the restore.
                    setLastPulled(0)
                    keyVerified = false
                }
                storeDataKey(id: existing.keyId, key: key)
                if join == .merge {
                    merged = try await merge(uid: uid, keyID: existing.keyId, key: key, restored: restored, context: context)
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

    // MARK: Backups

    /// When each record sync hasn't sent yet was edited, saved with a backup so
    /// a restore can tell those edits from what sync already has.
    func unsyncedEditTimes(container: ModelContainer) -> [String: Int64]? {
        guard isEnabled, boundUID != nil else { return nil }
        do {
            try ingestHistory(syncContext(container))
        } catch {
            Self.log.error("Couldn't read edits for the backup: \(String(describing: error), privacy: .public)")
        }
        let times = ledger.pending.filter { !$0.1.deleted }.map { ($0.0, $0.1.modifiedAt) }
        return times.isEmpty ? nil : Dictionary(times, uniquingKeysWith: max)
    }

    /// Call right after restoring a backup that sync will be joined on top of:
    /// from here on, every local change counts as made since the restore.
    func noteRestored(container: ModelContainer) {
        guard !isEnabled else { return }
        resetState()
        let context = syncContext(container)
        idMap = SyncIDMap()
        seedIDMap(from: context)
        markHistoryCaughtUp(context)
    }

    /// Re-locks the data key with `newPassphrase`, keeping its id, so every
    /// device keeps syncing. No-op when sync is off on this phone.
    func changePassphrase(to newPassphrase: String) async throws {
        guard isEnabled, let uid, uid == boundUID, let (keyID, key) = dataKey else { return }
        try await FirestoreSyncRemote.putKey(uid: uid, key: SyncCrypto.wrap(key, passphrase: newPassphrase, keyId: keyID))
    }

    /// Plan or account changed: resume a paused sync as soon as it may run.
    func accountOrPlanChanged() {
        RestoreCatchUp.shared.planChanged()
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
            let previous = dataKey?.id
            storeDataKey(id: key.keyId, key: try SyncCrypto.unwrap(key, passphrase: passphrase))
            // Records sealed under the new key were skipped while this phone had the old one,
            // and the cursor moved past them: read everything again once.
            if previous != key.keyId { setLastPulled(0) }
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
        setLastPulled(0)
        defaults.removeObject(forKey: Keys.historyToken)
        keyVerified = false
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
    private static let remoteDelay: Duration = .milliseconds(100)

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

    /// A background task's sync. It opens its own container, but once the app's
    /// is known sync stays on it: changes saved through another container don't
    /// reach the app's main context, so the screens would show them only after a relaunch.
    func syncInBackground(fallback: ModelContainer) async {
        await sync(container: container ?? fallback)
    }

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
            guard let (keyID, key) = dataKey else {
                needsPassphrase = true
                return
            }
            if !keyVerified {
                guard let serverKey = try await FirestoreSyncRemote.getKey(uid: uid), serverKey.keyId == keyID else {
                    needsPassphrase = true
                    return
                }
                keyVerified = true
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
            // Pull before push: a newer edit from another phone wins here and drops
            // out of pending, instead of an older local copy overwriting it on the server.
            step = "downloading"
            unreadable = try await pull(uid: uid, keyID: keyID, key: key, context: context)
            step = "uploading"
            try await push(uid: uid, keyID: keyID, key: key, context: context)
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
        keyVerified = false   // back in the foreground: check the key once on the next sync
        let me = deviceID
        listener = FirestoreSyncRemote.watchNewest(uid: uid) { [weak self] device, serverTime in
            Task { @MainActor in
                guard let self, device != me,
                      serverTime > self.lastPulled,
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
        if !idMap.seeded { seedIDMap(from: context) }
        for transaction in transactions {
            defer { saveToken(transaction.token) }
            // When the change was made, not when sync read it: an edit read late
            // (app backgrounded, offline, paused) mustn't beat a newer edit elsewhere.
            let at = Self.millis(transaction.timestamp)
            // Sync's own writes aren't pushed back, but their ids are still learned.
            let fromSync = transaction.author == Self.author
            for change in transaction.changes {
                guard let (type, id, deleted) = describe(change, in: context), !fromSync else { continue }
                if transaction.author == EnrichmentQueue.author, !deleted {
                    ledger.touchByAI(id: id, type: type, at: at)
                } else {
                    ledger.touch(id: id, type: type, at: at, deleted: deleted)
                }
            }
        }
        if unnamedDeletes {
            unnamedDeletes = false
            reconcileDeletes(in: context, at: Self.millis(Date()))
        }
        // Not a SwiftData model, so history doesn't mention it.
        if let at = OwnKeyRecord.changedAt, at > (ledger.entries[OwnKeyRecord.id]?.modifiedAt ?? 0) {
            ledger.touch(id: OwnKeyRecord.id, type: OwnKeyRecord.type, at: at, deleted: false)
        }
        if let at = SettingsRecord.changedAt, at > (ledger.entries[SettingsRecord.id]?.modifiedAt ?? 0) {
            ledger.touch(id: SettingsRecord.id, type: SettingsRecord.type, at: at, deleted: false)
        }
        ledger.save()
        idMap.save()
    }

    /// The backstop for a delete nothing could name: every record the ledger
    /// knows as live but the store no longer has was deleted here, so its delete
    /// is queued. Ids only; runs just when history held such a delete.
    private func reconcileDeletes(in context: ModelContext, at now: Int64) {
        func ids<T: PersistentModel>(_ type: T.Type, _ id: KeyPath<T, UUID>) -> Set<String> {
            var d = FetchDescriptor<T>()
            d.propertiesToFetch = [id]
            return Set(((try? context.fetch(d)) ?? []).map { $0[keyPath: id].uuidString.lowercased() })
        }
        let present: [String: Set<String>] = [
            "account": ids(Account.self, \.id), "category": ids(Category.self, \.id),
            "expense": ids(Expense.self, \.id), "transfer": ids(Transfer.self, \.id),
            "balanceAdjustment": ids(BalanceAdjustment.self, \.id), "recurringRule": ids(RecurringRule.self, \.id),
            "merchantRule": ids(MerchantRule.self, \.id), "budget": ids(Budget.self, \.id), "debt": ids(Debt.self, \.id),
            "itemRule": ids(ItemRule.self, \.id), "supplier": ids(Supplier.self, \.id),
            "renewal": ids(Renewal.self, \.id),
        ]
        var found = 0
        for (id, entry) in ledger.entries where !entry.deleted {
            guard let live = present[entry.type], !live.contains(id) else { continue }
            ledger.touch(id: id, type: entry.type, at: now, deleted: true)
            found += 1
        }
        Self.log.notice("Reconciled \(found, privacy: .public) delete(s)")
    }

    /// Every synced record's id by SwiftData identifier, once per install.
    private func seedIDMap(from context: ModelContext) {
        func add<T: PersistentModel>(_ type: T.Type, _ id: (T) -> UUID) {
            for m in (try? context.fetch(FetchDescriptor<T>())) ?? [] {
                idMap.set(m.persistentModelID, id: id(m).uuidString.lowercased())
            }
        }
        add(Account.self) { $0.id }
        add(Category.self) { $0.id }
        add(RecurringRule.self) { $0.id }
        add(MerchantRule.self) { $0.id }
        add(ItemRule.self) { $0.id }
        add(Supplier.self) { $0.id }
        add(Renewal.self) { $0.id }
        add(Expense.self) { $0.id }
        add(Transfer.self) { $0.id }
        add(BalanceAdjustment.self) { $0.id }
        add(Budget.self) { $0.id }
        add(Debt.self) { $0.id }
        for item in (try? context.fetch(FetchDescriptor<LineItem>())) ?? [] {
            if let id = item.expense?.id { idMap.setParent(item.persistentModelID, type: "expense", id: id.uuidString.lowercased()) }
        }
        for entry in (try? context.fetch(FetchDescriptor<DebtEntry>())) ?? [] {
            if let id = entry.debt?.id { idMap.setParent(entry.persistentModelID, type: "debt", id: id.uuidString.lowercased()) }
        }
        idMap.seeded = true
        idMap.save()
    }

    /// (type, lowercase id, deleted) for a history change; children map to their parent.
    private func describe(_ change: HistoryChange, in context: ModelContext) -> (String, String, Bool)? {
        switch change {
        case .delete(let d as DefaultHistoryDelete<Account>): return deleted("account", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d as DefaultHistoryDelete<Category>): return deleted("category", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d as DefaultHistoryDelete<Expense>): return deleted("expense", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d as DefaultHistoryDelete<Transfer>): return deleted("transfer", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d as DefaultHistoryDelete<BalanceAdjustment>): return deleted("balanceAdjustment", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d as DefaultHistoryDelete<RecurringRule>): return deleted("recurringRule", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d as DefaultHistoryDelete<MerchantRule>): return deleted("merchantRule", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d as DefaultHistoryDelete<ItemRule>): return deleted("itemRule", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d as DefaultHistoryDelete<Supplier>): return deleted("supplier", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d as DefaultHistoryDelete<Renewal>): return deleted("renewal", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d as DefaultHistoryDelete<Budget>): return deleted("budget", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d as DefaultHistoryDelete<Debt>): return deleted("debt", d.tombstone[\.id], d.changedPersistentIdentifier)
        case .delete(let d):
            // A removed line item or debt entry changes its parent, which may not show as an update of its own.
            guard let (type, id) = idMap.removeParent(d.changedPersistentIdentifier),
                  persistentID(type: type, id: id, in: context) != nil else { return nil }   // parent gone too: its own delete covers it
            return (type, id, false)
        case .insert(let i):
            return learned(live(i.changedPersistentIdentifier, in: context), i.changedPersistentIdentifier)
        case .update(let u):
            return learned(live(u.changedPersistentIdentifier, in: context), u.changedPersistentIdentifier)
        @unknown default:
            return nil
        }
    }

    /// Remembers a live record's id so its delete can be named even if SwiftData's tombstone is empty.
    private func learned(_ found: (String, String, Bool)?, _ pid: PersistentIdentifier) -> (String, String, Bool)? {
        guard let found else { return nil }
        if pid.entityName == "LineItem" || pid.entityName == "DebtEntry" {
            idMap.setParent(pid, type: found.0, id: found.1)   // a child describes its parent
        } else {
            idMap.set(pid, id: found.1)
        }
        return found
    }

    /// The tombstone's preserved id (type-erased as `any Sendable`), else the one learned earlier.
    private func deleted(_ type: String, _ value: Any?, _ pid: PersistentIdentifier) -> (String, String, Bool)? {
        let known = idMap.remove(pid)
        if let id = (value as? UUID)?.uuidString.lowercased() ?? known {
            return (type, id, true)
        }
        // Neither SwiftData nor the map named it: compare the ledger with the store after this read.
        Self.log.error("Couldn't name a deleted \(type, privacy: .public); reconciling")
        unnamedDeletes = true
        return nil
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
        case "ItemRule": return row("itemRule", first(ItemRule.self)?.id)
        case "Supplier": return row("supplier", first(Supplier.self)?.id)
        case "Renewal": return row("renewal", first(Renewal.self)?.id)
        case "Budget": return row("budget", first(Budget.self)?.id)
        case "Debt": return row("debt", first(Debt.self)?.id)
        case "DebtEntry": return row("debt", first(DebtEntry.self)?.debt?.id)
        default: return nil
        }
    }

    /// The SwiftData identifier of a synced record, by its id.
    private func persistentID(type: String, id: String, in context: ModelContext) -> PersistentIdentifier? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        func find<T: PersistentModel>(_ predicate: Predicate<T>) -> PersistentIdentifier? {
            var d = FetchDescriptor<T>(predicate: predicate)
            d.fetchLimit = 1
            return (try? context.fetch(d).first)?.persistentModelID
        }
        switch type {
        case "account": return find(#Predicate<Account> { $0.id == uuid })
        case "category": return find(#Predicate<Category> { $0.id == uuid })
        case "expense": return find(#Predicate<Expense> { $0.id == uuid })
        case "transfer": return find(#Predicate<Transfer> { $0.id == uuid })
        case "balanceAdjustment": return find(#Predicate<BalanceAdjustment> { $0.id == uuid })
        case "recurringRule": return find(#Predicate<RecurringRule> { $0.id == uuid })
        case "merchantRule": return find(#Predicate<MerchantRule> { $0.id == uuid })
        case "itemRule": return find(#Predicate<ItemRule> { $0.id == uuid })
        case "supplier": return find(#Predicate<Supplier> { $0.id == uuid })
        case "renewal": return find(#Predicate<Renewal> { $0.id == uuid })
        case "budget": return find(#Predicate<Budget> { $0.id == uuid })
        case "debt": return find(#Predicate<Debt> { $0.id == uuid })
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
        add(ItemRule.self, "itemRule") { $0.id }
        add(Supplier.self, "supplier") { $0.id }
        add(Renewal.self, "renewal") { $0.id }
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
        let summary = Dictionary(grouping: pending, by: { $0.1.type + ($0.1.deleted ? " delete" : "") })
            .map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: ", ")
        Self.log.notice("Sync: pushed \(records.count, privacy: .public) (\(summary, privacy: .public))")
        // A change made while the push was in flight stays pending for the next sync.
        for (id, entry) in pending where ledger.entries[id]?.modifiedAt == entry.modifiedAt {
            ledger.markSynced(id: id, at: entry.modifiedAt)
        }
        ledger.save()
    }

    // MARK: Pull

    /// Applies remote changes; returns how many couldn't be decrypted.
    private func pull(uid: String, keyID: String, key: Data, context: ModelContext) async throws -> Int {
        var cursor = lastPulled
        let remote = try await FirestoreSyncRemote.pull(uid: uid, since: cursor)
        // Saves made while the download was in flight join the ledger first, so
        // the conflict check below sees them and an older remote copy loses.
        try ingestHistory(context)
        var staged: [(type: String, id: String, record: Data?, modifiedAt: Int64)] = []
        var unreadable = 0
        for r in remote {
            cursor = max(cursor, r.serverTime)
            guard r.device != deviceID else { continue }
            // Another key: re-check the server's key on the next sync.
            if r.keyId != keyID { keyVerified = false }
            guard r.keyId == keyID,
                  let body = SyncCrypto.openRecord(r.body, dataKey: key, uid: uid, id: r.id),
                  let (type, record) = SyncRecordCodec.parseEnvelope(body) else { unreadable += 1; continue }
            // A delete from another phone beats a copy made here that never synced.
            // Only records both phones derive (stable ids: a recurring occurrence, a
            // default rule) can meet this way, and then "deleted there" must win over
            // "generated again here before hearing about it".
            // Settings merge field by field, so even an older copy may hold a newer field.
            if type != SettingsRecord.type,
               let mine = ledger.entries[r.id], mine.modifiedAt >= r.modifiedAt, !(r.deleted && mine.syncedAt == nil) { continue }
            staged.append((type, r.id, r.deleted ? nil : record, r.modifiedAt))
        }
        // A child of an account deleted here or elsewhere is deleted too, and that
        // delete is sent on: a delete wins over a concurrent add.
        var orphans = Set<String>()
        let accountsDeletedNow = Set(staged.filter { $0.type == "account" && $0.record == nil }.map(\.id))
        for item in staged where item.record != nil
            && orphanOfDeletedAccount(type: item.type, record: item.record!, deletedNow: accountsDeletedNow, in: context) {
            orphans.insert(item.id)
        }
        if !orphans.isEmpty {
            staged = staged.map { orphans.contains($0.id) ? ($0.type, $0.id, nil, $0.modifiedAt) : $0 }
        }
        // An account deleted elsewhere cascades here; its children's deletes are
        // tracked below, so the ones added here meanwhile reach the other phones.
        var cascaded: [(type: String, id: String, accountDeletedAt: Int64)] = []
        for item in staged where item.type == "account" && item.record == nil {
            cascaded += childrenOfAccount(item.id, in: context).map { ($0.type, $0.id, item.modifiedAt) }
        }
        if !staged.isEmpty {
            // Parents before children so references resolve within one pull.
            let order = ["account", "category", "recurringRule", "merchantRule", "itemRule", "supplier", "budget",
                         "expense", "transfer", "balanceAdjustment", "debt"]
            let sorted = staged.sorted { (order.firstIndex(of: $0.type) ?? 99) < (order.firstIndex(of: $1.type) ?? 99) }
            var failed = Set<String>()
            /// Stored differently from how they arrived (combined subcategories): sent back.
            var sendBack = Set<String>()
            for item in sorted {
                // One record this version can't read (say, from a newer app) mustn't stop the rest.
                do {
                    if let record = item.record {
                        if try SyncRecordCodec.apply(type: item.type, json: record, in: context) { sendBack.insert(item.id) }
                    } else {
                        try SyncRecordCodec.delete(type: item.type, id: item.id, in: context)
                    }
                } catch {
                    Self.log.error("Couldn't apply a synced \(item.type, privacy: .public): \(String(describing: error), privacy: .public)")
                    failed.insert(item.id)
                    unreadable += 1
                }
            }
            try context.save()
            let now = Self.millis(Date())
            for item in staged where !failed.contains(item.id) {
                if orphans.contains(item.id) {
                    // Deleted just after its own time and left pending, so the delete is pushed.
                    ledger.touch(id: item.id, type: item.type, at: max(now, item.modifiedAt + 1), deleted: true)
                    continue
                }
                var pid: PersistentIdentifier?
                if item.type == OwnKeyRecord.type {
                    OwnKeyRecord.changedAt = item.modifiedAt
                } else if item.type == SettingsRecord.type {
                    // Not a stored model; its field times live with the settings.
                } else if item.record != nil {
                    pid = persistentID(type: item.type, id: item.id, in: context)
                    // Not stored (an adjustment whose account hasn't arrived): don't record it
                    // as here, or the delete backstop would take it for a local delete.
                    if pid == nil { continue }
                }
                if sendBack.contains(item.id) {
                    // Pending just after the pulled version, so the combined record goes out.
                    ledger.touch(id: item.id, type: item.type, at: max(now, item.modifiedAt + 1), deleted: false)
                } else {
                    ledger.touch(id: item.id, type: item.type, at: item.modifiedAt, deleted: item.record == nil)
                    ledger.markSynced(id: item.id, at: item.modifiedAt)
                }
                // Learned now, not at the next history read: the record may be deleted before then.
                if let pid { idMap.set(pid, id: item.id) }
            }
            for child in cascaded {
                // Older than the account's delete: the other phone deleted it too, so
                // it counts as synced. Newer (added here meanwhile): pending, pushed.
                if (ledger.entries[child.id]?.modifiedAt ?? 0) < child.accountDeletedAt {
                    ledger.touch(id: child.id, type: child.type, at: child.accountDeletedAt, deleted: true)
                    if let t = ledger.entries[child.id]?.modifiedAt { ledger.markSynced(id: child.id, at: t) }
                } else {
                    ledger.touch(id: child.id, type: child.type, at: now, deleted: true)
                }
            }
            ledger.save()
            idMap.save()
            refreshSurfaces(context)
        }
        setLastPulled(cursor)
        return unreadable
    }

    /// Expenses, transfers and adjustments of an account, which its delete cascades to.
    private func childrenOfAccount(_ id: String, in context: ModelContext) -> [(type: String, id: String)] {
        guard let uuid = UUID(uuidString: id) else { return [] }
        var d = FetchDescriptor<Account>(predicate: #Predicate { $0.id == uuid })
        d.fetchLimit = 1
        guard let account = try? context.fetch(d).first else { return [] }
        func lower(_ u: UUID) -> String { u.uuidString.lowercased() }
        return account.expenses.map { ("expense", lower($0.id)) }
            + (account.outgoingTransfers + account.incomingTransfers).map { ("transfer", lower($0.id)) }
            + account.adjustments.map { ("balanceAdjustment", lower($0.id)) }
    }

    /// A pulled expense, transfer or adjustment pointing at an account that's
    /// deleted (a tombstone in the ledger), as opposed to one not here yet.
    private func orphanOfDeletedAccount(type: String, record: Data, deletedNow: Set<String>, in context: ModelContext) -> Bool {
        guard ["expense", "transfer", "balanceAdjustment"].contains(type),
              let object = try? JSONSerialization.jsonObject(with: record) as? [String: Any] else { return false }
        return ["accountID", "fromAccountID", "toAccountID"]
            .compactMap { (object[$0] as? String)?.lowercased() }
            .contains { deletedNow.contains($0)
                || (ledger.entries[$0]?.deleted == true && persistentID(type: "account", id: $0, in: context) == nil) }
    }

    /// Records written by sync didn't go through ExpenseWriter, so the
    /// widgets (and the watch, via WidgetRefresh) are told here.
    private func refreshSurfaces(_ context: ModelContext) {
        WidgetRefresh.refresh(using: context, upcomingRecurrings: buildUpcomingRecurrings(in: context))
        NotificationPlanner.requestPlan()
    }

    // MARK: Merge

    /// Joins an account another device already syncs without losing this
    /// phone's data: synced records are applied, local duplicates of them fold
    /// in (references moved, receipt photo kept), and everything else here is
    /// left in the ledger for the next push. See SyncMergePlanner. After a
    /// restore, `restored` decides which copy of a record both have is newer.
    private func merge(uid: String, keyID: String, key: Data, restored: RestoredBackup?,
                       context: ModelContext) async throws -> SyncMergeSummary {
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
        // Home is open while this downloads: read what was changed meanwhile before comparing.
        if restored != nil { try ingestHistory(context) }
        let editedHere = restored == nil ? [:] : ledger.entries
        let mine = try localRecords(context)
        let mineByID = Dictionary(mine.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let dates = ISO8601DateFormatter()
        let keptIDs = Set(opened.compactMap { o -> String? in
            guard o.type != OwnKeyRecord.type, o.type != SettingsRecord.type else { return nil }   // by their own times, below
            let id = o.record.id.lowercased()
            let createdAt = (mineByID[id]?.json["createdAt"] as? String).flatMap(dates.date(from:))
            let keeps = restored?.keepsLocal(id: id, editedSince: editedHere[id]?.modifiedAt, createdAt: createdAt,
                                             remoteModifiedAt: o.record.modifiedAt, remoteDeleted: o.json == nil)
            return keeps == true ? id : nil
        })
        let remoteLive = opened.compactMap { o -> SyncMergeRecord? in
            guard o.type != OwnKeyRecord.type, o.type != SettingsRecord.type else { return nil }
            // Deleted here since the restore: it isn't a match for anything.
            let id = o.record.id.lowercased()
            if keptIDs.contains(id), editedHere[id]?.deleted == true { return nil }
            return o.json.flatMap(Self.object).map { SyncMergeRecord(type: o.type, id: o.record.id, json: $0) }
        }
        let plan = SyncMergePlanner.plan(local: mine, remote: remoteLive)

        let rank = { (type: String) in SyncMergePlanner.order.firstIndex(of: type) ?? 99 }
        /// The merged settings hold something newer than the synced copy: sent back below.
        var settingsSendBack = false
        for o in opened.sorted(by: { rank($0.type) < rank($1.type) }) where !keptIDs.contains(o.record.id.lowercased()) {
            if o.type == SettingsRecord.type {
                if let json = o.json { settingsSendBack = try SettingsRecord.apply(json) }
                continue
            }
            if let json = o.json {
                if o.type == OwnKeyRecord.type {
                    // By time even here: a key added on this phone just before joining is the newer one.
                    guard (OwnKeyRecord.changedAt ?? 0) < o.record.modifiedAt else { continue }
                    OwnKeyRecord.changedAt = o.record.modifiedAt
                }
                try SyncRecordCodec.apply(type: o.type, json: json, in: context)
            } else {
                try SyncRecordCodec.delete(type: o.type, id: o.record.id, in: context)
            }
        }
        try context.save()
        // A rewrite of a record that sync just replaced would put the older copy back.
        let taken = Set(opened.map { $0.record.id.lowercased() }).subtracting(keptIDs)
        for r in plan.enriched + plan.rewrites.filter({ !taken.contains($0.id.lowercased()) }) {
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
        if restored != nil { ledger = SyncLedger() }
        seedLedger(from: context)
        for (id, entry) in editedHere where entry.deleted && keptIDs.contains(id) {
            ledger.touch(id: id, type: entry.type, at: entry.modifiedAt, deleted: true)
        }
        // Synced deletes are remembered too, so a default rule, category or recurring
        // occurrence deleted elsewhere isn't created again here under its stable id.
        for o in opened where o.json == nil {
            ledger.touch(id: o.record.id.lowercased(), type: o.type, at: o.record.modifiedAt, deleted: true)
        }
        if let o = opened.first(where: { $0.type == OwnKeyRecord.type }), OwnKeyRecord.changedAt == o.record.modifiedAt {
            ledger.touch(id: OwnKeyRecord.id, type: OwnKeyRecord.type, at: o.record.modifiedAt, deleted: false)
        }
        if let o = opened.first(where: { $0.type == SettingsRecord.type && $0.json != nil }) {
            // In step with the synced copy, or pending just after it when this phone adds to it.
            let at = settingsSendBack ? max(Self.millis(Date()), o.record.modifiedAt + 1) : o.record.modifiedAt
            ledger.touch(id: SettingsRecord.id, type: SettingsRecord.type, at: at, deleted: false)
        }
        let enrichedIDs = Set(plan.enriched.map { $0.id.lowercased() })
        for o in opened where !enrichedIDs.contains(o.record.id.lowercased()) && !keptIDs.contains(o.record.id.lowercased()) {
            if o.type == SettingsRecord.type && settingsSendBack { continue }
            ledger.markSynced(id: o.record.id.lowercased(), at: o.record.modifiedAt)
        }
        ledger.save()
        setLastPulled(cursor)
        self.unreadable = unreadable
        return SyncMergeSummary(matched: plan.duplicates.count, uploaded: mine.count - plan.duplicates.count,
                                downloaded: remoteLive.count,
                                newExpenses: remoteLive.filter { $0.type == "expense" && mineByID[$0.id.lowercased()] == nil }.count
                                    - plan.duplicates.filter { $0.type == "expense" }.count)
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
        try add(ItemRule.self, "itemRule") { $0.id }
        try add(Supplier.self, "supplier") { $0.id }
        try add(Renewal.self, "renewal") { $0.id }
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
        to.setReceipt(photo)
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
        ImportHistory.erase()
        try purge(DebtEntry.self)
        try purge(LineItem.self)
        try purge(EnrichmentTask.self)
        try purge(Debt.self)
        try purge(Expense.self)
        try purge(Transfer.self)
        try purge(BalanceAdjustment.self)
        try purge(Budget.self)
        try purge(RecurringRule.self)
        try purge(MerchantRule.self)
        try purge(ItemRule.self)
        try purge(Supplier.self)
        try purge(Renewal.self)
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

    /// A category AI filled in: one step after the version it answered, so it goes out, but any edit a person made
    /// since then on another phone is newer and wins.
    mutating func touchByAI(id: String, type: String, at: Int64) {
        touch(id: id, type: type, at: entries[id]?.modifiedAt ?? at, deleted: false)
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

/// SwiftData identifier → synced record id, kept beside the ledger. SwiftData's
/// delete tombstones can come back without the preserved id; this names them.
nonisolated struct SyncIDMap: Codable, Sendable {
    var seeded = false
    private var ids: [String: String] = [:]
    /// Line items and debt entries → their parent, as "type|id".
    private var parents: [String: String] = [:]

    mutating func setParent(_ pid: PersistentIdentifier, type: String, id: String) {
        guard let key = Self.key(pid) else { return }
        parents[key] = "\(type)|\(id)"
    }

    mutating func removeParent(_ pid: PersistentIdentifier) -> (String, String)? {
        guard let key = Self.key(pid), let value = parents.removeValue(forKey: key) else { return nil }
        let parts = value.split(separator: "|", maxSplits: 1).map(String.init)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }

    mutating func set(_ pid: PersistentIdentifier, id: String) {
        guard let key = Self.key(pid) else { return }
        ids[key] = id
    }

    mutating func remove(_ pid: PersistentIdentifier) -> String? {
        guard let key = Self.key(pid) else { return nil }
        return ids.removeValue(forKey: key)
    }

    /// Sorted keys: the same identifier must encode to the same string on every call and launch.
    private static func key(_ pid: PersistentIdentifier) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(pid)).map { $0.base64EncodedString() }
    }

    private static var url: URL {
        URL.applicationSupportDirectory.appending(path: "sync-ids.json")
    }

    static func load() -> SyncIDMap {
        (try? JSONDecoder().decode(SyncIDMap.self, from: Data(contentsOf: url))) ?? SyncIDMap()
    }

    func save() {
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
