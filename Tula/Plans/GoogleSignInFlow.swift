//
//  GoogleSignInFlow.swift
//  Tula
//
//  Google sign-in for Firebase: Google's SDK returns the tokens, TulaBackend
//  turns them into a Firebase credential. Compiled out when the GoogleSignIn
//  package isn't linked, so the button simply doesn't appear.
//

import SwiftUI
#if canImport(GoogleSignIn)
import FirebaseCore
import GoogleSignIn
#endif

enum GoogleSignInFlow {
    struct Tokens: Sendable {
        let idToken: String
        let accessToken: String
    }

    static var isAvailable: Bool {
        #if canImport(GoogleSignIn)
        FirebaseApp.app()?.options.clientID != nil
        #else
        false
        #endif
    }

    /// Presents Google's sign-in sheet. Returns nil when the user cancels.
    @MainActor
    static func run() async throws -> Tokens? {
        #if canImport(GoogleSignIn)
        guard let clientID = FirebaseApp.app()?.options.clientID,
              let presenter = topViewController() else { return nil }
        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
        do {
            let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter)
            guard let idToken = result.user.idToken?.tokenString else {
                throw BackendError.other("Google didn't return a sign-in token. Try again.")
            }
            return Tokens(idToken: idToken, accessToken: result.user.accessToken.tokenString)
        } catch let error as GIDSignInError where error.code == .canceled {
            return nil
        }
        #else
        return nil
        #endif
    }

    /// Completes the web sign-in when Google redirects back to the app.
    @MainActor
    static func handle(_ url: URL) -> Bool {
        #if canImport(GoogleSignIn)
        GIDSignIn.sharedInstance.handle(url)
        #else
        false
        #endif
    }

    /// Signs out of Google's SDK too, so the next sign-in offers the account picker.
    @MainActor
    static func signOut() {
        #if canImport(GoogleSignIn)
        GIDSignIn.sharedInstance.signOut()
        #endif
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var top = scene?.keyWindow?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

/// Google's sign-in button: white with a hairline border, matching the Apple
/// button's height and corners so the two sit together.
struct GoogleSignInButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text("G")
                    .font(.tulaSystem(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(red: 0.26, green: 0.52, blue: 0.96))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(Color(white: 0.12))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(.white, in: RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous)
                    .stroke(Color(white: 0.75), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
