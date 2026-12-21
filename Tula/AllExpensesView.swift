import SwiftUI
import SwiftData

/// Full list of every expense, grouped by day. Uses native `.insetGrouped`
/// list style with `.swipeActions` — the Loan Tracker pattern. iOS handles
/// the row clipping, swipe animation, and corner radius natively, so swipes
/// never break the card shape.
///
/// Search matches across merchant, note, category, account, and amount.
/// Opened from Home → "See all".
struct AllExpensesView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Expense.date, order: .reverse) private var queriedExpenses: [Expense]
    @Query(sort: \Category.sortOrder) private var queriedCategories: [Category]
    @Query(sort: \Account.sortOrder) private var queriedAccounts: [Account]
    private let privacy = PrivacySession.shared

    /// Search and filters only ever see what may be itemised.
    private var allExpenses: [Expense] { privacy.visible(queriedExpenses) }
    private var allCategories: [Category] { privacy.visibleCategories(queriedCategories) }
    private var allAccounts: [Account] { privacy.visibleAccounts(queriedAccounts) }
    @PrimaryCurrency private var currencyCode

    @State private var searchText: String = ""
    @State private var editingExpense: Expense?
    @State private var expenseToDelete: Expense?
    @State private var isSearchPresented: Bool = false

    // Filter state — kept on this view so it survives the sheet open/close.
    @State private var filter: ExpenseFilter = .empty
    @State private var showingFilterSheet = false
    @State private var sortOrder: SortOrder = .dateNewest

    enum SortOrder: String, CaseIterable {
        case dateNewest = "Newest First"
        case dateOldest = "Oldest First"
        case amountHighest = "Highest Amount"
        case amountLowest = "Lowest Amount"
    }

    /// Optional preset filter passed in from another screen (e.g. Stats
    /// → tap "Top Category" deep-links here with that category preselected).
    /// nil means "no preset" — the user starts unfiltered.
    private let presetFilter: ExpenseFilter?

    /// When true, the search bar is focused with the keyboard showing
    /// as soon as the view appears.
    private let startSearchFocused: Bool

    init(presetFilter: ExpenseFilter? = nil, startSearchFocused: Bool = false) {
        self.presetFilter = presetFilter
        self.startSearchFocused = startSearchFocused
        if let preset = presetFilter {
            _filter = State(initialValue: preset)
        }
    }

    // MARK: - Filtering & Grouping

    private struct DaySection: Identifiable {
        let id: Date
        let label: String
        let expenses: [Expense]
        let total: Double
    }

    /// Everything the body needs, derived in a single pass. Built once per
    /// render (see `body`) rather than recomputed by each of the several
    /// call sites that used to read `filtered` / `sections` / `grandTotal`.
    private struct Snapshot {
        let filtered: [Expense]
        let sections: [DaySection]
        let grandTotal: Double
        var isEmpty: Bool { filtered.isEmpty }
    }

    /// Combined search + filter pipeline. Filter clauses are ANDed; search
    /// is the final fuzzy pass over what filters left behind.
    private func applyFilters() -> [Expense] {
        let afterFilters = allExpenses.filter { filter.matches($0) }
        let trimmed = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !trimmed.isEmpty else { return afterFilters }
        let queryAmount = Double(trimmed)
        return afterFilters.filter { expense in
            if let m = expense.merchant?.lowercased(), FuzzyMatcher.searchContains(m, query: trimmed) { return true }
            if let n = expense.note?.lowercased(), FuzzyMatcher.searchContains(n, query: trimmed) { return true }
            if let c = expense.category?.name.lowercased(), FuzzyMatcher.searchContains(c, query: trimmed) { return true }
            if let a = expense.account?.name.lowercased(), FuzzyMatcher.searchContains(a, query: trimmed) { return true }
            if let queryAmount, abs(expense.amount - queryAmount) < 0.01 {
                return true
            }
            return false
        }
    }

    private func makeSnapshot() -> Snapshot {
        let filtered = applyFilters()
        let grandTotal = filtered.reduce(0) { $0 + $1.amount }
        let cal = Calendar.current
        let sections: [DaySection]

        // For amount-based sorts, flatten into a single section
        switch sortOrder {
        case .amountHighest:
            let sorted = filtered.sorted { $0.amount > $1.amount }
            sections = sorted.isEmpty ? [] : [DaySection(id: .distantPast, label: "By Amount", expenses: sorted, total: grandTotal)]
        case .amountLowest:
            let sorted = filtered.sorted { $0.amount < $1.amount }
            sections = sorted.isEmpty ? [] : [DaySection(id: .distantPast, label: "By Amount", expenses: sorted, total: grandTotal)]
        case .dateNewest, .dateOldest:
            let dateAscending = sortOrder == .dateOldest
            let groupedByDay = Dictionary(grouping: filtered) { cal.startOfDay(for: $0.date) }
            sections = groupedByDay.keys.sorted(by: dateAscending ? (<) : (>)).map { day in
                let dayExpenses = (groupedByDay[day] ?? []).sorted {
                    dateAscending ? $0.date < $1.date : $0.date > $1.date
                }
                let label: String
                if cal.isDateInToday(day) {
                    label = "Today"
                } else if cal.isDateInYesterday(day) {
                    label = "Yesterday"
                } else {
                    label = day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
                }
                return DaySection(
                    id: day,
                    label: label,
                    expenses: dayExpenses,
                    total: dayExpenses.reduce(0) { $0 + $1.amount }
                )
            }
        }
        return Snapshot(filtered: filtered, sections: sections, grandTotal: grandTotal)
    }

    // MARK: - Body
    //
    // No outer NavigationStack — this view is wrapped by its presenter:
    //   • As a sheet from Home: presenter wraps in NavigationStack
    //   • As a pushed destination from Stats: parent's NavigationStack hosts
    // Wrapping ourselves caused nested-stack runtime warnings and a
    // blank "destination" page when navigated to as a push.

    var body: some View {
        let snapshot = makeSnapshot()
        VStack(spacing: 0) {
            // Active filter chips — only visible when filters are set.
            // Sits above the list to make it obvious what's narrowing
            // the results and to provide one-tap removal. Bottom gap
            // larger than top so the chips visually attach to the
            // search bar above them, with breathing room before the
            // first day-section header below.
            if filter.hasAnyFilter {
                ActiveFilterChipBar(
                    filter: $filter,
                    currencyCode: currencyCode,
                    allCategories: allCategories,
                    allAccounts: allAccounts
                )
                .padding(.horizontal, Spacing.lg)
                .padding(.top, Spacing.sm)
                .padding(.bottom, Spacing.md)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Group {
                if snapshot.isEmpty {
                    emptyState
                        .frame(maxHeight: .infinity)
                        .background(Color(uiColor: .systemGroupedBackground))
                } else {
                    expensesList(snapshot.sections)
                }
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: filter.hasAnyFilter)
        .background {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [Color.tulaBrandFallback.opacity(0.12), Color.tulaBrandFallback.opacity(0.05), Color.tulaBackground],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 400)
                Color.tulaBackground
            }
            .ignoresSafeArea()
        }
        .navigationTitle("Activity")
        .tulaNavigationSubtitle(subtitleText(for: snapshot))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(
            text: $searchText,
            isPresented: $isSearchPresented,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search by merchant, category, amount"
        )
        .task {
            guard startSearchFocused else { return }
            try? await Task.sleep(for: .milliseconds(300))
            isSearchPresented = true
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    Haptics.tap()
                    showingFilterSheet = true
                } label: {
                    // Show the badge when any filter is active so the
                    // entry point reads as "currently filtered".
                    Image(systemName: filter.hasAnyFilter
                          ? "line.3.horizontal.decrease.circle.fill"
                          : "line.3.horizontal.decrease.circle")
                        .font(.tula(.body, weight: .medium))
                }
                .tint(filter.hasAnyFilter ? Color.tulaBrandFallback : .primary)
                .accessibilityLabel("Filters")
                .accessibilityHint("Opens filter options")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ForEach(SortOrder.allCases, id: \.self) { order in
                        Button {
                            withAnimation(AppAnimation.snappy) {
                                sortOrder = order
                            }
                        } label: {
                            if order == sortOrder {
                                Label(order.rawValue, systemImage: "checkmark")
                            } else {
                                Text(order.rawValue)
                            }
                        }
                    }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.tula(.footnote, weight: .semibold))
                }
                .tint(.primary)
                .accessibilityLabel("Sort")
                .accessibilityValue(sortOrder.rawValue)
            }
        }
        .sensoryFeedback(trigger: editingExpense) { _, _ in
            Haptics.isEnabled ? .impact(flexibility: .solid, intensity: 0.6) : nil
        }
        .sheet(item: $editingExpense) { expense in
            AddExpenseView(existingExpense: expense)
        }
        .sheet(isPresented: $showingFilterSheet) {
            FilterSheet(
                filter: $filter,
                categories: allCategories.filter { !$0.isArchived },
                accounts: allAccounts.filter { !$0.isArchived },
                currencyCode: currencyCode
            )
        }
        // One dialog for the whole list, driven by the optional item —
        // rather than one `confirmationDialog` modifier per row.
        .confirmationDialog(
            "Delete this expense?",
            isPresented: Binding(
                get: { expenseToDelete != nil },
                set: { if !$0 { expenseToDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: expenseToDelete
        ) { expense in
            Button("Delete", role: .destructive) {
                delete(expense)
                expenseToDelete = nil
            }
            Button("Cancel", role: .cancel) {
                expenseToDelete = nil
            }
        } message: { _ in
            Text("This action can't be undone.")
        }
    }

    /// Subtitle showing transaction count + grand total.
    private func subtitleText(for snapshot: Snapshot) -> String {
        guard !snapshot.isEmpty else { return "" }
        let count = snapshot.filtered.count
        let countText = String(AttributedString(localized: "^[\(count) transaction](inflect: true)").characters)
        return "\(countText) · \(Currency.format(snapshot.grandTotal, code: currencyCode))"
    }

    // MARK: - List

    /// Native iOS grouped list. Each day becomes a Section with a header
    /// showing the day label + the day's total. Rows have proper swipe
    /// actions that respect the section's rounded corners.
    private func expensesList(_ sections: [DaySection]) -> some View {
        List {
            let hidden = privacy.privateAggregate(queriedExpenses.filter { filter.matches($0) })
            if !hidden.isEmpty {
                Section {
                    PrivateAggregateRow(aggregate: hidden)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            ForEach(sections) { section in
                Section {
                    ForEach(section.expenses) { expense in
                        Button {
                            Haptics.tap()
                            editingExpense = expense
                        } label: {
                            ExpenseRow(expense: expense, showTimeOnly: true)
                        }
                        .buttonStyle(.plain)
                        // Let the row control its own height. We add 2pt
                        // top/bottom for subtle breathing room between
                        // tiles — fully tight read as a dense table, this
                        // gives just enough air to feel like individual
                        // items without making the list feel sparse.
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                expenseToDelete = expense
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(.red)

                            Button {
                                Haptics.tap()
                                editingExpense = expense
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            .tint(.blue)
                        }
                        .contextMenu {
                            Button {
                                Haptics.tap()
                                editingExpense = expense
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            Button { duplicate(expense) } label: {
                                Label("Duplicate", systemImage: "plus.square.on.square")
                            }
                            PrivateExpenseMenuItems(expense: expense)
                            Divider()
                            Button(role: .destructive) { expenseToDelete = expense } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        } preview: {
                            ExpenseContextPreview(expense: expense)
                        }
                    }
                } header: {
                    sectionHeader(section)
                        .font(.tula(.subheadline, weight: .medium))
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
    }

    /// Day label + day total. Side by side when it fits, stacked at larger
    /// Dynamic Type sizes so neither value truncates.
    private func sectionHeader(_ section: DaySection) -> some View {
        let label = Text(section.label)
            .font(.tula(.caption, weight: .semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .tracking(0.5)
        let total = Text(Currency.format(section.total, code: currencyCode))
            .font(.tula(.caption, weight: .semibold))
            .foregroundStyle(.secondary)
            .monospacedDigit()
        return ViewThatFits(in: .horizontal) {
            HStack {
                label
                Spacer()
                total
            }
            VStack(alignment: .leading, spacing: Spacing.xs) {
                label
                total
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Actions

    private func duplicate(_ expense: Expense) {
        let copy = Expense(
            amount: expense.amount,
            date: .now,
            merchant: expense.merchant,
            note: expense.note,
            source: .manual,
            category: expense.category,
            account: expense.account
        )
        context.insert(copy)
        context.safeSave(); WidgetRefresh.refresh(using: context)
        NotificationManager.refreshDailyReminder(using: context)
        Haptics.success()
    }

    private func delete(_ expense: Expense) {
        Haptics.warning()
        context.delete(expense)
        context.safeSave()
        WidgetRefresh.refresh(using: context)
        NotificationManager.refreshDailyReminder(using: context)
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(spacing: Spacing.md) {
            if searchText.isEmpty {
                // Branded empty state — breathing balance animation
                TulaBalanceView(tilt: 0, breathing: true, scale: 0.7, showLabel: true)
                    .frame(height: 60)
            } else {
                ZStack {
                    Circle()
                        .fill(Color.tulaBrandFallback.opacity(0.10))
                        .frame(width: 56, height: 56)
                    Image(systemName: "magnifyingglass")
                        .font(.tula(.title2))
                        .foregroundStyle(Color.tulaBrandFallback)
                }
            }
            VStack(spacing: 4) {
                Text(searchText.isEmpty ? "Nothing here yet" : "No matches")
                    .font(.tula(.subheadline, weight: .semibold))
                Text(searchText.isEmpty
                     ? "Logged expenses will appear here"
                     : "Try a different merchant, category, or amount")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(searchText.isEmpty ? "No expenses found" : "No matching expenses")
    }
}
