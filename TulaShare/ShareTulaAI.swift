//
//  ShareTulaAI.swift
//  TulaShare
//
//  Tula AI for the share extension: the same `ai` callable the app uses,
//  signed in as the app's user (shared keychain group) and presenting the
//  App Check token the app relayed. Never signs in by itself: with no user
//  or no valid token the extension simply routes past Tula AI.
//

import Foundation
import os
#if canImport(FirebaseAuth)
import FirebaseAuth
#endif
#if canImport(FirebaseFunctions)
import FirebaseFunctions
#endif
#if canImport(FirebaseAppCheck)
import FirebaseAppCheck
#endif

private let shareAILog = Logger(subsystem: "com.app.Tula", category: "ShareTulaAI")

@MainActor
enum ShareTulaAI {
    /// Why Tula AI isn't available in this share, for the preview's hint.
    enum Unavailable {
        case notConfigured
        case signedOut
        case tokenExpired
    }

    /// Installs the transport when Tula AI can work here; otherwise leaves
    /// it nil and returns the reason.
    @discardableResult
    static func install() -> Unavailable? {
        TulaAIBridge.transport = nil
        #if canImport(FirebaseAuth) && canImport(FirebaseFunctions) && canImport(FirebaseAppCheck)
        guard FirebaseBootstrap.configureIfPossible() else { return .notConfigured }
        guard Auth.auth().currentUser != nil else { return .signedOut }
        guard RelayedAppCheckToken.current() != nil else { return .tokenExpired }
        TulaAIBridge.transport = TulaAITransport { request in
            try await send(request)
        }
        return nil
        #else
        return .notConfigured
        #endif
    }

    #if canImport(FirebaseAuth) && canImport(FirebaseFunctions)
    /// Same timeout as the app's AI calls.
    nonisolated private static let timeout: TimeInterval = 60

    nonisolated private static func send(_ request: TulaAIRequest) async throws -> TulaAIResponse {
        let callable = Functions.functions(region: FirebaseRegion.functions).httpsCallable("ai")
        callable.timeoutInterval = timeout
        let data: Any
        do {
            data = try await callable.call(request.payload()).data
        } catch {
            let mapped = BackendError(firebaseError: error)
            shareAILog.warning("ai call failed: \(String(describing: mapped), privacy: .public)")
            throw mapped.aiError
        }
        guard let response = TulaAIResponse.from(jsonObject: data) else {
            throw TulaAIError.unavailable
        }
        return response
    }
    #endif
}
