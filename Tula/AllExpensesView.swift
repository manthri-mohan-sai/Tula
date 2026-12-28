import SwiftUI
import SwiftData

/// Full list of every expense, grouped by day. Uses native `.insetGrouped`
/// list style with `.swipeActions` — the Loan Tracker pattern. iOS handles
/// the row clipping, swipe animation, and corner radius natively, so swipes
/// never break the card shape.
///
/// Search matches across merchant, note, category, account, amount, and each item's
/// name, category and subcategory.
/// Opened from Home → "See all".
struct AllExpensesView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query(sort: \Expense.date, order: .reverse) private var queriedExpenses: [Expense]
    @Query(sort: \Category.sortOrder) private var queriedCategories: [Category]
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var queriedAccounts: [Account]
    private let privacy = PrivacySession.shared

    /// Search and filters only ever see what may be itemised.
    private var allExpenses: [Expense] { privacy.visible(queriedExpenses) }
    private var allCategories: [Category] { privacy.visibleCategories(queriedCategories) }
    private var allAccounts: [Account] { privacy.visibleAccounts(queriedAccounts) }
    @PrimaryCurrency private var currencyCode

    @State private var searchText: String = ""
    @State private var showingMoneyBack = false
    @State private var editingExpense: Expense?
    @State private var expenseToDelete: Expense?
    @State private var isSearchPresented: Bool = false

    // Filter state — kept on this view so it survives the sheet open/close.
    @State private var filter: ExpenseFilter = .empty
    @State private var showingFilterSheet = false
    @State private var sortOrder: SortOrder = .dateNewest

    /// Multi-select lives in the UIKit list; this view reads only whether it's on.
    @State private var selection = ActivitySelection()
    @State private var confirmingBulkDelete = false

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

    fileprivate struct DaySection: Identifiable {
        let id: Date
        let label: String
        let expenses: [Expense]
        let total: Double
    }

    /// Everything the body needs, derived in a single pass. Built once per
    /// render (see `body`) rather than recomputed by each of the several
    /// call sites that used to read `filtered` / `sections` / `grandTotal`.
    fileprivate struct Snapshot {
        let filtered: [Expense]
        let sections: [DaySection]
        let grandTotal: Double
        /// Some results were found only through an item on the bill. The total is of whole
        /// bills, so next to a search for "milk" it would read as what the milk cost.
        let matchedByItem: Bool
        let itemMatches: [PersistentIdentifier: ItemMatch]
        /// Listed expenses by model ID: selection resolves through this, never by walking the list.
        var list = ActivityListData()
        var isEmpty: Bool { filtered.isEmpty }
    }

    /// What a snapshot depends on. Selecting rows changes none of it, so a two-finger swipe across
    /// hundreds of rows redraws the checkmarks without re-filtering, re-sorting and re-grouping.
    private struct SnapshotKey: Equatable {
        var dataVersion: Int
        var expenseCount: Int
        var search: String
        var filter: ExpenseFilter
        var sort: SortOrder
        var revealed: Bool
    }

    private final class SnapshotCache {
        var key: SnapshotKey?
        var value: Snapshot?
        var generation = 0
        /// Every bill's items, kept while the data is the same, so typing doesn't sort them
        /// all again on each letter.
        var searchable: [PersistentIdentifier: [SearchableItem]] = [:]
        var searchableVersion: Int?
    }

    @State private var snapshotCache = SnapshotCache()

    private func currentSnapshot() -> Snapshot {
        let key = SnapshotKey(
            dataVersion: SpendingIndex.shared.version,
            expenseCount: queriedExpenses.count,
            search: searchText,
            filter: filter,
            sort: sortOrder,
            revealed: privacy.privateRevealed
        )
        if key == snapshotCache.key, let cached = snapshotCache.value { return cached }
        var snapshot = makeSnapshot()
        let hidden = privacy.privateAggregate(queriedExpenses.filter { filter.matches($0) })
        snapshotCache.generation += 1
        snapshot.list = ActivityListData(
            generation: snapshotCache.generation,
            sections: snapshot.sections.map { section in
                .init(id: section.id, label: section.label, total: section.total, ids: section.expenses.map(\.persistentModelID))
            },
            byID: Dictionary(snapshot.filtered.map { ($0.persistentModelID, $0) }, uniquingKeysWith: { first, _ in first }),
            hidden: hidden.isEmpty ? nil : hidden,
            itemMatches: snapshot.itemMatches
        )
        snapshotCache.key = key
        snapshotCache.value = snapshot
        return snapshot
    }

    /// One item on a bill, ready to search.
    fileprivate struct SearchableItem {
        let name: String
        let quantity: Int
        let price: Double?
        /// Its name, own category and subcategory, lowercased.
        let terms: [String]
    }

    private struct SearchResult {
        var expenses: [Expense]
        /// At least one bill was found only through its items.
        var matchedByItem = false
        var itemMatches: [PersistentIdentifier: ItemMatch] = [:]
    }

    /// Combined search + filter pipeline. Filter clauses are ANDed; search
    /// is the final fuzzy pass over what filters left behind.
    private func applyFilters() -> SearchResult {
        let afterFilters = allExpenses.filter { filter.matches($0) }
        let trimmed = searchText.trimmingCharacters(in: .whitespaces).lowercased()
        guard !trimmed.isEmpty else { return SearchResult(expenses: afterFilters) }
        let queryAmount = Double(trimmed)
        let searchable = searchableItems()
        var result = SearchResult(expenses: [])
        for expense in afterFilters {
            let items = (searchable[expense.persistentModelID] ?? []).filter { item in
                item.terms.contains { FuzzyMatcher.searchContains($0, query: trimmed) }
            }
            let matchesBill = matches(expense, query: trimmed, amount: queryAmount)
            guard matchesBill || !items.isEmpty else { continue }
            result.expenses.append(expense)
            if !matchesBill { result.matchedByItem = true }
            if !items.isEmpty {
                let found = items.map { item in (name: item.name, quantity: item.quantity, price: item.price) }
                result.itemMatches[expense.persistentModelID] = ItemMatch(items: found)
            }
        }
        return result
    }

    /// The bill itself, leaving its items aside.
    private func matches(_ expense: Expense, query: String, amount: Double?) -> Bool {
        if let m = expense.merchant?.lowercased(), FuzzyMatcher.searchContains(m, query: query) { return true }
        if let n = expense.note?.lowercased(), FuzzyMatcher.searchContains(n, query: query) { return true }
        if let c = expense.category?.name.lowercased(), FuzzyMatcher.searchContains(c, query: query) { return true }
        if let a = expense.account?.name.lowercased(), FuzzyMatcher.searchContains(a, query: query) { return true }
        if let amount, abs(expense.amount - amount) < 0.01 { return true }
        return false
    }

    /// An item without a saved subcategory is searched under the one Stats counts it in.
    private func searchableItems() -> [PersistentIdentifier: [SearchableItem]] {
        let version = SpendingIndex.shared.version
        if snapshotCache.searchableVersion == version { return snapshotCache.searchable }
        let categoryNames = Dictionary(queriedCategories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var searchable: [PersistentIdentifier: [SearchableItem]] = [:]
        for expense in queriedExpenses where !expense.items.isEmpty {
            searchable[expense.persistentModelID] = expense.orderedItems.map { item in
                let category = item.categoryID.flatMap { categoryNames[$0] }
                let subcategory = item.subcategory ?? (item.categoryID == nil
                    ? ItemTaxonomy.classify(item.name, billCategory: expense.category?.name, available: [])?.subcategory
                    : nil)
                return SearchableItem(name: item.name.capitalized, quantity: item.quantity, price: item.price,
                                      terms: [item.name, category, subcategory].compactMap { $0?.lowercased() })
            }
        }
        snapshotCache.searchable = searchable
        snapshotCache.searchableVersion = version
        return searchable
    }

    private func makeSnapshot() -> Snapshot {
        let result = applyFilters()
        let filtered = result.expenses
        // With a subcategory filter a bill counts only its matching items' share.
        let grandTotal = filtered.reduce(0) { $0 + filter.amount(of: $1) }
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
                    total: dayExpenses.reduce(0) { $0 + filter.amount(of: $1) }
                )
            }
        }
        return Snapshot(filtered: filtered, sections: sections, grandTotal: grandTotal,
                        matchedByItem: result.matchedByItem, itemMatches: result.itemMatches)
    }

    // MARK: - Body
    //
    // No outer NavigationStack — this view is wrapped by its presenter:
    //   • As a sheet from Home: presenter wraps in NavigationStack
    //   • As a pushed destination from Stats: parent's NavigationStack hosts
    // Wrapping ourselves caused nested-stack runtime warnings and a
    // blank "destination" page when navigated to as a push.

    var body: some View {
        let snapshot = currentSnapshot()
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
                        .tulaNavigationSubtitle("")
                } else {
                    ActivityCollectionList(
                        data: snapshot.list,
                        selection: selection,
                        actions: ActivityListActions(
                            open: { editingExpense = $0 },
                            delete: { expenseToDelete = $0 },
                            duplicate: duplicate,
                            deleteSelection: { confirmingBulkDelete = true }
                        ),
                        currencyCode: currencyCode
                    )
                    // Runs under the bars so UIKit, which animates the bar,
                    // also insets the list. Sized by SwiftUI inside the safe
                    // area, the list trailed the bar by a frame when search
                    // closed and the large title was left undrawn.
                    .ignoresSafeArea()
                    .tulaNavigationSubtitle(subtitleText(for: snapshot))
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
        .navigationBarTitleDisplayMode(.large)
        .searchable(
            text: $searchText,
            isPresented: $isSearchPresented,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search merchant, item, category, amount"
        )
        .task {
            guard startSearchFocused else { return }
            try? await Task.sleep(for: .milliseconds(300))
            isSearchPresented = true
        }
        .toolbar {
            if selection.isEditing {
                selectionToolbar(snapshot)
            } else {
                browsingToolbar(canSelect: !snapshot.isEmpty)
            }
        }
        .confirmationDialog(
            "Delete the selected expenses?",
            isPresented: $confirmingBulkDelete,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                let doomed = selection.ids.compactMap { snapshot.list.byID[$0] }
                selection.end()
                deleteMany(doomed)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This action can't be undone.")
        }
        .sensoryFeedback(trigger: editingExpense) { _, _ in
            Haptics.isEnabled ? .impact(flexibility: .solid, intensity: 0.6) : nil
        }
        .sheet(item: $editingExpense) { expense in
            AddExpenseView(existingExpense: expense)
        }
        .sheet(isPresented: $showingMoneyBack) { MoneyBackSheet() }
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

    // MARK: - Toolbars

    @ToolbarContentBuilder
    private func browsingToolbar(canSelect: Bool) -> some ToolbarContent {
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
                Section("Sort") {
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
                }
                // A yearly car allowance or one office payment covering several bills.
                Button { showingMoneyBack = true } label: {
                    Label("Money came back for bills…", systemImage: "arrow.uturn.backward.circle")
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.tula(.footnote, weight: .semibold))
            }
            .tint(.primary)
            .accessibilityLabel("Sort")
            .accessibilityValue(sortOrder.rawValue)
        }
        if canSelect {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Select") {
                    Haptics.tap()
                    selection.begin()
                }
                .font(.tula(.body, weight: .medium))
                .tint(.primary)
            }
        }
    }

    /// Mail and Photos' pattern: select all on the left; actions and Done on the right. The
    /// pieces read the selection themselves, so ticking rows redraws only them.
    @ToolbarContentBuilder
    private func selectionToolbar(_ snapshot: Snapshot) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            ActivitySelectAllButton(selection: selection)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            ActivitySelectionActions(
                selection: selection,
                onDuplicate: {
                    guard let id = selection.ids.first, let expense = snapshot.list.byID[id] else { return }
                    selection.end()
                    duplicate(expense)
                },
                onDelete: { confirmingBulkDelete = true }
            )
            Button("Done") { selection.end() }
                .fontWeight(.semibold)
                .tint(Color.tulaBrandFallback)
        }
    }

    /// Subtitle showing transaction count + grand total.
    private func subtitleText(for snapshot: Snapshot) -> String {
        guard !snapshot.isEmpty else { return "" }
        let count = snapshot.filtered.count
        let countText = String(AttributedString(localized: "^[\(count) transaction](inflect: true)").characters)
        if let sub = filter.subcategory {
            return "\(countText) · \(Currency.format(snapshot.grandTotal, code: currencyCode)) in \(sub.name ?? "everything else")"
        }
        if snapshot.matchedByItem {
            // Only when every bill listed has a priced match, so the figure is never part of the cost.
            let amounts = snapshot.filtered.compactMap { snapshot.itemMatches[$0.persistentModelID]?.amount }
            guard amounts.count == snapshot.filtered.count else { return countText }
            return "\(countText) · \(Currency.format(amounts.reduce(0, +), code: currencyCode)) on these items"
        }
        return "\(countText) · \(Currency.format(snapshot.grandTotal, code: currencyCode))"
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

    /// One save for the lot, then the surfaces that show spending refresh once.
    private func deleteMany(_ expenses: [Expense]) {
        guard !expenses.isEmpty else { return }
        Haptics.warning()
        withAnimation(AppAnimation.snappy) {
            for expense in expenses { context.delete(expense) }
        }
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
                     : "Try a different merchant, item, category, or amount")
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
