//
//  AppleSignInFlow.swift
//  Tula
//
//  Starts Sign in with Apple from an ordinary row (linking Apple to an account
//  that signed in with Google), where the system button doesn't fit.
//

import AuthenticationServices
import UIKit

@MainActor
final class AppleSignInFlow: NSObject, ASAuthorizationControllerDelegate,
                             ASAuthorizationControllerPresentationContextProviding {
    struct Result: Sendable {
        let idToken: String
        let rawNonce: String
        let fullName: PersonNameComponents?
    }

    private var continuation: CheckedContinuation<Result?, Error>?
    private var rawNonce = ""

    /// Presents Apple's sheet. Returns nil when the user cancels.
    func run() async throws -> Result? {
        rawNonce = AccountSettingsView.randomNonce()
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = [.email]
        request.nonce = AccountSettingsView.sha256(rawNonce)
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            controller.performRequests()
        }
    }

    func authorizationController(controller: ASAuthorizationController,
                                 didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let idToken = String(data: tokenData, encoding: .utf8) else {
            finish(.failure(BackendError.other("Apple didn't return a sign-in token. Try again.")))
            return
        }
        finish(.success(Result(idToken: idToken, rawNonce: rawNonce, fullName: credential.fullName)))
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        if (error as? ASAuthorizationError)?.code == .canceled {
            finish(.success(nil))
        } else {
            finish(.failure(error))
        }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .keyWindow ?? ASPresentationAnchor()
    }

    private func finish(_ result: Swift.Result<Result?, Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }
}
