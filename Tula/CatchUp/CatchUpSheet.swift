import SwiftUI

/// Multi-day backfill flow.
///
/// **Layering.** The sheet collects intent and hands back values; it never
/// touches `ModelContext`. This mirrors `VoiceInputOverlay`, which builds
/// uninserted `Expense` objects and lets `HomeView` persist them, and keeps
/// business logic out of the view per the project's stated separation of
/// concerns.
///
/// **Order of operations is deliberate.** Overdue recurring items come first
/// because they are the highest value per tap — one button can reconstruct
/// most of a typical week. Per-day entry follows for everything else.
struct CatchUpSheet: View {

    let state: CatchUpState
    let accounts: [Account]
    let categories: [Category]
    let merchantRules: [MerchantRule]
    var itemRules: [ItemRule] = []
    let defaultAccount: Account?
    let currencyCode: String

    /// Commit the staged backfill. The host persists via `ExpenseWriter`.
    let onCommitDrafts: ([ExpenseDraft]) -> Void
    /// Mark or unmark a day as "nothing spent".
    let onSetNoSpend: (Date, Bool) -> Void
    /// Materialise overdue recurring occurrences.
    let onConfirmRecurring: ([PendingOccurrence]) -> Void
    /// Close out unlogged days older than the lookback window.
    let onDismissOlder: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selectedDate: Date?
    @State private var input: String = ""
    @State private var previewDrafts: [ExpenseDraft] = []
    @State private var parseTask: Task<Void, Never>?
    @State private var staged: [StagedDraft] = []
    @State private var resolvedRecurring: Set<String> = []
    @State private var locallyClosed: Set<String> = []
    /// Of several expenses ready to save, the one that is open.
    @State private var openStaged: UUID?
    /// User edits to recurring amounts, keyed by occurrence ID.
    @State private var amountOverrides: [String: Double] = [:]
    @FocusState private var inputFocused: Bool
    @FocusState private var focusedRecurringID: String?

    /// Day chip minimums. Scaled with Dynamic Type so the two text lines
    /// inside never clip; the chip grows with its content beyond these.
    @ScaledMetric(relativeTo: .subheadline) private var chipMinWidth: CGFloat = 60
    @ScaledMetric(relativeTo: .subheadline) private var chipMinHeight: CGFloat = 76

    /// A draft queued for commit, with stable identity for `ForEach` and for
    /// binding into `EditableExpenseCard`.
    private struct StagedDraft: Identifiable {
        let id = UUID()
        var draft: ExpenseDraft
    }

    // MARK: - Derived

    /// Open recurring items with any in-sheet amount edits applied, so
    /// confirming logs exactly what the user sees.
    private var pendingRecurring: [PendingOccurrence] {
        state.pendingRecurring
            .filter { !resolvedRecurring.contains($0.id) }
            .map { occurrence in
                var edited = occurrence
                if let override = amountOverrides[occurrence.id] {
                    edited.expectedAmount = override
                }
                return edited
            }
    }

    private func amountBinding(for occurrence: PendingOccurrence) -> Binding<Double> {
        Binding(
            get: { amountOverrides[occurrence.id] ?? occurrence.expectedAmount },
            set: { amountOverrides[occurrence.id] = $0 }
        )
    }

    /// A zero amount would log a ₹0 expense, so confirming is blocked until
    /// every open item has a real amount.
    private var hasMissingRecurringAmount: Bool {
        pendingRecurring.contains { $0.expectedAmount <= 0 }
    }

    private var openDays: [CatchUpState.Day] {
        state.days.filter { day in
            !locallyClosed.contains(DayKey.string(from: day.date))
        }
    }

    private var activeAccounts: [Account] { accounts.filter { !$0.isArchived } }
    private var activeCategories: [Category] { categories.filter { !$0.isArchived } }

    /// Backfilled expenses are anchored at midday rather than `startOfDay`.
    /// Midnight is the boundary most likely to be shifted by a DST transition
    /// and can land an expense on the neighbouring day; midday is
    /// unambiguous in every zone.
    private func anchor(for day: Date, calendar: Calendar = .current) -> Date {
        calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
    }

    private var validPreviewDrafts: [ExpenseDraft] {
        previewDrafts.filter(\.isValid)
    }

    private var stagedTotal: Double {
        staged.reduce(0) { $0 + $1.draft.amount }
    }

    /// True once everything the sheet opened for has been handled in-session
    /// — every day closed or logged, every recurring item confirmed/skipped,
    /// nothing left staged — so the sheet can say so instead of going blank.
    private var isAllCaughtUp: Bool {
        pendingRecurring.isEmpty
            && staged.isEmpty
            && !openDays.contains(where: \.needsAttention)
            && state.truncatedOlderDays == 0
    }

    // MARK: - Body

    /// "3 days to fill in".
    private var daysLeftSummary: String {
        let left = openDays.filter(\.needsAttention).count
        return left == 0 ? "" : "\(left) \(left == 1 ? "day" : "days") to fill in"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.xxl) {
                    if !isAllCaughtUp {
                        VStack(alignment: .leading, spacing: Spacing.md) {
                            LegacyNavigationSubtitle(text: daysLeftSummary)
                            FeatureIntroCard(intro: .catchUp)
                        }
                    }
                    if isAllCaughtUp {
                        allCaughtUpState
                    }
                    if !pendingRecurring.isEmpty {
                        recurringSection
                    }
                    if !state.days.isEmpty, !isAllCaughtUp {
                        daysSection
                    }
                    if !staged.isEmpty {
                        stagedSection
                    }
                    if state.truncatedOlderDays > 0 {
                        olderRow
                    }
                }
                .padding(.horizontal, Spacing.xl)
                .padding(.top, Spacing.lg)
                .padding(.bottom, Spacing.xxxl)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.tulaBackground)
            .countsUse(.catchUp)
            .navigationTitle("Catch up")
            .tulaNavigationSubtitle(daysLeftSummary)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(saveTitle) { commit() }
                        .fontWeight(.semibold)
                        .disabled(staged.isEmpty)
                }
                // Decimal pad has no return key; give recurring amount
                // fields a way to dismiss it.
                ToolbarItemGroup(placement: .keyboard) {
                    if focusedRecurringID != nil {
                        Spacer()
                        Button("Done") { focusedRecurringID = nil }
                    }
                }
            }
            .onAppear(perform: selectFirstOpenDay)
        }
    }

    private var saveTitle: String {
        staged.isEmpty ? "Save" : "Save \(staged.count)"
    }

    /// Shown when the user has worked through every open item in this
    /// session. Without it the sheet emptied out with no acknowledgement.
    private var allCaughtUpState: some View {
        VStack(spacing: Spacing.md) {
            TulaBalanceView(tilt: 0, breathing: true)
            Text("All caught up")
                .font(.tula(.headline))
            Text("Every missed day is accounted for.")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.xxl)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Recurring

    private var recurringSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SectionHeader(title: "Due while you were away")

            VStack(spacing: 0) {
                ForEach(pendingRecurring) { occurrence in
                    recurringRow(occurrence)
                    if occurrence.id != pendingRecurring.last?.id {
                        Divider().padding(.leading, Spacing.lg)
                    }
                }
            }
            .background(Color.tulaCardSurface)
            .clipShape(
                RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
            )

            Button {
                Haptics.success()
                confirmRecurring(pendingRecurring)
            } label: {
                Label(
                    pendingRecurring.count == 1
                        ? "Confirm this payment"
                        : "Confirm all \(pendingRecurring.count)",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.tula(.subheadline, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.md)
            }
            .buttonStyle(.borderedProminent)
            .disabled(hasMissingRecurringAmount)

            if hasMissingRecurringAmount {
                Text("Enter an amount for each payment to confirm.")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func recurringRow(_ occurrence: PendingOccurrence) -> some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.15))
                    .frame(width: 40, height: 40)
                Image(systemName: occurrence.isBill ? "doc.text.fill" : "repeat")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(occurrence.ruleName)
                    .font(.tula(.subheadline, weight: .medium))
                    .lineLimit(1)
                Text(occurrence.dueDate, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated))
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: Spacing.sm)

            // Tap-to-edit amount: prefilled with the prediction, so variable
            // bills (electricity, fuel) can be corrected before confirming.
            HStack(spacing: 2) {
                Text(Currency.symbol(for: currencyCode))
                    .foregroundStyle(.secondary)
                FormattedAmountField(
                    value: amountBinding(for: occurrence),
                    currencyCode: currencyCode,
                    placeholder: "0",
                    font: .subheadline.weight(.semibold),
                    accessibilityLabel: "\(occurrence.ruleName) amount"
                )
                .monospacedDigit()
                .fixedSize()
                .focused($focusedRecurringID, equals: occurrence.id)
            }
            .font(.tula(.subheadline, weight: .semibold))
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.sm)
            .background(
                Capsule().fill(
                    occurrence.expectedAmount > 0
                        ? Color.accentColor.opacity(0.10)
                        : Color.orange.opacity(0.18)
                )
            )
            .contentShape(Capsule())
            .onTapGesture { focusedRecurringID = occurrence.id }

            Button {
                Haptics.tap()
                resolvedRecurring.insert(occurrence.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.tula(.caption2, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Skip \(occurrence.ruleName)")
        }
        .padding(.leading, Spacing.lg)
        .padding(.trailing, Spacing.sm)
        .padding(.vertical, Spacing.md)
    }

    // MARK: - Days

    private var daysSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SectionHeader(title: "Missed days")

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.md) {
                    ForEach(state.days) { day in
                        dayChip(day)
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
            }

            if let selected = selectedDate {
                entryPanel(for: selected)
            }
        }
    }

    private func dayChip(_ day: CatchUpState.Day) -> some View {
        let key = DayKey.string(from: day.date)
        let closed = locallyClosed.contains(key)
        let isSelected = selectedDate.map {
            DayKey.string(from: $0) == key
        } ?? false
        let resolved = closed || !day.needsAttention
        let stagedCount = staged.filter {
            DayKey.string(from: $0.draft.date) == key
        }.count

        return Button {
            Haptics.selection()
            selectedDate = day.date
            input = ""
            previewDrafts = []
        } label: {
            VStack(spacing: Spacing.xs) {
                Text(day.date, format: .dateTime.weekday(.abbreviated))
                    .font(.tula(.caption2, weight: .semibold))
                Text(day.date, format: .dateTime.day())
                    .font(.tula(.subheadline, weight: .bold))
                    .monospacedDigit()
                chipIndicator(resolved: resolved, stagedCount: stagedCount)
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.md)
            // Minimums only — the chip grows with Dynamic Type rather than
            // clipping its two text lines at a fixed 60×76.
            .frame(minWidth: chipMinWidth, minHeight: chipMinHeight)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.tulaCardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                    .stroke(
                        isSelected ? Color.accentColor : Color.clear,
                        lineWidth: 1.5
                    )
            )
            .foregroundStyle(resolved ? Color.secondary : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            day.date.formatted(.dateTime.weekday(.wide).day().month(.wide))
        )
        .accessibilityValue(chipAccessibilityValue(resolved: resolved, stagedCount: stagedCount))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func chipAccessibilityValue(resolved: Bool, stagedCount: Int) -> String {
        if stagedCount > 0 {
            return String(inflecting: "^[\(stagedCount) expense](inflect: true) ready to save")
        }
        return resolved ? String(localized: "Done") : String(localized: "Unlogged")
    }

    @ViewBuilder
    private func chipIndicator(resolved: Bool, stagedCount: Int) -> some View {
        if stagedCount > 0 {
            Text("\(stagedCount)")
                .font(.tula(.caption2, weight: .bold))
                .foregroundStyle(Color.accentColor)
        } else if resolved {
            // Secondary rather than system green: a 2.2:1 green glyph fails
            // the 3:1 UI-component floor, and the chip's "Done" value
            // already carries the meaning for VoiceOver.
            Image(systemName: "checkmark")
                .font(.tula(.caption2, weight: .bold))
                .foregroundStyle(.secondary)
        } else {
            Circle()
                .strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1.2)
                .frame(width: 7, height: 7)
        }
    }

    // MARK: - Entry

    private func entryPanel(for day: Date) -> some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.sm) {
                TextField("What did you spend?", text: $input)
                    .limitText($input, to: TextLimits.entry)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($inputFocused)
                    .submitLabel(.done)
                    .onSubmit(stagePreview)
                    .padding(.horizontal, Spacing.lg)
                    .padding(.vertical, Spacing.md)
                    .background(
                        Capsule().fill(Color.tulaCardSurface)
                    )

                Button(action: stagePreview) {
                    Image(systemName: "plus.circle.fill")
                        .font(.tula(.title2))
                        .foregroundStyle(
                            validPreviewDrafts.isEmpty ? Color.secondary : Color.accentColor
                        )
                }
                .buttonStyle(.plain)
                .disabled(validPreviewDrafts.isEmpty)
                .accessibilityLabel("Add to this day")
            }

            // The preview array is replaced wholesale on every parse, so
            // identity is derived from position + content rather than a
            // bare index (which would keep stale rows alive across edits).
            ForEach(keyedPreviewDrafts, id: \.key) { entry in
                previewRow(entry.draft)
            }

            Button {
                Haptics.success()
                closeDayAsNoSpend(day)
            } label: {
                Label("Nothing spent this day", systemImage: "moon.zzz")
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .onChange(of: input) { _, newValue in
            scheduleParse(newValue, for: day)
        }
    }

    private var keyedPreviewDrafts: [(key: String, draft: ExpenseDraft)] {
        validPreviewDrafts.enumerated().map { index, draft in
            ("\(index)-\(draft.amount)-\(draft.merchant ?? "")", draft)
        }
    }

    private func previewRow(_ draft: ExpenseDraft) -> some View {
        HStack(spacing: Spacing.sm) {
            Text(Currency.format(draft.amount, code: currencyCode))
                .font(.tula(.subheadline, weight: .semibold))
                .monospacedDigit()
            if let merchant = draft.merchant {
                Text(merchant)
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let category = draft.category {
                Image(systemName: category.iconKey)
                    .font(.tula(.caption))
                    .foregroundStyle(Color(hex: category.colorHex))
            }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
        )
    }

    // MARK: - Staged

    private var stagedSection: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            SectionHeader(title: "Ready to save")
                .padding(.bottom, Spacing.xs)

            EditableExpenseCard(
                items: $staged,
                draft: \.draft,
                openItem: $openStaged,
                accounts: activeAccounts,
                categories: activeCategories,
                currencyCode: currencyCode,
                interpreter: { interpreter(for: .now) },
                allowsEmpty: true
            )

            HStack {
                Text("^[\(staged.count) expense](inflect: true)")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(Currency.format(stagedTotal, code: currencyCode))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
            }
        }
    }

    private var olderRow: some View {
        Button {
            Haptics.tap()
            onDismissOlder()
            dismiss()
        } label: {
            HStack {
                Text("^[\(state.truncatedOlderDays) older day](inflect: true)")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Dismiss")
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.lg)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                    .fill(Color.tulaCardSurface)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss ^[\(state.truncatedOlderDays) older day](inflect: true)")
    }

    // MARK: - Actions

    private func selectFirstOpenDay() {
        guard selectedDate == nil else { return }
        selectedDate = openDays.first(where: \.needsAttention)?.date
            ?? state.days.last?.date
    }

    /// Debounced parse, matching `QuickLogBar`'s 180ms cadence — the
    /// interpreter is cheap once but not once per keystroke.
    private func scheduleParse(_ text: String, for day: Date) {
        parseTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            previewDrafts = []
            return
        }
        let reference = anchor(for: day)
        parseTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            previewDrafts = interpreter(for: reference).interpret(text)
        }
    }

    private func interpreter(for day: Date) -> ExpenseInterpreter {
        ExpenseInterpreter(
            accounts: accounts,
            categories: categories,
            merchantRules: merchantRules,
            defaultAccount: defaultAccount,
            itemRules: itemRules,
            referenceDate: day
        )
    }

    private func stagePreview() {
        // The preview waits for a pause in typing, so it can be a digit behind.
        parseTask?.cancel()
        if let day = selectedDate { previewDrafts = interpreter(for: anchor(for: day)).interpret(input) }
        let drafts = validPreviewDrafts
        guard !drafts.isEmpty else { return }
        Haptics.success()
        let added = drafts.map { StagedDraft(draft: $0) }
        staged.append(contentsOf: added)
        openStaged = added.first { $0.draft.question != nil }?.id
        input = ""
        previewDrafts = []
    }

    private func closeDayAsNoSpend(_ day: Date) {
        onSetNoSpend(day, true)
        locallyClosed.insert(DayKey.string(from: day))
        advanceSelection(after: day)
    }

    private func confirmRecurring(_ occurrences: [PendingOccurrence]) {
        guard !occurrences.isEmpty else { return }
        onConfirmRecurring(occurrences)
        resolvedRecurring.formUnion(occurrences.map(\.id))
    }

    /// Moves focus to the next day still needing attention, so closing a day
    /// keeps the flow moving without a second tap.
    private func advanceSelection(after day: Date) {
        let key = DayKey.string(from: day)
        let remaining = state.days.filter {
            let candidate = DayKey.string(from: $0.date)
            return candidate != key
                && $0.needsAttention
                && !locallyClosed.contains(candidate)
        }
        withAnimation(AppAnimation.snappy) {
            selectedDate = remaining.first?.date
        }
        input = ""
        previewDrafts = []
    }

    private func commit() {
        // One that can't be saved is shown, never left behind.
        if let unready = staged.first(where: { !$0.draft.isValid }) {
            Haptics.warning()
            withAnimation(AppAnimation.adaptive(AppAnimation.cardPhysics)) { openStaged = unready.id }
            return
        }
        let drafts = staged.map(\.draft)
        guard !drafts.isEmpty else { return }
        onCommitDrafts(drafts)
        staged.removeAll()
        dismiss()
    }
}
