//
//  AccountSettingsView.swift
//  Tula
//
//  Settings › Account: who is signed in and on which plan, logins (linking
//  keeps the anonymous uid), export all data, support with the Tula ID,
//  sign out, delete account.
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
    @State private var errorTitle = "Couldn’t sign in"
    @State private var infoMessage: String?
    @State private var copied = false
    @State private var showingNameEditor = false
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
            profileSection
            signInSection
            helpSection
            signOutSection
            deleteSection
        }
        .listSectionSpacing(Spacing.lg)
        .navigationTitle("Account")
        .navigationDestination(isPresented: $showingNameEditor) { AccountNameView() }
        .navigationBarTitleDisplayMode(.inline)
        // Confirmation dialogs sit on the rows that open them: on iOS 26 a dialog
        // animates out of the view it is attached to, and has no origin when attached here.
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
        .alert("Include private items?", isPresented: $showingIncludePrivateConfirm) {
            Button("Include", role: .destructive) { runExportAll(includePrivate: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Private expenses and the vault will be in the export, readable by anyone who opens it.")
        }
        .sheet(item: $exportedFile) { file in
            ShareSheet(items: file.urls)
        }
        .alert(errorTitle, isPresented: Binding(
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

    private var profileSection: some View {
        Section {
            // A button, not a NavigationLink: the row shows an edit icon where the link would put its chevron.
            Button {
                showingNameEditor = true
            } label: {
                HStack(spacing: Spacing.md) {
                    profileBadge
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        HStack(spacing: Spacing.sm) {
                            Text(fullName ?? "Add your name")
                                .font(.tula(.headline))
                                .lineLimit(1)
                            PlanPill(text: services.entitlements.current.plan.displayName.uppercased())
                        }
                        Text(profileSubtitle)
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "pencil")
                        .font(.tula(.body, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .padding(.vertical, Spacing.xs)
                .contentShape(Rectangle())
            }
            .tint(Color.primary)
            .accessibilityHint("Edits your name")
        }
    }

    private var profileBadge: some View {
        Group {
            if let initials {
                Text(initials).font(.tula(.headline, weight: .semibold))
            } else {
                Image(systemName: "person.fill").font(.tula(.headline))
            }
        }
        .foregroundStyle(Color.tulaBrandFallback)
        .frame(width: 48, height: 48)
        .background(Circle().fill(Color.tulaBrandFallback.opacity(0.14)))
        .accessibilityHidden(true)
    }

    private var fullName: String? { UserName.fullName(first: firstName, last: lastName) }

    private var initials: String? {
        let letters = [firstName, lastName]
            .compactMap { $0.trimmingCharacters(in: .whitespaces).first }
            .map { String($0).uppercased() }
        return letters.isEmpty ? nil : letters.joined()
    }

    /// Backup state rather than the email, which the login rows already show.
    private var profileSubtitle: String {
        guard account.isSignedIn else { return "On this iPhone only" }
        guard let last = CloudBackupCenter.shared.lastBackupAt else { return "Signed in" }
        return "Backed up \(last.formatted(.relative(presentation: .named)))"
    }

    private static func isAppleRelay(_ email: String) -> Bool {
        email.lowercased().hasSuffix("@privaterelay.appleid.com")
    }

    @ViewBuilder
    private var signInSection: some View {
        if services.isOnlineServicesAvailable {
            Section {
                if account.isSignedIn {
                    loginRow("Apple", providerID: "apple.com", linked: account.isLinkedWithApple, action: startAppleLink) {
                        Image(systemName: "apple.logo")
                    }
                    if GoogleSignInFlow.isAvailable || account.isLinkedWithGoogle {
                        loginRow("Google", providerID: "google.com", linked: account.isLinkedWithGoogle, action: startGoogleSignIn) {
                            Text("G").font(.tulaSystem(size: 19, weight: .medium, design: .rounded))
                        }
                    }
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
                if let loginsFooter {
                    Text(loginsFooter)
                        .font(.tula(.footnote))
                }
            }
        }
    }

    /// Nothing once both logins are linked: there is nothing left to do.
    private var loginsFooter: String? {
        guard account.isSignedIn else {
            return "Optional. Keeps your plan and Tula ID if you reinstall or switch phones, and turns on cloud backup."
        }
        let googleMissing = GoogleSignInFlow.isAvailable && !account.isLinkedWithGoogle
        guard !account.isLinkedWithApple || googleMissing else { return nil }
        return "Your plan and backups follow this account. Link both logins to reach it from an iPhone or an Android phone."
    }

    /// One login in the signed-in card: its address when linked, "Link" when not.
    /// Apple's relay address means nothing to the user, so it reads "Email hidden".
    private func loginRow<Icon: View>(_ provider: String, providerID: String, linked: Bool,
                                      action: @escaping () -> Void,
                                      @ViewBuilder icon: () -> Icon) -> some View {
        row(icon: icon) {
            VStack(alignment: .leading, spacing: 2) {
                Text(provider)
                if let email = account.providerEmails[providerID], linked {
                    Text(Self.isAppleRelay(email) ? "Email hidden" : email)
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
            if linked {
                Text("Linked")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
            } else {
                Button("Link", action: action)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(Color.tulaBrandFallback)
                    .accessibilityLabel("Link \(provider)")
            }
        }
        .padding(.vertical, 2)
        .fullWidthSeparator()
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
                errorTitle = "Couldn’t sign in"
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
                errorTitle = "Couldn’t sign in"
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Export, support and the Tula ID share one card: three one-line rows don't earn two headers.
    private var helpSection: some View {
        Section {
            actionRow("Export all my data", systemImage: "square.and.arrow.up", action: exportAll)
                .confirmationDialog("Private items", isPresented: $showingExportPrivacyChoice, titleVisibility: .visible) {
                    Button("Export without private items") { runExportAll(includePrivate: false) }
                    Button("Include private items…") { showingIncludePrivateConfirm = true }
                } message: {
                    Text("Private expenses and the vault are left out unless you include them.")
                }
            actionRow("Contact support", systemImage: "envelope", action: contactSupport)
            if let tulaID = services.tulaID {
                Button {
                    copyTulaID(tulaID)
                } label: {
                    row {
                        Image(systemName: "person.text.rectangle")
                    } content: {
                        Text("Tula ID")
                            .foregroundStyle(Color.primary)
                        Spacer()
                        Text(tulaID)
                            .font(.tulaSystem(.subheadline, design: .monospaced))
                            .foregroundStyle(Color.secondary)
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.tula(.footnote))
                            .foregroundStyle(Color.primary)
                    }
                }
                .fullWidthSeparator()
                .accessibilityLabel("Tula ID \(tulaID)")
                .accessibilityHint("Copies your Tula ID")
            }
        } footer: {
            if !services.isOnlineServicesAvailable {
                Text("Tula's online services aren't set up in this build. Everything else works on this device.")
                    .font(.tula(.footnote))
            }
        }
    }

    /// A row that does something: icon, label, and a chevron marking it as tappable.
    private func actionRow(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            row {
                Image(systemName: systemImage)
            } content: {
                Text(title)
                    .foregroundStyle(Color.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
                    .accessibilityHidden(true)
            }
        }
        .fullWidthSeparator()
    }

    /// The one layout every row uses: a fixed icon column in the text colour, so rows
    /// line up and match whatever the glyph's shape. Colours are explicit because a
    /// list button would otherwise tint icons and hierarchical styles amber.
    private func row<Icon: View, Content: View>(@ViewBuilder icon: () -> Icon,
                                                @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: Spacing.md) {
            icon()
                .font(.tula(.body))
                .foregroundStyle(Color.primary)
                .frame(width: 28)
                .accessibilityHidden(true)
            content()
        }
        .contentShape(Rectangle())
    }

    /// Kept apart from the logins so a stray tap on a login row can't reach it.
    @ViewBuilder
    private var signOutSection: some View {
        if services.isOnlineServicesAvailable && account.isSignedIn {
            Section {
                Button("Sign out") { showingSignOutConfirm = true }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .confirmationDialog("Sign out?", isPresented: $showingSignOutConfirm, titleVisibility: .visible) {
                        Button("Sign out", role: .destructive) { signOut() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Your data stays on this iPhone. Subscriptions follow your Apple Account — use Restore purchases if you sign in again.")
                    }
            }
        }
    }

    private var deleteSection: some View {
        Section {
            Button("Delete account", role: .destructive) {
                if services.purchases.hasActiveSubscription {
                    showingCancelSubscriptionFirst = true
                } else {
                    showingDeleteConfirm = true
                }
            }
            .font(.tula(.subheadline))
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
            .confirmationDialog("Delete your account and all data?", isPresented: $showingDeleteConfirm,
                                titleVisibility: .visible) {
                Button("Delete everything", role: .destructive) { deleteAccount() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently deletes every expense, account, budget, receipt and setting on this iPhone, and your Tula account on our servers. Export first if you want a copy. This can't be undone.")
            }
        }
    }

    // MARK: Actions

    private func handleAppleSignIn(_ result: Result<ASAuthorization, Error>) {
        switch result {
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code != .canceled {
                errorTitle = "Couldn’t sign in"
                errorMessage = error.localizedDescription
            }
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8),
                  let nonce = currentNonce else {
                errorTitle = "Couldn’t sign in"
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

    private func copyTulaID(_ tulaID: String) {
        UIPasteboard.general.string = tulaID
        Haptics.success()
        withAnimation { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { copied = false }
        }
    }

    /// Opens a mail draft that already carries the Tula ID, so support never has to ask for it.
    private func contactSupport() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = TulaSupport.email
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Tula support"),
            URLQueryItem(name: "body", value: "\n\n---\nTula ID: \(services.tulaID ?? "not available")\nApp version: \(version) (iOS)"),
        ]
        guard let url = components.url else { return }
        Task {
            if await UIApplication.shared.open(url) { return }
            UIPasteboard.general.string = TulaSupport.email
            infoMessage = "No mail app is set up. Write to \(TulaSupport.email) — the address has been copied."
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
                errorTitle = Self.failureTitle(for: label)
                errorMessage = error.localizedDescription
            }
        }
    }

    private static func failureTitle(for label: String) -> String {
        switch label {
        case "Signing out…": "Couldn’t sign out"
        case "Preparing your export…": "Couldn’t export your data"
        case "Deleting…": "Couldn’t delete your account"
        default: "Couldn’t sign in"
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

private extension View {
    /// Starts the row divider at the row's leading edge instead of at its text.
    func fullWidthSeparator() -> some View {
        alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    }
}

enum TulaSupport {
    static let email = "tula.support@gmail.com"
}
