import SwiftUI
import SwiftData
import UniformTypeIdentifiers

/// Imports expenses from an Excel file, a CSV or a Tula export:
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
    /// One for a CSV, or each sheet of a workbook.
    @State private var sheets: [ExcelReader.Sheet] = []
    @State private var sheet = 0
    /// The chosen sheet from its header row down.
    @State private var table: [[String]] = []
    @State private var isReading = false
    @State private var format: ImportManager.Format = .generic
    /// Rows left out, so nothing goes missing without a word.
    @State private var unreadable = 0
    @State private var notSpending = 0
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
            // The mapping and preview steps are lists; the others are centred single messages.
            .tulaSettingsList("Import")
            .toolbar {
                if !pushed {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                if step == .preview, format == .generic || sheets.count > 1 {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            step = .mapColumns
                        } label: {
                            Label("Columns", systemImage: "chevron.backward")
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
                        .disabled(isReading || mapping.dateCol == nil || mapping.amountCol == nil)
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
            allowedContentTypes: Self.fileTypes,
            allowsMultipleSelection: false
        ) { result in
            handleFileSelection(result)
        }
    }

    private static let fileTypes: [UTType] = [.commaSeparatedText, .tabSeparatedText, .plainText]
        + ["org.openxmlformats.spreadsheetml.sheet", "org.openxmlformats.spreadsheetml.sheet.macroenabled", "com.microsoft.excel.xls"].compactMap { UTType($0) }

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

                Text("Select a File")
                    .font(.tula(.headline))
                    .accessibilityAddTraits(.isHeader)
                Text("An Excel file (.xlsx), a CSV or a Tula export. Bank statements work too.")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Spacing.xxl)

                if isReading {
                    ProgressView("Reading the file…").font(.tula(.subheadline))
                } else {
                    SettingsPrimaryButton(title: "Choose File") {
                        showingFilePicker = true
                    }
                    .settingsHorizontalMargin()
                }
            }
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - Column Mapping

    private var columnMappingView: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Choose the Columns")
                        .font(.tula(.title3, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Date and amount are needed. The rest is optional.")
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, SettingsMetrics.rowHorizontal)
                .clearSettingsRow()
            }

            if sheets.count > 1 {
                Section {
                    mappingRow(label: "Sheet", icon: "tablecells") {
                        Picker("Sheet", selection: Binding(get: { sheet }, set: { openSheet($0) })) {
                            ForEach(sheets.indices, id: \.self) { Text(sheets[$0].name).tag($0) }
                        }
                        .labelsHidden()
                        .accessibilityLabel("Sheet")
                    }
                } footer: {
                    Text("One sheet at a time. Import again for another.").font(.tula(.footnote))
                }
            }

            Section {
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
            } header: {
                SettingsHeader("Columns")
            }
        }
        .disabled(isReading)
        .overlay { if isReading { ProgressView().controlSize(.large) } }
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
        .frame(minHeight: SettingsMetrics.rowMinHeight)
    }

    private func mappingPicker(label: String, icon: String, selection: Binding<Int?>) -> some View {
        mappingRow(label: label, icon: icon) {
            Picker(label, selection: selection) {
                if selection.wrappedValue == nil { Text("Choose").tag(nil as Int?) }
                ForEach(headers.indices, id: \.self) { i in
                    Text(headers[i]).tag(i as Int?)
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
        List {
            Section {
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
                    if unreadable > 0 {
                        statPill(count: unreadable, label: "not readable", icon: "exclamationmark.triangle.fill", color: .red)
                    }
                    if notSpending > 0 {
                        statPill(count: notSpending, label: "not spending", icon: "minus.circle.fill", color: .gray)
                    }
                }
                .padding(.horizontal, SettingsMetrics.rowHorizontal)
                .clearSettingsRow()
            } footer: {
                if !previewNotes.isEmpty { Text(previewNotes.joined(separator: "\n")).font(.tula(.footnote)) }
            }

            Section {
                ForEach(parsedRows) { row in
                    importRowView(row)
                }
            } header: {
                SettingsHeader("Expenses")
            }
        }
    }

    private var previewNotes: [String] {
        var notes: [String] = []
        if unreadable > 0 { notes.append("Not readable: the date or the amount is missing or unclear.") }
        if notSpending > 0 { notes.append("Not spending: no amount, money coming in, or a transfer.") }
        if let names = missing(parsedRows.compactMap(\.categoryName), from: categories.map(\.name)) {
            notes.append("Not a category in Tula: \(names). These come in without one.")
        }
        if let names = missing(parsedRows.compactMap(\.accountName), from: accounts.map(\.name)) {
            notes.append("Not an account in Tula: \(names). These come in without one.")
        }
        return notes
    }

    private func missing(_ names: [String], from known: [String]) -> String? {
        let known = Set(known.map { $0.lowercased() }), missing = Set(names).filter { !known.contains($0.lowercased()) }.sorted()
        guard !missing.isEmpty else { return nil }
        return missing.prefix(3).joined(separator: ", ") + (missing.count > 3 ? " and \(missing.count - 3) more" : "")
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
                            if unreadable > 0 {
                                summaryLine(
                                    icon: "exclamationmark.triangle.fill",
                                    color: .red,
                                    text: Text("^[\(unreadable) row](inflect: true) couldn't be read")
                                )
                            }
                            if notSpending > 0 {
                                summaryLine(
                                    icon: "minus.circle.fill",
                                    color: .gray,
                                    text: Text("^[\(notSpending) row](inflect: true) not spending")
                                )
                            }
                        }
                    }
                }

                SettingsPrimaryButton(title: "Done") {
                    Haptics.tap()
                    dismiss()
                }
                .settingsHorizontalMargin()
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
    /// "Select a File" page so they can try another file. Only a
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
                read(try Data(contentsOf: url), named: url.deletingPathExtension().lastPathComponent)
            } catch {
                fail("Tula couldn't open that file. (\(error.localizedDescription))")
            }

        case .failure(let error):
            fail(error.localizedDescription)
        }
    }

    /// Off the main thread: a year of bank statements takes a moment.
    private func read(_ data: Data, named name: String) {
        isReading = true
        Task {
            let result = await Task.detached { Result { try Self.sheets(in: data, named: name) } }.value
            isReading = false
            switch result {
            case .success(let found) where found.isEmpty: fail("There is nothing in that file.")
            case .success(let found):
                sheets = found
                openSheet(found.firstIndex { ImportTable.headerRow($0.rows) != nil } ?? 0)
            case .failure(let error): fail(error.localizedDescription)
            }
        }
    }

    /// By what is in the file: an Excel file can carry any name.
    nonisolated private static func sheets(in data: Data, named name: String) throws -> [ExcelReader.Sheet] {
        if data.starts(with: [0x50, 0x4B]) || data.starts(with: [0xD0, 0xCF]) { return try ExcelReader.sheets(in: data) }
        // Excel's own text files are UTF-16 or, from older versions, Windows text.
        let isUTF16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let text = isUTF16 ? String(data: data, encoding: .utf16) : String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
        let rows = ImportTable.rows(fromCSV: text ?? "")
        return rows.isEmpty ? [] : [ExcelReader.Sheet(name: name, rows: rows)]
    }

    private func openSheet(_ index: Int) {
        sheet = index
        let rows = sheets[index].rows
        format = ImportManager.detectFormat(rows)
        table = ImportTable.fromHeader(rows)
        mapping = ImportTable.suggestedMapping(table.first ?? [])
        if format == .tulaExport {
            parse { ImportManager.parseTulaFormat(rows) }
            return
        }
        // Another sheet can still be chosen, so only a file with one is turned away.
        guard sheets.count > 1 || table.count > 1 && headers.count >= 2 else {
            fail("That file needs a row of headings with at least a date and an amount, and expenses below it.")
            return
        }
        step = .mapColumns
    }

    private var headers: [String] {
        (table.first ?? []).enumerated().map { $1.isEmpty ? "Column \($0 + 1)" : $1 }
    }

    private func show(_ reading: ImportManager.Reading) {
        parsedRows = reading.rows
        unreadable = reading.unreadable
        notSpending = reading.notSpending
        ImportManager.markDuplicates(&parsedRows, existing: PrivacySession.shared.visible(existingExpenses))
        step = .preview
    }

    private func fail(_ message: String) {
        sheets = []
        table = []
        step = .pickFile
        errorMessage = message
        Haptics.error()
    }

    private func parseGenericWithMapping() {
        let table = table, mapping = mapping
        parse { ImportManager.parseGeneric(table, mapping: mapping) }
    }

    /// Off the main thread, as dates are tried in many forms.
    private func parse(_ read: @escaping @Sendable () -> ImportManager.Reading) {
        isReading = true
        Task {
            let reading = await Task.detached(operation: read).value
            isReading = false
            if !reading.rows.isEmpty {
                show(reading)
            } else if step == .mapColumns {
                errorMessage = "No expenses could be read with those columns. Check that Date and Amount are right."
                Haptics.warning()
            } else {
                fail("There are no expenses in that file.")
            }
        }
    }

    private func performImport() {
        step = .importing
        isImporting = true
        AccessibilityNotification.Announcement("Importing expenses").post()

        Task {
            // Yield so the importing state paints before the commit blocks.
            await Task.yield()
            defer { isImporting = false }
            do {
                importResult = try ImportManager.commit(rows: parsedRows, into: context, categories: categories, accounts: accounts)
                step = .summary
                Haptics.success()
            } catch {
                step = .preview
                errorMessage = "Tula couldn't save these, so nothing was imported. Try again."
                Haptics.error()
            }
        }
    }
}
