//
//  PINSecurity.swift
//  Tula
//
//  Tula PIN: hashing, verification, brute-force lockout and the rule for
//  when "PIN + biometrics" must ask for the PIN instead of Face ID.
//  The pure parts are value types so they're unit-tested without Keychain.
//

import Foundation
import CommonCrypto
import Security

// MARK: - Hashing

/// A stored PIN: PBKDF2-HMAC-SHA256 over the digits with a random salt.
/// The PIN itself is never stored.
nonisolated struct PINHash: Codable, Equatable, Sendable {
    static let iterations = 210_000
    static let saltLength = 16
    static let keyLength = 32
    static let allowedLengths = 4...6

    var salt: Data
    var hash: Data
    var iterations: Int
    /// Digit count, so the pad knows when to auto-submit.
    var length: Int

    static func isValid(_ pin: String) -> Bool {
        allowedLengths.contains(pin.count) && pin.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Hashes a new PIN with a fresh random salt. Nil for an invalid PIN or
    /// a failed random/KDF call.
    static func make(pin: String, iterations: Int = PINHash.iterations) -> PINHash? {
        guard isValid(pin), let salt = randomBytes(saltLength),
              let hash = derive(pin: pin, salt: salt, iterations: iterations) else { return nil }
        return PINHash(salt: salt, hash: hash, iterations: iterations, length: pin.count)
    }

    func verify(_ pin: String) -> Bool {
        guard let candidate = Self.derive(pin: pin, salt: salt, iterations: iterations) else { return false }
        return Self.constantTimeEquals(candidate, hash)
    }

    static func derive(pin: String, salt: Data, iterations: Int) -> Data? {
        KeyDerivation.pbkdf2SHA256(password: pin, salt: salt, iterations: iterations, keyLength: keyLength)
    }

    /// Compares every byte regardless of where the first mismatch is.
    static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(lhs, rhs) { difference |= a ^ b }
        return difference == 0
    }

    static func randomBytes(_ count: Int) -> Data? {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        return status == errSecSuccess ? data : nil
    }
}

// MARK: - Key derivation

nonisolated enum KeyDerivation {
    /// PBKDF2-HMAC-SHA256. Nil when CommonCrypto rejects the input.
    static func pbkdf2SHA256(password: String, salt: Data, iterations: Int, keyLength: Int) -> Data? {
        let passwordData = Data(password.utf8)
        var derived = Data(count: keyLength)
        let status = derived.withUnsafeMutableBytes { derivedBytes -> Int32 in
            salt.withUnsafeBytes { saltBytes in
                passwordData.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), passwordData.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), keyLength
                    )
                }
            }
        }
        return status == kCCSuccess ? derived : nil
    }
}

// MARK: - Lockout

/// Wrong-PIN state, persisted so a relaunch doesn't reset the counter.
nonisolated struct PINLockoutState: Codable, Equatable, Sendable {
    var failedAttempts: Int = 0
    var lockedUntil: Date? = nil
}

/// Five free attempts, then 30 s, 1 min, 5 min, 15 min, and 1 h for every
/// further wrong PIN. Android uses the same schedule.
nonisolated enum PINLockoutPolicy {
    static let freeAttempts = 5
    static let schedule: [TimeInterval] = [30, 60, 5 * 60, 15 * 60, 60 * 60]

    /// Lockout that follows the `failedAttempts`-th consecutive wrong PIN.
    static func lockoutDuration(afterFailures failedAttempts: Int) -> TimeInterval {
        guard failedAttempts >= freeAttempts else { return 0 }
        let index = min(failedAttempts - freeAttempts, schedule.count - 1)
        return schedule[index]
    }

    static func recordingFailure(_ state: PINLockoutState, now: Date) -> PINLockoutState {
        var next = state
        next.failedAttempts += 1
        let duration = lockoutDuration(afterFailures: next.failedAttempts)
        next.lockedUntil = duration > 0 ? now.addingTimeInterval(duration) : nil
        return next
    }

    static func remainingLockout(_ state: PINLockoutState, now: Date) -> TimeInterval {
        guard let until = state.lockedUntil else { return 0 }
        return max(0, until.timeIntervalSince(now))
    }
}

// MARK: - PIN vs biometrics

/// "Tula PIN + biometrics": when Face ID is not enough.
nonisolated enum PINRequirementPolicy {
    static let pinMaxAge: TimeInterval = 24 * 60 * 60

    /// - Parameters:
    ///   - coldStart: the app process just launched.
    ///   - lastPINEntry: last successful PIN unlock.
    ///   - storedDomainState: `evaluatedPolicyDomainState` saved at the last
    ///     PIN unlock; nil if never saved.
    ///   - currentDomainState: the device's current state; nil when
    ///     biometrics are unavailable.
    static func requiresPIN(mode: AppLockMode, coldStart: Bool, lastPINEntry: Date?,
                            now: Date, storedDomainState: Data?, currentDomainState: Data?) -> Bool {
        switch mode {
        case .off, .device: return false
        case .pinOnly: return true
        case .pinAndBiometrics:
            if biometricEnrollmentChanged(stored: storedDomainState, current: currentDomainState) { return true }
            guard let lastPINEntry else { return true }
            return coldStart && now.timeIntervalSince(lastPINEntry) >= pinMaxAge
        }
    }

    /// No saved state, no biometrics, or a different enrollment: any of these
    /// means Face ID can't be trusted to be the same people as at PIN time.
    static func biometricEnrollmentChanged(stored: Data?, current: Data?) -> Bool {
        guard let stored, let current else { return true }
        return stored != current
    }
}

// MARK: - Keychain store

/// PIN hash, lockout state and last-PIN bookkeeping in the Keychain
/// (this device only).
nonisolated struct PINStore: Sendable {
    static let shared = PINStore(keychain: KeychainStore(service: "com.app.Tula.privacy"))

    let keychain: KeychainStore

    nonisolated private enum Account {
        static let hash = "pin.hash.v1"
        static let lockout = "pin.lockout.v1"
        static let lastPINEntry = "pin.lastEntry.v1"
        static let domainState = "pin.biometricDomainState.v1"
    }

    var hasPIN: Bool { storedHash != nil }

    var storedHash: PINHash? { decode(PINHash.self, Account.hash) }

    @discardableResult
    func setPIN(_ pin: String) -> Bool {
        guard let hash = PINHash.make(pin: pin) else { return false }
        guard encode(hash, Account.hash) else { return false }
        resetLockout()
        return true
    }

    func removePIN() {
        keychain.remove(Account.hash)
        keychain.remove(Account.lockout)
        keychain.remove(Account.lastPINEntry)
        keychain.remove(Account.domainState)
    }

    var lockoutState: PINLockoutState { decode(PINLockoutState.self, Account.lockout) ?? PINLockoutState() }

    func resetLockout() { keychain.remove(Account.lockout) }

    nonisolated enum VerifyResult: Equatable {
        case success
        case wrong(lockedFor: TimeInterval)
        case lockedOut(remaining: TimeInterval)
        case noPIN
    }

    func verify(_ pin: String, now: Date = .now) -> VerifyResult {
        guard let hash = storedHash else { return .noPIN }
        let state = lockoutState
        let remaining = PINLockoutPolicy.remainingLockout(state, now: now)
        if remaining > 0 { return .lockedOut(remaining: remaining) }
        if hash.verify(pin) {
            resetLockout()
            return .success
        }
        let next = PINLockoutPolicy.recordingFailure(state, now: now)
        encode(next, Account.lockout)
        return .wrong(lockedFor: PINLockoutPolicy.remainingLockout(next, now: now))
    }

    var lastPINEntry: Date? { decode(Date.self, Account.lastPINEntry) }

    func recordPINEntry(at date: Date = .now, domainState: Data?) {
        encode(date, Account.lastPINEntry)
        if let domainState {
            keychain.set(domainState, for: Account.domainState)
        } else {
            keychain.remove(Account.domainState)
        }
    }

    var storedDomainState: Data? { keychain.data(for: Account.domainState) }

    // MARK: Coding

    private func decode<T: Decodable>(_ type: T.Type, _ account: String) -> T? {
        guard let data = keychain.data(for: account) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    @discardableResult
    private func encode<T: Encodable>(_ value: T, _ account: String) -> Bool {
        guard let data = try? JSONEncoder().encode(value) else { return false }
        return keychain.set(data, for: account)
    }
}
