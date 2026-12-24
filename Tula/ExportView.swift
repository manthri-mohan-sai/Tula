import SwiftUI
import SwiftData

/// Sheet for exporting expense data. User picks a date range and a
/// format (CSV / PDF), the file is generated, and a system share sheet
/// is presented so they can save it to Files, AirDrop, email, etc.
struct ExportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage("primaryCurrencyCode") private var currencyCode: String = "INR"

    @Query(sort: \Expense.date, order: .reverse) private var allExpenses: [Expense]

    @State private var selectedRange: ExportRange = .thisMonth
    @State private var selectedFormat: ExportFormat = .csv
    @State private var exportedFile: ExportedFile?
    @State private var errorMessage: String?
    @State private var isExporting = false
    @State private var showingPaywall = false
    @State private var proPaywallPlan: PlanTier = .plus

    // Privacy: private items are left out unless included explicitly (Pro,
    // confirmed, unlocked); any export can be sealed with a password.
    @State private var includePrivate = false
    @State private var showingIncludePrivateConfirm = false
    @State private var encrypt = false
    @State private var password = ""
    @State private var passwordConfirm = ""
    private let privacy = PrivacySession.shared

    private var exportableExpenses: [Expense] {
        ExportPrivacy.filter(allExpenses, includePrivate: includePrivate) { privacy.isPrivate($0) }
    }

    private var hasPrivateExpenses: Bool {
        allExpenses.contains { privacy.isPrivate($0) }
    }

    private var passwordProblem: String? {
        guard encrypt else { return nil }
        if password.count < EncryptedExport.minimumPasswordLength {
            return "Use at least \(EncryptedExport.minimumPasswordLength) characters."
        }
        if password != passwordConfirm { return "Passwords don't match." }
        return nil
    }

    /// PDF reports are Plus; CSV export is free on every plan.
    private var pdfLocked: Bool {
        selectedFormat == .pdf && !EntitlementsStore.shared.access(.pdfExport).isGranted
    }

    /// How many expenses fall into the currently-selected window — useful
    /// to set expectations before tapping Export (and to disable the
    /// button if the result would be empty).
    private var matchCount: Int {
        let window = selectedRange.interval()
        return exportableExpenses.filter { $0.date >= window.start && $0.date < window.end }.count
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Range") {
                    Picker("Range", selection: $selectedRange) {
                        ForEach(ExportRange.allCases) { range in
                            Text(range.displayName).tag(range)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                Section("Format") {
                    Picker("Format", selection: $selectedFormat) {
                        ForEach(ExportFormat.allCases) { fmt in
                            HStack {
                                Text(fmt.displayName)
                                if fmt == .pdf && !EntitlementsStore.shared.access(.pdfExport).isGranted {
                                    LockedPlanPill(plan: .plus)
                                }
                            }
                            .tag(fmt)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }

                privacySection

                Section {
                    HStack {
                        Text("Expenses to export")
                        Spacer()
                        Text("\(matchCount)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)

                    Button {
                        if pdfLocked {
                            proPaywallPlan = .plus
                            showingPaywall = true
                        } else {
                            runExport()
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if isExporting {
                                ProgressView().tint(Color.onBrand)
                            } else if pdfLocked {
                                Label("PDF reports are in Plus", systemImage: "lock.fill")
                                    .font(.tula(.body, weight: .semibold))
                                    .foregroundStyle(Color.onBrand)
                            } else {
                                Label("Export & Share", systemImage: "square.and.arrow.up")
                                    .font(.tula(.body, weight: .semibold))
                                    .foregroundStyle(Color.onBrand)
                            }
                            Spacer()
                        }
                        .frame(minHeight: 44)
                        .background(matchCount > 0 ? Color.tulaBrandFallback : .gray)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(matchCount == 0 || isExporting || passwordProblem != nil)
                    .accessibilityValue(isExporting ? "Exporting" : "")
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                } footer: {
                    Text("CSV opens in Excel, Numbers, or any spreadsheet app. PDF is a paginated report you can save or print.")
                        .font(.tula(.footnote))
                }
            }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $exportedFile) { file in
                ShareSheet(items: file.urls)
            }
            .paywallSheet(isPresented: $showingPaywall, highlight: proPaywallPlan)
            .alert("Include private items?", isPresented: $showingIncludePrivateConfirm) {
                Button("Include", role: .destructive) {
                    Task {
                        guard await privacy.requireUnlock(reason: "Unlock to include private items", fresh: true) else { return }
                        includePrivate = true
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Private expenses will be in the file, readable by anyone who opens it. Consider encrypting it with a password.")
            }
            .alert("Export failed", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                if let msg = errorMessage { Text(msg) }
            }
        }
    }

    // MARK: Privacy

    private var privacySection: some View {
        Section {
            if hasPrivateExpenses {
                Toggle(isOn: Binding(
                    get: { includePrivate },
                    set: { include in
                        if !include {
                            includePrivate = false
                        } else if PrivacyActions.canMarkPrivate {
                            showingIncludePrivateConfirm = true
                        } else {
                            proPaywallPlan = .pro
                            showingPaywall = true
                        }
                    }
                )) {
                    HStack {
                        Text("Include private items")
                        if !PrivacyActions.canMarkPrivate { LockedPlanPill(plan: .pro) }
                    }
                }
            }
            Toggle("Encrypt with a password", isOn: $encrypt)
            if encrypt {
                SecureField("Password", text: $password)
                    .textContentType(.newPassword)
                SecureField("Confirm password", text: $passwordConfirm)
                    .textContentType(.newPassword)
                if let passwordProblem, !password.isEmpty {
                    Text(passwordProblem)
                        .font(.tula(.footnote))
                        .foregroundStyle(.red)
                }
            }
        } header: {
            Text("Privacy")
                .font(.tula(.subheadline, weight: .medium))
        } footer: {
            Text(privacyFooter)
                .font(.tula(.footnote))
        }
    }

    private var privacyFooter: String {
        var lines: [String] = []
        if hasPrivateExpenses && !includePrivate {
            lines.append("Private expenses are left out.")
        }
        if encrypt {
            lines.append("Tula doesn't keep this password. If you forget it, the file can't be opened — not even by Tula.")
        } else {
            lines.append("Exporting asks for \(AppLockManager.biometricTypeName), your passcode or your Tula PIN.")
        }
        return lines.joined(separator: " ")
    }

    /// `ExportManager.export` is main-actor isolated and takes SwiftData
    /// models, so the generation itself can't hop threads from here. We
    /// yield first so SwiftUI paints the in-progress state before the
    /// (potentially long) PDF render blocks the main actor.
    private func runExport() {
        Haptics.tap()
        isExporting = true
        AccessibilityNotification.Announcement("Exporting").post()

        Task {
            guard await privacy.requireUnlock(reason: "Unlock to export your expenses") else {
                isExporting = false
                return
            }
            await Task.yield()
            do {
                let url = try ExportManager.export(
                    expenses: exportableExpenses,
                    range: selectedRange,
                    format: selectedFormat,
                    currencyCode: currencyCode,
                    privateLeftOut: hasPrivateExpenses && !includePrivate
                )
                let urls = try encrypt ? EncryptedExport.sealFile(at: url, password: password) : [url]
                password = ""
                passwordConfirm = ""
                Haptics.success()
                exportedFile = ExportedFile(urls: urls)
            } catch {
                Haptics.error()
                errorMessage = error.localizedDescription
            }
            isExporting = false
        }
    }
}

// MARK: - Exported file item

/// `Identifiable` wrapper so `.sheet(item:)` can drive the share sheet
/// without a retroactive conformance on `URL`.
struct ExportedFile: Identifiable {
    let id = UUID()
    let urls: [URL]

    init(url: URL) { urls = [url] }
    init(urls: [URL]) { self.urls = urls }

    var url: URL { urls[0] }
}

// MARK: - Share Sheet wrapper

/// SwiftUI wrapper around `UIActivityViewController`. Used to present
/// the system share sheet for the generated export file.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
