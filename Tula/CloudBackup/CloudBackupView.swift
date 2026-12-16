//
//  CloudBackupView.swift
//  Tula
//
//  Settings › Backup & Restore › Cloud Backup.
//

import SwiftData
import SwiftUI

struct CloudBackupView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var center = CloudBackupCenter.shared
    @State private var backups: [CloudBackupFile] = []
    @State private var busyMessage: String?
    @State private var message: String?

    @State private var newPassphrase = ""
    @State private var confirmPassphrase = ""

    @State private var restoreTarget: CloudBackupFile?
    @State private var restoreNeedsPassphrase = false
    @State private var restorePassphrase = ""
    @State private var deleteTarget: CloudBackupFile?
    @State private var restoreSuccess = false
    @State private var showingPaywall = false
    @State private var showingAccount = false
    @State private var showingIntro = false
    @FocusState private var passphraseFocused: Bool

    private static let minPassphrase = 6

    var body: some View {
        Form {
            privacySection
            switch center.availability {
            case .unavailable:
                Section { Text("Cloud backup isn't available in this build.").foregroundStyle(.secondary) }
            case .notSignedIn:
                Section {
                    Button("Sign in to turn on") { showingAccount = true }
                } footer: {
                    Text("Sign in with Apple or Google so your backups follow you to any iPhone or Android phone.")
                }
            case .needsPlan, .ready:
                if center.availability == .needsPlan {
                    if EntitlementsStore.shared.current.plan == .free {
                        Section {
                            Button("See Plus") { showingPaywall = true }
                        } footer: {
                            Text("New backups need Plus or Pro. Backups you already have can always be restored.")
                        }
                    } else {
                        Section {
                            Button("Refresh my plan") { refreshPlan() }
                        } footer: {
                            Text("Your plan includes cloud backup, but this iPhone hasn't heard that from Tula's servers yet.")
                        }
                    }
                } else if !center.hasPassphrase {
                    passphraseSection
                } else {
                    settingsSection
                }
                if !backups.isEmpty { restoreSection }
            }
            if let message {
                Section { Text(message).font(.footnote) }
            }
        }
        .navigationTitle("Cloud Backup")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busyMessage != nil)
        .overlay {
            if let busyMessage {
                ProgressView(busyMessage)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .task {
            await reload()
            if center.availability == .ready, !center.hasPassphrase { showingIntro = true }
        }
        .fullScreenCover(isPresented: $showingIntro) {
            CloudBackupIntroView(onContinue: {
                showingIntro = false
                passphraseFocused = true
            }, onCancel: {
                showingIntro = false
                dismiss()
            })
        }
        .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
        .sheet(isPresented: $showingAccount, onDismiss: { Task { await reload() } }) {
            NavigationStack { AccountSettingsView() }
        }
        .alert("Restore this backup?", isPresented: restoreBinding, presenting: restoreTarget) { file in
            if restoreNeedsPassphrase {
                SecureField("Backup passphrase", text: $restorePassphrase)
            }
            Button("Restore", role: .destructive) { restore(file) }
            Button("Cancel", role: .cancel) { restorePassphrase = "" }
        } message: { file in
            Text("Everything on this iPhone is replaced with the backup from \(file.createdAt.formatted(date: .abbreviated, time: .shortened)).")
        }
        .alert("Delete this backup?", isPresented: deleteBinding, presenting: deleteTarget) { file in
            Button("Delete", role: .destructive) { delete(file) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It's removed from the cloud for good.")
        }
        .alert("Backup restored", isPresented: $restoreSuccess) {
            Button("OK") { dismiss() }
        }
    }

    // MARK: Sections

    private var privacySection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Only you can read your backups").font(.headline)
                    Text("Each backup is locked on this iPhone with your passphrase before it's uploaded. Not even Tula can open it, and nobody can reset the passphrase for you.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "lock.shield.fill").foregroundStyle(.green)
            }
        }
    }

    private var passphraseSection: some View {
        Section {
            // .newPassword lets iOS offer to save it in the Passwords app.
            SecureField("Passphrase", text: $newPassphrase)
                .textContentType(.newPassword)
                .focused($passphraseFocused)
            SecureField("Confirm passphrase", text: $confirmPassphrase)
                .textContentType(.newPassword)
            Button("Save passphrase") {
                center.setPassphrase(newPassphrase)
                newPassphrase = ""
                confirmPassphrase = ""
            }
            .disabled(newPassphrase.count < Self.minPassphrase || newPassphrase != confirmPassphrase)
        } header: {
            Text("Backup passphrase")
        } footer: {
            Text("At least \(Self.minPassphrase) characters. You'll need it to restore on a new phone. Tula can't read or reset it, so keep it in your Passwords app or somewhere safe.")
        }
    }

    private var settingsSection: some View {
        Section {
            Toggle("Back up daily", isOn: $center.automatic)
            Toggle("Include receipt photos", isOn: $center.includeReceipts)
            Button {
                backUpNow()
            } label: {
                Label("Back up now", systemImage: "icloud.and.arrow.up")
            }
        } header: {
            Text("Backups")
        } footer: {
            if let last = center.lastBackupAt {
                Text("Last backup \(last.formatted(.relative(presentation: .named))). The newest 7 are kept.")
            } else {
                Text("No cloud backup yet. The newest 7 are kept. Receipt photos make backups bigger.")
            }
        }
    }

    private var restoreSection: some View {
        Section {
            ForEach(backups) { file in
                Button {
                    restoreNeedsPassphrase = !center.hasPassphrase
                    restoreTarget = file
                } label: {
                    HStack {
                        Text(file.createdAt.formatted(date: .abbreviated, time: .shortened))
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                            .foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button("Delete", role: .destructive) { deleteTarget = file }
                }
            }
        } header: {
            Text("Restore")
        } footer: {
            Text("Restoring replaces everything on this iPhone. Backups made on Tula for Android restore here too.")
        }
    }

    // MARK: Actions

    private var restoreBinding: Binding<Bool> {
        Binding(get: { restoreTarget != nil }, set: { if !$0 { restoreTarget = nil } })
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })
    }

    private func reload() async {
        guard center.availability == .ready || center.availability == .needsPlan else { return }
        do {
            backups = try await center.list()
        } catch {
            message = error.localizedDescription
        }
    }

    private func refreshPlan() {
        run("Checking your plan…") {
            await AppServices.shared.refreshEntitlements(force: true)
            await reload()
        }
    }

    private func backUpNow() {
        run("Backing up…") {
            try await center.backUpNow(container: context.container)
            message = "Backed up. Encrypted on this iPhone before it left."
            await reload()
        }
    }

    private func restore(_ file: CloudBackupFile) {
        let typed = restorePassphrase
        restorePassphrase = ""
        run("Restoring…") {
            do {
                try await center.restore(file, passphrase: typed, into: context)
                restoreSuccess = true
            } catch BackupError.wrongPassphrase, BackupError.decryptionFailed {
                message = "That passphrase doesn't open this backup."
                restoreNeedsPassphrase = true
                restoreTarget = file
            }
        }
    }

    private func delete(_ file: CloudBackupFile) {
        run("Deleting…") {
            try await center.delete(file)
            await reload()
        }
    }

    private func run(_ label: String, _ work: @escaping () async throws -> Void) {
        busyMessage = label
        message = nil
        Task {
            defer { busyMessage = nil }
            do {
                try await work()
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
