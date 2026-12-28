import Combine
import SwiftUI
import SwiftData

/// One account: what was spent in each period, what it holds or owes today, and its history
/// (expenses and transfers together). Everything less used is in the "…" menu.
struct AccountDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Bindable var account: Account
    @PrimaryCurrency private var currencyCode

    @State private var showingPayment = false
    @State private var showingTransfer = false
    @State private var showingTopUp = false
    @State private var showingEditAccount = false
    @State private var editingExpense: Expense?
    @State private var editingTransfer: Transfer?
    @State private var deletingAdjustment: BalanceAdjustment?
    @State private var openingLedger: LedgerSheet?
    @State private var showingUpdateBalance = false
    @State private var timelineScope: TimelineScope = .thisMonth
    @State private var timelineSort: TimelineSort = .dateNewest
    @State private var searchText: String = ""
    @State private var history: [Entry] = []
    @State private var hasLoaded = false
    @State private var searchTerms = AccountSearch.TermCache()
    @State private var isSelecting = false
    /// Ticked entries, any kind. One hidden by another period or a search is left alone.
    @State private var picked: Set<UUID> = []
    @State private var confirmingDelete = false
    @State private var dragSelector = DragSelector()
    /// The drag in progress: its first row, what was ticked before it, and whether it ticks or unticks.
    @State private var drag: SelectionDrag?
    @State private var figures = Figures()
    /// Deleted from the edit sheet: leave this screen first, then delete, so nothing renders the
    /// account after it's gone.
    @State private var deleteOnLeave = false

    enum TimelineScope: String, CaseIterable {
        case thisMonth = "This Month"
        case lastMonth = "Last Month"
        case all = "All Time"
    }

    enum TimelineSort: String, CaseIterable {
        case dateNewest = "Newest First"
        case dateOldest = "Oldest First"
        case amountHighest = "Highest Amount"
        case amountLowest = "Lowest Amount"
    }

    private var color: Color { Color(hex: account.colorHex) }

    /// Date window for the selected scope. nil = all time.
    private var scopeWindow: DateInterval? {
        let cal = Calendar.current
        switch timelineScope {
        case .thisMonth:
            return cal.dateInterval(of: .month, for: .now)
        case .lastMonth:
            guard let lastMonth = cal.date(byAdding: .month, value: -1, to: .now) else { return nil }
            return cal.dateInterval(of: .month, for: lastMonth)
        case .all:
            return nil
        }
    }

    /// One line of the account's history. The sort values are copied out, so filtering never goes
    /// back to the store and a row deleted a moment ago is still safe to compare.
    private struct Entry: Identifiable {
        let id: UUID
        let item: TimelineItem
        let date: Date
        let amount: Double
        /// What it counts as spending; nil unless it's an expense.
        let spent: Double?

        init(_ item: TimelineItem) {
            id = item.id
            self.item = item
            date = item.date
            amount = item.amount
            if case .expense(let expense) = item { spent = expense.spendAmount } else { spent = nil }
        }
    }

    private struct EntryGroup: Identifiable {
        let label: String
        var entries: [Entry]
        var id: UUID? { entries.first?.id }
    }

    /// What the list shows for the picked period, sort and search.
    private struct Shown {
        var groups: [EntryGroup] = []
        var expenseCount = 0
        var spent: Double = 0

        var entries: [Entry] { groups.flatMap(\.entries) }
    }

    /// Reads the account once. Switching period, sorting and searching work from this copy.
    private func loadHistory() {
        // Private expenses aren't itemised outside the vault until revealed;
        // a vault account is only reachable from the unlocked vault.
        let privacy = PrivacySession.shared
        var items: [TimelineItem] = account.expenses
            .filter { account.isVault || !privacy.isHiddenFromMainViews($0) }
            .map(TimelineItem.expense)
        items += account.outgoingTransfers.map(TimelineItem.transferOut)
        items += account.incomingTransfers.map(TimelineItem.transferIn)
        items += account.adjustments.map(TimelineItem.adjustment)
        items += account.debtEntries.filter { $0.debt != nil }.map(TimelineItem.debt)
        history = items.map(Entry.init).sorted { $0.date > $1.date }
        searchTerms.clear()
        figures = makeFigures()
        hasLoaded = true
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func makeShown() -> Shown {
        var entries = history
        if let window = scopeWindow {
            entries = entries.filter { $0.date >= window.start && $0.date < window.end }
        }
        if isSearching {
            let search = AccountSearch(searchText)
            entries = entries.filter { !$0.item.isGone && search.matches($0.item, terms: searchTerms) }
        }
        switch timelineSort {
        case .dateNewest: break // as loaded
        case .dateOldest: entries.reverse()
        case .amountHighest: entries.sort { $0.amount > $1.amount }
        case .amountLowest: entries.sort { $0.amount < $1.amount }
        }

        var shown = Shown()
        let calendar = Calendar.current
        var lastDay: Date?
        for entry in entries {
            if let spent = entry.spent {
                shown.expenseCount += 1
                shown.spent += spent
            }
            let day = calendar.startOfDay(for: entry.date)
            if day == lastDay {
                shown.groups[shown.groups.count - 1].entries.append(entry)
            } else {
                shown.groups.append(EntryGroup(label: dateSectionLabel(for: entry.date), entries: [entry]))
                lastDay = day
            }
        }
        return shown
    }

    private func dateSectionLabel(for date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
    }

    /// The period's total is at the top of the page, so it's repeated only for a search's own matches.
    private func timelineSummary(_ shown: Shown) -> String {
        guard hasLoaded else { return "" }
        guard shown.expenseCount > 0 else { return "No spending" }
        let expenses = "\(shown.expenseCount) expense\(shown.expenseCount == 1 ? "" : "s")"
        return isSearching ? "\(Currency.whole(shown.spent, code: currencyCode)) · \(expenses)" : expenses
    }

    /// "December", "November", "Since Feb 2024".
    private var timelineTitle: String {
        if timelineScope == .all {
            return figures.since.map { "Since \($0.formatted(.dateTime.month(.abbreviated).year()))" } ?? "All time"
        }
        return (scopeWindow?.start ?? .now).formatted(.dateTime.month(.wide))
    }

    private struct Figures {
        var month: Double = 0
        var lastMonth: Double = 0
        var overall: Double = 0
        var since: Date?
    }

    /// What was spent from this account in each period, search aside. Transfers and card
    /// payments aren't spending.
    private func makeFigures() -> Figures {
        let cal = Calendar.current
        let month = cal.dateInterval(of: .month, for: .now)
        let lastMonth = month.flatMap { cal.dateInterval(of: .month, for: $0.start.addingTimeInterval(-1)) }
        var figures = Figures()
        for expense in account.expenses {
            let amount = expense.spendAmount
            figures.overall += amount
            figures.since = min(figures.since ?? expense.date, expense.date)
            if let month, expense.date >= month.start, expense.date < month.end {
                figures.month += amount
            } else if let lastMonth, expense.date >= lastMonth.start, expense.date < lastMonth.end {
                figures.lastMonth += amount
            }
        }
        return figures
    }

    private func spent(in scope: TimelineScope) -> Double {
        switch scope {
        case .thisMonth: figures.month
        case .lastMonth: figures.lastMonth
        case .all: figures.overall
        }
    }

    // In three parts: one long chain is slow for the compiler to type-check.
    var body: some View {
        titled(makeShown())
            .sheet(isPresented: $showingEditAccount, onDismiss: {
                if deleteOnLeave { dismiss() }
            }) {
                AccountFormView(account: account, onDelete: { deleteOnLeave = true })
            }
            .onDisappear {
                guard deleteOnLeave else { return }
                deleteOnLeave = false
                ModelDeletion.delete(account, in: context)
                context.safeSave()
                WidgetRefresh.refresh(using: context)
            }
            .sheet(isPresented: $showingTopUp) {
                TransferFormView(
                    presetKind: .topUp,
                    presetToAccount: account
                )
            }
            .sheet(isPresented: $showingPayment) {
                CardPaymentSheet(account: account)
            }
            .sheet(isPresented: $showingTransfer) {
                TransferFormView(presetFromAccount: account)
            }
            .sheet(item: $editingExpense) { expense in
                AddExpenseView(existingExpense: expense)
            }
            .sheet(item: $openingLedger) { sheet in
                NavigationStack {
                    PersonLedgerView(personKey: sheet.personKey)
                }
            }
            .sheet(item: $editingTransfer) { transfer in
                TransferFormView(existingTransfer: transfer)
            }
            .sheet(isPresented: $showingUpdateBalance) {
                UpdateBalanceView(account: account)
            }
    }

    private func title(_ shown: Shown) -> String {
        guard isSelecting else { return account.name }
        return picked.isEmpty ? "Select" : "\(selected(in: shown).count) selected"
    }

    private func deleteTitle(_ shown: Shown) -> String {
        let count = selected(in: shown).count
        return count == 1 ? "Delete 1 entry?" : "Delete \(count) entries?"
    }

    /// The page with its title, search, toolbar and delete question.
    private func titled(_ shown: Shown) -> some View {
        page(shown)
            .navigationTitle(title(shown))
            .tulaNavigationSubtitle(isSelecting ? "" : account.type.title)
            .navigationBarBackButtonHidden(isSelecting)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Name, item, amount or day")
            .toolbar {
                if isSelecting {
                    selectionToolbar(shown)
                } else {
                    ToolbarItem(placement: .topBarTrailing) {
                        actionsMenu
                    }
                }
            }
            .confirmationDialog(
                deleteTitle(shown),
                isPresented: $confirmingDelete,
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    let doomed = selected(in: shown)
                    endSelecting()
                    delete(doomed)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Balances are recalculated without them. This can't be undone.")
            }
    }

    private func page(_ shown: Shown) -> some View {
        ScrollView {
            // Lazy: "All Time" can be hundreds of rows.
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("Spent")
                    .font(.tula(.footnote, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, Spacing.sm)
                    .padding(.bottom, Spacing.sm)
                FigureTabs(
                    items: TimelineScope.allCases.map { scope in
                        .init(id: scope, title: scope.rawValue,
                              value: Currency.whole(spent(in: scope), code: currencyCode))
                    },
                    selection: $timelineScope
                )
                standingCard
                timelineHeader(shown)
                    .padding(.top, Spacing.xxl)
                if hasLoaded, shown.groups.isEmpty {
                    emptyTimeline
                }
                ForEach(shown.groups) { group in
                    timelineGroup(group)
                        .padding(.bottom, Spacing.xl)
                }
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.bottom, Spacing.xl)
            .coordinateSpace(.named("timeline"))
            .background(ScrollViewFinder { scrollView in
                dragSelector.attach(to: scrollView, isSelecting: { isSelecting }, onBegan: beginDrag, onMoved: extendDrag)
            })
        }
        .onDisappear { dragSelector.detach() }
        .background { TopTint(color: color) }
        .onAppear(perform: loadHistory)
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: DispatchQueue.main)) { _ in
            if !account.isGone { loadHistory() }
        }
        .onChange(of: PrivacySession.shared.privateRevealed) { loadHistory() }
    }

    // MARK: - Left to pay, balance

    /// What the account holds or owes today, whichever period is picked above.
    @ViewBuilder
    private var standingCard: some View {
        if let standing = account.standing {
            VStack(spacing: Spacing.md) {
                HStack(spacing: Spacing.md) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(standing.label)
                            .font(.tula(.footnote))
                            .foregroundStyle(.secondary)
                        Text(standing.amountText(code: currencyCode))
                            .font(.tula(.title3, weight: .bold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: Spacing.sm)
                    standingAction(standing)
                }
                if account.type == .creditCard, let limit = account.creditLimit, limit > 0 {
                    creditLimitBar(used: standing.kind == .leftToPay ? standing.amount : 0, limit: limit)
                }
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.md)
            .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
            .padding(.top, Spacing.sm + 2)
        } else if account.type.owes {
            Button {
                Haptics.tap()
                showingUpdateBalance = true
            } label: {
                HStack {
                    Text("Add what's left to pay")
                    Spacer(minLength: Spacing.sm)
                    Image(systemName: "chevron.right")
                        .font(.tula(.caption, weight: .semibold))
                }
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .padding(.horizontal, Spacing.lg)
                .frame(minHeight: 52)
                .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, Spacing.sm + 2)
        }
    }

    @ViewBuilder
    private func standingAction(_ standing: AccountStanding) -> some View {
        switch standing.kind {
        case .leftToPay where standing.amount > 0:
            standingButton("I Paid") { showingPayment = true }
        case .leftToPay, .paidExtra:
            EmptyView()
        case .left, .moreThanNoted:
            standingButton("Top Up") { showingTopUp = true }
        case .had:
            standingButton("Update") { showingUpdateBalance = true }
        }
    }

    private func standingButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(title)
                .font(.tula(.subheadline, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, Spacing.xl)
                .frame(minHeight: 38)
                .background(color.cardified(), in: Capsule())
                .contentShape(Capsule().inset(by: -4))
        }
        .buttonStyle(PressableScaleStyle(scale: 0.95))
    }

    private func creditLimitBar(used: Double, limit: Double) -> some View {
        let fraction = min(1, max(0, used / limit))
        return VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(color.opacity(0.15))
                        .frame(height: 8)
                    Capsule()
                        .fill(color)
                        .frame(width: max(0, geo.size.width * fraction), height: 8)
                }
            }
            .frame(height: 8)
            HStack {
                Text("\(Int(fraction * 100))% used")
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Limit \(Currency.compact(limit, code: currencyCode))")
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Actions

    private var actionsMenu: some View {
        Menu {
            if account.type.owes {
                Button { showingPayment = true } label: { Label("I Paid", systemImage: "checkmark.circle") }
            } else {
                Button { showingTopUp = true } label: {
                    Label(account.kind == .bank ? "Money In" : "Top Up", systemImage: "plus.circle")
                }
            }
            Button { showingTransfer = true } label: { Label("Transfer", systemImage: "arrow.left.arrow.right") }
            Button { showingUpdateBalance = true } label: {
                Label(account.type.owes ? "Update Left to Pay" : "Update Balance", systemImage: "slider.horizontal.3")
            }
            Divider()
            Button { startSelecting() } label: { Label("Select", systemImage: "checkmark.circle") }
            Picker(selection: $timelineSort) {
                ForEach(TimelineSort.allCases, id: \.self) { sort in
                    Text(sort.rawValue).tag(sort)
                }
            } label: {
                Label("Sort By", systemImage: "arrow.up.arrow.down")
            }
            .pickerStyle(.menu)
            Divider()
            Button { showingEditAccount = true } label: { Label("Edit Account", systemImage: "pencil") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.tula(.body, weight: .medium))
        }
        .tint(.primary)
        .accessibilityLabel("Actions for \(account.name)")
    }

    // MARK: - Selecting

    private func startSelecting(with id: UUID? = nil) {
        Haptics.tap()
        picked = id.map { [$0] } ?? []
        isSelecting = true
    }

    private func endSelecting() {
        isSelecting = false
        picked = []
    }

    private struct SelectionDrag {
        let first: UUID
        /// The list's order when the drag began.
        let order: [UUID]
        let before: Set<UUID>
        let ticks: Bool
    }

    /// Starting on a ticked row unticks, as in Activity.
    private func beginDrag(at id: UUID) {
        Haptics.impact()
        let before = isSelecting ? picked : []
        drag = SelectionDrag(first: id, order: makeShown().entries.map(\.id), before: before, ticks: !before.contains(id))
        isSelecting = true
        applyDrag(through: id)
    }

    private func extendDrag(to id: UUID) {
        Haptics.selection()
        applyDrag(through: id)
    }

    /// Every row from the first to this one; dragging back lets go of the rows in between.
    private func applyDrag(through id: UUID) {
        guard let drag, let start = drag.order.firstIndex(of: drag.first), let end = drag.order.firstIndex(of: id) else { return }
        let range = Set(drag.order[min(start, end)...max(start, end)])
        picked = drag.ticks ? drag.before.union(range) : drag.before.subtracting(range)
    }

    private func selected(in shown: Shown) -> [Entry] { shown.entries.filter { picked.contains($0.id) } }

    @ToolbarContentBuilder
    private func selectionToolbar(_ shown: Shown) -> some ToolbarContent {
        let listed = Set(shown.entries.map(\.id))
        let allPicked = !listed.isEmpty && listed.isSubset(of: picked)
        let chosen = selected(in: shown)
        ToolbarItem(placement: .topBarLeading) {
            Button(allPicked ? "Deselect All" : "Select All") {
                Haptics.tap()
                picked = allPicked ? [] : listed
            }
            .tint(Color.tulaBrandFallback)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if chosen.count == 1, case .expense(let expense) = chosen[0].item {
                Button {
                    endSelecting()
                    duplicate(expense)
                } label: {
                    Image(systemName: "plus.square.on.square")
                }
                .tint(.primary)
                .accessibilityLabel("Duplicate")
            }
            Button(role: .destructive) { confirmingDelete = true } label: { Image(systemName: "trash") }
                .tint(.red)
                .disabled(chosen.isEmpty)
                .accessibilityLabel("Delete \(chosen.count)")
            Button("Done") { endSelecting() }
                .fontWeight(.semibold)
                .tint(Color.tulaBrandFallback)
        }
    }

    /// The row with a check beside it while selecting; hold it, or drag two fingers over it, to start.
    private func selectableRow(_ entry: Entry) -> some View {
        let isPicked = picked.contains(entry.id)
        return HStack(spacing: 0) {
            if isSelecting {
                Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
                    .font(.tula(.title3))
                    .foregroundStyle(isPicked ? Color.tulaBrandFallback : Color(.tertiaryLabel))
                    .padding(.leading, Spacing.md)
                    .accessibilityHidden(true)
            }
            timelineRow(entry.item)
                .allowsHitTesting(!isSelecting)
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("timeline")) } action: { dragSelector.frames[entry.id] = $0 }
        .onDisappear { dragSelector.frames[entry.id] = nil }
        .overlay {
            if isSelecting {
                Button {
                    Haptics.selection()
                    if isPicked { picked.remove(entry.id) } else { picked.insert(entry.id) }
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPicked ? "Deselect" : "Select")
            }
        }
        .contextMenu {
            if !isSelecting {
                Button { startSelecting(with: entry.id) } label: { Label("Select", systemImage: "checkmark.circle") }
                if case .expense(let expense) = entry.item {
                    Button { duplicate(expense) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                }
            }
        }
    }

    private func duplicate(_ expense: Expense) {
        let copy = Expense(amount: expense.amount, merchant: expense.merchant, note: expense.note, source: .manual,
                           category: expense.category, account: expense.account)
        context.insert(copy)
        saveAndRefresh()
        Haptics.success()
    }

    private func delete(_ entries: [Entry]) {
        guard !entries.isEmpty else { return }
        Haptics.warning()
        // Off the screen first, so no row reads a model that's gone.
        let doomed = Set(entries.map(\.id))
        history.removeAll { doomed.contains($0.id) }
        var debts: [DebtEntry] = []
        for entry in entries where !entry.item.isGone {
            switch entry.item {
            case .expense(let expense): context.delete(expense)
            case .transferIn(let transfer), .transferOut(let transfer): context.delete(transfer)
            case .adjustment(let adjustment): context.delete(adjustment)
            case .debt(let entry): debts.append(entry)
            }
        }
        // These settle or reopen the person's ledger, and save as they go.
        for entry in debts { DebtLedger.delete(entry, in: context) }
        saveAndRefresh()
    }

    private func saveAndRefresh() {
        context.safeSave()
        WidgetRefresh.refresh(using: context)
        NotificationManager.refreshDailyReminder(using: context)
    }

    // MARK: - Timeline

    private func timelineHeader(_ shown: Shown) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(timelineTitle)
                .font(.tula(.title3, weight: .bold))
            Spacer(minLength: Spacing.sm)
            Text(timelineSummary(shown))
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.bottom, Spacing.md)
    }

    private func timelineGroup(_ group: EntryGroup) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(group.label)
                .font(.tula(.footnote))
                .foregroundStyle(.secondary)

            Card(padding: 0, cornerRadius: CornerRadius.medium) {
                VStack(spacing: 0) {
                    ForEach(group.entries) { entry in
                        selectableRow(entry)
                        if entry.id != group.entries.last?.id {
                            Divider().padding(.leading, 64)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func timelineRow(_ item: TimelineItem) -> some View {
        switch item {
        case .expense(let expense):
            Button {
                Haptics.tap()
                editingExpense = expense
            } label: {
                ExpenseRow(expense: expense, showTimeOnly: true)
                    .padding(.horizontal, Spacing.md)
            }
            .buttonStyle(PlainRowButtonStyle())

        case .transferIn(let transfer):
            Button {
                Haptics.tap()
                editingTransfer = transfer
            } label: {
                TransferRow(transfer: transfer, perspective: .incoming)
                    .padding(.horizontal, Spacing.md)
            }
            .buttonStyle(PlainRowButtonStyle())

        case .transferOut(let transfer):
            Button {
                Haptics.tap()
                editingTransfer = transfer
            } label: {
                TransferRow(transfer: transfer, perspective: .outgoing)
                    .padding(.horizontal, Spacing.md)
            }
            .buttonStyle(PlainRowButtonStyle())

        case .debt(let entry):
            Button {
                Haptics.tap()
                openingLedger = entry.debt.map { LedgerSheet(personKey: $0.personKey) }
            } label: {
                DebtEntryRow(entry: entry, showsPerson: true)
                    .padding(.horizontal, Spacing.md)
            }
            .buttonStyle(PlainRowButtonStyle())

        case .adjustment(let adjustment):
            Button {
                Haptics.tap()
                deletingAdjustment = adjustment
            } label: {
                AdjustmentRow(adjustment: adjustment)
                    .padding(.horizontal, Spacing.md)
            }
            .buttonStyle(PlainRowButtonStyle())
            .confirmationDialog(
                "Delete this balance adjustment?",
                isPresented: Binding(
                    get: { deletingAdjustment?.id == adjustment.id },
                    set: { if !$0 { deletingAdjustment = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete", role: .destructive) {
                    context.delete(adjustment)
                    context.safeSave(); WidgetRefresh.refresh(using: context)
                    Haptics.warning()
                    deletingAdjustment = nil
                }
                Button("Cancel", role: .cancel) { deletingAdjustment = nil }
            } message: {
                Text("The account balance will recalculate without this adjustment.")
            }
        }
    }

    private var emptyTimeline: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: "tray")
                .font(.tula(.title))
                .foregroundStyle(.tertiary)
            Text(timelineScope == .all || history.isEmpty ? "No activity yet" : "No activity \(timelineScope.rawValue.lowercased())")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.xl)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
    }
}

/// Sheet identity for a person's ledger, keyed by name rather than by the
/// model so presenting it doesn't lean on the model's conformances.
private struct LedgerSheet: Identifiable {
    let personKey: String
    var id: String { personKey }
}

// MARK: - Timeline Item

enum TimelineItem: Identifiable {
    case expense(Expense)
    case transferIn(Transfer)
    case transferOut(Transfer)
    case adjustment(BalanceAdjustment)
    case debt(DebtEntry)

    var id: UUID {
        switch self {
        case .expense(let e): return e.id
        case .transferIn(let t): return t.id
        case .transferOut(let t): return t.id
        case .adjustment(let a): return a.id
        case .debt(let d): return d.id
        }
    }

    var date: Date {
        switch self {
        case .expense(let e): return e.date
        case .transferIn(let t): return t.date
        case .transferOut(let t): return t.date
        case .adjustment(let a): return a.date
        case .debt(let d): return d.date
        }
    }

    var amount: Double {
        switch self {
        case .expense(let e): return e.amount
        case .transferIn(let t): return t.amount
        case .transferOut(let t): return t.amount
        case .adjustment(let a): return abs(a.delta)
        case .debt(let d): return d.amount
        }
    }

    /// Its model has been deleted; don't read anything else from it.
    var isGone: Bool {
        switch self {
        case .expense(let e): return e.isGone
        case .transferIn(let t), .transferOut(let t): return t.isGone
        case .adjustment(let a): return a.isGone
        case .debt(let d): return d.isGone
        }
    }
}

// MARK: - Transfer Row

struct TransferRow: View {
    let transfer: Transfer
    let perspective: TransferPerspective
    @PrimaryCurrency private var currencyCode

    enum TransferPerspective { case incoming, outgoing }

    private var icon: String {
        switch transfer.kind {
        case .cardBillPayment: return "indianrupeesign.circle.fill"
        case .withdrawal:      return "arrow.up.right.circle.fill"
        case .deposit:         return "arrow.down.left.circle.fill"
        case .topUp:           return "plus.circle.fill"
        case .generic:         return "arrow.left.arrow.right.circle.fill"
        }
    }

    private var label: String { Self.label(transfer, perspective) }

    static func label(_ transfer: Transfer, _ perspective: TransferPerspective) -> String {
        switch transfer.kind {
        case .cardBillPayment:
            return perspective == .incoming ? "You paid" : "Paid \(transfer.toAccount?.name ?? "card")"
        case .withdrawal:
            return perspective == .incoming ? "Cash withdrawn" : "Withdrew cash"
        case .deposit:
            return perspective == .incoming ? "Cash deposited" : "Deposited cash"
        case .topUp:
            let isBankTarget = transfer.toAccount?.kind == .bank
            if perspective == .incoming {
                if let from = transfer.fromAccount {
                    return isBankTarget ? "Money in from \(from.name)" : "Top up from \(from.name)"
                }
                return isBankTarget ? "Money in" : "Top up"
            } else {
                if let to = transfer.toAccount {
                    return isBankTarget ? "Money in to \(to.name)" : "Top up to \(to.name)"
                }
                return isBankTarget ? "Money in" : "Top up"
            }
        case .generic:
            if let other = (perspective == .incoming ? transfer.fromAccount : transfer.toAccount) {
                return perspective == .incoming ? "From \(other.name)" : "To \(other.name)"
            }
            return "Transfer"
        }
    }

    private var color: Color {
        perspective == .incoming ? .green : .blue
    }

    private var amountPrefix: String {
        perspective == .incoming ? "+" : "−"
    }

    var body: some View {
        // A row redraws from its model's deletion before the list drops it; never read a deleted model.
        if transfer.isGone {
            EmptyView()
        } else {
            liveBody
        }
    }

    @ViewBuilder private var liveBody: some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.15))
                    .frame(width: 40, height: 40)
                Image(systemName: icon)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(color)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.tula(.subheadline, weight: .semibold))
                    .lineLimit(1)
                if let note = transfer.note, !note.isEmpty {
                    Text(note)
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: Spacing.xs)

            VStack(alignment: .trailing, spacing: 2) {
                Text("\(amountPrefix)\(Currency.format(transfer.amount, code: currencyCode))")
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(color)
                Text(relativeDateString(for: transfer.date))
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, Spacing.sm)
    }

    private func relativeDateString(for date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

// MARK: - Adjustment Row

struct AdjustmentRow: View {
    let adjustment: BalanceAdjustment
    @PrimaryCurrency private var currencyCode

    private var title: String {
        let amount = Currency.whole(adjustment.resultingBalance, code: currencyCode)
        return adjustment.account?.kind == .creditCard ? "\(amount) left to pay" : "Balance was \(amount)"
    }

    var body: some View {
        // A row redraws from its model's deletion before the list drops it; never read a deleted model.
        if adjustment.isGone {
            EmptyView()
        } else {
            liveBody
        }
    }

    @ViewBuilder private var liveBody: some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                Circle()
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: 40, height: 40)
                Image(systemName: "slider.horizontal.3")
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.tula(.subheadline, weight: .semibold))
                    .lineLimit(1)
                Text(adjustment.source == .billPayment ? "Updated after a bill payment" : "Updated by you")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: Spacing.xs)

            // No amount: the change is Tula's own correction, not money that moved.
            Text(relativeDateString(for: adjustment.date))
                .font(.tula(.caption2))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, Spacing.sm)
    }

    private func relativeDateString(for date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}
