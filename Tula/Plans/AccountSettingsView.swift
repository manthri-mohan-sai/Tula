//
//  AccountSettingsView.swift
//  Tula
//
//  Settings › Account: Tula ID, optional Sign in with Apple (links the
//  anonymous account, keeping the uid), sign out, export all data, delete
//  account.
//

import SwiftUI
import SwiftData
import AuthenticationServices
import CryptoKit
import UIKit

struct AccountSettingsView: View {
    /// Dismisses Settings after a deletion so onboarding can be presented.
    var onAccountDeleted: () -> Void = {}

    @Environment(\.modelContext) private var context
    @AppStorage("primaryCurrencyCode") private var currencyCode: String = "INR"

    @State private var currentNonce: String?
    @State private var isWorking = false
    @State private var workingLabel = ""
    @State private var errorMessage: String?
    @State private var infoMessage: String?
    @State private var copied = false
    @State private var exportedFile: ExportedFile?
    @State private var showingExportPrivacyChoice = false
    @State private var showingIncludePrivateConfirm = false
    @State private var showingSignOutConfirm = false
    @State private var showingDeleteConfirm = false
    @State private var showingCancelSubscriptionFirst = false

    private var services: AppServices { AppServices.shared }
    private var account: AccountSummary { services.account }

    var body: some View {
        List {
            tulaIDSection
            signInSection
            dataSection
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(isWorking)
        .overlay {
            if isWorking {
                VStack(spacing: Spacing.sm) {
                    ProgressView()
                    Text(workingLabel)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(Spacing.xl)
                .tulaGlass(cornerRadius: CornerRadius.large)
            }
        }
        .confirmationDialog("Private items", isPresented: $showingExportPrivacyChoice, titleVisibility: .visible) {
            Button("Export without private items") { runExportAll(includePrivate: false) }
            Button("Include private items…") { showingIncludePrivateConfirm = true }
        } message: {
            Text("Private expenses and the vault are left out unless you include them.")
        }
        .alert("Include private items?", isPresented: $showingIncludePrivateConfirm) {
            Button("Include", role: .destructive) { runExportAll(includePrivate: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Private expenses and the vault will be in the export, readable by anyone who opens it.")
        }
        .sheet(item: $exportedFile) { file in
            ShareSheet(items: file.urls)
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .alert(infoMessage ?? "", isPresented: Binding(
            get: { infoMessage != nil },
            set: { if !$0 { infoMessage = nil } }
        )) {
            Button("OK", role: .cancel) { infoMessage = nil }
        }
        .confirmationDialog("Sign out?", isPresented: $showingSignOutConfirm, titleVisibility: .visible) {
            Button("Sign out", role: .destructive) { signOut() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your data stays on this iPhone. Subscriptions follow your Apple Account — use Restore purchases if you sign in again.")
        }
        .confirmationDialog("Delete your account and all data?", isPresented: $showingDeleteConfirm,
                            titleVisibility: .visible) {
            Button("Delete everything", role: .destructive) { deleteAccount() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes every expense, account, budget, receipt and setting on this iPhone, and your Tula account on our servers. Export first if you want a copy. This can't be undone.")
        }
        .alert("Cancel your subscription first", isPresented: $showingCancelSubscriptionFirst) {
            Button("Manage subscription") {
                Task { await services.purchases.showManageSubscriptions() }
            }
            Button("I've cancelled — continue", role: .destructive) {
                showingDeleteConfirm = true
            }
            Button("Not now", role: .cancel) {}
        } message: {
            Text("Deleting your Tula account doesn't stop App Store billing. Cancel your subscription in the App Store first.")
        }
    }

    // MARK: Sections

    private var tulaIDSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tula ID")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(services.tulaID ?? "Not available")
                        .font(.title3.monospaced().weight(.semibold))
                        .textSelection(.enabled)
                }
                Spacer()
                if let tulaID = services.tulaID {
                    Button {
                        UIPasteboard.general.string = tulaID
                        Haptics.success()
                        withAnimation { copied = true }
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            withAnimation { copied = false }
                        }
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(Color.tulaBrandFallback)
                }
            }
            .accessibilityElement(children: .combine)
        } footer: {
            Text(services.isOnlineServicesAvailable
                 ? "Share your Tula ID with support if you ever need help with your plan."
                 : "Tula's online services aren't set up in this build. Everything else works on this device.")
        }
    }

    @ViewBuilder
    private var signInSection: some View {
        if services.isOnlineServicesAvailable {
            Section {
                if account.isSignedIn {
                    if account.isLinkedWithApple { linkedRow("Apple", systemImage: "apple.logo") }
                    if account.isLinkedWithGoogle { linkedRow("Google", systemImage: "g.circle.fill") }
                    if !account.isLinkedWithApple {
                        appleButton(.continue)
                    }
                    if !account.isLinkedWithGoogle, GoogleSignInFlow.isAvailable {
                        GoogleSignInButton(title: "Link Google", action: startGoogleSignIn)
                            .standaloneListRow()
                    }
                    Button("Sign out", role: .destructive) { showingSignOutConfirm = true }
                } else {
                    appleButton(.signIn)
                    if GoogleSignInFlow.isAvailable {
                        GoogleSignInButton(title: "Sign in with Google", action: startGoogleSignIn)
                            .standaloneListRow()
                    }
                }
            } header: {
                Text("Sign in")
            } footer: {
                Text(account.isSignedIn
                     ? "Your plan and backups follow this account on any iPhone or Android phone. Link both logins to reach it either way."
                     : "Optional. Keeps your plan and Tula ID if you reinstall or switch phones, and turns on cloud backup.")
            }
        }
    }

    private func linkedRow(_ provider: String, systemImage: String) -> some View {
        HStack {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Signed in with \(provider)")
                if let email = account.email {
                    Text(email)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func appleButton(_ label: SignInWithAppleButton.Label) -> some View {
        AppleSignInButton(label: label) { request in
            let nonce = Self.randomNonce()
            currentNonce = nonce
            request.requestedScopes = [.email]
            request.nonce = Self.sha256(nonce)
        } onCompletion: { result in
            handleAppleSignIn(result)
        }
        .standaloneListRow()
    }

    private func startGoogleSignIn() {
        Task {
            do {
                guard let tokens = try await GoogleSignInFlow.run() else { return }
                run("Signing in…") {
                    let outcome = try await services.signInWithGoogle(idToken: tokens.idToken,
                                                                      accessToken: tokens.accessToken)
                    if case .switchedToExisting = outcome {
                        infoMessage = "Signed in to your existing Tula account. Your plan from that account now applies here."
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private var dataSection: some View {
        Section {
            Button {
                exportAll()
            } label: {
                Label("Export all my data", systemImage: "square.and.arrow.up")
            }
            Button(role: .destructive) {
                if services.purchases.hasActiveSubscription {
                    showingCancelSubscriptionFirst = true
                } else {
                    showingDeleteConfirm = true
                }
            } label: {
                Label("Delete account", systemImage: "trash")
            }
        } header: {
            Text("Your data")
        } footer: {
            Text("Export creates a ZIP with every expense (CSV and JSON), your receipt photos and what our servers hold about you. Export and delete are free on every plan.")
        }
    }

    // MARK: Actions

    private func handleAppleSignIn(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code != .canceled {
                errorMessage = error.localizedDescription
            }
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8),
                  let nonce = currentNonce else {
                errorMessage = "Apple didn't return a sign-in token. Try again."
                return
            }
            let fullName = credential.fullName
            run("Signing in…") {
                let outcome = try await services.signInWithApple(idToken: idToken, rawNonce: nonce, fullName: fullName)
                if case .switchedToExisting = outcome {
                    infoMessage = "Signed in to your existing Tula account. Your plan from that account now applies here."
                }
            }
        }
    }

    private func signOut() {
        run("Signing out…") {
            try await services.signOut()
        }
    }

    /// Every export asks for unlock; private items are opt-in (Pro).
    private func exportAll() {
        Task {
            let privacy = PrivacySession.shared
            guard await privacy.requireUnlock(reason: "Unlock to export your data") else { return }
            let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
            let hasPrivate = !privacy.scope.isEmpty || expenses.contains { privacy.isPrivate($0) }
            if hasPrivate && PrivacyActions.canMarkPrivate {
                showingExportPrivacyChoice = true
            } else {
                runExportAll(includePrivate: false)
            }
        }
    }

    private func runExportAll(includePrivate: Bool) {
        run("Preparing your export…") {
            let url = try await AccountDataExporter.export(context: context, currencyCode: currencyCode,
                                                           includePrivate: includePrivate)
            exportedFile = ExportedFile(url: url)
        }
    }

    private func deleteAccount() {
        run("Deleting…") {
            try await AccountDeletion.deleteEverything(context: context)
            Haptics.success()
            onAccountDeleted()
            // Present onboarding once Settings has gone away.
            try? await Task.sleep(for: .seconds(0.7))
            UserDefaults.standard.set(false, forKey: "onboardingComplete")
        }
    }

    private func run(_ label: String, _ work: @escaping () async throws -> Void) {
        workingLabel = label
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                try await work()
            } catch {
                Haptics.error()
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Nonce

    static func randomNonce(length: Int = 32) -> String {
        let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in charset[Int.random(in: 0..<charset.count, using: &generator)] })
    }

    static func sha256(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
