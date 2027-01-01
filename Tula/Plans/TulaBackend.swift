//
//  TulaBackend.swift
//  Tula
//
//  The app's door to Firebase (Auth + callable Functions). Bootstrap, App
//  Check and error mapping live in FirebaseShared.swift, which the share
//  extension compiles too.
//  Everything Firebase-specific is behind `#if canImport(...)` so the app
//  still builds before the SPM packages are added, and behind
//  `FirebaseBootstrap.isConfigured` so it still runs without
//  GoogleService-Info.plist (everyone is on Free; AI stays on device).
//

import Foundation
#if canImport(FirebaseCore)
import FirebaseCore
#endif
#if canImport(FirebaseAuth)
import FirebaseAuth
#endif
#if canImport(FirebaseFunctions)
import FirebaseFunctions
#endif

// MARK: - Backend contract

nonisolated struct AccountSummary: Equatable, Sendable {
    var uid: String?
    var isAnonymous: Bool
    var email: String?
    var isEmailVerified: Bool = false
    /// Firebase provider ids, e.g. "apple.com".
    var providerIDs: [String]
    /// Each linked login's own address (the Apple relay vs the Gmail address).
    var providerEmails: [String: String] = [:]
    /// The name a linked login shared, when it did.
    var displayName: String? = nil

    static let signedOut = AccountSummary(uid: nil, isAnonymous: true, email: nil, providerIDs: [])

    var isLinkedWithApple: Bool { providerIDs.contains("apple.com") }
    var isLinkedWithGoogle: Bool { providerIDs.contains("google.com") }
    var isSignedIn: Bool { !isAnonymous && uid != nil }

    /// Monthly report email needs a linked account with a verified address.
    var canReceiveReportEmail: Bool { !isAnonymous && email != nil && isEmailVerified }
}

nonisolated enum SignInOutcome: Equatable, Sendable {
    /// Credential linked to the current user (anonymous or signed in); uid unchanged.
    case linked(uid: String)
    /// The login already belonged to another Tula account; now signed in
    /// to that one instead (CONTRACT.md "Identity"). Only from an anonymous user.
    case switchedToExisting(uid: String)
}

@MainActor
protocol TulaBackend: AnyObject, Sendable {
    var isConfigured: Bool { get }
    var accountSummary: AccountSummary { get }

    /// Signs in anonymously when nobody is signed in. Returns the uid.
    func ensureSignedIn() async throws -> String
    /// `refresh: true` makes the server re-read RevenueCat first — use right
    /// after a purchase or restore (CONTRACT.md v1.2).
    func getEntitlements(refresh: Bool) async throws -> Entitlements
    func startTrial(deviceToken: String, installId: String) async throws -> Entitlements
    func redeemCode(_ code: String, deviceToken: String, installId: String) async throws -> Entitlements
    /// Server-side account data as pretty-printed JSON.
    func exportAccount() async throws -> Data
    func deleteAccount() async throws
    func ai(_ request: TulaAIRequest) async throws -> TulaAIResponse
    func signInWithApple(idToken: String, rawNonce: String,
                         fullName: PersonNameComponents?) async throws -> SignInOutcome
    func signInWithGoogle(idToken: String, accessToken: String) async throws -> SignInOutcome
    /// Forgot Tula PIN: true only when the login re-authenticates the current, signed-in user.
    func reauthenticateApple(idToken: String, rawNonce: String) async -> Bool
    func reauthenticateGoogle(idToken: String, accessToken: String) async -> Bool
    func signOut() throws
    /// Saves the name on the signed-in account so other devices pick it up. No-op when anonymous.
    func setDisplayName(_ name: String?) async throws
    /// Reloads the signed-in account from the server, to see a name set on another device.
    func reloadAccount() async
    /// Monthly report email opt-in (CONTRACT.md v1.3).
    /// `statement`: the locked PDF goes with the email; nil leaves it as it was.
    func setReportEmail(enabled: Bool, statement: Bool?) async throws
    /// `statement`: the month's PDF, already locked. True when it goes with the email.
    func submitMonthlyReport(_ report: MonthlyReport, timeZone: String, statement: Data?) async throws -> Bool
    /// This phone gets this account's messages (CONTRACT.md v1.8). Moves the token here from any other account.
    func registerPushDevice(token: String, news: Bool, appVersion: String?) async throws
    func unregisterPushDevice(token: String) async throws
    /// How often messages were seen, opened and closed; counted without who (CONTRACT.md "messageEvents").
    func messageEvents(_ events: [MessageEvents.Event]) async throws
    /// How often each feature was used on days that are over (CONTRACT.md "usageCounts").
    func usageCounts(_ days: [UsageCounts.Day]) async throws
}

enum TulaBackendFactory {
    static func make() -> TulaBackend {
        #if canImport(FirebaseCore) && canImport(FirebaseAuth) && canImport(FirebaseFunctions)
        if FirebaseBootstrap.isConfigured {
            return FirebaseTulaBackend()
        }
        #endif
        return UnavailableTulaBackend()
    }
}

// MARK: - Unavailable backend

/// Used when Firebase isn't linked or configured: every call fails fast with
/// `.notConfigured` and the app behaves as Free with on-device AI.
@MainActor
final class UnavailableTulaBackend: TulaBackend {
    var isConfigured: Bool { false }
    var accountSummary: AccountSummary { .signedOut }

    func ensureSignedIn() async throws -> String { throw BackendError.notConfigured }
    func getEntitlements(refresh: Bool) async throws -> Entitlements { throw BackendError.notConfigured }
    func startTrial(deviceToken: String, installId: String) async throws -> Entitlements {
        throw BackendError.notConfigured
    }
    func redeemCode(_ code: String, deviceToken: String, installId: String) async throws -> Entitlements {
        throw BackendError.notConfigured
    }
    func exportAccount() async throws -> Data { throw BackendError.notConfigured }
    func deleteAccount() async throws { throw BackendError.notConfigured }
    func ai(_ request: TulaAIRequest) async throws -> TulaAIResponse { throw TulaAIError.notConfigured }
    func signInWithApple(idToken: String, rawNonce: String,
                         fullName: PersonNameComponents?) async throws -> SignInOutcome {
        throw BackendError.notConfigured
    }
    func signInWithGoogle(idToken: String, accessToken: String) async throws -> SignInOutcome {
        throw BackendError.notConfigured
    }
    func reauthenticateApple(idToken: String, rawNonce: String) async -> Bool { false }
    func reauthenticateGoogle(idToken: String, accessToken: String) async -> Bool { false }
    func signOut() throws {}
    func setDisplayName(_ name: String?) async throws {}
    func reloadAccount() async {}
    func setReportEmail(enabled: Bool, statement: Bool?) async throws { throw BackendError.notConfigured }
    func submitMonthlyReport(_ report: MonthlyReport, timeZone: String, statement: Data?) async throws -> Bool {
        throw BackendError.notConfigured
    }
    func registerPushDevice(token: String, news: Bool, appVersion: String?) async throws { throw BackendError.notConfigured }
    func unregisterPushDevice(token: String) async throws { throw BackendError.notConfigured }
    func messageEvents(_ events: [MessageEvents.Event]) async throws { throw BackendError.notConfigured }
    func usageCounts(_ days: [UsageCounts.Day]) async throws { throw BackendError.notConfigured }
}

// MARK: - Firebase backend

#if canImport(FirebaseCore) && canImport(FirebaseAuth) && canImport(FirebaseFunctions)
@MainActor
final class FirebaseTulaBackend: TulaBackend {
    static let region = FirebaseRegion.functions

    private enum Timeout {
        static let standard: TimeInterval = 20
        /// Sign-out waits for it.
        static let short: TimeInterval = 6
        static let ai: TimeInterval = 60
        static let export: TimeInterval = 60
    }

    /// Created on first use, after `FirebaseApp.configure`.
    private lazy var functions = Functions.functions(region: Self.region)

    var isConfigured: Bool { FirebaseApp.app() != nil }

    var accountSummary: AccountSummary {
        guard isConfigured, let user = Auth.auth().currentUser else { return .signedOut }
        return AccountSummary(
            uid: user.uid,
            isAnonymous: user.isAnonymous,
            email: user.email,
            isEmailVerified: user.isEmailVerified,
            providerIDs: user.providerData.map(\.providerID),
            providerEmails: Dictionary(
                user.providerData.compactMap { info in info.email.map { (info.providerID, $0) } },
                uniquingKeysWith: { first, _ in first }
            ),
            // A login can leave an empty name rather than none; skip those.
            displayName: [user.displayName].compactMap { $0 }.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
                ?? user.providerData.lazy.compactMap(\.displayName).first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        )
    }

    func ensureSignedIn() async throws -> String {
        guard isConfigured else { throw BackendError.notConfigured }
        if let user = Auth.auth().currentUser { return user.uid }
        do {
            let result = try await Auth.auth().signInAnonymously()
            return result.user.uid
        } catch {
            throw Self.map(error)
        }
    }

    func getEntitlements(refresh: Bool) async throws -> Entitlements {
        var payload: [String: Any] = ["platform": "ios"]
        if refresh { payload["refresh"] = true }
        guard let version = TulaVersion.current else { return try decodeEntitlements(await call("getEntitlements", payload)) }
        do {
            return try decodeEntitlements(await call("getEntitlements", payload.merging(["appVersion": version]) { $1 }))
        } catch BackendError.invalidArgument {
            // A server from before messages refuses fields it doesn't know. The plan matters more.
            return try decodeEntitlements(await call("getEntitlements", payload))
        }
    }

    func startTrial(deviceToken: String, installId: String) async throws -> Entitlements {
        var payload: [String: Any] = [
            "platform": "ios",
            "deviceToken": deviceToken,
            "installId": installId,
        ]
        #if DEBUG
        // Development DeviceCheck environment; the server honours it only
        // when ALLOW_DEBUG_INTEGRITY is set (CONTRACT.md v1.2).
        payload["development"] = true
        #endif
        let data = try await call("startTrial", payload)
        return try decodeEntitlements(data)
    }

    func redeemCode(_ code: String, deviceToken: String, installId: String) async throws -> Entitlements {
        var payload: [String: Any] = [
            "code": code,
            "platform": "ios",
            "deviceToken": deviceToken,
            "installId": installId,
        ]
        #if DEBUG
        payload["development"] = true
        #endif
        let data = try await call("redeemCode", payload)
        return try decodeEntitlements(data)
    }

    func exportAccount() async throws -> Data {
        let data = try await call("exportAccount", timeout: Timeout.export)
        guard JSONSerialization.isValidJSONObject(data) else {
            throw BackendError.other("The server returned an unreadable export.")
        }
        return try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
    }

    func deleteAccount() async throws {
        _ = try await call("deleteAccount", timeout: Timeout.export)
    }

    func ai(_ request: TulaAIRequest) async throws -> TulaAIResponse {
        let data: Any
        do {
            data = try await call("ai", request.payload(), timeout: Timeout.ai)
        } catch let error as BackendError {
            throw error.aiError
        }
        guard let response = TulaAIResponse.from(jsonObject: data) else {
            throw TulaAIError.unavailable
        }
        return response
    }

    func signInWithApple(idToken: String, rawNonce: String,
                         fullName: PersonNameComponents?) async throws -> SignInOutcome {
        guard isConfigured else { throw BackendError.notConfigured }
        return try await signIn(with: OAuthProvider.appleCredential(withIDToken: idToken,
                                                                    rawNonce: rawNonce,
                                                                    fullName: fullName))
    }

    func signInWithGoogle(idToken: String, accessToken: String) async throws -> SignInOutcome {
        guard isConfigured else { throw BackendError.notConfigured }
        return try await signIn(with: GoogleAuthProvider.credential(withIDToken: idToken,
                                                                    accessToken: accessToken))
    }

    func reauthenticateApple(idToken: String, rawNonce: String) async -> Bool {
        await reauthenticate(with: OAuthProvider.appleCredential(withIDToken: idToken, rawNonce: rawNonce, fullName: nil))
    }

    func reauthenticateGoogle(idToken: String, accessToken: String) async -> Bool {
        await reauthenticate(with: GoogleAuthProvider.credential(withIDToken: idToken, accessToken: accessToken))
    }

    /// Fails with a user mismatch when the login belongs to another account.
    private func reauthenticate(with credential: AuthCredential) async -> Bool {
        guard isConfigured, let user = Auth.auth().currentUser, !user.isAnonymous else { return false }
        do {
            let result = try await user.reauthenticate(with: credential)
            return result.user.uid == user.uid
        } catch {
            return false
        }
    }

    /// Links the login to the current user. An anonymous user whose login already
    /// owns a Tula account switches to that account; a signed-in user never does,
    /// since that would silently leave the account they're in.
    private func signIn(with credential: AuthCredential) async throws -> SignInOutcome {
        guard let user = Auth.auth().currentUser else {
            do {
                let result = try await Auth.auth().signIn(with: credential)
                return .switchedToExisting(uid: result.user.uid)
            } catch {
                throw Self.map(error)
            }
        }
        do {
            let result = try await user.link(with: credential)
            return .linked(uid: result.user.uid)
        } catch {
            let nsError = error as NSError
            let inUse = nsError.domain == AuthErrors.domain
                && (nsError.code == AuthErrorCode.credentialAlreadyInUse.rawValue
                    || nsError.code == AuthErrorCode.emailAlreadyInUse.rawValue)
            guard inUse else { throw Self.map(error) }
            guard user.isAnonymous else { throw BackendError.alreadyExists(reason: "credential-in-use") }
            // Apple id tokens are single-use, so prefer the updated credential.
            let updated = nsError.userInfo[AuthErrors.userInfoUpdatedCredentialKey] as? AuthCredential
            do {
                let result = try await Auth.auth().signIn(with: updated ?? credential)
                return .switchedToExisting(uid: result.user.uid)
            } catch {
                throw Self.map(error)
            }
        }
    }

    func setDisplayName(_ name: String?) async throws {
        guard isConfigured, let user = Auth.auth().currentUser, !user.isAnonymous else { return }
        let change = user.createProfileChangeRequest()
        change.displayName = name
        do {
            try await change.commitChanges()
        } catch {
            throw Self.map(error)
        }
    }

    func reloadAccount() async {
        guard isConfigured, let user = Auth.auth().currentUser, !user.isAnonymous else { return }
        try? await user.reload()
    }

    func signOut() throws {
        guard isConfigured else { return }
        do {
            try Auth.auth().signOut()
        } catch {
            throw Self.map(error)
        }
    }

    func setReportEmail(enabled: Bool, statement: Bool?) async throws {
        var payload: [String: Any] = ["enabled": enabled]
        if let statement { payload["statement"] = statement }
        _ = try await call("setReportEmail", payload)
    }

    func submitMonthlyReport(_ report: MonthlyReport, timeZone: String, statement: Data?) async throws -> Bool {
        let data = try JSONEncoder().encode(report.wirePayload)
        let reportObject = try JSONSerialization.jsonObject(with: data)
        var payload: [String: Any] = ["month": report.month, "report": reportObject, "timeZone": timeZone]
        if let statement { payload["statement"] = statement.base64EncodedString() }
        let answer = try await call("submitMonthlyReport", payload, timeout: statement == nil ? Timeout.standard : Timeout.export)
        return (answer as? [String: Any])?["statement"] as? Bool ?? false
    }

    func registerPushDevice(token: String, news: Bool, appVersion: String?) async throws {
        var payload: [String: Any] = ["token": token, "platform": "ios", "news": news]
        if let appVersion { payload["appVersion"] = appVersion }
        _ = try await call("registerPushDevice", payload)
    }

    func unregisterPushDevice(token: String) async throws {
        _ = try await call("unregisterPushDevice", ["token": token], timeout: Timeout.short)
    }

    func messageEvents(_ events: [MessageEvents.Event]) async throws {
        _ = try await call("messageEvents", ["events": events.map { ["id": $0.id, "type": $0.type.rawValue] }])
    }

    func usageCounts(_ days: [UsageCounts.Day]) async throws {
        let days: [[String: Any]] = days.map { ["day": $0.day, "counts": $0.counts, "firstThisMonth": $0.firstThisMonth] }
        _ = try await call("usageCounts", ["platform": "ios", "days": days])
    }

    // MARK: Plumbing

    private func call(_ name: String,
                      _ payload: [String: Any] = [:],
                      timeout: TimeInterval = Timeout.standard) async throws -> Any {
        _ = try await ensureSignedIn()
        let callable = functions.httpsCallable(name)
        callable.timeoutInterval = timeout
        do {
            let result = try await callable.call(payload)
            return result.data
        } catch {
            throw Self.map(error)
        }
    }

    private func decodeEntitlements(_ data: Any) throws -> Entitlements {
        do {
            return try Entitlements.decode(jsonObject: data)
        } catch {
            throw BackendError.other("Couldn't read your plan from the server.")
        }
    }

    static func map(_ error: Error) -> BackendError {
        BackendError(firebaseError: error)
    }
}
#endif
