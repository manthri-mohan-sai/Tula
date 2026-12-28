import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Settings › Backup & sync. The screen itself is `CloudBackupView`; this gives it its own stack and Done.
struct BackupRestoreView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CloudBackupView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

/// Backup & sync › Export & restore: the copies saved on this phone, an encrypted backup file to keep anywhere,
/// restoring from a file, and the passphrase.
/// 1. Export: a passphrase (typed twice) encrypts the data into a .tulabackup file, shared with the share sheet.
/// 2. Restore: pick a file in Files (or a copy saved on this phone), type its passphrase, and it replaces the data.
struct ExportRestoreView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var center = CloudBackupCenter.shared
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
    @State private var phoneCopies: [BackupManager.AutoBackupFile] = []
    @State private var backupNowMessage: String?
    @State private var showingChangePassphrase = false
    @State private var passphraseMessage: String?
    @State private var showingDailyCopies = false

    @State private var isRestoring = false

    @State private var showingImportPicker = false
    /// Raw bytes of the picked backup file, read inside the picker callback while iOS's security-scoped access is
    /// still live; the URL alone fails later, after the user has typed the passphrase.
    @State private var importedFileData: Data?
    /// The picked file's name, shown in the passphrase prompt.
    @State private var importedFileName: String?
    @State private var showingPassphrasePrompt = false
    /// A copy saved on this phone: plain JSON, restored without a passphrase.
    @State private var importIsPlain = false
    @State private var restorePassphrase: String = ""
    @State private var restoreError: String?
    @State private var restoreSuccess: Bool = false

    private var isBusy: Bool { isExporting || isRestoring }
    private var busyMessage: String { isExporting ? "Creating backup…" : "Restoring…" }

    var body: some View {
        Form {
            phoneSection
            fileSection
        }
        .navigationTitle("Export & restore")
        .navigationDestination(isPresented: $showingDailyCopies) {
            DailyCopiesView(copies: phoneCopies) { copy in
                // Back to this screen first, where the restore confirmation lives.
                showingDailyCopies = false
                restorePhoneCopy(copy)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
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
        .onAppear { phoneCopies = BackupManager.recentAutoBackups() }
        .sheet(item: $exportShareItem) { item in
            ShareSheetView(data: item.data)
        }
        .sheet(isPresented: $showingExportPassphrase, onDismiss: clearPassphrases) {
            exportPassphraseSheet
        }
        .sheet(isPresented: $showingChangePassphrase) {
            ChangePassphraseSheet(minLength: CloudBackupView.minPassphrase) { current, new in
                Task {
                    do {
                        try await center.changePassphrase(current: current, to: new)
                        passphraseMessage = "Passphrase changed. Backups made before today still open with the old one."
                    } catch {
                        passphraseMessage = error.localizedDescription
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $showingImportPicker,
            allowedContentTypes: [.data],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result)
        }
        .alert("Restore this backup?", isPresented: $showingPassphrasePrompt) {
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
                Text("Everything here is replaced with \(importedFileName ?? "this copy").")
            } else if let name = importedFileName {
                Text("Everything here is replaced with \(name). Type the passphrase it was made with.")
            } else {
                Text("Everything here is replaced with the backup. Type the passphrase it was made with.")
            }
        }
        .alert("Backup restored", isPresented: $restoreSuccess) {
            Button("OK") { dismiss() }
        } message: {
            Text("Your data has been restored.")
        }
    }

    // MARK: - On this phone

    private var phoneSection: some View {
        Section {
            Button(action: backUpNow) {
                BackupRow(title: "Save a copy now", icon: "arrow.down.doc", tint: .tulaBrandFallback, isAction: true,
                          trailing: lastBackup.map { "Last: \($0.formatted(.relative(presentation: .named)))" } ?? "None yet")
            }
            if let message = backupNowMessage {
                errorRow(message)
            }
            Button { showingDailyCopies = true } label: {
                BackupRow(title: "Daily copies", icon: "clock.arrow.circlepath", tint: .teal,
                          trailing: "\(phoneCopies.count)", chevron: true)
            }
            Button {
                showingBackupFolderPicker = true
            } label: {
                BackupRow(title: "Save copies to", icon: "folder", tint: .blue,
                          trailing: customBackupFolderName ?? "Tula's folder", chevron: true)
            }
            // On the row, not the Form: the Form already hosts the restore file picker,
            // and two file importers on one view clash.
            .fileImporter(isPresented: $showingBackupFolderPicker, allowedContentTypes: [.folder]) { result in
                if case .success(let url) = result, BackupManager.setCustomBackupDirectory(url) {
                    customBackupFolderName = url.lastPathComponent
                    phoneCopies = BackupManager.recentAutoBackups()
                }
            }
            if customBackupFolderName != nil {
                Button {
                    BackupManager.clearCustomBackupDirectory()
                    customBackupFolderName = nil
                    phoneCopies = BackupManager.recentAutoBackups()
                } label: {
                    Text("Use Tula's folder").foregroundStyle(Color.tulaBrandFallback)
                }
            }
        } header: {
            Text("On this phone").font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text("A copy is saved every day; the last 7 are kept.")
                .font(.tula(.footnote))
        }
    }

    private func backUpNow() {
        Haptics.tap()
        do {
            try BackupManager.autoBackupNow(context: context)
            lastBackup = BackupManager.lastAutoBackupDate
            phoneCopies = BackupManager.recentAutoBackups()
            backupNowMessage = nil
            Haptics.success()
        } catch {
            backupNowMessage = "Couldn't save a copy. \(error.localizedDescription)"
            Haptics.error()
        }
    }

    private func restorePhoneCopy(_ copy: BackupManager.AutoBackupFile) {
        do {
            let bytes = try Data(contentsOf: copy.url)
            importedFileData = bytes
            importedFileName = copy.date.formatted(date: .abbreviated, time: .omitted) + "'s copy"
            importIsPlain = BackupManager.isPlainBackup(bytes)
            restorePassphrase = ""
            restoreError = nil
            showingPassphrasePrompt = true
        } catch {
            backupNowMessage = "Couldn't open that copy. \(error.localizedDescription)"
            Haptics.error()
        }
    }

    // MARK: - Backup file

    private var fileSection: some View {
        Section {
            Button {
                exportError = nil
                showingExportPassphrase = true
            } label: {
                BackupRow(title: "Export backup file", icon: "square.and.arrow.up", tint: .tulaBrandFallback, isAction: true)
            }
            .disabled(isExporting)
            if let error = exportError {
                errorRow(error)
            }
            Button {
                Haptics.tap()
                showingImportPicker = true
            } label: {
                BackupRow(title: "Restore from file…", icon: "doc", tint: .tulaBrandFallback, isAction: true)
            }
            if let error = restoreError {
                errorRow(error)
            }
            if center.hasPassphrase {
                Button { showingChangePassphrase = true } label: {
                    BackupRow(title: "Change passphrase", icon: "key", tint: .gray, chevron: true)
                }
                if let passphraseMessage {
                    Text(passphraseMessage).font(.tula(.footnote)).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Backup file").font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text(center.hasPassphrase
                 ? "An encrypted file you can keep anywhere. Android backups restore too. Nobody, not even Tula, can reset your passphrase."
                 : "An encrypted file you can keep anywhere. Android backups restore too.")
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
            restoreError = "Couldn't read that file. \(error.localizedDescription)"
            Haptics.error()
        }
    }

    private func attemptRestore() {
        guard let data = importedFileData else {
            restoreError = "The backup file is missing. Pick it again."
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


/// A row on Export & restore: an icon tile, then brand text for actions or primary text with a chevron for settings.
private struct BackupRow: View {
    let title: String
    let icon: String
    let tint: Color
    var isAction = false
    var trailing: String? = nil
    var chevron = false

    var body: some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint)
                    .frame(width: 28, height: 28)
                Image(systemName: icon)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(isAction ? Color.tulaBrandFallback : Color.primary)
            Spacer(minLength: Spacing.sm)
            if let trailing {
                Text(trailing)
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .monospacedDigit()
            }
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
    }
}

/// The daily copies kept on this phone, newest first, each with its own Restore.
private struct DailyCopiesView: View {
    let copies: [BackupManager.AutoBackupFile]
    let onRestore: (BackupManager.AutoBackupFile) -> Void

    var body: some View {
        Form {
            if copies.isEmpty {
                ContentUnavailableView("No copies yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Tula saves a copy here every day."))
            } else {
                Section {
                    ForEach(copies) { copy in
                        HStack(spacing: Spacing.md) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(copy.date.formatted(date: .abbreviated, time: .omitted))
                                    .foregroundStyle(.primary)
                                Text("\(copy.date.formatted(date: .omitted, time: .shortened)) · \(ByteCountFormatter.string(fromByteCount: copy.size, countStyle: .file))")
                                    .font(.tula(.footnote))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Spacer(minLength: Spacing.sm)
                            Button("Restore") {
                                Haptics.tap()
                                onRestore(copy)
                            }
                            .buttonStyle(.tulaLink)
                            .accessibilityLabel("Restore the copy from \(copy.date.formatted(date: .abbreviated, time: .shortened))")
                        }
                        .frame(minHeight: 56)
                    }
                } footer: {
                    Text("Restoring replaces everything in Tula with that day's copy. You'll be asked first.")
                        .font(.tula(.footnote))
                }
            }
        }
        .navigationTitle("Daily copies")
        .navigationBarTitleDisplayMode(.inline)
    }
}
