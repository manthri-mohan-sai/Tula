//
//  ReceiptSyncCenter.swift
//  Tula
//
//  Synced receipt photos (contract v3.0, Pro). Before each push, new or
//  replaced photos are encrypted with the sync data key and uploaded to
//  `sync-receipts/{uid}/{expenseId}`, removed ones are deleted, and the
//  expense record carries `receipt {size, sha256, inCloud}`. Other devices
//  download a photo when its expense is opened. Saving a ZIP never deletes:
//  the user is asked whether the cloud copies should go.
//

import CryptoKit
import Foundation
import SwiftData
#if canImport(FirebaseStorage)
import FirebaseAuth
import FirebaseFirestore
import FirebaseStorage
#endif

nonisolated struct ReceiptRefDTO: Codable, Equatable, Sendable {
    let size: Int
    let sha256: String
    var inCloud: Bool? = true
}

nonisolated struct ReceiptUsage: Equatable, Sendable {
    static let defaultCap: Int64 = 1024 * 1024 * 1024
    static let retainDays = 60

    let bytes: Int64
    let capBytes: Int64
    let full: Bool
    let blockedUntil: Date?
    /// The sync lease; once in the past, receipts leave the cloud 60 days after it.
    let syncUntil: Date?

    var fraction: Double { capBytes > 0 ? Double(bytes) / Double(capBytes) : 0 }

    func removalDate(now: Date = .now) -> Date? {
        guard let syncUntil, syncUntil < now else { return nil }
        return Calendar.current.date(byAdding: .day, value: Self.retainDays, to: syncUntil)
    }
}

nonisolated struct ReceiptZipResult: Sendable {
    let url: URL
    let saved: Int
    let missing: [String]
    /// Saved receipts whose photos are also in the cloud.
    let cloudIDs: [String]
    let cloudBytes: Int64
}

nonisolated enum ReceiptSyncError: LocalizedError, Sendable {
    case refused, notFound, failed(String)
    var errorDescription: String? {
        switch self {
        case .refused: return "The cloud didn't accept this receipt."
        case .notFound: return "This receipt photo is no longer in the cloud."
        case .failed(let m): return m
        }
    }
}

@MainActor
@Observable
final class ReceiptSyncCenter {
    static let shared = ReceiptSyncCenter()

    /// What this device knows about one expense's synced photo. `localSha` is
    /// the hash of the photo here when it was last uploaded or downloaded.
    struct Row: Codable, Equatable {
        var cloudSha: String?
        var cloudSize: Int?
        var inCloud = true
        var localSha: String?
        var removePending = false
    }

    private(set) var usage: ReceiptUsage?
    private var usageReadAt: Date?
    private static let usageTTL: TimeInterval = 600
    /// Bumped when rows change, so views listing cloud-only photos refresh.
    private(set) var revision = 0
    private var rows: [String: Row]
    private let defaults = UserDefaults.standard

    private static let purgedKey = "receipts.purged"
    private static let enabledKey = "receipts.syncEnabled"

    /// This iPhone's "Sync receipt photos" switch. Off: nothing uploads or
    /// downloads on its own; photos already in the cloud stay there.
    private(set) var isEnabled = UserDefaults.standard.object(forKey: "receipts.syncEnabled") as? Bool ?? true

    /// Back on: every photo here is looked at again on the next sync, so
    /// changes made while it was off are caught up.
    func setEnabled(_ on: Bool, context: ModelContext) {
        isEnabled = on
        defaults.set(on, forKey: Self.enabledKey)
        revision += 1
        guard on else { return }
        let withPhoto = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.receiptImageData != nil }))) ?? []
        CloudSyncCenter.shared.markChanged(expenseIDs: withPhoto.map { $0.id.uuidString.lowercased() } + Array(rows.keys))
    }
    private static let lastBytesKey = "receipts.lastBytes"

    private init() {
        rows = (try? JSONDecoder().decode([String: Row].self, from: Data(contentsOf: Self.url))) ?? [:]
        // Auto-deleted photos used to be kept in the cloud; that list is no longer used.
        defaults.removeObject(forKey: Self.purgedKey)
    }

    // MARK: Records

    func ref(for id: String) -> ReceiptRefDTO? {
        guard let row = rows[id.lowercased()], !row.removePending, let sha = row.cloudSha else { return nil }
        return ReceiptRefDTO(size: row.cloudSize ?? 0, sha256: sha, inCloud: row.inCloud)
    }

    func hasCloudPhoto(_ id: UUID) -> Bool { rows[id.uuidString.lowercased()]?.cloudSha != nil }

    /// A pulled expense record: track its photo ref, or drop the photo here
    /// when another device removed it and this is that same synced photo.
    func applyRemote(id: UUID, ref: ReceiptRefDTO?, expense: Expense) {
        let key = id.uuidString.lowercased()
        let row = rows[key]
        if let ref {
            var next = row ?? Row()
            next.cloudSha = ref.sha256
            next.cloudSize = ref.size
            next.inCloud = ref.inCloud ?? true
            next.removePending = false
            if next != row { rows[key] = next; save() }
            return
        }
        guard let row, !row.removePending else { return }
        if let data = expense.receiptImageData, let local = row.localSha, local == row.cloudSha, Self.sha256(data) == local {
            expense.setReceipt(nil)
        }
        rows[key] = nil
        save()
    }

    /// The cloud holds a photo this device doesn't have: none here, or the one
    /// here is an older synced photo. A photo changed here wins.
    func needsDownload(_ expense: Expense) -> Bool {
        guard let row = rows[expense.id.uuidString.lowercased()], let cloud = row.cloudSha, row.inCloud, !row.removePending else { return false }
        guard let data = expense.receiptImageData else { return true }
        guard let local = row.localSha, local != cloud else { return false }
        return Self.sha256(data) == local
    }

    func cloudOnlyIDs() -> [UUID] {
        _ = revision
        return isEnabled ? cloudPhotoIDs() : []
    }

    /// Photos in the cloud and not on this iPhone, whatever the switch says (ZIPs still include them).
    private func cloudPhotoIDs() -> [UUID] {
        rows.compactMap { key, row in
            row.cloudSha != nil && row.inCloud && !row.removePending && row.localSha == nil ? UUID(uuidString: key) : nil
        }
    }

    /// Auto-delete removes old photos everywhere. Photos here are cleared by `cleanupOldReceipts` and
    /// leave the cloud like any removed photo; this handles the ones only in the cloud (another phone's,
    /// or ones auto-deleted here when the cloud copy was kept). They drop out of the gallery now and are
    /// deleted from the cloud at the next sync, which also tells other phones to drop their copy.
    func removeExpiredCloudCopies(before cutoff: Date, context: ModelContext) {
        let cloudOnly = cloudPhotoIDs()
        guard !cloudOnly.isEmpty else { return }
        let old = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate {
            cloudOnly.contains($0.id) && $0.date < cutoff && $0.receiptImageData == nil
        }))) ?? []
        guard !old.isEmpty else { return }
        let ids = old.map { $0.id.uuidString.lowercased() }
        for id in ids { rows[id]?.removePending = true }
        save()
        revision += 1
        CloudSyncCenter.shared.markChanged(expenseIDs: ids)
    }

    // MARK: Before each push

    /// Uploads and deletes what changed in `changed` (expense id, deleted).
    /// Returns expense ids whose records must be pushed again.
    func syncPending(uid: String, key: Data, context: ModelContext, changed: [(String, Bool)]) async -> Set<String> {
        guard isEnabled else { return [] }
        var touch = Set<String>()
        var work = changed
        // Two reads, and every sync runs this: an edit or another device's write.
        // Uploads past the cap are refused anyway (and that refreshes it), so a recent answer does.
        let stale = usageReadAt.map { Date.now.timeIntervalSince($0) >= Self.usageTTL } ?? true
        var usage = self.usage
        if stale { usage = await refreshUsage(uid: uid) }
        if stale, let usage, wiped(usage) {
            // The cloud lost every photo (removed 60 days after Pro ended) and Pro is back.
            for (k, var row) in rows where row.inCloud && !row.removePending {
                row.cloudSha = nil; row.cloudSize = nil; row.localSha = nil
                rows[k] = row
                work.append((k, false))
            }
            save()
        }
        var uploadsAllowed = true
        if let usage {
            let blocked = usage.blockedUntil.map { until in until > .now } ?? false
            uploadsAllowed = !usage.full && !blocked
        }
        defer { save() }

        for (id, deleted) in work {
            let row = rows[id]
            let expense = deleted ? nil : Self.expense(id, in: context)
            do {
                guard let expense else {
                    if let row, row.cloudSha != nil, row.inCloud { try await Self.remove(uid: uid, id: id) }
                    rows[id] = nil
                    continue
                }
                if let data = expense.receiptImageData {
                    let sha = Self.sha256(data)
                    if row?.localSha == sha, row?.removePending != true { continue }
                    if var row, row.cloudSha == sha {
                        let wasRemoved = row.removePending
                        row.localSha = sha; row.removePending = false
                        rows[id] = row
                        if wasRemoved { touch.insert(id) }
                        continue
                    }
                    guard uploadsAllowed else { continue }
                    do {
                        try await Self.upload(SyncCrypto.sealReceipt(data, dataKey: key, uid: uid, id: id), uid: uid, id: id)
                        rows[id] = Row(cloudSha: sha, cloudSize: data.count, inCloud: true, localSha: sha)
                        touch.insert(id)
                    } catch ReceiptSyncError.refused {
                        uploadsAllowed = false
                    }
                } else if let row, row.localSha != nil || row.removePending {
                    // Removed here, by the user or by auto-delete: it leaves the cloud too.
                    if row.cloudSha != nil, row.inCloud { try await Self.remove(uid: uid, id: id) }
                    rows[id] = nil
                    touch.insert(id)
                }
            } catch {
                continue   // offline or a transient error: the next sync tries again
            }
        }
        if !uploadsAllowed { await refreshUsage(uid: uid) }
        revision += 1
        return touch
    }

    // MARK: Download

    /// Fetches the synced photo into the expense. False when it can't.
    @discardableResult
    func ensureLocal(_ expense: Expense, context: ModelContext) async -> Bool {
        guard needsDownload(expense), let access = CloudSyncCenter.shared.receiptAccess else { return expense.receiptImageData != nil }
        let id = expense.id.uuidString.lowercased()
        guard var row = rows[id], let cloud = row.cloudSha else { return false }
        do {
            let sealed = try await Self.download(uid: access.uid, id: id)
            guard let jpeg = SyncCrypto.openReceipt(sealed, dataKey: access.key, uid: access.uid, id: id),
                  Self.sha256(jpeg) == cloud else { return false }
            row.localSha = cloud
            rows[id] = row
            save()
            expense.setReceipt(jpeg)
            try? context.save()
            revision += 1
            return true
        } catch ReceiptSyncError.notFound {
            row.inCloud = false
            rows[id] = row
            save()
            revision += 1
            return false
        } catch {
            return false
        }
    }

    // MARK: Usage

    @discardableResult
    func refreshUsage(uid: String) async -> ReceiptUsage? {
        guard let fresh = try? await Self.fetchUsage(uid: uid) else { return usage }
        usage = fresh
        usageReadAt = .now
        return fresh
    }

    func loadUsage() async {
        guard let access = CloudSyncCenter.shared.receiptAccess else { return }
        await refreshUsage(uid: access.uid)
    }

    private func wiped(_ usage: ReceiptUsage) -> Bool {
        let last = Int64(defaults.integer(forKey: Self.lastBytesKey))
        defaults.set(Int(usage.bytes), forKey: Self.lastBytesKey)
        return usage.bytes == 0 && last > 0 && (usage.syncUntil.map { $0 > .now } ?? false)
    }

    // MARK: ZIP and removing cloud copies

    /// Years with receipts here or in the cloud, newest first.
    func years(context: ModelContext) -> [Int] {
        let cal = Calendar.current
        return Set(zipCandidates(context: context).map { cal.component(.year, from: $0.date) }).sorted(by: >)
    }

    /// Files › On My iPhone › Tula › Receipts.
    static var zipFolder: URL { URL.documentsDirectory.appending(path: "Receipts", directoryHint: .isDirectory) }

    /// Writes every receipt dated in `year` (all when nil) to a ZIP in
    /// `zipFolder`, downloading what isn't here. Deletes nothing.
    func saveZip(year: Int?, context: ModelContext, progress: (Int, Int) -> Void = { _, _ in }) async throws -> ReceiptZipResult {
        let cal = Calendar.current
        let chosen = zipCandidates(context: context).filter { year == nil || cal.component(.year, from: $0.date) == year }
        let stamp = Date.now.formatted(.iso8601.year().month().day())
        let name = year.map { "Tula receipts \($0) (saved \(stamp)).zip" } ?? "Tula receipts (saved \(stamp)).zip"
        try FileManager.default.createDirectory(at: Self.zipFolder, withIntermediateDirectories: true)
        let url = Self.zipFolder.appending(path: name)
        let zip = try ZipWriter(url: url)
        var finished = false
        defer { if !finished { try? FileManager.default.removeItem(at: url) } }   // no half-written ZIPs
        var used = Set<String>()
        var missing: [String] = []
        var cloudIDs: [String] = []
        var cloudBytes: Int64 = 0
        var saved = 0
        for (index, expense) in chosen.enumerated() {
            try Task.checkCancellation()
            progress(index, chosen.count)
            let label = Self.entryName(expense)
            if needsDownload(expense) { await ensureLocal(expense, context: context) }
            guard let data = expense.receiptImageData else { missing.append(label); continue }
            try zip.add(name: Self.unique(label, &used), data: data)
            saved += 1
            let id = expense.id.uuidString.lowercased()
            if let row = rows[id], row.cloudSha != nil, row.inCloud, !row.removePending {
                cloudIDs.append(id)
                cloudBytes += Int64(row.cloudSize ?? data.count)
            }
        }
        try zip.finish()
        finished = true
        progress(chosen.count, chosen.count)
        return ReceiptZipResult(url: url, saved: saved, missing: missing, cloudIDs: cloudIDs, cloudBytes: cloudBytes)
    }

    /// Removes the cloud copies after the user confirmed. Devices keep their
    /// photos: the records say the photo exists but isn't in the cloud.
    func deleteFromCloud(_ ids: [String]) async throws {
        guard let access = CloudSyncCenter.shared.receiptAccess else { throw ReceiptSyncError.refused }
        var changed: [String] = []
        for id in ids {
            guard var row = rows[id] else { continue }
            try await Self.remove(uid: access.uid, id: id)
            row.inCloud = false
            rows[id] = row
            changed.append(id)
        }
        save()
        revision += 1
        CloudSyncCenter.shared.markChanged(expenseIDs: changed)
        await refreshUsage(uid: access.uid)
    }

    private func zipCandidates(context: ModelContext) -> [Expense] {
        let withPhoto = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.receiptImageData != nil }))) ?? []
        let cloudIDs = cloudPhotoIDs()
        let cloudOnly = cloudIDs.isEmpty ? [] : ((try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { cloudIDs.contains($0.id) }))) ?? [])
        var seen = Set<UUID>()
        return (withPhoto + cloudOnly).filter { seen.insert($0.id).inserted }.sorted { $0.date < $1.date }
    }

    // MARK: Helpers

    private func save() {
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(rows).write(to: Self.url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static var url: URL { URL.applicationSupportDirectory.appending(path: "receipt-ledger.json") }

    nonisolated static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func expense(_ id: String, in context: ModelContext) -> Expense? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        var d = FetchDescriptor<Expense>(predicate: #Predicate { $0.id == uuid })
        d.fetchLimit = 1
        return try? context.fetch(d).first
    }

    private static func entryName(_ e: Expense) -> String {
        let day = e.date.formatted(.iso8601.year().month().day())
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-"))
        let merchant = String((e.merchant ?? "").unicodeScalars.filter(allowed.contains).map(Character.init))
            .trimmingCharacters(in: .whitespaces).prefix(40)
        let amount = e.amount.rounded() == e.amount ? String(Int(e.amount)) : String(format: "%.2f", e.amount)
        return "\(day) \(merchant.isEmpty ? "Receipt" : String(merchant)) \(amount).jpg"
    }

    private static func unique(_ name: String, _ used: inout Set<String>) -> String {
        if used.insert(name).inserted { return name }
        let base = String(name.dropLast(4))
        var n = 2
        while !used.insert("\(base) \(n).jpg").inserted { n += 1 }
        return "\(base) \(n).jpg"
    }

    // MARK: Firebase

    #if canImport(FirebaseStorage)
    private static func ref(_ uid: String, _ id: String) -> StorageReference {
        Storage.storage().reference().child("sync-receipts").child(uid).child(id.lowercased())
    }

    private static func upload(_ sealed: Data, uid: String, id: String) async throws {
        let metadata = StorageMetadata()
        metadata.contentType = "application/octet-stream"
        do { _ = try await ref(uid, id).putDataAsync(sealed, metadata: metadata) } catch { throw map(error) }
    }

    private static func download(uid: String, id: String) async throws -> Data {
        do { return try await ref(uid, id).data(maxSize: 2 * 1024 * 1024) } catch { throw map(error) }
    }

    private static func remove(uid: String, id: String) async throws {
        do { try await ref(uid, id).delete() } catch {
            if case ReceiptSyncError.notFound = map(error) { return }   // already gone
            throw map(error)
        }
    }

    private static func fetchUsage(uid: String) async throws -> ReceiptUsage {
        let db = Firestore.firestore()
        let user = try await db.collection("users").document(uid).getDocument().data() ?? [:]
        let config = try? await db.collection("config").document("sync").getDocument().data()
        let cap = (config?["receiptCapBytes"] as? NSNumber)?.int64Value ?? 0
        return ReceiptUsage(
            bytes: (user["receiptBytes"] as? NSNumber)?.int64Value ?? 0,
            capBytes: cap > 0 ? cap : ReceiptUsage.defaultCap,
            full: user["receiptFull"] as? Bool ?? false,
            blockedUntil: (user["receiptBlockedUntil"] as? Timestamp)?.dateValue(),
            syncUntil: (user["cloudSyncUntil"] as? Timestamp)?.dateValue())
    }

    private static func map(_ error: Error) -> Error {
        let ns = error as NSError
        guard ns.domain == StorageErrorDomain else { return error }
        switch StorageErrorCode(rawValue: ns.code) {
        case .unauthorized, .unauthenticated: return ReceiptSyncError.refused
        case .objectNotFound: return ReceiptSyncError.notFound
        default: return error
        }
    }
    #else
    private static func upload(_ sealed: Data, uid: String, id: String) async throws { throw ReceiptSyncError.failed("Unavailable in this build.") }
    private static func download(uid: String, id: String) async throws -> Data { throw ReceiptSyncError.failed("Unavailable in this build.") }
    private static func remove(uid: String, id: String) async throws { throw ReceiptSyncError.failed("Unavailable in this build.") }
    private static func fetchUsage(uid: String) async throws -> ReceiptUsage { throw ReceiptSyncError.failed("Unavailable in this build.") }
    #endif
}

/// A ZIP of stored (uncompressed) entries, streamed to disk so a large
/// export never sits in memory. JPEGs don't shrink further anyway.
nonisolated final class ZipWriter {
    private let handle: FileHandle
    private var central = Data()
    private var count: UInt16 = 0
    private var offset: UInt32 = 0

    init(url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
    }

    func add(name: String, data: Data) throws {
        let nameData = Data(name.utf8)
        let crc = Self.crc32(data)
        let size = UInt32(data.count)
        var local = Data()
        local.append(le32: 0x0403_4b50); local.append(le16: 20); local.append(le16: 0x0800) // UTF-8 names
        local.append(le16: 0); local.append(le16: 0); local.append(le16: 0)                  // stored, no time
        local.append(le32: crc); local.append(le32: size); local.append(le32: size)
        local.append(le16: UInt16(nameData.count)); local.append(le16: 0)
        local.append(nameData)
        try handle.write(contentsOf: local)
        try handle.write(contentsOf: data)

        central.append(le32: 0x0201_4b50); central.append(le16: 20); central.append(le16: 20); central.append(le16: 0x0800)
        central.append(le16: 0); central.append(le16: 0); central.append(le16: 0)
        central.append(le32: crc); central.append(le32: size); central.append(le32: size)
        central.append(le16: UInt16(nameData.count)); central.append(le16: 0); central.append(le16: 0)
        central.append(le16: 0); central.append(le16: 0); central.append(le32: 0); central.append(le32: offset)
        central.append(nameData)

        offset += UInt32(local.count) + size
        count += 1
    }

    func finish() throws {
        try handle.write(contentsOf: central)
        var end = Data()
        end.append(le32: 0x0605_4b50); end.append(le16: 0); end.append(le16: 0)
        end.append(le16: count); end.append(le16: count)
        end.append(le32: UInt32(central.count)); end.append(le32: offset); end.append(le16: 0)
        try handle.write(contentsOf: end)
        try handle.close()
    }

    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }
}

private extension Data {
    nonisolated mutating func append(le16 v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    nonisolated mutating func append(le32 v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
