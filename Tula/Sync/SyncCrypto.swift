//
//  SyncCrypto.swift
//  Tula
//
//  Encrypted sync crypto (contract v2.8), byte-compatible with Android's
//  SyncCrypto. AES-256-GCM everywhere. The account's random data key is
//  wrapped under PBKDF2-HMAC-SHA256(passphrase, salt, iterations) with the
//  keyId as associated data; record bodies are bound to "{uid}/{id}".
//

import CommonCrypto
import CryptoKit
import Foundation

nonisolated struct WrappedSyncKey: Equatable, Sendable {
    let keyId: String
    let wrapped: String
    let salt: String
    let iterations: Int
}

nonisolated enum SyncKeyError: LocalizedError, Sendable {
    case wrongPassphrase, malformed

    var errorDescription: String? {
        switch self {
        case .wrongPassphrase: return "That passphrase doesn't match the one used for sync."
        case .malformed: return "The sync key on the server is malformed."
        }
    }
}

nonisolated enum SyncCrypto {
    static let iterations = 600_000
    private static let maxIterations = 10_000_000

    static func newDataKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    static func wrap(_ dataKey: Data, passphrase: String, iterations: Int = iterations,
                     keyId: String = UUID().uuidString.lowercased()) throws -> WrappedSyncKey {
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { throw SyncKeyError.malformed }
        let kek = try deriveKey(passphrase, salt: salt, iterations: iterations)
        let sealed = try seal(dataKey, key: kek, aad: Data(keyId.utf8))
        return WrappedSyncKey(keyId: keyId, wrapped: sealed.base64EncodedString(),
                              salt: salt.base64EncodedString(), iterations: iterations)
    }

    static func unwrap(_ key: WrappedSyncKey, passphrase: String) throws -> Data {
        guard (100_000...maxIterations).contains(key.iterations),
              let salt = Data(base64Encoded: key.salt) else { throw SyncKeyError.malformed }
        let kek = try deriveKey(passphrase, salt: salt, iterations: key.iterations)
        guard let dataKey = open(key.wrapped, key: kek, aad: Data(key.keyId.utf8)) else {
            throw SyncKeyError.wrongPassphrase
        }
        guard dataKey.count == 32 else { throw SyncKeyError.malformed }
        return dataKey
    }

    static func sealRecord(_ json: Data, dataKey: Data, uid: String, id: String) throws -> String {
        try seal(json, key: SymmetricKey(data: dataKey), aad: aad(uid, id)).base64EncodedString()
    }

    /// nil when the body fails authentication.
    static func openRecord(_ body: String, dataKey: Data, uid: String, id: String) -> Data? {
        open(body, key: SymmetricKey(data: dataKey), aad: aad(uid, id))
    }

    private static func aad(_ uid: String, _ id: String) -> Data { Data("\(uid)/\(id.lowercased())".utf8) }

    /// A receipt photo for `sync-receipts/{uid}/{id}`: raw `[nonce][ct‖tag]`,
    /// associated data `"{uid}/receipt/{id}"` (contract v3.0).
    static func sealReceipt(_ jpeg: Data, dataKey: Data, uid: String, id: String) throws -> Data {
        try seal(jpeg, key: SymmetricKey(data: dataKey), aad: Data("\(uid)/receipt/\(id.lowercased())".utf8))
    }

    static func openReceipt(_ sealed: Data, dataKey: Data, uid: String, id: String) -> Data? {
        guard sealed.count > 28, let box = try? AES.GCM.SealedBox(combined: sealed) else { return nil }
        return try? AES.GCM.open(box, using: SymmetricKey(data: dataKey), authenticating: Data("\(uid)/receipt/\(id.lowercased())".utf8))
    }

    /// `[12B nonce][ciphertext‖tag]` (CryptoKit's `combined`).
    private static func seal(_ plain: Data, key: SymmetricKey, aad: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(plain, using: key, authenticating: aad).combined else {
            throw SyncKeyError.malformed
        }
        return combined
    }

    private static func open(_ body: String, key: SymmetricKey, aad: Data) -> Data? {
        guard let data = Data(base64Encoded: body), data.count > 28,
              let box = try? AES.GCM.SealedBox(combined: data) else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: aad)
    }

    static func deriveKey(_ passphrase: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        let password = Data(passphrase.utf8)
        var derived = Data(count: 32)
        let status = derived.withUnsafeMutableBytes { out in
            salt.withUnsafeBytes { saltBytes in
                password.withUnsafeBytes { pw in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                         pw.baseAddress, password.count,
                                         saltBytes.baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                         UInt32(iterations), out.baseAddress, 32)
                }
            }
        }
        guard status == kCCSuccess else { throw SyncKeyError.malformed }
        return SymmetricKey(data: derived)
    }
}
