//
//  CloudBackupView.swift
//  Tula
//
//  Settings › Backup & sync: where backups stand and one way to back up now, then daily backup, sync, restore,
//  and Export & restore for files and on-phone copies.
//

import SwiftData
import SwiftUI

struct CloudBackupView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var center = CloudBackupCenter.shared
    @State private var sync = CloudSyncCenter.shared
    @State private var backups: [CloudBackupFile] = []
    @State private var busyMessage: String?
    @State private var message: String?

    @State private var newPassphrase = ""
    @State private var confirmPassphrase = ""

    @State private var showingPaywall = false
    @State private var showingProPaywall = false
    @State private var showingAccount = false
    @State private var showingIntro = false
    @State private var confirmReplace = false
    @State private var showingSyncPassphrase = false
    @State private var syncPassphrase = ""
    @FocusState private var passphraseFocused: Bool

    /// The running "Back up now", so Cancel can stop it.
    @State private var backupTask: Task<Void, Never>?
    @State private var backupError: String?
    @State private var lastLocalBackup: Date? = BackupManager.lastAutoBackupDate

    static let minPassphrase = 6

    var body: some View {
        Form {
            statusSection
            planSection
            if center.availability == .ready && !center.hasPassphrase { passphraseSection }
            if center.availability == .ready && center.hasPassphrase { dailySection }
            if center.hasPassphrase { syncSection }
            if center.hasPassphrase && sync.isEnabled { ReceiptCloudSection { showingProPaywall = true } }
            moreSection
            if let message {
                Section { Text(message).font(.tula(.footnote)) }
            }
        }
        .navigationTitle("Backup & sync")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busyMessage != nil)
        .overlay {
            if let busyMessage {
                ProgressView(busyMessage)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .task { await reload() }
        .fullScreenCover(isPresented: $showingIntro) {
            CloudBackupIntroView(onContinue: {
                showingIntro = false
                passphraseFocused = true
            }, onCancel: {
                showingIntro = false
            })
        }
        .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
        .paywallSheet(isPresented: $showingProPaywall, highlight: .pro)
        .sheet(isPresented: $showingAccount, onDismiss: { Task { await reload() } }) {
            NavigationStack { AccountSettingsView() }
        }
        .alert("This account already syncs", isPresented: $confirmReplace) {
            Button("Merge and sync") { enableSync(join: .merge) }
            Button("Replace this iPhone's data", role: .destructive) { enableSync(join: .replace) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Merge keeps this iPhone's data and joins it with your synced data. Items that are the same on both are matched, not doubled. Replace drops this iPhone's data and uses the synced data only. Private expenses and the vault come across either way; this iPhone's lock protects them.")
        }
        .alert("Enter your passphrase", isPresented: $showingSyncPassphrase) {
            SecureField("Passphrase", text: $syncPassphrase)
            Button("Unlock") { unlockSync() }
            Button("Cancel", role: .cancel) { syncPassphrase = "" }
        } message: {
            Text("The passphrase was changed on another device. Enter the new one to keep syncing.")
        }
        .onDisappear { backupTask?.cancel() }
    }

    // MARK: Status

    private var usesCloud: Bool { center.availability == .ready && center.hasPassphrase }

    private var lastBackup: Date? { usesCloud ? center.lastBackupAt : lastLocalBackup }

    private var backedUpRecently: Bool {
        guard let lastBackup else { return false }
        return Date.now.timeIntervalSince(lastBackup) < 2 * 24 * 3600
    }

    private var statusTitle: String {
        guard let lastBackup else { return "Not backed up yet" }
        return "Backed up \(lastBackup.formatted(.relative(presentation: .named)))"
    }

    private var statusDetail: String {
        usesCloud ? "Encrypted · in the cloud and on this phone" : "On this phone · the last 7 are kept"
    }

    private var statusSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(alignment: .center, spacing: Spacing.md) {
                    Image(systemName: backedUpRecently ? "checkmark.icloud.fill" : "icloud.slash")
                        .font(.tula(.title3, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(backedUpRecently ? Color.green : Color.orange,
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusTitle).font(.tula(.headline))
                        Text(statusDetail).font(.tula(.subheadline)).foregroundStyle(.secondary)
                    }
                }
                primaryAction
                if let backupError {
                    Label {
                        Text(backupError).font(.tula(.footnote))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
            .padding(.vertical, Spacing.xs)
        } footer: {
            statusFooter.font(.tula(.footnote))
        }
    }

    /// The screen's one filled button: back up now, or turn cloud backup on when it isn't yet.
    @ViewBuilder private var primaryAction: some View {
        if backupTask != nil {
            HStack(spacing: Spacing.sm) {
                ProgressView()
                Text("Backing up…").font(.tula(.subheadline, weight: .medium)).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { cancelBackup() }
                    .font(.tula(.subheadline, weight: .semibold))
            }
            .frame(minHeight: 44)
        } else {
            Button {
                switch center.availability {
                case .notSignedIn:
                    showingAccount = true
                case .ready where !center.hasPassphrase:
                    showingIntro = true
                default:
                    backUpNow()
                }
            } label: {
                Text(turnOnNeeded ? "Turn on cloud backup" : "Back up now")
                    .font(.tula(.subheadline, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.tulaBrandFallback)
        }
    }

    private var turnOnNeeded: Bool {
        center.availability == .notSignedIn || (center.availability == .ready && !center.hasPassphrase)
    }

    @ViewBuilder private var statusFooter: some View {
        switch center.availability {
        case .unavailable:
            Text("Cloud backup isn't available in this build. Daily copies stay on this phone.")
        case .notSignedIn:
            Text("Sign in with Apple or Google so your backups follow you to any iPhone or Android phone.")
        case .needsPlan, .ready:
            if center.hasPassphrase {
                Text("Locked with your passphrase on this iPhone before it's uploaded. Nobody, not even Tula, can open it or reset the passphrase.")
            } else if center.availability == .ready {
                Text("You'll pick a passphrase. Only you can open your backups with it.")
            }
        }
    }

    // MARK: Plan

    @ViewBuilder private var planSection: some View {
        if center.availability == .needsPlan {
            if EntitlementsStore.shared.current.plan == .free {
                Section {
                    Button(center.automatic ? "Daily backup paused · See Plus" : "See Plus") { showingPaywall = true }
                } footer: {
                    Text(center.automatic
                         ? "It starts again when Plus or Pro is back. Backups you already have can always be restored."
                         : "Cloud backups need Plus or Pro. Backups you already have can always be restored.")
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
            Text("Passphrase").font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text("At least \(Self.minPassphrase) characters. You'll need it to restore on a new phone. Nobody can reset it, so keep it in your Passwords app.")
                .font(.tula(.footnote))
        }
    }

    // MARK: Daily backup

    private var dailySection: some View {
        Section {
            Toggle("Daily backup", isOn: $center.automatic)
            if photosKeptBySync {
                // Sync already carries the photos, so backups leave them out: a plain row, no switch to misread.
                LabeledContent("Receipt photos") {
                    Text("Kept by sync").foregroundStyle(.secondary)
                }
            } else {
                Toggle("Include receipt photos", isOn: $center.includeReceipts)
            }
        } footer: {
            Text(photosKeptBySync || !center.includeReceipts
                 ? "The newest 7 backups are kept."
                 : "The newest 7 backups are kept. Receipt photos make backups bigger.")
                .font(.tula(.footnote))
        }
    }

    private var photosKeptBySync: Bool {
        sync.isEnabled && sync.pause == .none && ReceiptSyncCenter.shared.isEnabled
    }

    // MARK: Sync

    @ViewBuilder
    private var syncSection: some View {
        Section {
            if !sync.canUse && !sync.isEnabled {
                Button("See Pro") { showingProPaywall = true }
            } else {
                Toggle("Sync across devices", isOn: Binding(get: { sync.isEnabled },
                                                            set: { $0 ? enableSync(join: nil) : sync.disable() }))
                if sync.isEnabled {
                    switch sync.pause {
                    case .plan:
                        Button { showingProPaywall = true } label: {
                            LabeledContent("Paused · part of Pro") { Text("See Pro") }
                        }
                    case .signedOut, .otherAccount:
                        LabeledContent("Paused") {
                            Text("Sign in with the account sync was turned on for").font(.tula(.caption))
                        }
                    case .service:
                        LabeledContent("Paused by Tula") { Text("Your data is safe").font(.tula(.caption)) }
                    case .none:
                        syncStatusRow
                    }
                }
            }
        } header: {
            Text("Sync across devices · Beta").font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text(sync.pause == .plan
                 ? "Your data stays here and in the cloud. Sync starts again when Pro is back."
                 : sync.canUse || sync.isEnabled
                 ? "Keeps Tula the same on your iPhone and Android phones, private items included. Uses your passphrase, so only your devices can read it."
                 : "Part of Pro. Keeps Tula the same on your iPhone and Android phones, encrypted end to end.")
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
                             ? "Synced \(last.formatted(.relative(presentation: .named))) · \(sync.unreadable) couldn't be read"
                             : "Synced \(last.formatted(.relative(presentation: .named)))")
                    }
                }
            }
            .disabled(sync.isSyncing)
        }
    }

    // MARK: Restore, export & restore

    private var canRestoreFromCloud: Bool {
        (center.availability == .ready || center.availability == .needsPlan) && !backups.isEmpty
    }

    private var moreSection: some View {
        Section {
            if canRestoreFromCloud {
                NavigationLink {
                    CloudRestoreView(onRestored: { dismiss() })
                } label: {
                    LabeledContent("Restore from backup") {
                        Text(backups.count == 1 ? "1 backup" : "\(backups.count) backups")
                    }
                }
            }
            NavigationLink {
                ExportRestoreView()
            } label: {
                Text("Export & restore")
            }
        } footer: {
            Text("Export a backup file, restore from a file, or use the copies saved on this phone.")
                .font(.tula(.footnote))
        }
    }

    // MARK: Actions

    private func reload() async {
        lastLocalBackup = BackupManager.lastAutoBackupDate
        guard center.availability == .ready || center.availability == .needsPlan else { return }
        backups = (try? await center.list()) ?? backups
    }

    private func backUpNow() {
        Haptics.tap()
        backupError = nil
        message = nil
        let cloud = usesCloud
        backupTask = Task {
            defer { backupTask = nil }
            do {
                if cloud {
                    try await center.backUpNow(container: context.container)
                    try Task.checkCancellation()
                    await reload()
                } else {
                    // Let the progress row draw before the local write, which runs on the main actor.
                    await Task.yield()
                    try BackupManager.autoBackupNow(context: context)
                    lastLocalBackup = BackupManager.lastAutoBackupDate
                }
                Haptics.success()
            } catch is CancellationError {
                // Cancelled from the progress row; nothing to report.
            } catch let error as URLError where error.code == .notConnectedToInternet || error.code == .networkConnectionLost {
                backupError = lastBackup.map {
                    "You're offline. Your backup from \($0.formatted(date: .abbreviated, time: .shortened)) is safe."
                } ?? "You're offline. Connect to the internet and try again."
                Haptics.error()
            } catch {
                backupError = "Couldn't back up. \(error.localizedDescription)"
                Haptics.error()
            }
        }
    }

    private func cancelBackup() {
        backupTask?.cancel()
        backupTask = nil
    }

    private func refreshPlan() {
        run("Checking your plan…") {
            await AppServices.shared.refreshEntitlements(force: true)
            await reload()
        }
    }

    private func enableSync(join: SyncJoinMode?) {
        guard let passphrase = center.storedPassphrase else {
            message = "Set a passphrase first: sync uses the same one."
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

// MARK: - Restore from backup

/// The cloud backups, newest first. Restoring is never gated by plan.
struct CloudRestoreView: View {
    var onRestored: () -> Void = {}
    @Environment(\.modelContext) private var context
    @State private var center = CloudBackupCenter.shared
    @State private var backups: [CloudBackupFile] = []
    @State private var restoreTarget: CloudBackupFile?
    @State private var restoreNeedsPassphrase = false
    @State private var restorePassphrase = ""
    @State private var deleteTarget: CloudBackupFile?
    @State private var restoreSuccess = false
    @State private var busyMessage: String?
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                ForEach(backups) { file in
                    Button {
                        restoreNeedsPassphrase = !center.hasPassphrase
                        restoreTarget = file
                    } label: {
                        LabeledContent(file.createdAt.formatted(date: .abbreviated, time: .shortened)) {
                            Text(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                        }
                        .foregroundStyle(.primary)
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { deleteTarget = file }
                    }
                }
            } footer: {
                Text("Restoring replaces everything on this iPhone. Backups made on Tula for Android restore here too.")
                    .font(.tula(.footnote))
            }
            if let message {
                Section { Text(message).font(.tula(.footnote)) }
            }
        }
        .navigationTitle("Restore from backup")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busyMessage != nil)
        .overlay {
            if let busyMessage {
                ProgressView(busyMessage)
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            }
        }
        .task { await reload() }
        .alert("Restore this backup?", isPresented: restoreBinding, presenting: restoreTarget) { file in
            if restoreNeedsPassphrase {
                SecureField("Passphrase", text: $restorePassphrase)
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
            Button("OK") { onRestored() }
        }
    }

    private var restoreBinding: Binding<Bool> {
        Binding(get: { restoreTarget != nil }, set: { if !$0 { restoreTarget = nil } })
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })
    }

    private func reload() async {
        do {
            backups = try await center.list()
        } catch {
            message = error.localizedDescription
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
struct ChangePassphraseSheet: View {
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
                    Text("New backups and sync use the new passphrase on every device. Backups made before now still need the old one. Nobody can reset it for you.")
                        .font(.tula(.footnote))
                }
            }
            .navigationTitle("Change passphrase")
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
