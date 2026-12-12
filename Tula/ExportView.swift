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

    /// PDF reports are Plus; CSV export is free on every plan.
    private var pdfLocked: Bool {
        selectedFormat == .pdf && !EntitlementsStore.shared.access(.pdfExport).isGranted
    }

    /// How many expenses fall into the currently-selected window — useful
    /// to set expectations before tapping Export (and to disable the
    /// button if the result would be empty).
    private var matchCount: Int {
        let window = selectedRange.interval()
        return allExpenses.filter { $0.date >= window.start && $0.date < window.end }.count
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
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.onBrand)
                            } else {
                                Label("Export & Share", systemImage: "square.and.arrow.up")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.onBrand)
                            }
                            Spacer()
                        }
                        .frame(minHeight: 44)
                        .background(matchCount > 0 ? Color.tulaBrandFallback : .gray)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(matchCount == 0 || isExporting)
                    .accessibilityValue(isExporting ? "Exporting" : "")
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                } footer: {
                    Text("CSV opens in Excel, Numbers, or any spreadsheet app. PDF is a paginated report you can save or print.")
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
                ShareSheet(items: [file.url])
            }
            .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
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

    /// `ExportManager.export` is main-actor isolated and takes SwiftData
    /// models, so the generation itself can't hop threads from here. We
    /// yield first so SwiftUI paints the in-progress state before the
    /// (potentially long) PDF render blocks the main actor.
    private func runExport() {
        Haptics.tap()
        isExporting = true
        AccessibilityNotification.Announcement("Exporting").post()

        Task {
            await Task.yield()
            do {
                let url = try ExportManager.export(
                    expenses: allExpenses,
                    range: selectedRange,
                    format: selectedFormat,
                    currencyCode: currencyCode
                )
                Haptics.success()
                exportedFile = ExportedFile(url: url)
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
    let url: URL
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
