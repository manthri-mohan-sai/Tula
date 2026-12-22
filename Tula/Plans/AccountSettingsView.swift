//
//  AccountSettingsView.swift
//  Tula
//
//  Settings › Account: name, Tula ID, optional Sign in with Apple (links the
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
    @AppStorage(UserName.key) private var firstName: String = ""
    @AppStorage(UserName.lastKey) private var lastName: String = ""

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
            nameSection
            tulaIDSection
            signInSection
            dataSection
        }
        .navigationTitle("Account")
        // Names save on every keystroke here; the account copy is written once, on leaving.
        .onDisappear { Task { await services.saveNameToAccount() } }
        .navigationBarTitleDisplayMode(.inline)
        .disabled(isWorking)
        .overlay {
            if isWorking {
                VStack(spacing: Spacing.sm) {
                    ProgressView()
                    Text(workingLabel)
                        .font(.tula(.subheadline))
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

    private var nameSection: some View {
        Section {
            TextField("First name", text: $firstName)
                .textContentType(.givenName)
                .textInputAutocapitalization(.words)
                .onChange(of: firstName) { _, new in firstName = String(new.prefix(TextLimits.name)) }
            TextField("Last name", text: $lastName)
                .textContentType(.familyName)
                .textInputAutocapitalization(.words)
                .onChange(of: lastName) { _, new in lastName = String(new.prefix(TextLimits.name)) }
        } header: {
            Text("Name")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text("Home greets you by your first name. Signed in, your name is saved to your account so your other phones get it too.")
                .font(.tula(.footnote))
        }
    }

    private var tulaIDSection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tula ID")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                    Text(services.tulaID ?? "Not available")
                        .font(.tula(.title3).monospaced().weight(.semibold))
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
                            .font(.tula(.subheadline, weight: .semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(Color.tulaBrandFallback)
                }
            }
            .accessibilityElement(children: .combine)
        } footer: {
            Group {
                Text(services.isOnlineServicesAvailable
                     ? "Share your Tula ID with support if you ever need help with your plan."
                     : "Tula's online services aren't set up in this build. Everything else works on this device.")
            }
            .font(.tula(.footnote))
        }
    }

    @ViewBuilder
    private var signInSection: some View {
        if services.isOnlineServicesAvailable {
            Section {
                if account.isSignedIn {
                    loginRow("Apple", providerID: "apple.com", linked: account.isLinkedWithApple, action: startAppleLink) {
                        Image(systemName: "apple.logo").font(.tula(.title3))
                    }
                    if GoogleSignInFlow.isAvailable || account.isLinkedWithGoogle {
                        loginRow("Google", providerID: "google.com", linked: account.isLinkedWithGoogle, action: startGoogleSignIn) {
                            Text("G").font(.tulaSystem(size: 19, weight: .bold, design: .rounded))
                                .foregroundStyle(Color(red: 0.26, green: 0.52, blue: 0.96))
                        }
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
                Text(account.isSignedIn ? "Logins" : "Sign in")
                    .font(.tula(.subheadline, weight: .medium))
            } footer: {
                Group {
                    Text(account.isSignedIn
                         ? "Your plan and backups follow this account on any iPhone or Android phone. Link both logins to reach it either way."
                         : "Optional. Keeps your plan and Tula ID if you reinstall or switch phones, and turns on cloud backup.")
                }
                .font(.tula(.footnote))
            }
        }
    }

    /// One login in the signed-in card: its address when linked, "Link" when not.
    private func loginRow<Icon: View>(_ provider: String, providerID: String, linked: Bool,
                                      action: @escaping () -> Void,
                                      @ViewBuilder icon: () -> Icon) -> some View {
        HStack(spacing: 12) {
            icon()
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(provider)
                Text(linked ? (account.providerEmails[providerID] ?? "Linked") : "Not linked")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if linked {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityLabel("Linked")
            } else {
                Button("Link", action: action)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(Color.tulaBrandFallback)
                    .accessibilityLabel("Link \(provider)")
            }
        }
        .padding(.vertical, 2)
    }

    private func startAppleLink() {
        Task {
            do {
                let flow = AppleSignInFlow()
                guard let result = try await flow.run() else { return }
                run("Linking…") {
                    _ = try await services.signInWithApple(idToken: result.idToken, rawNonce: result.rawNonce,
                                                           fullName: result.fullName)
                }
            } catch {
                errorMessage = error.localizedDescription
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
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text("Export creates a ZIP with every expense (CSV and JSON), your receipt photos and what our servers hold about you. Export and delete are free on every plan.")
                .font(.tula(.footnote))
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
