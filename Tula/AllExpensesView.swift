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
    private var allCategories: [Category] { privacy.visibleCategories(queriedCategories) }
    private var allAccounts: [Account] { privacy.visibleAccounts(queriedAccounts) }
    @PrimaryCurrency private var currencyCode

    @State private var searchText: String = ""
    /// `searchText` after typing settles; the list filters on this so a fast typist doesn't rescan every expense per keystroke.
    @State private var appliedSearch: String = ""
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
        var namesToken: Int
        var search: String
        var filter: ExpenseFilter
        var sort: SortOrder
        var revealed: Bool
    }

    private final class SnapshotCache {
        var key: SnapshotKey?
        var value: Snapshot?
        var generation = 0
        /// Every bill's searchable text, kept while the data is the same, so typing doesn't
        /// rebuild it on each letter and the scan can run off-main on plain values.
        var docs: [ActivitySearch.Doc] = []
        var docsKey: DocsKey?
        /// The last background search, valid only for its query and data.
        var search: (query: String, docsKey: DocsKey, result: ActivitySearch.Result)?
    }

    private struct DocsKey: Equatable {
        var dataVersion: Int
        var expenseCount: Int
        /// Category and account names; renaming one doesn't touch any expense.
        var namesToken: Int
    }

    private var currentNamesToken: Int {
        ActivitySearch.namesToken(categories: queriedCategories.map { ($0.id, $0.name) },
                                  accounts: queriedAccounts.map { ($0.id, $0.name) })
    }

    private var currentDocsKey: DocsKey {
        DocsKey(dataVersion: SpendingIndex.shared.version, expenseCount: queriedExpenses.count, namesToken: currentNamesToken)
    }

    @State private var snapshotCache = SnapshotCache()

    private func currentSnapshot() -> Snapshot {
        let key = SnapshotKey(
            dataVersion: SpendingIndex.shared.version,
            expenseCount: queriedExpenses.count,
            namesToken: currentNamesToken,
            search: appliedSearch,
            filter: filter,
            sort: sortOrder,
            revealed: privacy.privateRevealed
        )
        if key == snapshotCache.key, let cached = snapshotCache.value { return cached }
        let pass = filterPass()
        var snapshot = makeSnapshot(from: pass.visible)
        let hidden = pass.hidden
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

    private struct SearchResult {
        var expenses: [Expense]
        /// At least one bill was found only through its items.
        var matchedByItem = false
        var itemMatches: [PersistentIdentifier: ItemMatch] = [:]
    }

    /// What the filters keep, split into what the list shows and the "Private" line.
    /// The query is newest first, so a date filter (Home's hero opens this month) reads
    /// only its window instead of every expense ever logged.
    private func filterPass() -> (visible: [Expense], hidden: PrivateAggregate) {
        let window: ArraySlice<Expense>
        if filter.dateRange == .anytime {
            window = queriedExpenses[...]
        } else {
            let (start, end) = filter.dateRange.interval()
            window = NewestFirst.slice(queriedExpenses, from: start, to: end, date: \.date)
        }
        return privacy.split(window.lazy.filter { filter.matches($0) })
    }

    /// Search over what the filters kept. Filter clauses are ANDed; search
    /// is the final fuzzy pass over what filters left behind.
    private func applySearch(to afterFilters: [Expense]) -> SearchResult {
        let trimmed = ActivitySearch.normalize(appliedSearch)
        guard !trimmed.isEmpty else { return SearchResult(expenses: afterFilters) }
        let match = searchMatch(for: trimmed)
        var result = SearchResult(expenses: [])
        for expense in afterFilters where match.matched.contains(expense.persistentModelID) {
            let id = expense.persistentModelID
            result.expenses.append(expense)
            if match.itemOnly.contains(id) { result.matchedByItem = true }
            if let items = match.items[id] {
                result.itemMatches[id] = ItemMatch(items: items.map { (name: $0.name, quantity: $0.quantity, price: $0.price) })
            }
        }
        return result
    }

    /// The background result when it's for this query and data; otherwise the same scan inline
    /// (data changed under an active search), so results never depend on timing.
    private func searchMatch(for query: String) -> ActivitySearch.Result {
        let key = currentDocsKey
        if let cached = snapshotCache.search, cached.query == query, cached.docsKey == key { return cached.result }
        let result = ActivitySearch.run(docs: searchDocs(), query: query)
        snapshotCache.search = (query, key, result)
        return result
    }

    /// Debounced query, scanned off-main. A newer keystroke cancels this task and the scan with it.
    private func runSearch(_ text: String) async {
        let query = ActivitySearch.normalize(text)
        let key = currentDocsKey
        let docs = searchDocs()
        let work = Task.detached(priority: .userInitiated) { ActivitySearch.run(docs: docs, query: query) }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else { return }
        snapshotCache.search = (query, key, result)
        appliedSearch = text
    }

    /// Value snapshot of every expense for searching. An item without a saved subcategory
    /// is searched under the one Stats counts it in.
    private func searchDocs() -> [ActivitySearch.Doc] {
        let key = currentDocsKey
        if snapshotCache.docsKey == key { return snapshotCache.docs }
        let categoryNames = Dictionary(queriedCategories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let docs = queriedExpenses.map { expense in
            let items: [ActivitySearch.Item] = expense.items.isEmpty ? [] : expense.orderedItems.map { item in
                let category = item.categoryID.flatMap { categoryNames[$0] }
                let subcategory = item.subcategory ?? (item.categoryID == nil
                    ? ItemTaxonomy.classify(item.name, billCategory: expense.category?.name, available: [])?.subcategory
                    : nil)
                return ActivitySearch.Item(name: item.name.capitalized, quantity: item.quantity, price: item.price,
                                           terms: [item.name, category, subcategory].compactMap { $0?.lowercased() })
            }
            return ActivitySearch.Doc(
                id: expense.persistentModelID,
                merchant: expense.merchant?.lowercased(),
                note: expense.note?.lowercased(),
                category: expense.category?.name.lowercased(),
                account: expense.account?.name.lowercased(),
                amount: expense.amount,
                items: items
            )
        }
        snapshotCache.docs = docs
        snapshotCache.docsKey = key
        return docs
    }

    private func makeSnapshot(from afterFilters: [Expense]) -> Snapshot {
        let result = applySearch(to: afterFilters)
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
            // `filtered` keeps the query's newest-first order, so days are already contiguous.
            let ordered: [Expense] = sortOrder == .dateOldest ? filtered.reversed() : filtered
            sections = NewestFirst.runs(ordered) { cal.startOfDay(for: $0.date) }.map { run in
                let day = run.key
                let dayExpenses = run.items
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

    /// Active filters with one-tap removal. In the list they're its first row, so they scroll
    /// and stretch with the title and search bar. The bigger gap below keeps them attached to
    /// the search bar rather than the first day.
    private var filterChips: some View {
        ActiveFilterChipBar(
            filter: $filter,
            currencyCode: currencyCode,
            allCategories: allCategories,
            allAccounts: allAccounts
        )
        .padding(.horizontal, Spacing.lg)
        .padding(.top, Spacing.sm)
        .padding(.bottom, Spacing.md)
    }

    var body: some View {
        let snapshot = currentSnapshot()
        VStack(spacing: 0) {
            // With no results there's no list to scroll, so the chips sit above the empty state.
            if filter.hasAnyFilter && snapshot.isEmpty {
                filterChips
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Group {
                if snapshot.isEmpty {
                    emptyState
                        .frame(maxHeight: .infinity)
                        .background(Color(uiColor: .systemGroupedBackground))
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
                        currencyCode: currencyCode,
                        header: filter.hasAnyFilter ? AnyView(filterChips) : nil
                    )
                    // Runs under the bars so UIKit, which animates the bar,
                    // also insets the list. Sized by SwiftUI inside the safe
                    // area, the list trailed the bar by a frame when search
                    // closed and the large title was left undrawn.
                    .ignoresSafeArea()
                }
            }
        }
        .animation(reduceMotion ? nil : AppAnimation.snappy, value: filter.hasAnyFilter)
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
        .countsUse(.search, when: startSearchFocused || !searchText.isEmpty)
        .navigationTitle("Activity")
        // On the root, not the list: set with the title in the first frame, not once the UIKit list reports in.
        .tulaNavigationSubtitle(subtitleText(for: snapshot))
        .navigationBarTitleDisplayMode(.large)
        .searchable(
            text: $searchText,
            isPresented: $isSearchPresented,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search merchant, item, category, amount"
        )
        .task(id: searchText) {
            // Clearing applies at once; typing waits for a short pause.
            guard !searchText.isEmpty else { appliedSearch = ""; return }
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await runSearch(searchText)
        }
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
            if appliedSearch.isEmpty {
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
                Text(appliedSearch.isEmpty ? "Nothing here yet" : "No matches")
                    .font(.tula(.subheadline, weight: .semibold))
                Text(appliedSearch.isEmpty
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
        .accessibilityLabel(appliedSearch.isEmpty ? "No expenses found" : "No matching expenses")
    }
}
