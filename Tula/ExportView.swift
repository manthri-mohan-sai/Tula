import SwiftUI
import SwiftData

/// Sheet for exporting expense data. User picks a period (a month, a year,
/// everything or their own dates) and a format (CSV / PDF), the file is generated, and a
/// system share sheet is presented so they can save it to Files, AirDrop,
/// email, etc. The export button stays pinned at the bottom.
struct ExportView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    /// Pushed onto another stack (Settings): no stack of its own, and the system back replaces Done.
    private let pushed: Bool

    init(pushed: Bool = false) { self.pushed = pushed }
    @AppStorage("primaryCurrencyCode") private var currencyCode: String = "INR"

    @Query(sort: \Expense.date, order: .reverse) private var allExpenses: [Expense]

    @State private var periodMode: PeriodMode = .month
    @State private var monthStart = ExportView.start(of: .month)
    @State private var yearStart = ExportView.start(of: .year)
    @State private var fromDate = Date.now
    @State private var toDate = Date.now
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

    /// Counted when the period or the privacy choice changes, not on every
    /// render: the body reads these many times, and each count walks every expense.
    @State private var matchCount = 0
    @State private var hasPrivateExpenses = false
    /// The day of the first expense that can be exported; nil when there is none.
    @State private var earliestExpenseDay: Date?

    private var passwordProblem: String? {
        guard encrypt else { return nil }
        if password.count < EncryptedExport.minimumPasswordLength {
            return "Use at least \(EncryptedExport.minimumPasswordLength) characters."
        }
        if password != passwordConfirm { return "The two passwords don't match." }
        return nil
    }

    private var pdfGranted: Bool { EntitlementsStore.shared.access(.pdfExport).isGranted }

    /// PDF reports are Plus; CSV export is free on every plan.
    private var pdfLocked: Bool { selectedFormat == .pdf && !pdfGranted }

    /// The period being exported.
    private var range: ExportRange {
        switch periodMode {
        case .month: .monthContaining(monthStart)
        case .year: .yearContaining(yearStart)
        case .allTime: .allTime
        case .custom: .custom(from: fromDate, through: toDate)
        }
    }

    private func recount() {
        let exportable = exportableExpenses
        let window = range.interval()
        matchCount = exportable.filter { $0.date >= window.start && $0.date < window.end }.count
        earliestExpenseDay = exportable.map(\.date).min().map { Calendar.current.startOfDay(for: $0) }
        hasPrivateExpenses = allExpenses.contains { privacy.isPrivate($0) }
    }

    private var countTitle: String {
        switch matchCount {
        case 0: "No expenses"
        case 1: "1 expense"
        default: "\(matchCount) expenses"
        }
    }

    private static let dayStyle = Date.FormatStyle.dateTime.day().month(.abbreviated).year()

    /// What Export will ask for, matching `PrivacySession.requireUnlock`: nothing once Tula is
    /// unlocked this session, otherwise the PIN (with Face ID if allowed) or the device's own check.
    private var unlockHint: String? {
        guard !privacy.sessionUnlocked else { return nil }
        let biometric = AppLockManager.isBiometricsAvailable ? AppLockManager.biometricTypeName : nil
        if privacy.lockMode.usesPIN {
            if privacy.biometricsAllowed, let biometric { return "You'll confirm with \(biometric) or your Tula PIN first." }
            return "You'll enter your Tula PIN first."
        }
        guard AppLockManager.deviceAuthenticationAvailability().available else { return nil }
        if let biometric { return "You'll confirm with \(biometric) or your passcode first." }
        return "You'll enter your passcode first."
    }

    /// The first and last day the period covers so far: a month or year still
    /// running ends today, and All time starts at the first expense.
    private var coveredDays: (first: Date, last: Date) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let window = range.interval()
        let first = range == .allTime ? (earliestExpenseDay ?? today) : window.start
        let last = calendar.date(byAdding: .day, value: -1, to: window.end) ?? today
        return (first, min(last, today))
    }

    private var periodLine: String {
        let days = coveredDays
        return "\(days.first.formatted(Self.dayStyle)) to \(days.last.formatted(Self.dayStyle))"
    }

    var body: some View {
        StackUnlessPushed(pushed: pushed) {
            ScrollView {
                VStack(spacing: Spacing.xl) {
                    TulaFormHero(icon: "square.and.arrow.up", title: countTitle, subtitle: periodLine, numericTitle: true)
                    periodSection
                    formatSection
                    privacySection
                }
                .padding(.horizontal, Spacing.lg)
                .padding(.top, Spacing.sm)
                .padding(.bottom, Spacing.xl)
                .animation(AppAnimation.adaptive(AppAnimation.gentle), value: encrypt)
                .animation(AppAnimation.adaptive(AppAnimation.gentle), value: periodMode)
            }
            .background(Color.tulaBackground)
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { exportBar }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !pushed {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
            }
            .onAppear { recount() }
            .onChange(of: range) { _, _ in recount() }
            .onChange(of: includePrivate) { _, _ in recount() }
            .onChange(of: allExpenses.count) { _, _ in recount() }
            .sheet(item: $exportedFile) { file in
                ShareSheet(items: file.urls)
            }
            .paywallSheet(isPresented: $showingPaywall, highlight: proPaywallPlan)
            .alert("Include private expenses?", isPresented: $showingIncludePrivateConfirm) {
                Button("Include", role: .destructive) {
                    Task {
                        guard await privacy.requireUnlock(reason: "Unlock to include private expenses", fresh: true) else { return }
                        includePrivate = true
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Anyone who opens the file will be able to read them. Consider locking it with a password.")
            }
            .alert("Couldn't export", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                if let msg = errorMessage { Text(msg) }
            }
        }
    }

    // MARK: Period

    private var periodSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "Period")
            TulaSegmented(options: PeriodMode.allCases, selection: periodMode,
                          label: { $0.label },
                          onSelect: { selectPeriodMode($0) })
            TulaFormCard {
                switch periodMode {
                case .month:
                    periodStepper(.month, name: "month", start: $monthStart)
                        .transition(.opacity)
                case .year:
                    periodStepper(.year, name: "year", start: $yearStart)
                        .transition(.opacity)
                case .allTime:
                    TulaFormRow(icon: "calendar", label: allTimeLine) { EmptyView() }
                        .transition(.opacity)
                case .custom:
                    customDateRows
                        // Compact date pickers change width with the date; animated, that reads as a stutter.
                        .transaction { $0.animation = nil }
                        .transition(.opacity)
                }
            }
        }
    }

    /// Custom starts from the days that were showing, so the dates don't jump on the switch.
    private func selectPeriodMode(_ mode: PeriodMode) {
        if mode == .custom, periodMode != .custom {
            let days = coveredDays
            fromDate = days.first
            toDate = days.last
        }
        periodMode = mode
    }

    private func periodStepper(_ unit: Calendar.Component, name: String, start: Binding<Date>) -> some View {
        let current = Self.start(of: unit)
        let earliest = earliestExpenseDay.map { Self.start(of: unit, for: $0) } ?? current
        return TulaFormStepper(
            title: range.displayName,
            note: relativeNote(for: start.wrappedValue, unit: unit, name: name),
            canStepBack: start.wrappedValue > earliest,
            canStepForward: start.wrappedValue < current,
            backLabel: "Earlier \(name)",
            forwardLabel: "Later \(name)",
            onStep: { delta in
                start.wrappedValue = Calendar.current.date(byAdding: unit, value: delta, to: start.wrappedValue)
                    ?? start.wrappedValue
            }
        )
    }

    /// "This month so far", "Last month", "3 months ago".
    private func relativeNote(for start: Date, unit: Calendar.Component, name: String) -> String {
        let ago = Calendar.current.dateComponents([unit], from: start, to: Self.start(of: unit)).value(for: unit) ?? 0
        switch ago {
        case ...0: return "This \(name) so far"
        case 1: return "Last \(name)"
        default: return "\(ago) \(name)s ago"
        }
    }

    private static func start(of unit: Calendar.Component, for date: Date = .now) -> Date {
        Calendar.current.dateInterval(of: unit, for: date)?.start ?? date
    }

    private var allTimeLine: String {
        earliestExpenseDay.map { "Since \($0.formatted(Self.dayStyle))" } ?? "Everything so far"
    }

    @ViewBuilder private var customDateRows: some View {
        TulaFormRow(icon: "calendar", label: "From") {
            DatePicker("From", selection: Binding(get: { fromDate }, set: { setFrom($0) }),
                       in: ...Date.now, displayedComponents: .date)
                .labelsHidden()
        }
        TulaFormDivider()
        TulaFormRow(icon: "calendar", label: "To") {
            DatePicker("To", selection: Binding(get: { toDate }, set: { setTo($0) }),
                       in: ...Date.now, displayedComponents: .date)
                .labelsHidden()
        }
    }

    private func setFrom(_ date: Date) {
        fromDate = date
        if toDate < date { toDate = date }
        Haptics.selection()
    }

    private func setTo(_ date: Date) {
        toDate = date
        if fromDate > date { fromDate = date }
        Haptics.selection()
    }

    // MARK: Format

    private var formatSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "Save as")
            HStack(alignment: .top, spacing: Spacing.md) {
                formatCard(.pdf, tag: "PDF", tint: .red, title: "Report", detail: "To read, save or print", locked: !pdfGranted)
                formatCard(.csv, tag: "CSV", tint: .green, title: "Spreadsheet", detail: "For Excel, Numbers or Sheets", locked: false)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func formatCard(_ format: ExportFormat, tag: String, tint: Color, title: String, detail: String,
                            locked: Bool) -> some View {
        let selected = selectedFormat == format
        return Button {
            Haptics.selection()
            withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { selectedFormat = format }
        } label: {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack {
                    Text(tag)
                        .font(.tula(.caption, weight: .bold))
                        .foregroundStyle(tint)
                        .padding(.horizontal, Spacing.sm)
                        .padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint.opacity(0.16)))
                    if locked { LockedPlanPill(plan: .plus) }
                    Spacer(minLength: 0)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.tula(.title3))
                        .foregroundStyle(selected ? Color.tulaBrandFallback : Color(.tertiaryLabel))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.tula(.callout, weight: .bold))
                    .foregroundStyle(.primary)
                Text(detail)
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Spacing.lg - 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(selected ? Color.tulaBrandFallback.opacity(0.12) : Color.tulaCardSurface))
            .overlay(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .strokeBorder(selected ? Color.tulaBrandFallback : Color.clear, lineWidth: 1.5))
            .contentShape(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        }
        .buttonStyle(PressableScaleStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Privacy

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            TulaFormCard {
                if hasPrivateExpenses {
                    TulaFormRow(icon: "eye.slash", label: "Include private") {
                        HStack(spacing: Spacing.sm) {
                            if !PrivacyActions.canMarkPrivate { LockedPlanPill(plan: .pro) }
                            Toggle("Include private expenses", isOn: Binding(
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
                            ))
                            .labelsHidden()
                            .tint(Color.tulaBrandFallback)
                        }
                    }
                    TulaFormDivider()
                }
                TulaFormRow(icon: "lock", label: "Lock with a password") {
                    Toggle("Lock with a password", isOn: $encrypt)
                        .labelsHidden()
                        .tint(Color.tulaBrandFallback)
                }
                if encrypt {
                    TulaFormDivider()
                    TulaFormRow(icon: "key", label: "Password") {
                        SecureField("At least \(EncryptedExport.minimumPasswordLength) characters", text: $password)
                            .textContentType(.newPassword)
                            .font(.tula(.subheadline, weight: .medium))
                            .multilineTextAlignment(.trailing)
                            .frame(minHeight: 44)
                    }
                    TulaFormDivider()
                    TulaFormRow(icon: "key", label: "Once more") {
                        SecureField("Type it again", text: $passwordConfirm)
                            .textContentType(.newPassword)
                            .font(.tula(.subheadline, weight: .medium))
                            .multilineTextAlignment(.trailing)
                            .frame(minHeight: 44)
                    }
                }
            }
            if let passwordProblem, !password.isEmpty {
                TulaFormHint(text: passwordProblem, icon: "exclamationmark.circle", color: .red)
            }
            if let privacyNote { TulaFormHint(text: privacyNote) }
        }
    }

    private var privacyNote: String? {
        var lines: [String] = []
        if hasPrivateExpenses && !includePrivate { lines.append("Private expenses are left out.") }
        if encrypt {
            lines.append("Tula doesn't keep this password. Lose it and the file can't be opened.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    // MARK: Export

    /// Pinned under the form, so the one thing this sheet is for is never off screen.
    private var exportBar: some View {
        VStack(spacing: Spacing.sm) {
            Button {
                if pdfLocked {
                    proPaywallPlan = .plus
                    showingPaywall = true
                } else {
                    runExport()
                }
            } label: {
                Group {
                    if isExporting {
                        ProgressView().tint(Color.onBrand)
                    } else if pdfLocked {
                        Label("PDF reports are in Plus", systemImage: "lock.fill")
                    } else if matchCount == 0 {
                        Text("Nothing to export")
                    } else {
                        Label("Export \(matchCount) \(matchCount == 1 ? "expense" : "expenses")", systemImage: "square.and.arrow.up")
                    }
                }
                .font(.tula(.body, weight: .bold))
                .foregroundStyle(Color.onBrand)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Capsule().fill(matchCount > 0 ? Color.tulaBrandFallback : Color.gray))
                .contentShape(Capsule())
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
            .disabled(matchCount == 0 || isExporting || passwordProblem != nil)
            .accessibilityValue(isExporting ? "Exporting" : "")
            if let unlockHint {
                Text(unlockHint)
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.top, Spacing.md)
        .padding(.bottom, Spacing.sm)
        .background(Color.tulaBackground)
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
                    range: range,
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

// MARK: - Period mode

/// How the period is chosen: the four segments.
private enum PeriodMode: CaseIterable {
    case month, year, allTime, custom

    var label: String {
        switch self {
        case .month: "Month"
        case .year: "Year"
        case .allTime: "All time"
        case .custom: "Custom"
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
