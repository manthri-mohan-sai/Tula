//
//  FirestoreSyncRemote.swift
//  Tula
//
//  Firestore side of encrypted sync (contract v2.8):
//  users/{uid}/sync/key and users/{uid}/records/{lowercase id}.
//

import Foundation
#if canImport(FirebaseFirestore)
import FirebaseAuth
import FirebaseFirestore
#endif

nonisolated struct RemoteSyncRecord: Sendable {
    let id: String
    let keyId: String
    let body: String
    let modifiedAt: Int64
    let deleted: Bool
    let device: String
    var serverTime: Int64 = 0
}

/// A live listener; `remove()` stops it.
final class SyncListener {
    private let stop: () -> Void
    init(_ stop: @escaping () -> Void) { self.stop = stop }
    func remove() { stop() }
}

enum FirestoreSyncRemote {
    static var isAvailable: Bool {
        #if canImport(FirebaseFirestore)
        true
        #else
        false
        #endif
    }

    #if canImport(FirebaseFirestore)
    private static var db: Firestore { Firestore.firestore() }
    @MainActor private static var serviceCache: (at: Date, enabled: Bool)?

    /// `config/sync.enabled` (contract v2.9), cached for five minutes. A
    /// missing doc, or a failed read, counts as on.
    @MainActor static func isServiceEnabled() async -> Bool {
        if let cache = serviceCache, Date().timeIntervalSince(cache.at) < 300 { return cache.enabled }
        let enabled: Bool
        do {
            let snap = try await db.collection("config").document("sync").getDocument()
            enabled = snap.data()?["enabled"] as? Bool ?? true
        } catch {
            enabled = serviceCache?.enabled ?? true
        }
        serviceCache = (Date(), enabled)
        return enabled
    }

    /// Calls `onWrite(device, serverTimeMicros)` whenever the newest record changes.
    static func watchNewest(uid: String, onWrite: @escaping @Sendable (String, Int64) -> Void) -> SyncListener {
        let registration = user(uid).collection("records")
            .order(by: "s", descending: true)
            .limit(to: 1)
            .addSnapshotListener { snap, error in
                guard error == nil, let d = snap?.documents.first, !d.metadata.hasPendingWrites,
                      let s = d.data()["s"] as? Timestamp else { return }
                onWrite(d.data()["dev"] as? String ?? "", micros(s))
            }
        return SyncListener { registration.remove() }
    }
    private static func user(_ uid: String) -> DocumentReference { db.collection("users").document(uid) }

    static func getKey(uid: String) async throws -> WrappedSyncKey? {
        try await freshToken()
        let snap = try await user(uid).collection("sync").document("key").getDocument()
        guard let d = snap.data(),
              let keyId = d["keyId"] as? String, let wrapped = d["wrapped"] as? String,
              let salt = d["salt"] as? String, let iterations = (d["iterations"] as? NSNumber)?.intValue
        else { return nil }
        return WrappedSyncKey(keyId: keyId, wrapped: wrapped, salt: salt, iterations: iterations)
    }

    static func putKey(uid: String, key: WrappedSyncKey) async throws {
        try await freshToken()
        let ref = user(uid).collection("sync").document("key")
        var data: [String: Any] = [
            "v": 1, "keyId": key.keyId, "wrapped": key.wrapped, "salt": key.salt,
            "iterations": key.iterations, "updatedAt": FieldValue.serverTimestamp(),
        ]
        if try await !ref.getDocument().exists { data["createdAt"] = FieldValue.serverTimestamp() }
        try await ref.setData(data, merge: true)
    }

    static func push(uid: String, records: [RemoteSyncRecord]) async throws {
        try await freshToken()
        let col = user(uid).collection("records")
        for chunk in stride(from: 0, to: records.count, by: 400).map({ Array(records[$0..<min($0 + 400, records.count)]) }) {
            let batch = db.batch()
            for r in chunk {
                batch.setData([
                    "k": r.keyId, "c": r.body, "t": NSNumber(value: r.modifiedAt), "d": r.deleted,
                    "dev": r.device, "s": FieldValue.serverTimestamp(),
                ], forDocument: col.document(r.id.lowercased()))
            }
            try await batch.commit()
        }
    }

    /// The server stamps time in microseconds, and one write batch shares it.
    /// A millisecond cursor re-read the newest batch on every pull (it sits
    /// after the rounded-down cursor), so the cursor keeps the full precision.
    private static func micros(_ s: Timestamp) -> Int64 { s.seconds * 1_000_000 + Int64(s.nanoseconds / 1000) }

    /// Every record after `since` (epoch µs), paged by document: one write
    /// batch shares a single server time.
    static func pull(uid: String, since: Int64) async throws -> [RemoteSyncRecord] {
        try await freshToken()
        let start = Timestamp(seconds: since / 1_000_000, nanoseconds: Int32((since % 1_000_000) * 1000))
        let base = user(uid).collection("records")
            .whereField("s", isGreaterThan: start)
            .order(by: "s")
            .order(by: FieldPath.documentID())
        var out: [RemoteSyncRecord] = []
        var last: DocumentSnapshot?
        while true {
            var query = base.limit(to: 500)
            if let last { query = query.start(afterDocument: last) }
            // From the server only: a pull answered from the offline cache could skip records.
            let page = try await query.getDocuments(source: .server)
            for d in page.documents {
                let data = d.data()
                guard let s = data["s"] as? Timestamp, let k = data["k"] as? String, let c = data["c"] as? String,
                      let t = (data["t"] as? NSNumber)?.int64Value else { continue }
                out.append(RemoteSyncRecord(
                    id: d.documentID, keyId: k, body: c, modifiedAt: t,
                    deleted: data["d"] as? Bool ?? false, device: data["dev"] as? String ?? "",
                    serverTime: micros(s)))
            }
            last = page.documents.last
            if page.documents.count < 500 { break }
        }
        return out
    }

    /// Rules need an Apple or Google identity on the token; right after
    /// linking, the cached token can predate the link.
    private static func freshToken() async throws {
        guard let user = Auth.auth().currentUser, !user.isAnonymous else { throw CloudBackupError.notSignedIn }
        let result = try await user.getIDTokenResult(forcingRefresh: false)
        let identities = (result.claims["firebase"] as? [String: Any])?["identities"] as? [String: Any]
        if identities?.keys.contains(where: { $0 == "apple.com" || $0 == "google.com" }) != true {
            _ = try await user.getIDTokenResult(forcingRefresh: true)
        }
    }
    #else
    @MainActor static func isServiceEnabled() async -> Bool { true }
    static func watchNewest(uid: String, onWrite: @escaping @Sendable (String, Int64) -> Void) -> SyncListener { SyncListener {} }
    static func getKey(uid: String) async throws -> WrappedSyncKey? { throw CloudBackupError.unavailable }
    static func putKey(uid: String, key: WrappedSyncKey) async throws { throw CloudBackupError.unavailable }
    static func push(uid: String, records: [RemoteSyncRecord]) async throws { throw CloudBackupError.unavailable }
    static func pull(uid: String, since: Int64) async throws -> [RemoteSyncRecord] { throw CloudBackupError.unavailable }
    #endif
}
