import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Encrypted backup and restore UI. Two flows:
/// 1. Export: user taps Create, types and confirms a passphrase in a sheet,
///    the database is serialized + AES-GCM encrypted into a .tulabackup
///    file, then surfaced via the share sheet.
/// 2. Restore: user picks a .tulabackup file, types the passphrase, the
///    backup is decrypted and replaces the current database.
struct BackupRestoreView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var passphrase: String = ""
    @State private var confirmPassphrase: String = ""

    @State private var isExporting = false
    @State private var includeAttachments = true
    @State private var exportShareItem: ExportShareItem?
    @State private var exportError: String?
    @State private var showingExportPassphrase = false
    @State private var showingBackupFolderPicker = false
    @State private var customBackupFolderName: String? = BackupManager.customBackupDirectoryName
    @State private var lastBackup: Date? = BackupManager.lastAutoBackupDate
    @State private var backupNowMessage: String?

    @State private var isRestoring = false

    @State private var showingImportPicker = false
    /// Raw bytes of the picked backup file. We read these *inside* the
    /// file picker callback while iOS's security-scoped access is
    /// still live — storing just the URL fails on the subsequent
    /// `Data(contentsOf:)` because the scoped access ends with the
    /// callback's defer block, before the user has typed the passphrase.
    @State private var importedFileData: Data?
    /// Original filename for the picked backup — purely for display
    /// in the passphrase prompt so the user knows which file they're
    /// about to restore from.
    @State private var importedFileName: String?
    @State private var showingPassphrasePrompt = false
    /// An auto-backup: plain JSON, restored without a passphrase.
    @State private var importIsPlain = false
    @State private var restorePassphrase: String = ""
    @State private var restoreError: String?
    @State private var showingRestoreConfirm = false
    @State private var restoreSuccess: Bool = false

    private var isBusy: Bool { isExporting || isRestoring }
    private var busyMessage: String { isExporting ? "Creating backup…" : "Restoring…" }

    var body: some View {
        NavigationStack {
            Form {
                statusSection
                cloudSection
                fileSection
                autoBackupSection

                Section {} footer: {
                    Text("Backup files are encrypted with AES-256 and your passphrase. Forget it and the file can't be opened, not even by Tula.")
                        .font(.tula(.footnote))
                }
            }
            .navigationTitle("Backup & Restore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .disabled(isBusy)
            .overlay {
                if isBusy {
                    ZStack {
                        Color(.systemBackground).opacity(0.6)
                            .ignoresSafeArea()
                        VStack(spacing: 12) {
                            ProgressView()
                                .controlSize(.large)
                            Text(busyMessage)
                                .font(.tula(.subheadline, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        .padding(24)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(busyMessage)
                        .accessibilityAddTraits(.updatesFrequently)
                    }
                }
            }
            .onChange(of: isBusy) { _, busy in
                if busy {
                    AccessibilityNotification.Announcement(busyMessage).post()
                }
            }
            .sheet(item: $exportShareItem) { item in
                ShareSheetView(data: item.data)
            }
            .sheet(isPresented: $showingExportPassphrase, onDismiss: clearPassphrases) {
                exportPassphraseSheet
            }
            .fileImporter(
                isPresented: $showingImportPicker,
                allowedContentTypes: [.data],
                allowsMultipleSelection: false
            ) { result in
                handleFileImport(result)
            }
            .alert("Restore Backup", isPresented: $showingPassphrasePrompt) {
                if !importIsPlain {
                    SecureField("Passphrase", text: $restorePassphrase)
                        .textContentType(.password)
                }
                Button("Restore", role: .destructive) { attemptRestore() }
                Button("Cancel", role: .cancel) {
                    restorePassphrase = ""
                    importedFileData = nil
                    importedFileName = nil
                }
            } message: {
                if importIsPlain {
                    Text("Restoring from \(importedFileName ?? "this auto-backup"). This will replace all current data.")
                } else if let name = importedFileName {
                    Text("Restoring from \(name). This will replace all current data. Type the passphrase used when creating the backup.")
                } else {
                    Text("This will replace all current data with the backup. Type the passphrase used when creating the backup.")
                }
            }
            .alert("Backup restored", isPresented: $restoreSuccess) {
                Button("OK") { dismiss() }
            } message: {
                Text("Your data has been restored.")
            }
        }
    }

    // MARK: - Status

    /// Where things stand: when the last backup ran, where it went, and a
    /// way to run one now.
    private var statusSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(alignment: .top, spacing: Spacing.md) {
                    Image(systemName: backedUpRecently ? "checkmark.shield.fill" : "clock.arrow.circlepath")
                        .font(.tula(.title3, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(backedUpRecently ? Color.green : Color.orange, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusTitle)
                            .font(.tula(.headline))
                        Text("Daily on this phone · last 7 kept · \(customBackupFolderName ?? "Tula's folder")")
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                    }
                }
                Button {
                    backUpNow()
                } label: {
                    Label("Back up now", systemImage: "arrow.clockwise")
                        .font(.tula(.subheadline, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(Color.tulaBrandFallback)
                if let message = backupNowMessage {
                    Text(message)
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, Spacing.xs)
        }
    }

    private var backedUpRecently: Bool {
        guard let lastBackup else { return false }
        return Date.now.timeIntervalSince(lastBackup) < 2 * 24 * 3600
    }

    private var statusTitle: String {
        guard let lastBackup else { return "No backup yet" }
        return "Backed up \(lastBackup.formatted(.relative(presentation: .named)))"
    }

    private func backUpNow() {
        Haptics.tap()
        do {
            try BackupManager.autoBackupNow(context: context)
            lastBackup = BackupManager.lastAutoBackupDate
            backupNowMessage = nil
            Haptics.success()
        } catch {
            backupNowMessage = "Couldn't back up: \(error.localizedDescription)"
            Haptics.error()
        }
    }

    // MARK: - Cloud

    private var cloudSection: some View {
        Section {
            NavigationLink {
                CloudBackupView()
            } label: {
                rowLabel("Cloud Backup", subtitle: "Encrypted, restore on any iPhone or Android phone",
                         icon: "icloud.and.arrow.up.fill", color: .blue)
            }
        }
    }

    // MARK: - Backup file

    private var fileSection: some View {
        Section {
            Button {
                exportError = nil
                showingExportPassphrase = true
            } label: {
                rowLabel("Create Encrypted Backup", subtitle: "A passphrase-protected file you can keep anywhere",
                         icon: "arrow.up.doc.fill", color: Color.tulaBrandFallback)
            }
            .buttonStyle(.plain)
            .disabled(isExporting)
            if let error = exportError {
                errorRow(error)
            }

            Button {
                Haptics.tap()
                showingImportPicker = true
            } label: {
                rowLabel("Restore from a File", subtitle: "Replaces everything in Tula with the backup",
                         icon: "arrow.down.doc.fill", color: .orange)
            }
            .buttonStyle(.plain)
            if let error = restoreError {
                errorRow(error)
            }
        } header: {
            Text("Backup file")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text("Backups from Tula on Android work too. Make a fresh backup before restoring if you want to keep what's here now.")
                .font(.tula(.footnote))
        }
    }

    // MARK: - Auto-backup

    private var autoBackupSection: some View {
        Section {
            Button {
                showingBackupFolderPicker = true
            } label: {
                HStack {
                    rowLabel("Auto-Backup Location", subtitle: nil, icon: "folder.fill", color: .gray)
                    Text(customBackupFolderName ?? "Default")
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            // On the row, not the Form: the Form already hosts the restore file picker,
            // and two file importers on one view clash.
            .fileImporter(isPresented: $showingBackupFolderPicker, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result, BackupManager.setCustomBackupDirectory(url) {
                    customBackupFolderName = url.lastPathComponent
                }
            }
            if customBackupFolderName != nil {
                Button {
                    BackupManager.clearCustomBackupDirectory()
                    customBackupFolderName = nil
                } label: {
                    rowLabel("Use Default Location", subtitle: nil, icon: "arrow.counterclockwise", color: .red)
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Auto-backup")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text("Auto-backups stay on this phone, or in the folder you pick, unless you share them.")
                .font(.tula(.footnote))
        }
    }

    // MARK: - Export passphrase

    /// Asks for the backup passphrase twice, and whether to include photos,
    /// before exporting.
    private var exportPassphraseSheet: some View {
        NavigationStack {
            Form {
                Section {
                    // `.password` rather than `.newPassword`: this is an app-level
                    // backup passphrase, not an account credential, so the system
                    // strong-password suggestion UI is noise here.
                    SecureField("Passphrase", text: $passphrase)
                        .textContentType(.password)
                    SecureField("Confirm passphrase", text: $confirmPassphrase)
                        .textContentType(.password)
                        .onSubmit { if canExport { startExport() } }
                    if let hint = validationHint {
                        HStack(spacing: 6) {
                            Image(systemName: "info.circle")
                                .font(.tula(.caption))
                                .accessibilityHidden(true)
                            Text(hint)
                                .font(.tula(.caption))
                        }
                        .foregroundStyle(.secondary)
                        .accessibilityElement(children: .combine)
                    }
                } footer: {
                    Text("At least 6 characters. If you forget it, this backup can't be opened, not even by Tula.")
                        .font(.tula(.footnote))
                }
                Section {
                    Toggle(isOn: $includeAttachments) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Include receipt photos")
                            Text("Larger file")
                                .font(.tula(.caption))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Set a passphrase")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingExportPassphrase = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { startExport() }
                        .fontWeight(.semibold)
                        .disabled(!canExport)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Icon tile, title and optional subtitle, as on the Settings rows.
    private func rowLabel(_ title: String, subtitle: String?, icon: String, color: Color) -> some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: icon)
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.tula(.body))
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .frame(minHeight: 44)
    }

    private func startExport() {
        guard canExport else { return }
        showingExportPassphrase = false
        runExport()
    }

    private func clearPassphrases() {
        // Keep them only while the export that uses them is running.
        if !isExporting {
            passphrase = ""
            confirmPassphrase = ""
        }
    }

    private var canExport: Bool {
        passphrase.count >= 6 && passphrase == confirmPassphrase
    }

    /// Why Create is disabled, or nil when it's ready. Empty fields show no
    /// hint; the placeholders explain themselves.
    private var validationHint: String? {
        if passphrase.isEmpty && confirmPassphrase.isEmpty {
            return nil
        }
        if passphrase.count < 6 {
            return "Passphrase needs at least 6 characters."
        }
        if confirmPassphrase.isEmpty {
            return "Confirm your passphrase."
        }
        if passphrase != confirmPassphrase {
            return "Passphrases don't match."
        }
        return nil
    }

    /// Error text stays `.primary` for legibility; the red lives on the
    /// glyph so the state is still conveyed by colour *and* icon.
    private func errorRow(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.tula(.caption))
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text(message)
                .font(.tula(.caption))
                .foregroundStyle(.primary)
        }
        .accessibilityElement(children: .combine)
    }

    private func runExport() {
        isExporting = true
        Task {
            // A backup is a full, passphrase-encrypted copy (private items
            // and the vault included, so a restore loses nothing); it still
            // needs the same unlock as any export.
            guard await PrivacySession.shared.requireUnlock(reason: "Unlock to create a backup") else {
                passphrase = ""
                confirmPassphrase = ""
                isExporting = false
                return
            }
            // Yield so SwiftUI renders the loading overlay before blocking work.
            await Task.yield()
            do {
                let data = try BackupManager.exportBackup(from: context, passphrase: passphrase, includeAttachments: includeAttachments)
                exportError = nil
                Haptics.success()
                exportShareItem = ExportShareItem(data: data)
            } catch {
                exportError = error.localizedDescription
                Haptics.error()
            }
            passphrase = ""
            confirmPassphrase = ""
            isExporting = false
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }

        // Read the file's bytes IMMEDIATELY while iOS's scoped access
        // is live. Storing just the URL would fail on the later
        // `Data(contentsOf:)` because access ends with this function's
        // defer block — before the user types the passphrase.
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }

        do {
            let bytes = try Data(contentsOf: url)
            importedFileData = bytes
            importedFileName = url.lastPathComponent
            importIsPlain = BackupManager.isPlainBackup(bytes)
            restorePassphrase = ""
            restoreError = nil
            showingPassphrasePrompt = true
        } catch {
            restoreError = "Couldn't read the file: \(error.localizedDescription)"
            Haptics.error()
        }
    }

    private func attemptRestore() {
        guard let data = importedFileData else {
            restoreError = "Backup file is missing — try selecting it again."
            return
        }
        isRestoring = true
        let pw = restorePassphrase
        restorePassphrase = ""
        Task {
            // Yield so SwiftUI renders the loading overlay before blocking work.
            await Task.yield()
            do {
                try BackupManager.importBackup(data, into: context, passphrase: pw)
                Haptics.success()
                restoreSuccess = true
            } catch let error as BackupError {
                restoreError = error.errorDescription
                Haptics.error()
            } catch {
                restoreError = error.localizedDescription
                Haptics.error()
            }
            isRestoring = false
        }
    }
}

// MARK: - Export Share Item

/// Identifiable wrapper so `.sheet(item:)` can tie the share sheet's
/// lifecycle to the data's existence — no race between a Bool flag
/// and the Data arriving.
struct ExportShareItem: Identifiable {
    let id = UUID()
    let data: Data
}

// MARK: - Share Sheet

private struct ShareSheetView: UIViewControllerRepresentable {
    let data: Data

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tula-backup-\(Int(Date.now.timeIntervalSince1970)).tulabackup")
        try? data.write(to: tempURL)
        return UIActivityViewController(activityItems: [tempURL], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
