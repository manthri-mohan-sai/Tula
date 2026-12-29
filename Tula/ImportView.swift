import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Multi-step CSV import flow:
/// 1. Pick a file
/// 2. Detect format → if generic, map columns
/// 3. Preview parsed rows
/// 4. Import
/// 5. Show summary
struct ImportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    /// Pushed onto another stack (Settings): no stack of its own, and the system back replaces Done.
    private let pushed: Bool

    init(pushed: Bool = false) { self.pushed = pushed }
    @PrimaryCurrency private var currencyCode

    @Query private var categories: [Category]
    @Query private var accounts: [Account]
    @Query private var existingExpenses: [Expense]

    @State private var step: ImportStep = .pickFile
    @State private var showingFilePicker = true
    @State private var csvContent: String = ""
    @State private var format: ImportManager.CSVFormat = .generic
    @State private var headers: [String] = []
    @State private var mapping = ImportManager.ColumnMapping()
    @State private var parsedRows: [ImportManager.ParsedRow] = []
    @State private var importResult: ImportManager.ImportResult?
    @State private var isImporting = false
    @State private var errorMessage: String?

    @ScaledMetric(relativeTo: .largeTitle) private var heroDiameter: CGFloat = 72

    enum ImportStep {
        case pickFile
        case mapColumns
        case preview
        case importing
        case summary
    }

    var body: some View {
        StackUnlessPushed(pushed: pushed) {
            Group {
                switch step {
                case .pickFile:
                    pickFilePlaceholder
                case .mapColumns:
                    columnMappingView
                case .preview:
                    previewView
                case .importing:
                    importingView
                case .summary:
                    summaryView
                }
            }
            .navigationTitle("Import CSV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !pushed {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                if step == .preview && format == .generic {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            step = .mapColumns
                        } label: {
                            Label("Back to column mapping", systemImage: "chevron.backward")
                                .labelStyle(.titleAndIcon)
                        }
                    }
                }
                if step == .preview {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Import") {
                            performImport()
                        }
                        .fontWeight(.semibold)
                        .disabled(nonDuplicateCount == 0)
                    }
                }
                if step == .mapColumns {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Next") {
                            parseGenericWithMapping()
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
            .alert("Couldn't import", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                if let errorMessage { Text(errorMessage) }
            }
        }
        .fileImporter(
            isPresented: $showingFilePicker,
            allowedContentTypes: [UTType.commaSeparatedText, UTType.plainText],
            allowsMultipleSelection: false
        ) { result in
            handleFileSelection(result)
        }
    }

    // MARK: - Non-duplicate count

    private var nonDuplicateCount: Int {
        parsedRows.filter { !$0.isDuplicate }.count
    }

    private var duplicateCount: Int {
        parsedRows.filter { $0.isDuplicate }.count
    }

    // MARK: - Pick File Placeholder

    /// Landing state when the picker is dismissed without a usable file
    /// (cancelled, unreadable, or a failed parse). Lets the user retry
    /// instead of being bounced out of the sheet.
    private var pickFilePlaceholder: some View {
        ScrollView {
            VStack(spacing: Spacing.lg) {
                ZStack {
                    Circle()
                        .fill(Color.indigo.opacity(0.12))
                        .frame(width: heroDiameter, height: heroDiameter)
                    Image(systemName: "square.and.arrow.down.fill")
                        .font(.tula(.largeTitle))
                        .foregroundStyle(.indigo)
                }
                .accessibilityHidden(true)
                .padding(.top, Spacing.xxxl)

                Text("Select a CSV file")
                    .font(.tula(.headline))
                    .accessibilityAddTraits(.isHeader)
                Text("Choose a Tula export or any CSV with expense data.")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Spacing.xxl)

                Button {
                    showingFilePicker = true
                } label: {
                    Text("Choose File")
                        .font(.tula(.headline))
                        .foregroundStyle(.white)
                        .padding(.horizontal, Spacing.xxl)
                        .frame(minHeight: 44)
                        .background(Color.indigo, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - Column Mapping

    private var columnMappingView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Map your columns")
                        .font(.tula(.title3, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Tell us which columns contain which data. Date and Amount are required.")
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, Spacing.lg)

                VStack(spacing: Spacing.md) {
                    mappingPicker(label: "Date", icon: "calendar", selection: Binding(
                        get: { mapping.dateCol },
                        set: { mapping.dateCol = $0 }
                    ))
                    mappingPicker(label: "Amount", icon: "number", selection: Binding(
                        get: { mapping.amountCol },
                        set: { mapping.amountCol = $0 }
                    ))
                    optionalMappingPicker(label: "Merchant", icon: "building.2", selection: Binding(
                        get: { mapping.merchantCol },
                        set: { mapping.merchantCol = $0 }
                    ))
                    optionalMappingPicker(label: "Category", icon: "tag", selection: Binding(
                        get: { mapping.categoryCol },
                        set: { mapping.categoryCol = $0 }
                    ))
                    optionalMappingPicker(label: "Account", icon: "creditcard", selection: Binding(
                        get: { mapping.accountCol },
                        set: { mapping.accountCol = $0 }
                    ))
                    optionalMappingPicker(label: "Note", icon: "note.text", selection: Binding(
                        get: { mapping.noteCol },
                        set: { mapping.noteCol = $0 }
                    ))
                }
                .padding(.horizontal, Spacing.lg)
            }
            .padding(.top, Spacing.lg)
            .padding(.bottom, Spacing.xxxl)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    /// Label + picker side by side when there's room; stacked when the
    /// label grows at accessibility sizes. No fixed label width.
    private func mappingRow<Content: View>(label: String, icon: String, @ViewBuilder picker: () -> Content) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Label(label, systemImage: icon)
                    .font(.tula(.subheadline, weight: .medium))
                    .layoutPriority(1)
                Spacer(minLength: Spacing.md)
                picker()
            }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Label(label, systemImage: icon)
                    .font(.tula(.subheadline, weight: .medium))
                HStack {
                    Spacer(minLength: 0)
                    picker()
                }
            }
        }
        .padding(Spacing.md)
        .frame(minHeight: 44)
        .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous))
    }

    private func mappingPicker(label: String, icon: String, selection: Binding<Int>) -> some View {
        mappingRow(label: label, icon: icon) {
            Picker(label, selection: selection) {
                ForEach(headers.indices, id: \.self) { i in
                    Text(headers[i]).tag(i)
                }
            }
            .labelsHidden()
            .accessibilityLabel(label)
        }
    }

    private func optionalMappingPicker(label: String, icon: String, selection: Binding<Int?>) -> some View {
        mappingRow(label: label, icon: icon) {
            Picker(label, selection: selection) {
                Text("None").tag(nil as Int?)
                ForEach(headers.indices, id: \.self) { i in
                    Text(headers[i]).tag(i as Int?)
                }
            }
            .labelsHidden()
            .accessibilityLabel(label)
        }
    }

    // MARK: - Preview

    private var previewView: some View {
        VStack(spacing: 0) {
            // Stats bar
            WrapLayout(spacing: Spacing.sm, alignment: .leading) {
                statPill(
                    count: nonDuplicateCount,
                    label: "to import",
                    icon: "checkmark.circle.fill",
                    color: .green
                )
                if duplicateCount > 0 {
                    statPill(
                        count: duplicateCount,
                        label: "duplicates",
                        icon: "doc.on.doc.fill",
                        color: .orange
                    )
                }
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.md)

            Divider()

            ScrollView {
                LazyVStack(spacing: Spacing.sm) {
                    ForEach(parsedRows) { row in
                        importRowView(row)
                    }
                }
                .padding(.horizontal, Spacing.lg)
                .padding(.vertical, Spacing.md)
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    /// Count in `.primary`, status colour only on the glyph.
    private func statPill(count: Int, label: String, icon: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.tula(.caption))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text("\(count)")
                .font(.tula(.subheadline, weight: .bold))
                .foregroundStyle(.primary)
            Text(label)
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.xs)
        .frame(minHeight: 32)
        .background(color.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private func importRowView(_ row: ImportManager.ParsedRow) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.merchant ?? "Unknown")
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(row.isDuplicate ? .secondary : .primary)
                HStack(spacing: 6) {
                    if let cat = row.categoryName {
                        Text(cat)
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                    }
                    Text(row.date, style: .date)
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Currency.format(row.amount, code: currencyCode, showDecimals: true))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(row.isDuplicate ? .secondary : .primary)
                if row.isDuplicate {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.on.doc.fill")
                            .font(.tula(.caption2))
                            .foregroundStyle(.orange)
                        Text("Duplicate")
                            .font(.tula(.caption2, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(Spacing.md)
        .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityValue(row.isDuplicate ? "Duplicate, will be skipped" : "")
    }

    // MARK: - Importing

    private var importingView: some View {
        VStack(spacing: Spacing.lg) {
            Spacer()
            ProgressView()
                .controlSize(.large)
            Text("Importing expenses…")
                .font(.tula(.headline))
            Text("^[\(nonDuplicateCount) expense](inflect: true)")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
            Spacer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    // MARK: - Summary

    private var summaryView: some View {
        ScrollView {
            VStack(spacing: Spacing.xl) {
                ZStack {
                    Circle()
                        .fill(Color.green.opacity(0.12))
                        .frame(width: heroDiameter, height: heroDiameter)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.tula(.largeTitle))
                        .foregroundStyle(.green)
                }
                .accessibilityHidden(true)
                .padding(.top, Spacing.xxxl)

                VStack(spacing: Spacing.xs) {
                    Text("Import Complete")
                        .font(.tula(.title2, weight: .bold))
                        .accessibilityAddTraits(.isHeader)

                    if let result = importResult {
                        VStack(spacing: 4) {
                            Text("^[\(result.imported) expense](inflect: true) imported")
                                .font(.tula(.subheadline))
                                .foregroundStyle(.secondary)
                            if result.skipped > 0 {
                                summaryLine(
                                    icon: "doc.on.doc.fill",
                                    color: .orange,
                                    text: Text("^[\(result.skipped) duplicate](inflect: true) skipped")
                                )
                            }
                            if result.errors > 0 {
                                summaryLine(
                                    icon: "exclamationmark.triangle.fill",
                                    color: .red,
                                    text: Text("^[\(result.errors) error](inflect: true)")
                                )
                            }
                        }
                    }
                }

                Button {
                    Haptics.tap()
                    dismiss()
                } label: {
                    Text("Done")
                        .font(.tula(.headline))
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .padding(.vertical, Spacing.xs)
                        .background(Color.tulaBrandFallback, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, Spacing.xl)
            }
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func summaryLine(icon: String, color: Color, text: Text) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.tula(.caption2))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            text
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    /// Every failure surfaces an alert and leaves the user on the
    /// "Select a CSV file" page so they can try another file. Only a
    /// clean cancel (no URL) closes the sheet.
    private func handleFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                dismiss()
                return
            }

            guard url.startAccessingSecurityScopedResource() else {
                fail("Tula wasn't allowed to read that file. Try picking it again, or copy it into the Files app first.")
                return
            }
            defer { url.stopAccessingSecurityScopedResource() }

            do {
                csvContent = try String(contentsOf: url, encoding: .utf8)
            } catch {
                fail("The file couldn't be read as text. Make sure it's a UTF-8 CSV. (\(error.localizedDescription))")
                return
            }

            format = ImportManager.detectFormat(csvContent)

            switch format {
            case .tulaExport:
                parsedRows = ImportManager.parseTulaFormat(csvContent)
                ImportManager.markDuplicates(&parsedRows, existing: PrivacySession.shared.visible(existingExpenses))
                step = .preview
            case .generic:
                headers = ImportManager.readHeaders(csvContent)
                if headers.count >= 2 {
                    // Auto-detect common column names
                    autoDetectMapping()
                    step = .mapColumns
                } else {
                    fail("That CSV needs at least two columns (a date and an amount). Check the file's header row and try again.")
                }
            }

        case .failure(let error):
            fail(error.localizedDescription)
        }
    }

    private func fail(_ message: String) {
        csvContent = ""
        step = .pickFile
        errorMessage = message
        Haptics.error()
    }

    private func autoDetectMapping() {
        let lower = headers.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }

        for (i, h) in lower.enumerated() {
            if h.contains("date") { mapping.dateCol = i }
            if h.contains("amount") || h.contains("sum") || h.contains("total") { mapping.amountCol = i }
            if h.contains("merchant") || h.contains("payee") || h.contains("description") { mapping.merchantCol = i }
            if h.contains("category") || h.contains("type") { mapping.categoryCol = i }
            if h.contains("account") { mapping.accountCol = i }
            if h.contains("note") || h.contains("memo") || h.contains("comment") { mapping.noteCol = i }
        }
    }

    private func parseGenericWithMapping() {
        parsedRows = ImportManager.parseGeneric(csvContent, mapping: mapping)
        ImportManager.markDuplicates(&parsedRows, existing: PrivacySession.shared.visible(existingExpenses))
        if parsedRows.isEmpty {
            errorMessage = "No rows could be parsed with that mapping. Check that the Date and Amount columns are right."
            Haptics.warning()
            return
        }
        step = .preview
    }

    private func performImport() {
        step = .importing
        isImporting = true
        AccessibilityNotification.Announcement("Importing expenses").post()

        Task {
            // Yield so the importing state paints before the commit blocks.
            await Task.yield()
            let result = ImportManager.commit(
                rows: parsedRows,
                into: context,
                categories: categories,
                accounts: accounts
            )

            importResult = result
            isImporting = false
            step = .summary
            Haptics.success()
        }
    }
}
