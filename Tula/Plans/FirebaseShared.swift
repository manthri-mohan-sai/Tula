//
//  FirebaseShared.swift
//  Tula
//
//  Firebase pieces compiled into both the app and the share extension:
//  bootstrap with the shared sign-in keychain group, App Check providers,
//  the App Check token the app hands to the extension, and callable error
//  mapping.
//
//  Why the extension borrows the app's App Check token: App Attest does not
//  work in share extensions (`generateKey` fails there), and every callable
//  enforces App Check. The app, which is attested, copies its current token
//  into the shared keychain; the extension presents it until it expires.
//  The token is device-bound in practice (it never leaves this device's
//  keychain) and short-lived (the App Check TTL set in the console).
//

import Foundation
import os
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

private let firebaseLog = Logger(subsystem: "com.app.Tula", category: "Firebase")

nonisolated enum FirebaseRegion {
    static let functions = "asia-south1"
}

/// Which process is running this code.
nonisolated enum AppProcess {
    static let isExtension = Bundle.main.bundleURL.pathExtension == "appex"
}

/// Keychain group shared by the app and the share extension
/// ("<TeamID>.com.app.tula-native.shared"). Read from Info.plist
/// `TulaKeychainGroup`, which Xcode fills from `$(AppIdentifierPrefix)`.
nonisolated enum SharedKeychain {
    static let accessGroup: String? = {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "TulaKeychainGroup") as? String,
              !value.isEmpty, !value.contains("$(") else { return nil }
        return value
    }()
}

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
        case .alreadyExists(let reason):
            return reason == "credential-in-use"
                ? "That login already has its own Tula account. Sign out and sign in with it to use that account."
                : "Already used."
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

#if canImport(FirebaseFunctions) && canImport(FirebaseAuth)
extension BackendError {
    /// Maps a Functions, Auth or URL error to the contract's vocabulary.
    nonisolated init(firebaseError error: Error) {
        let nsError = error as NSError
        if nsError.domain == FunctionsErrorDomain,
           let code = FunctionsErrorCode(rawValue: nsError.code) {
            let details = nsError.userInfo[FunctionsErrorDetailsKey] as? [String: Any]
            let reason = details?["reason"] as? String
            switch code {
            case .unauthenticated: self = .unauthenticated
            case .permissionDenied: self = .permissionDenied(reason: reason)
            case .resourceExhausted: self = .resourceExhausted(reason: reason)
            case .failedPrecondition: self = .failedPrecondition(reason: reason)
            case .notFound: self = .notFound(reason: reason)
            case .alreadyExists: self = .alreadyExists(reason: reason)
            case .invalidArgument: self = .invalidArgument
            case .unavailable, .deadlineExceeded: self = .unavailable
            default: self = .other(nsError.localizedDescription)
            }
            return
        }
        if nsError.domain == NSURLErrorDomain {
            self = .network
            return
        }
        if nsError.domain == AuthErrors.domain,
           nsError.code == AuthErrorCode.networkError.rawValue {
            self = .network
            return
        }
        self = .other(nsError.localizedDescription)
    }
}
#endif

// MARK: - Bootstrap

@MainActor
enum FirebaseBootstrap {
    /// Configures Firebase if GoogleService-Info.plist is bundled. Must run
    /// before any other Firebase call (App Check's factory first). Sign-in
    /// is kept in the shared keychain group so the share extension sees
    /// the same user.
    @discardableResult
    static func configureIfPossible() -> Bool {
        #if canImport(FirebaseCore)
        if FirebaseApp.app() != nil { return true }
        guard let options = FirebaseOptions.defaultOptions() else { return false }
        #if canImport(FirebaseAppCheck)
        AppCheck.setAppCheckProviderFactory(TulaAppCheckProviderFactory())
        #endif
        FirebaseApp.configure(options: options)
        #if canImport(FirebaseAuth)
        if let group = SharedKeychain.accessGroup {
            do {
                // A user signed in before the shared group existed lives in
                // the app's own group; carry it over once so it isn't lost.
                let previous = AppProcess.isExtension ? nil : Auth.auth().currentUser
                try Auth.auth().useUserAccessGroup(group)
                if Auth.auth().currentUser == nil, let previous {
                    Auth.auth().updateCurrentUser(previous) { error in
                        if let error {
                            firebaseLog.error("Sign-in not moved to the shared keychain: \(error.localizedDescription, privacy: .public)")
                        }
                    }
                }
            } catch {
                firebaseLog.error("Shared sign-in keychain unavailable: \(error.localizedDescription, privacy: .public)")
            }
        } else {
            firebaseLog.error("TulaKeychainGroup missing from Info.plist; share extension can't use Tula AI")
        }
        #endif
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

// MARK: - App Check

#if canImport(FirebaseAppCheck) && canImport(FirebaseCore)
/// App: App Attest in Release, the debug provider in Debug (register the
/// console-printed token in Firebase console › App Check). Extension: the
/// token relayed by the app.
nonisolated final class TulaAppCheckProviderFactory: NSObject, AppCheckProviderFactory {
    func createProvider(with app: FirebaseApp) -> AppCheckProvider? {
        if AppProcess.isExtension {
            return RelayedAppCheckProvider()
        }
        #if DEBUG
        return AppCheckDebugProvider(app: app)
        #else
        return AppAttestProvider(app: app)
        #endif
    }
}

/// The App Check token the app shares with the share extension.
nonisolated enum RelayedAppCheckToken {
    private struct Stored: Codable {
        var token: String
        var expiresAt: Date
    }

    private static let account = "appCheckToken"
    /// A token this close to expiry isn't offered; the call would race it.
    private static let minimumValidity: TimeInterval = 120

    private static var store: KeychainStore? {
        SharedKeychain.accessGroup.map {
            KeychainStore(service: "com.app.Tula.appcheck", accessGroup: $0)
        }
    }

    /// App only: copies the current App Check token for the extension.
    /// Cheap when the SDK already holds a valid token.
    static func publish() async {
        guard !AppProcess.isExtension, FirebaseApp.app() != nil, let store else { return }
        do {
            let token = try await AppCheck.appCheck().token(forcingRefresh: false)
            let stored = Stored(token: token.token, expiresAt: token.expirationDate)
            guard let data = try? JSONEncoder().encode(stored) else { return }
            store.set(data, for: account)
        } catch {
            firebaseLog.warning("App Check token not relayed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The relayed token, if it has at least `minimumValidity` left.
    static func current(now: Date = .now) -> AppCheckToken? {
        guard let data = store?.data(for: account),
              let stored = try? JSONDecoder().decode(Stored.self, from: data),
              stored.expiresAt.timeIntervalSince(now) > minimumValidity else { return nil }
        return AppCheckToken(token: stored.token, expirationDate: stored.expiresAt)
    }

    static func clear() {
        store?.remove(account)
    }
}

/// Extension-side provider: hands out the token the app relayed. Fails
/// once it expires; the extension then routes past Tula AI.
nonisolated final class RelayedAppCheckProvider: NSObject, AppCheckProvider {
    func getToken(completion handler: @escaping (AppCheckToken?, Error?) -> Void) {
        if let token = RelayedAppCheckToken.current() {
            handler(token, nil)
        } else {
            handler(nil, NSError(domain: "TulaAppCheck", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "No App Check token from the app. Open Tula once.",
            ]))
        }
    }
}
#endif
