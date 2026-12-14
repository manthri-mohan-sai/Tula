//
//  AppleSignInButton.swift
//  Tula
//
//  Sign in with Apple as Apple's guidelines ask: the system button, black on
//  light backgrounds and white on dark ones, full width at a comfortable
//  height, with corners rounded to match Tula's own buttons.
//

import AuthenticationServices
import SwiftUI

struct AppleSignInButton: View {
    let label: SignInWithAppleButton.Label
    let onRequest: (ASAuthorizationAppleIDRequest) -> Void
    let onCompletion: (Result<ASAuthorization, Error>) -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        SignInWithAppleButton(label, onRequest: onRequest, onCompletion: onCompletion)
            .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
            .frame(height: 50)
            .clipShape(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
            // The system button keeps the style it was created with; a new
            // identity per colour scheme makes it follow a theme change.
            .id(colorScheme)
    }
}

extension View {
    /// Shows a control on the list's own background instead of inside a row
    /// card, so a full-width button doesn't read as a button within a button.
    func standaloneListRow() -> some View {
        listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
    }
}
