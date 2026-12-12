//
//  TulaBackend.swift
//  Tula
//
//  The app's only door to Firebase (Auth + callable Functions + App Check).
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
#if canImport(FirebaseAppCheck)
import FirebaseAppCheck
#endif

// MARK: - Errors

/// Callable error codes from CONTRACT.md, plus local conditions.
nonisolated enum BackendError: Error, Equatable, LocalizedError, Sendable {
    case notConfigured
    case unauthenticated
    case permissionDenied(reason: String?)
    case resourceExhausted(reason: String?)
    case failedPrecondition(reason: String?)
    case notFound(reason: String?)
    case alreadyExists(reason: String?)
    case invalidArgument
    case unavailable
    case network
    case other(String)

    /// The `details.reason` string the server attached, if any.
    var reason: String? {
        switch self {
        case .permissionDenied(let reason), .resourceExhausted(let reason),
             .failedPrecondition(let reason), .notFound(let reason),
             .alreadyExists(let reason):
            return reason
        default:
            return nil
        }
    }

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Tula's online services aren't set up in this build."
        case .unauthenticated: return "Couldn't verify this device. Try again in a moment."
        case .permissionDenied: return "This isn't available on your plan."
        case .resourceExhausted: return "Too many requests. Try again in a minute."
        case .failedPrecondition: return "This can't be done right now."
        case .notFound: return "Not found."
        case .alreadyExists: return "Already used."
        case .invalidArgument: return "Something in the request wasn't valid."
        case .unavailable: return "Tula's servers are busy. Try again shortly."
        case .network: return "You're offline. Check your connection and try again."
        case .other(let message): return message
        }
    }

    /// Maps to the AI transport's error vocabulary.
    var aiError: TulaAIError {
        switch self {
        case .resourceExhausted(let reason):
            // "quota" / "fair-use" end Tula AI for the month, "daily" for the
            // UTC day; "rate" / "review-used" are per-call refusals.
            switch reason {
            case "quota": return .quotaExhausted
            case "daily": return .dailyLimit
            case "fair-use": return .fairUseReached
            default: return .rateLimited
            }
        case .permissionDenied: return .notEntitled
        case .unauthenticated: return .unauthenticated
        case .invalidArgument: return .invalidRequest
        case .notConfigured: return .notConfigured
        case .network: return .network
        default: return .unavailable
        }
    }
}

// MARK: - Backend contract

nonisolated struct AccountSummary: Equatable, Sendable {
    var uid: String?
    var isAnonymous: Bool
    var email: String?
    var isEmailVerified: Bool = false
    /// Firebase provider ids, e.g. "apple.com".
    var providerIDs: [String]

    static let signedOut = AccountSummary(uid: nil, isAnonymous: true, email: nil, providerIDs: [])

    var isLinkedWithApple: Bool { providerIDs.contains("apple.com") }

    /// Monthly report email needs a linked account with a verified address.
    var canReceiveReportEmail: Bool { !isAnonymous && email != nil && isEmailVerified }
}

nonisolated enum AppleSignInOutcome: Equatable, Sendable {
    /// Credential linked to the current anonymous user; uid unchanged.
    case linked(uid: String)
    /// The Apple ID already belonged to another Tula account; now signed in
    /// to that one instead (CONTRACT.md "Identity").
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
                         fullName: PersonNameComponents?) async throws -> AppleSignInOutcome
    func signOut() throws
    /// Monthly report email opt-in (CONTRACT.md v1.3).
    func setReportEmail(enabled: Bool) async throws
    func submitMonthlyReport(_ report: MonthlyReport, timeZone: String) async throws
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

// MARK: - Bootstrap

enum FirebaseBootstrap {
    /// Configures Firebase if GoogleService-Info.plist is bundled. Must run
    /// before any other Firebase call (App Check's factory first).
    @discardableResult
    static func configureIfPossible() -> Bool {
        #if canImport(FirebaseCore)
        if FirebaseApp.app() != nil { return true }
        guard let options = FirebaseOptions.defaultOptions() else { return false }
        #if canImport(FirebaseAppCheck)
        AppCheck.setAppCheckProviderFactory(TulaAppCheckProviderFactory())
        #endif
        FirebaseApp.configure(options: options)
        return true
        #else
        return false
        #endif
    }

    static var isConfigured: Bool {
        #if canImport(FirebaseCore)
        return FirebaseApp.app() != nil
        #else
        return false
        #endif
    }
}

#if canImport(FirebaseAppCheck) && canImport(FirebaseCore)
/// App Attest in Release; the debug provider in every Debug build, device
/// included (register the token printed in the console in Firebase console ›
/// App Check). Debug device builds can't rely on App Attest's development
/// environment.
nonisolated final class TulaAppCheckProviderFactory: NSObject, AppCheckProviderFactory {
    func createProvider(with app: FirebaseApp) -> AppCheckProvider? {
        #if DEBUG
        return AppCheckDebugProvider(app: app)
        #else
        return AppAttestProvider(app: app)
        #endif
    }
}
#endif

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
                         fullName: PersonNameComponents?) async throws -> AppleSignInOutcome {
        throw BackendError.notConfigured
    }
    func signOut() throws {}
    func setReportEmail(enabled: Bool) async throws { throw BackendError.notConfigured }
    func submitMonthlyReport(_ report: MonthlyReport, timeZone: String) async throws {
        throw BackendError.notConfigured
    }
}

// MARK: - Firebase backend

#if canImport(FirebaseCore) && canImport(FirebaseAuth) && canImport(FirebaseFunctions)
@MainActor
final class FirebaseTulaBackend: TulaBackend {
    static let region = "asia-south1"

    private enum Timeout {
        static let standard: TimeInterval = 20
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
            providerIDs: user.providerData.map(\.providerID)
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
        let data = try await call("getEntitlements", payload)
        return try decodeEntitlements(data)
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
                         fullName: PersonNameComponents?) async throws -> AppleSignInOutcome {
        guard isConfigured else { throw BackendError.notConfigured }
        let credential = OAuthProvider.appleCredential(withIDToken: idToken,
                                                       rawNonce: rawNonce,
                                                       fullName: fullName)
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
            guard nsError.domain == AuthErrors.domain,
                  nsError.code == AuthErrorCode.credentialAlreadyInUse.rawValue else {
                throw Self.map(error)
            }
            // The Apple ID already owns a Tula account: switch to it. Apple
            // id tokens are single-use, so prefer the updated credential.
            let updated = nsError.userInfo[AuthErrors.userInfoUpdatedCredentialKey] as? AuthCredential
            do {
                let result = try await Auth.auth().signIn(with: updated ?? credential)
                return .switchedToExisting(uid: result.user.uid)
            } catch {
                throw Self.map(error)
            }
        }
    }

    func signOut() throws {
        guard isConfigured else { return }
        do {
            try Auth.auth().signOut()
        } catch {
            throw Self.map(error)
        }
    }

    func setReportEmail(enabled: Bool) async throws {
        _ = try await call("setReportEmail", ["enabled": enabled])
    }

    func submitMonthlyReport(_ report: MonthlyReport, timeZone: String) async throws {
        let data = try JSONEncoder().encode(report.wirePayload)
        let reportObject = try JSONSerialization.jsonObject(with: data)
        _ = try await call("submitMonthlyReport", [
            "month": report.month,
            "report": reportObject,
            "timeZone": timeZone,
        ])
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
        let nsError = error as NSError
        if nsError.domain == FunctionsErrorDomain,
           let code = FunctionsErrorCode(rawValue: nsError.code) {
            let details = nsError.userInfo[FunctionsErrorDetailsKey] as? [String: Any]
            let reason = details?["reason"] as? String
            switch code {
            case .unauthenticated: return .unauthenticated
            case .permissionDenied: return .permissionDenied(reason: reason)
            case .resourceExhausted: return .resourceExhausted(reason: reason)
            case .failedPrecondition: return .failedPrecondition(reason: reason)
            case .notFound: return .notFound(reason: reason)
            case .alreadyExists: return .alreadyExists(reason: reason)
            case .invalidArgument: return .invalidArgument
            case .unavailable, .deadlineExceeded: return .unavailable
            default: return .other(nsError.localizedDescription)
            }
        }
        if nsError.domain == NSURLErrorDomain {
            return .network
        }
        if nsError.domain == AuthErrors.domain,
           nsError.code == AuthErrorCode.networkError.rawValue {
            return .network
        }
        return .other(nsError.localizedDescription)
    }
}
#endif
