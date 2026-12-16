//
//  ExportPrivacy.swift
//  Tula
//
//  What leaves the device in an export: private items are left out unless
//  the user (Pro) explicitly includes them, and any export can be sealed
//  with a password.
//

import Foundation
import CryptoKit

// MARK: - Filtering

nonisolated enum ExportPrivacy {
    /// Keeps everything when `includePrivate`, otherwise drops what
    /// `isPrivate` flags.
    static func filter<T>(_ items: [T], includePrivate: Bool, isPrivate: (T) -> Bool) -> [T] {
        includePrivate ? items : items.filter { !isPrivate($0) }
    }
}

extension BackupBundle {
    /// The bundle without private expenses, private categories and merchant
    /// rules, vault accounts / budgets, and anything that references them.
    /// Used by "Export all my data" when private items aren't included.
    func excludingPrivate(_ scope: PrivacyScope) -> BackupBundle {
        var copy = self
        copy.expenses = expenses.filter {
            !scope.isPrivate(flagged: $0.isPrivate ?? false, categoryID: $0.categoryID,
                             accountID: $0.accountID, merchant: $0.merchant)
        }
        copy.categories = categories.filter { !scope.privateCategoryIDs.contains($0.id) }
        copy.accounts = accounts.filter { !scope.vaultAccountIDs.contains($0.id) }
        copy.merchantRules = merchantRules.filter { !($0.isPrivate ?? false) }
        copy.recurringRules = recurringRules.filter { rule in
            let accountIDs = [rule.accountID, rule.fromAccountID, rule.toAccountID].compactMap { $0 }
            return !scope.isPrivate(flagged: false, categoryID: rule.categoryID, accountID: nil,
                                    merchant: rule.merchant ?? rule.name)
                && !accountIDs.contains { scope.vaultAccountIDs.contains($0) }
        }
        copy.transfers = transfers.filter { transfer in
            ![transfer.fromAccountID, transfer.toAccountID].compactMap { $0 }
                .contains { scope.vaultAccountIDs.contains($0) }
        }
        // A ledger with any money through the vault is left out whole: a
        // partial history would show a wrong outstanding amount.
        copy.debts = debts?.filter { debt in
            !debt.entries.contains { entry in
                entry.accountID.map(scope.vaultAccountIDs.contains) ?? false
            }
        }
        copy.balanceAdjustments = balanceAdjustments?.filter { !scope.vaultAccountIDs.contains($0.accountID) }
        copy.budgets = budgets?.filter { budget in
            !(budget.isVault ?? false) && !(budget.categoryID.map { scope.privateCategoryIDs.contains($0) } ?? false)
        }
        return copy
    }
}

// MARK: - Encrypted container

/// Password-protected export file (`.tulaenc`).
///
/// Format (all integers big-endian):
///   bytes 0–7    magic "TULAENC1"
///   bytes 8–11   PBKDF2 iteration count (UInt32)
///   bytes 12–27  salt (16 random bytes)
///   bytes 28–39  AES-GCM nonce (12 bytes)
///   bytes 40…    ciphertext, then the 16-byte GCM tag
/// Key: PBKDF2-HMAC-SHA256(password UTF-8, salt, iterations) → 32 bytes,
/// used as an AES-256-GCM key. The plaintext is the exported file itself
/// (CSV, PDF or ZIP). The password is never stored.
nonisolated enum EncryptedExport {
    static let magic = Data("TULAENC1".utf8)
    static let iterations: UInt32 = 210_000
    static let saltLength = 16
    static let nonceLength = 12
    static let tagLength = 16
    static let fileExtension = "tulaenc"
    static let minimumPasswordLength = 8

    nonisolated enum Failure: Error, Equatable {
        case weakPassword
        case keyDerivation
        case malformed
        case wrongPassword
    }

    static func seal(_ plaintext: Data, password: String, iterations: UInt32 = EncryptedExport.iterations) throws -> Data {
        guard password.count >= minimumPasswordLength else { throw Failure.weakPassword }
        guard let salt = PINHash.randomBytes(saltLength) else { throw Failure.keyDerivation }
        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        var output = magic
        var count = iterations.bigEndian
        output.append(Data(bytes: &count, count: MemoryLayout<UInt32>.size))
        output.append(salt)
        output.append(contentsOf: sealed.nonce)
        output.append(sealed.ciphertext)
        output.append(sealed.tag)
        return output
    }

    static func open(_ data: Data, password: String) throws -> Data {
        let header = magic.count + 4 + saltLength + nonceLength
        guard data.count >= header + tagLength, data.prefix(magic.count) == magic else { throw Failure.malformed }
        let bytes = [UInt8](data)
        var iterations: UInt32 = 0
        for byte in bytes[magic.count..<(magic.count + 4)] { iterations = iterations << 8 | UInt32(byte) }
        let saltStart = magic.count + 4
        let salt = Data(bytes[saltStart..<(saltStart + saltLength)])
        let nonceStart = saltStart + saltLength
        let nonceData = Data(bytes[nonceStart..<(nonceStart + nonceLength)])
        let body = Data(bytes[header...])
        let ciphertext = body.prefix(body.count - tagLength)
        let tag = body.suffix(tagLength)
        let key = try deriveKey(password: password, salt: salt, iterations: iterations)
        do {
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonceData), ciphertext: ciphertext, tag: tag)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw Failure.wrongPassword
        }
    }

    private static func deriveKey(password: String, salt: Data, iterations: UInt32) throws -> SymmetricKey {
        guard let raw = KeyDerivation.pbkdf2SHA256(password: password, salt: salt,
                                                   iterations: Int(iterations), keyLength: 32)
        else { throw Failure.keyDerivation }
        return SymmetricKey(data: raw)
    }

    /// Plain-text note shared next to an encrypted file.
    static let readme = """
    Tula encrypted export (.tulaenc)

    This file is encrypted with the password you chose in Tula. Tula does not keep the password and cannot recover it.

    Format: "TULAENC1" (8 bytes), PBKDF2 iteration count (4 bytes, big-endian), salt (16 bytes), AES-GCM nonce (12 bytes), ciphertext, GCM tag (16 bytes).
    Key: PBKDF2-HMAC-SHA256 over the UTF-8 password with the salt and iteration count, 32 bytes, used as an AES-256-GCM key.
    Decrypting gives back the original export file (CSV, PDF or ZIP).
    """

    /// Writes `plaintextURL` sealed next to it as `<name>.<ext>.tulaenc`,
    /// plus a README. Returns both URLs (encrypted file first).
    static func sealFile(at plaintextURL: URL, password: String) throws -> [URL] {
        let data = try Data(contentsOf: plaintextURL)
        let sealed = try seal(data, password: password)
        let encryptedURL = plaintextURL.appendingPathExtension(fileExtension)
        try sealed.write(to: encryptedURL, options: [.atomic, .completeFileProtection])
        try? FileManager.default.removeItem(at: plaintextURL)
        let readmeURL = plaintextURL.deletingLastPathComponent()
            .appendingPathComponent("Tula encrypted export README.txt")
        try Data(readme.utf8).write(to: readmeURL, options: .atomic)
        return [encryptedURL, readmeURL]
    }
}
