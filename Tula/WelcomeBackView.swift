import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// First-run restore ("I already use Tula"). Sign in to bring the plan back,
/// then restore a cloud backup or start syncing; or restore a backup file
/// without signing in. A successful restore finishes onboarding.
struct WelcomeBackView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage("onboardingComplete") private var onboardingComplete = false

    private struct Found {
        var backups: [CloudBackupFile]
        var canSync: Bool
    }

    private enum Target: Identifiable {
        case backup(CloudBackupFile)
        case sync
        case file(data: Data, name: String, encrypted: Bool)

        var id: String {
            switch self {
            case .backup(let file): "backup-\(file.name)"
            case .sync: "sync"
            case .file(_, let name, _): "file-\(name)"
            }
        }
    }

    @State private var signedInAs: String?
    @State private var found: Found?
    @State private var busy: String?
    @State private var message: String?
    @State private var target: Target?
    @State private var passphrase = ""
    @State private var showingFilePicker = false

    private var services: AppServices { AppServices.shared }

    var body: some View {
        NavigationStack {
            Form {
                if signedInAs == nil {
                    signInSection
                } else if let found {
                    foundSections(found)
                }
                fileSection
                if let message {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .font(.tula(.footnote))
                            .foregroundStyle(.primary)
                    }
                }
                if found != nil {
                    Section {
                        Button("Start fresh") { finishOnboarding() }
                            .frame(maxWidth: .infinity)
                    } footer: {
                        Text("Your plan stays with your account either way.")
                            .font(.tula(.footnote))
                    }
                }
            }
            .navigationTitle("Welcome back")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { dismiss() }
                }
            }
            .disabled(busy != nil)
            .overlay {
                if let busy {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text(busy)
                            .font(.tula(.subheadline, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(24)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityElement(children: .combine)
                }
            }
            .task {
                // Coming back to this screen after signing in: skip straight to the account's data.
                if signedInAs == nil, services.account.isSignedIn {
                    busy = "Looking for your data…"
                    await checkAccount()
                }
            }
            .fileImporter(isPresented: $showingFilePicker, allowedContentTypes: [.data]) { result in
                pickedFile(result)
            }
            .alert(alertTitle, isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } })) {
                if needsPassphrase {
                    SecureField("Passphrase", text: $passphrase)
                        .textContentType(.password)
                }
                Button(isSyncTarget ? "Sync" : "Restore") { confirm() }
                Button("Cancel", role: .cancel) { passphrase = "" }
            } message: {
                Text(alertMessage)
            }
        }
    }

    // MARK: Sections

    @ViewBuilder
    private var signInSection: some View {
        Section {
            Button {
                signInWithApple()
            } label: {
                Label("Sign in with Apple", systemImage: "apple.logo")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(.primary)
            .standaloneListRow()
            if GoogleSignInFlow.isAvailable {
                GoogleSignInButton(title: "Sign in with Google", action: signInWithGoogle)
                    .standaloneListRow()
            }
        } header: {
            Text("Sign in")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text("Use the account you signed in with on your other phone. Your plan and encrypted backups come back with it.")
                .font(.tula(.footnote))
        }
    }

    @ViewBuilder
    private func foundSections(_ found: Found) -> some View {
        Section {
            Text("Signed in as \(signedInAs ?? "your account"). Your plan is back.")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
            Button("Use a different account", action: useAnotherAccount)
                .font(.tula(.subheadline, weight: .medium))
        }
        if found.canSync {
            Section {
                Button {
                    target = .sync
                } label: {
                    Label("Sync this phone", systemImage: "arrow.triangle.2.circlepath")
                }
            } header: {
                Text("Sync")
                    .font(.tula(.subheadline, weight: .medium))
            } footer: {
                Text("Brings everything from your other phones and keeps them in step.")
                    .font(.tula(.footnote))
            }
        }
        if !found.backups.isEmpty {
            Section {
                ForEach(Array(found.backups.enumerated()), id: \.element.id) { index, file in
                    Button {
                        target = .backup(file)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(file.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .foregroundStyle(.primary)
                            Text((index == 0 ? "Newest · " : "") + ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                                .font(.tula(.caption))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Cloud backups")
                    .font(.tula(.subheadline, weight: .medium))
            }
        }
        if !found.canSync && found.backups.isEmpty {
            Section {
                Text("No cloud backups on this account yet. Restore a file you saved, or start fresh.")
                    .font(.tula(.subheadline))
            }
        }
    }

    private var fileSection: some View {
        Section {
            Button {
                showingFilePicker = true
            } label: {
                Label("Restore from a File", systemImage: "arrow.down.doc")
            }
        } header: {
            Text("Backup file")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text("A .tulabackup you saved, from iPhone or Android. No sign-in needed.")
                .font(.tula(.footnote))
        }
    }

    // MARK: Sign in

    private func signInWithApple() {
        Task {
            do {
                guard let result = try await AppleSignInFlow().run() else { return }
                await afterSignIn(provider: "apple.com") {
                    _ = try await services.signInWithApple(idToken: result.idToken, rawNonce: result.rawNonce, fullName: result.fullName)
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func signInWithGoogle() {
        Task {
            do {
                guard let tokens = try await GoogleSignInFlow.run() else { return }
                await afterSignIn(provider: "google.com") {
                    _ = try await services.signInWithGoogle(idToken: tokens.idToken, accessToken: tokens.accessToken)
                }
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func afterSignIn(provider: String, _ signIn: () async throws -> Void) async {
        busy = "Signing in…"
        message = nil
        do {
            try await signIn()
        } catch {
            // Linking a login the account already has fails; the person is signed in all the same.
            guard services.account.isSignedIn, services.account.providerIDs.contains(provider) else {
                busy = nil
                message = error.localizedDescription
                return
            }
        }
        busy = "Looking for your data…"
        await checkAccount()
    }

    /// Signs out so a different login can be used. This phone's data stays.
    private func useAnotherAccount() {
        busy = "Signing out…"
        message = nil
        Task {
            do {
                try await services.signOut()
                signedInAs = nil
                found = nil
            } catch {
                message = error.localizedDescription
            }
            busy = nil
        }
    }

    private func checkAccount() async {
        await services.refreshEntitlements(force: true)
        let account = services.account
        signedInAs = account.email ?? account.providerEmails.values.first ?? "your account"
        let backups = (try? await CloudBackupCenter.shared.list()) ?? []
        var canSync = false
        if CloudSyncCenter.shared.canUse, let uid = account.uid {
            canSync = ((try? await FirestoreSyncRemote.getKey(uid: uid)) ?? nil) != nil
        }
        found = Found(backups: backups, canSync: canSync)
        busy = nil
    }

    // MARK: Restore

    private var isSyncTarget: Bool { if case .sync = target { true } else { false } }

    private var needsPassphrase: Bool {
        if case .file(_, _, let encrypted) = target { return encrypted }
        return true
    }

    private var alertTitle: String { isSyncTarget ? "Sync this phone" : "Restore backup" }

    private var alertMessage: String {
        switch target {
        case .sync: "Enter your backup passphrase. It's the same one your other phone uses."
        case .backup: "Enter the passphrase you set for cloud backup."
        case .file(_, let name, let encrypted):
            "Restoring \(name). " + (encrypted ? "Enter the passphrase used when the backup was made." : "This backup has no passphrase.")
        case nil: ""
        }
    }

    private func pickedFile(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        // Read now, while the picker's security-scoped access is live.
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            passphrase = ""
            target = .file(data: data, name: url.lastPathComponent, encrypted: !BackupManager.isPlainBackup(data))
        } catch {
            message = "Couldn't read the file: \(error.localizedDescription)"
        }
    }

    private func confirm() {
        guard let target else { return }
        let pass = passphrase
        passphrase = ""
        self.target = nil
        busy = "Restoring…"
        message = nil
        Task {
            await Task.yield()
            do {
                switch target {
                case .backup(let file):
                    try await CloudBackupCenter.shared.restore(file, passphrase: pass, into: context)
                    CloudBackupCenter.shared.setPassphrase(pass)
                case .sync:
                    CloudBackupCenter.shared.setPassphrase(pass)
                    // A new phone has nothing to merge: take the account's data as it is.
                    switch await CloudSyncCenter.shared.enable(passphrase: pass, join: .replace, container: context.container) {
                    case .enabled: break
                    case .failed(let reason):
                        busy = nil
                        message = reason
                        return
                    case .needsJoinChoice:
                        busy = nil
                        message = "Couldn't start syncing. Try again."
                        return
                    }
                case .file(let data, _, _):
                    try BackupManager.importBackup(data, into: context, passphrase: pass)
                }
                Haptics.success()
                finishOnboarding()
            } catch let error as BackupError {
                busy = nil
                message = error.errorDescription
                Haptics.error()
            } catch {
                busy = nil
                message = error.localizedDescription
                Haptics.error()
            }
        }
    }

    private func finishOnboarding() {
        busy = nil
        // Restoring counts as continuing past the first-run Terms line.
        TulaLegal.recordAcceptance()
        onboardingComplete = true
        dismiss()
    }
}
