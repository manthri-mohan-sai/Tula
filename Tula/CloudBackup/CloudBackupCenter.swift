//
//  CloudBackupCenter.swift
//  Tula
//
//  Cloud backup (contract v2.7): the existing passphrase-encrypted backup,
//  uploaded to the signed-in user's folder in Cloud Storage. The passphrase
//  stays in this iPhone's Keychain, so neither Tula nor Google can read a
//  backup. New backups need Plus or Pro; listing, restoring and deleting
//  existing ones never do.
//

import BackgroundTasks
import Foundation
import SwiftData
#if canImport(FirebaseStorage)
import FirebaseAuth
import FirebaseStorage
#endif

nonisolated struct CloudBackupFile: Identifiable, Hashable, Sendable {
    let name: String
    let createdAt: Date
    let sizeBytes: Int64
    var id: String { name }

    static func name(for date: Date) -> String {
        String(format: "%013lld.tulabackup", Int64(date.timeIntervalSince1970 * 1000))
    }

    static func createdAt(of name: String) -> Date? {
        guard name.count == 23, name.hasSuffix(".tulabackup"),
              let millis = Int64(name.prefix(13)) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
    }
}

nonisolated enum CloudBackupError: LocalizedError, Sendable {
    case unavailable, notSignedIn, notAllowed, noPassphrase, notFound, notSetUp, wrongPassphrase, syncKeyUpdate
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: return "Cloud backup isn't available in this build."
        case .notSignedIn: return "Sign in with Apple or Google to use cloud backup."
        case .notAllowed: return "Cloud backup isn't included in your plan."
        case .noPassphrase: return "Set a backup passphrase first."
        case .wrongPassphrase: return "The current passphrase isn't right."
        case .syncKeyUpdate: return "Couldn't update sync with the new passphrase. Check your connection and try again."
        case .notFound: return "That backup no longer exists."
        case .notSetUp: return "Cloud backup isn't set up on Tula's servers yet. Try again later."
        case .failed(let message): return message
        }
    }
}

enum CloudBackupAvailability: Equatable {
    case unavailable, notSignedIn, needsPlan, ready
}

@MainActor
@Observable
final class CloudBackupCenter {
    static let shared = CloudBackupCenter()
    static let backgroundTaskID = "com.app.Tula.cloudBackup"

    private static let keep = 7
    private static let minInterval: TimeInterval = 20 * 60 * 60
    private static let maxDownload: Int64 = 200 * 1024 * 1024

    private enum Keys {
        static let automatic = "cloudBackup.automatic"
        static let receipts = "cloudBackup.includeReceipts"
        static let last = "cloudBackup.lastBackupAt"
        static let passphrase = "passphrase"
    }

    private let keychain = KeychainStore(service: "com.app.Tula.cloudBackup")
    private let defaults = UserDefaults.standard
    private var isUploading = false

    var automatic: Bool {
        didSet { defaults.set(automatic, forKey: Keys.automatic); if automatic { scheduleBackground() } }
    }
    var includeReceipts: Bool {
        didSet { defaults.set(includeReceipts, forKey: Keys.receipts) }
    }
    private(set) var lastBackupAt: Date?
    private(set) var hasPassphrase: Bool

    private init() {
        automatic = UserDefaults.standard.bool(forKey: Keys.automatic)
        includeReceipts = UserDefaults.standard.bool(forKey: Keys.receipts)
        lastBackupAt = UserDefaults.standard.object(forKey: Keys.last) as? Date
        hasPassphrase = keychain.data(for: Keys.passphrase) != nil
    }

    var availability: CloudBackupAvailability {
        let services = AppServices.shared
        guard services.isOnlineServicesAvailable, Self.storageLinked else { return .unavailable }
        guard services.account.isSignedIn else { return .notSignedIn }
        return EntitlementsStore.shared.access(.cloudBackup) == .granted ? .ready : .needsPlan
    }

    func setPassphrase(_ passphrase: String) {
        keychain.set(Data(passphrase.utf8), for: Keys.passphrase)
        hasPassphrase = true
    }

    /// Replaces the backup passphrase and re-locks sync's key with it, sync
    /// first so a failure leaves both on the old one. Backups already in the
    /// cloud keep the passphrase they were made with.
    func changePassphrase(current: String, to new: String) async throws {
        guard current == passphrase else { throw CloudBackupError.wrongPassphrase }
        do {
            try await CloudSyncCenter.shared.changePassphrase(to: new)
        } catch {
            throw CloudBackupError.syncKeyUpdate
        }
        setPassphrase(new)
    }

    /// The backup passphrase, which also locks sync's key (contract v2.8).
    var storedPassphrase: String? { passphrase }

    private var passphrase: String? {
        keychain.data(for: Keys.passphrase).flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: Backup

    @discardableResult
    func backUpNow(container: ModelContainer) async throws -> CloudBackupFile {
        guard !isUploading else { throw CloudBackupError.failed("A backup is already running.") }
        isUploading = true
        defer { isUploading = false }

        let uid = try signedInUID()
        // getEntitlements renews the server's upload lease (contract v2.7).
        await AppServices.shared.refreshEntitlements(force: true)
        guard EntitlementsStore.shared.access(.cloudBackup) == .granted else { throw CloudBackupError.notAllowed }
        guard let passphrase else { throw CloudBackupError.noPassphrase }

        // Photos sync on their own while sync runs; backups then skip them
        // (each of the 7 backups would store every photo again).
        let photosSync = CloudSyncCenter.shared.isEnabled && CloudSyncCenter.shared.pause == .none
            && ReceiptSyncCenter.shared.isEnabled
        let data = try BackupManager.exportBackup(from: ModelContext(container), passphrase: passphrase,
                                                  includeAttachments: includeReceipts && !photosSync)
        let now = Date()
        let name = CloudBackupFile.name(for: now)
        try await upload(data, uid: uid, name: name)
        lastBackupAt = now
        defaults.set(now, forKey: Keys.last)
        UsageCounter.count(.backup)
        await prune(uid: uid)
        return CloudBackupFile(name: name, createdAt: now, sizeBytes: Int64(data.count))
    }

    /// Background task and foreground: backs up when automatic is on, the user
    /// can, and the last backup is old enough. Errors are dropped; the
    /// screen shows the last backup time.
    func runIfDue(container: ModelContainer) async {
        defer { if automatic { scheduleBackground() } }
        guard automatic, hasPassphrase, availability == .ready else { return }
        if let lastBackupAt, Date().timeIntervalSince(lastBackupAt) < Self.minInterval { return }
        _ = try? await backUpNow(container: container)
    }

    func scheduleBackground() {
        let request = BGProcessingTaskRequest(identifier: Self.backgroundTaskID)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = (lastBackupAt ?? Date()).addingTimeInterval(24 * 60 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: Restore

    func list() async throws -> [CloudBackupFile] {
        let uid = try signedInUID()
        return try await listFiles(uid: uid)
    }

    /// Replaces all local data. `passphrase` falls back to the one saved here.
    @discardableResult
    func restore(_ file: CloudBackupFile, passphrase typed: String?, into context: ModelContext) async throws -> RestoredBackup {
        let uid = try signedInUID()
        let data = try await download(uid: uid, name: file.name)
        let key = typed.flatMap { $0.isEmpty ? nil : $0 } ?? passphrase
        guard let key else { throw BackupError.wrongPassphrase }
        let json = try await BackupManager.unlock(data, passphrase: key)
        return try BackupManager.importBackup(json, into: context, passphrase: key)
    }

    func delete(_ file: CloudBackupFile) async throws {
        let uid = try signedInUID()
        try await remove(uid: uid, name: file.name)
    }

    private func signedInUID() throws -> String {
        let account = AppServices.shared.account
        guard account.isSignedIn, let uid = account.uid else { throw CloudBackupError.notSignedIn }
        return uid
    }

    private func prune(uid: String) async {
        guard let files = try? await listFiles(uid: uid) else { return }
        for file in files.dropFirst(Self.keep) {
            try? await remove(uid: uid, name: file.name)
        }
    }

    // MARK: Storage

    #if canImport(FirebaseStorage)
    private static var storageLinked: Bool { true }

    private func folder(_ uid: String) -> StorageReference {
        Storage.storage().reference().child("backups").child(uid)
    }

    /// Storage rules need an Apple or Google identity on the ID token; right
    /// after linking, the cached token can predate the link.
    private func freshToken() async throws {
        guard let user = Auth.auth().currentUser, !user.isAnonymous else { throw CloudBackupError.notSignedIn }
        let result = try await user.getIDTokenResult(forcingRefresh: false)
        let identities = (result.claims["firebase"] as? [String: Any])?["identities"] as? [String: Any]
        if identities?.keys.contains(where: { $0 == "apple.com" || $0 == "google.com" }) != true {
            _ = try await user.getIDTokenResult(forcingRefresh: true)
        }
    }

    private func upload(_ data: Data, uid: String, name: String) async throws {
        try await freshToken()
        let metadata = StorageMetadata()
        metadata.contentType = "application/octet-stream"
        do {
            _ = try await folder(uid).child(name).putDataAsync(data, metadata: metadata)
        } catch {
            throw Self.map(error)
        }
    }

    private func listFiles(uid: String) async throws -> [CloudBackupFile] {
        try await freshToken()
        do {
            let items: [StorageReference]
            do {
                items = try await folder(uid).listAll().items
            } catch let error as NSError
                where error.domain == StorageErrorDomain && error.code == StorageErrorCode.objectNotFound.rawValue {
                return []   // nothing uploaded yet
            }
            var files: [CloudBackupFile] = []
            for item in items {
                guard let created = CloudBackupFile.createdAt(of: item.name) else { continue }
                let size = (try? await item.getMetadata())?.size ?? 0
                files.append(CloudBackupFile(name: item.name, createdAt: created, sizeBytes: size))
            }
            return files.sorted { $0.createdAt > $1.createdAt }
        } catch {
            throw Self.map(error)
        }
    }

    private func download(uid: String, name: String) async throws -> Data {
        try await freshToken()
        do {
            return try await folder(uid).child(name).data(maxSize: Self.maxDownload)
        } catch {
            throw Self.map(error)
        }
    }

    private func remove(uid: String, name: String) async throws {
        try await freshToken()
        do {
            try await folder(uid).child(name).delete()
        } catch {
            throw Self.map(error)
        }
    }

    private static func map(_ error: Error) -> Error {
        let nsError = error as NSError
        guard nsError.domain == StorageErrorDomain else { return error }
        switch StorageErrorCode(rawValue: nsError.code) {
        case .unauthorized, .unauthenticated: return CloudBackupError.notAllowed
        case .objectNotFound: return CloudBackupError.notFound
        case .bucketNotFound, .projectNotFound: return CloudBackupError.notSetUp
        default: return CloudBackupError.failed(nsError.localizedDescription)
        }
    }
    #else
    private static var storageLinked: Bool { false }
    private func upload(_ data: Data, uid: String, name: String) async throws { throw CloudBackupError.unavailable }
    private func listFiles(uid: String) async throws -> [CloudBackupFile] { throw CloudBackupError.unavailable }
    private func download(uid: String, name: String) async throws -> Data { throw CloudBackupError.unavailable }
    private func remove(uid: String, name: String) async throws { throw CloudBackupError.unavailable }
    #endif
}
