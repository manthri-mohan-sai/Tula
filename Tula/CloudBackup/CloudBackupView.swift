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
    @State private var sync = CloudSyncCenter.shared
    @State private var confirmReplace = false
    @State private var showingSyncPassphrase = false
    @State private var syncPassphrase = ""
    @State private var showingProPaywall = false
    @State private var showingChangePassphrase = false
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
                        .font(.tula(.footnote))
                }
            case .needsPlan, .ready:
                if center.availability == .needsPlan {
                    if EntitlementsStore.shared.current.plan == .free {
                        Section {
                            Button(center.automatic ? "Daily backups paused · See Plus" : "See Plus") { showingPaywall = true }
                        } footer: {
                            Group {
                                Text(center.automatic
                                     ? "They pick up again when Plus or Pro is back. Backups you already have can always be restored."
                                     : "New backups need Plus or Pro. Backups you already have can always be restored.")
                            }
                            .font(.tula(.footnote))
                        }
                    } else {
                        Section {
                            Button("Refresh my plan") { refreshPlan() }
                        } footer: {
                            Text("Your plan includes cloud backup, but this iPhone hasn't heard that from Tula's servers yet.")
                                .font(.tula(.footnote))
                        }
                    }
                } else if !center.hasPassphrase {
                    passphraseSection
                } else {
                    settingsSection
                }
                if center.hasPassphrase { syncSection }
                if center.hasPassphrase && sync.isEnabled { ReceiptCloudSection { showingProPaywall = true } }
                if !backups.isEmpty { restoreSection }
            }
            if let message {
                Section { Text(message).font(.tula(.footnote)) }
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
        .paywallSheet(isPresented: $showingProPaywall, highlight: .pro)
        .alert("This account already syncs", isPresented: $confirmReplace) {
            Button("Merge and Sync") { enableSync(join: .merge) }
            Button("Replace This iPhone's Data", role: .destructive) { enableSync(join: .replace) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Merge keeps this iPhone's data and joins it with your synced data. Accounts, categories and spends that are the same on both are matched, not doubled. Replace drops this iPhone's data and uses the synced data only. Private expenses and the vault come across either way; this iPhone's own lock protects them.")
        }
        .alert("Enter your backup passphrase", isPresented: $showingSyncPassphrase) {
            SecureField("Passphrase", text: $syncPassphrase)
            Button("Unlock") { unlockSync() }
            Button("Cancel", role: .cancel) { syncPassphrase = "" }
        } message: {
            Text("The passphrase was changed on another device. Enter the new one to keep syncing.")
        }
        .sheet(isPresented: $showingChangePassphrase) {
            ChangePassphraseSheet(minLength: Self.minPassphrase) { current, new in
                run("Changing passphrase…") {
                    try await center.changePassphrase(current: current, to: new)
                    message = "Passphrase changed. Backups made before today still open with the old one."
                }
            }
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
                    Text("Only you can read your backups").font(.tula(.headline))
                    Text("Each backup is locked on this iPhone with your passphrase before it's uploaded. Not even Tula can open it, and nobody can reset the passphrase for you.")
                        .font(.tula(.footnote))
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
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text("At least \(Self.minPassphrase) characters. You'll need it to restore on a new phone. Tula can't read or reset it, so keep it in your Passwords app or somewhere safe.")
                .font(.tula(.footnote))
        }
    }

    private var settingsSection: some View {
        Section {
            Toggle("Back up daily", isOn: $center.automatic)
            Toggle("Include receipt photos", isOn: $center.includeReceipts)
            if sync.isEnabled && sync.pause == .none && ReceiptSyncCenter.shared.isEnabled {
                Text("Skipped while sync is on: your photos sync on their own.").font(.tula(.caption)).foregroundStyle(.secondary)
            }
            Button {
                backUpNow()
            } label: {
                Label("Back up now", systemImage: "icloud.and.arrow.up")
            }
            Button {
                showingChangePassphrase = true
            } label: {
                Label("Change passphrase", systemImage: "key")
            }
        } header: {
            Text("Backups")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Group {
                if let last = center.lastBackupAt {
                    Text("Last backup \(last.formatted(.relative(presentation: .named))). The newest 7 are kept.")
                } else {
                    Text("No cloud backup yet. The newest 7 are kept. Receipt photos make backups bigger.")
                }
            }
            .font(.tula(.footnote))
        }
    }

    @ViewBuilder
    private var syncSection: some View {
        Section {
            if !sync.canUse && !sync.isEnabled {
                Button("See Pro") { showingProPaywall = true }
            } else {
                Toggle("Sync this iPhone", isOn: Binding(get: { sync.isEnabled }, set: { $0 ? enableSync(join: nil) : sync.disable() }))
                if sync.isEnabled {
                    switch sync.pause {
                    case .plan:
                        Button { showingProPaywall = true } label: {
                            LabeledContent("Paused · part of Pro") { Text("See Pro") }
                        }
                    case .signedOut, .otherAccount:
                        LabeledContent("Paused") { Text("Sign in with the account sync was turned on for").font(.tula(.caption)) }
                    case .service:
                        LabeledContent("Paused by Tula") { Text("Your data is safe").font(.tula(.caption)) }
                    case .none:
                        syncStatusRow
                    }
                }
            }
        } header: {
            Text("Sync across devices · Beta")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Group {
                Text(sync.pause == .plan
                     ? "Your data stays here and in the cloud. Sync picks up again when Pro is back."
                     : sync.canUse || sync.isEnabled
                     ? "Keeps Tula in step on your iPhone and Android phones, private items included. Uses your backup passphrase; only your devices can read the data."
                     : "Part of Pro. Keeps Tula in step on your iPhone and Android phones, encrypted end to end.")
            }
            .font(.tula(.footnote))
        }
    }

    @ViewBuilder
    private var syncStatusRow: some View {
        if sync.needsPassphrase {
            Button("Enter passphrase to keep syncing") { showingSyncPassphrase = true }
        } else {
            Button {
                Task { await sync.sync(container: context.container) }
            } label: {
                LabeledContent(sync.isSyncing ? "Syncing…" : "Sync now") {
                    if let error = sync.lastError {
                        Text(error).font(.tula(.caption)).foregroundStyle(.red)
                    } else if let last = sync.lastSyncedAt {
                        Text(sync.unreadable > 0
                             ? "\(last.formatted(.relative(presentation: .named))) · \(sync.unreadable) couldn't be read"
                             : last.formatted(.relative(presentation: .named)))
                    }
                }
            }
            .disabled(sync.isSyncing)
        }
    }

    private func enableSync(join: SyncJoinMode?) {
        guard let passphrase = center.storedPassphrase else {
            message = "Set a backup passphrase first: sync uses the same one."
            return
        }
        run(join == .merge ? "Merging…" : "Turning on sync…") {
            switch await sync.enable(passphrase: passphrase, join: join, container: context.container) {
            case .enabled(let merged): message = Self.enabledMessage(merged)
            case .needsJoinChoice: confirmReplace = true
            case .failed(let reason): message = reason
            }
        }
    }

    private static func enabledMessage(_ m: SyncMergeSummary?) -> String {
        guard let m else { return "Sync is on. Changes stay encrypted on every device." }
        if m.matched == 0 { return "Sync is on. \(m.uploaded) items from this iPhone are joining your synced data." }
        return "Sync is on. \(m.matched) items were already synced and merged; \(m.uploaded) new ones from this iPhone are joining."
    }

    private func unlockSync() {
        let typed = syncPassphrase
        syncPassphrase = ""
        run("Unlocking sync…") {
            if await sync.unlock(passphrase: typed, container: context.container) {
                center.setPassphrase(typed)
            } else {
                message = sync.lastError ?? "That passphrase doesn't match."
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
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text("Restoring replaces everything on this iPhone. Backups made on Tula for Android restore here too.")
                .font(.tula(.footnote))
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

/// Current, new and confirm. Checking the current one happens in
/// `CloudBackupCenter.changePassphrase`.
private struct ChangePassphraseSheet: View {
    let minLength: Int
    let onChange: (String, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirm = ""

    private var valid: Bool { !current.isEmpty && new.count >= minLength && new == confirm && new != current }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Current passphrase", text: $current).textContentType(.password)
                }
                Section {
                    SecureField("New passphrase", text: $new).textContentType(.newPassword)
                    SecureField("Confirm new passphrase", text: $confirm).textContentType(.newPassword)
                } footer: {
                    Text("New backups and sync use the new passphrase on every device. Backups made before now still need the old one, so keep it until they've been replaced.")
                        .font(.tula(.footnote))
                }
            }
            .navigationTitle("Change Passphrase")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Change") {
                        onChange(current, new)
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
        }
    }
}
