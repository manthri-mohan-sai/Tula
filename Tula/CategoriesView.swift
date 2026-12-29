import SwiftUI
import SwiftData

// MARK: - This month's spend by category

/// This month's spend by category and subcategory, plus the same days of
/// last month for the change pills. Built off the main thread from the
/// spending index with the Stats screen's own snapshot, so the numbers match
/// Stats exactly. Android's categories screen shows the same.
nonisolated struct CategoryMonthSpend: Sendable {
    var current = StatsSnapshot()
    /// Last month up to the same point, for "▲ 18%".
    var before = StatsSnapshot()
    var monthStart = Date.distantPast

    nonisolated struct Key: Hashable, Sendable { var version: Int; var built: Int; var revealed: Bool; var minute: Date }

    static func make(records: [ExpenseRecord], now: Date, revealed: Bool, calendar: Calendar = .current) -> CategoryMonthSpend {
        let month = calendar.dateInterval(of: .month, for: now) ?? DateInterval(start: now, duration: 1)
        let lastStart = calendar.date(byAdding: .month, value: -1, to: month.start) ?? month.start
        let last = DateInterval(start: lastStart, end: month.start)
        let elapsed = now.timeIntervalSince(month.start)
        let cap = min(last.end, lastStart.addingTimeInterval(max(elapsed, 1)))
        let current = StatsSnapshot.make(records: records, inputs: .init(
            range: month, previousRange: last, isCurrentPeriod: true, monthlyBuckets: false, revealed: revealed, now: now
        ), calendar: calendar)
        let before = StatsSnapshot.make(records: records, inputs: .init(
            range: DateInterval(start: lastStart, end: cap), previousRange: DateInterval(start: lastStart, duration: 0),
            isCurrentPeriod: false, monthlyBuckets: false, revealed: revealed, now: now
        ), calendar: calendar)
        return CategoryMonthSpend(current: current, before: before, monthStart: month.start)
    }

    func amount(_ id: UUID) -> Double { current.categoryTotals.first { $0.id == id }?.amount ?? 0 }
    func amountBefore(_ id: UUID) -> Double { before.categoryTotals.first { $0.id == id }?.amount ?? 0 }

    /// The category's parts by its current subcategories, named ones largest
    /// first and the rest (nil) last. A name since deleted counts as the rest,
    /// as on Stats.
    @MainActor
    static func parts(_ raw: [(name: String?, amount: Double)]?, of category: Category) -> [(name: String?, amount: Double)] {
        SubcategoryParts.merge(raw, of: category)
    }

    @MainActor
    func parts(of category: Category) -> [(name: String?, amount: Double)] {
        Self.parts(current.subcategoryTotals[category.id], of: category)
    }

    @MainActor
    func partsBefore(of category: Category) -> [(name: String?, amount: Double)] {
        Self.parts(before.subcategoryTotals[category.id], of: category)
    }

    /// The change pill's value; nil when there's nothing fair to compare.
    static func change(_ now: Double, _ then: Double) -> SpendChange? {
        SpendChange.between(now, then)
    }
}

/// Recomputes `CategoryMonthSpend` whenever the index or privacy changes.
@MainActor
struct CategorySpendLoader: ViewModifier {
    @Binding var spend: CategoryMonthSpend?
    private let index = SpendingIndex.shared
    private let privacy = PrivacySession.shared

    private var key: CategoryMonthSpend.Key {
        let minute = Date(timeIntervalSinceReferenceDate: (Date.now.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
        return .init(version: index.version, built: index.builtVersion, revealed: privacy.privateRevealed, minute: minute)
    }

    func body(content: Content) -> some View {
        content.task(id: key) {
            let minute = key.minute, revealed = key.revealed
            guard let result = await SnapshotRunner.compute({ CategoryMonthSpend.make(records: $0, now: minute, revealed: revealed) })
            else { return }
            // New numbers never animate the list: rows would slide into place.
            var quiet = Transaction()
            quiet.disablesAnimations = true
            withTransaction(quiet) { spend = result.snapshot }
        }
    }
}

extension Color {
    /// Steps of one colour for a category's subcategories, lightest last;
    /// "everything else" is always neutral grey.
    static func shades(of base: Color, count: Int) -> [Color] {
        (0..<count).map { i in base.opacity(max(0.28, 1 - Double(i) * 0.17)) }
    }
}

// MARK: - Categories

/// This month's spend by category, with each one's subcategory split one tap
/// away. Edit turns the same list into ordering, renaming and archiving.
/// Mirrors the "ship on both" design; Android's CategoriesScreen matches.
struct CategoriesView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    /// Pushed onto another stack (Settings): no stack of its own, and the system back replaces Done.
    private let pushed: Bool

    init(pushed: Bool = false) { self.pushed = pushed }
    @AppStorage("primaryCurrencyCode") private var currencyCode: String = "INR"

    @Query(sort: \Category.sortOrder) private var allCategories: [Category]

    @State private var showingAdd = false
    @State private var editingCategory: Category?
    @State private var editMode: EditMode = .inactive
    @State private var showingPaywall = false
    @State private var spend: CategoryMonthSpend?
    @State private var expanded: UUID?
    /// Row order by spend, fixed once the numbers first arrive so later
    /// updates don't reshuffle rows under the finger.
    @State private var order: [UUID] = []
    /// Rows wait for the first numbers (or a moment), so they appear once, in place.
    @State private var ready = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let privacy = PrivacySession.shared

    /// Private categories are listed only while private items are revealed.
    private var shownCategories: [Category] { privacy.visibleCategories(allCategories) }
    private var activeCategories: [Category] { shownCategories.filter { !$0.isArchived } }
    private var archivedCategories: [Category] { shownCategories.filter { $0.isArchived } }
    private var hiddenPrivateCount: Int { allCategories.count - shownCategories.count }
    private var isEditing: Bool { editMode.isEditing }

    /// Largest spend first while browsing (in the order fixed by `freezeOrder`);
    /// picker order while editing. Categories added since go last.
    private var rows: [Category] {
        guard !isEditing, !order.isEmpty else { return activeCategories }
        let rank = Dictionary(order.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return activeCategories.enumerated().sorted { a, b in
            let x = rank[a.element.id] ?? Int.max, y = rank[b.element.id] ?? Int.max
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
    }

    private func freezeOrder() {
        guard let spend else { return }
        order = activeCategories.enumerated().sorted { a, b in
            let x = spend.amount(a.element.id), y = spend.amount(b.element.id)
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element.id)
    }

    private var expandAnimation: Animation? { reduceMotion ? nil : .snappy(duration: 0.3) }

    private var largest: Double {
        activeCategories.map { spend?.amount($0.id) ?? 0 }.max() ?? 0
    }

    var body: some View {
        StackUnlessPushed(pushed: pushed) {
            categoryList
            .listStyle(.insetGrouped)
            .listSectionSpacing(.compact)
            .navigationTitle("Categories")
            .navigationBarTitleDisplayMode(.large)
            .environment(\.editMode, $editMode)
            .modifier(CategorySpendLoader(spend: $spend))
            .onChange(of: spend == nil) { _, missing in
                guard !missing else { return }
                var quiet = Transaction()
                quiet.disablesAnimations = true
                withTransaction(quiet) {
                    if order.isEmpty { freezeOrder() }
                    ready = true
                }
            }
            .task {
                // If the index is still building, list rows anyway after a moment.
                try? await Task.sleep(for: .milliseconds(600))
                ready = true
            }
            .toolbar { toolbarItems }
            .safeAreaInset(edge: .bottom) { newCategoryButton }
            .sheet(isPresented: $showingAdd) { CategoryFormView() }
            .sheet(item: $editingCategory) { cat in CategoryFormView(category: cat) }
            .paywallSheet(isPresented: $showingPaywall, highlight: .pro)
        }
    }

    private var categoryList: some View {
            List {
                Section {
                    MonthSummary(spend: spend, categories: activeCategories, currencyCode: currencyCode)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                }

                Section {
                    if ready {
                        ForEach(rows) { cat in
                            row(cat)
                                // Rows follow spend while browsing; only edit mode reorders.
                                .moveDisabled(!isEditing)
                            if isOpen(cat) {
                                splitRow(cat)
                            }
                        }
                        .onMove(perform: moveActive)
                    }
                } footer: {
                    if isEditing {
                        Text("Drag to set the order in pickers. Tap one to rename it, change its colour or archive it.")
                            .font(.tula(.footnote))
                    }
                }

                if hiddenPrivateCount > 0 {
                    Section {
                        Button {
                            Task { await privacy.setPrivateRevealed(true) }
                        } label: {
                            Label(hiddenPrivateCount == 1 ? "1 private category" : "\(hiddenPrivateCount) private categories",
                                  systemImage: "lock.fill")
                        }
                    } footer: {
                        Text("Unlock to show and edit private categories.")
                            .font(.tula(.footnote))
                    }
                }

                if !archivedCategories.isEmpty {
                    Section("Archived") {
                        ForEach(archivedCategories) { cat in archivedRow(cat) }
                    }
                }
            }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
                if !pushed {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Done") { dismiss() }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if activeCategories.count > 1 {
                        Button(isEditing ? "Done" : "Edit") {
                            Haptics.tap()
                            let leaving = isEditing
                            withAnimation(reduceMotion ? nil : AppAnimation.gentle) {
                                expanded = nil
                                editMode = leaving ? .inactive : .active
                                if leaving { freezeOrder() }
                            }
                        }
                        .fontWeight(isEditing ? .semibold : .regular)
                    }
                }
    }

    private var newCategoryButton: some View {
                Button {
                    Haptics.tap()
                    showingAdd = true
                } label: {
                    Label("New category", systemImage: "plus")
                        .font(.tula(.subheadline, weight: .semibold))
                        .padding(.horizontal, Spacing.sm)
                        .padding(.vertical, 4)
                }
                .tulaProminentButtonStyle()
                .tint(Color.tulaBrandFallback)
                .padding(.bottom, Spacing.sm)
    }

    @ViewBuilder
    private func row(_ cat: Category) -> some View {
        if cat.isGone {
            EmptyView()
        } else {
            let parts = spend?.parts(of: cat) ?? []
            let open = isOpen(cat)
            Button {
                Haptics.tap()
                if isEditing || parts.isEmpty {
                    editingCategory = cat
                } else {
                    withAnimation(expandAnimation) { expanded = open ? nil : cat.id }
                }
            } label: {
                    CategorySpendRow(
                        category: cat,
                        amount: spend?.amount(cat.id) ?? 0,
                        change: spend.flatMap { CategoryMonthSpend.change($0.amount(cat.id), $0.amountBefore(cat.id)) },
                        largest: largest,
                        editing: isEditing,
                        expandable: !parts.isEmpty,
                        open: open,
                        currencyCode: currencyCode
                    )
            }
            .buttonStyle(.plain)
            .listRowSeparator(open ? .hidden : .automatic, edges: .bottom)
            .contextMenu { contextActions(cat) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Archive") { archive(cat) }.tint(.orange)
                Button("Edit") { editingCategory = cat }.tint(.gray)
            }
        }
    }

    private func isOpen(_ cat: Category) -> Bool {
        !isEditing && expanded == cat.id && !(spend?.parts(of: cat) ?? []).isEmpty
    }

    /// The opened category's split, as its own row so the list animates it
    /// like any inserted row instead of stretching the category row.
    private func splitRow(_ cat: Category) -> some View {
        CategorySplitPanel(category: cat, parts: spend?.parts(of: cat) ?? [],
                           monthStart: spend?.monthStart ?? .now, currencyCode: currencyCode)
            .listRowSeparator(.hidden, edges: .top)
            .moveDisabled(true)
            .transition(.opacity)
    }

    @ViewBuilder
    private func contextActions(_ cat: Category) -> some View {
        Button { editingCategory = cat } label: { Label("Edit", systemImage: "pencil") }
        Button {
            Task {
                await PrivacyActions.setCategoryPrivate(cat, !cat.isPrivate, context: context, onNeedsPro: { showingPaywall = true })
            }
        } label: {
            if cat.isPrivate {
                Label("Remove from private", systemImage: "lock.open")
            } else {
                Label("Mark private", systemImage: "lock")
            }
        }
        Button { archive(cat) } label: { Label("Archive", systemImage: "archivebox") }
    }

    private func archivedRow(_ cat: Category) -> some View {
        HStack(spacing: Spacing.md) {
            CategoryIcon(category: cat, size: 34)
            Text(cat.name)
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button("Unarchive") {
                Haptics.tap()
                unarchive(cat)
            }
            .font(.tula(.caption, weight: .semibold))
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .tint(Color.tulaBrandFallback)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            Haptics.tap()
            editingCategory = cat
        }
    }

    // MARK: - Reorder

    /// Updates the `sortOrder` of every active category to match the new
    /// order, in steps of 10 so later edits rarely need a renumber.
    private func moveActive(from source: IndexSet, to destination: Int) {
        var items = activeCategories
        items.move(fromOffsets: source, toOffset: destination)
        for (index, cat) in items.enumerated() {
            cat.sortOrder = index * 10
        }
        context.safeSave()
        Haptics.tap()
    }

    private func archive(_ cat: Category) {
        cat.isArchived = true
        context.safeSave()
        Haptics.success()
    }

    private func unarchive(_ cat: Category) {
        cat.isArchived = false
        context.safeSave()
        Haptics.success()
    }
}

// MARK: - Pieces

/// The category's symbol in a tinted rounded square.
struct CategoryIcon: View {
    let category: Category
    var size: CGFloat = 36

    var body: some View {
        let color = Color(hex: category.colorHex)
        Image(systemName: category.iconKey)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).fill(color.opacity(0.16)))
            .opacity(category.isArchived ? 0.6 : 1)
            .accessibilityHidden(true)
    }
}

/// "December 2026 · ₹24,680 · ₹1,920 less than November · 7 categories",
/// with every category's share in one bar.
private struct MonthSummary: View {
    let spend: CategoryMonthSpend?
    let categories: [Category]
    let currencyCode: String

    var body: some View {
        let s = spend?.current
        let shown = categories.compactMap { c -> (Category, Double)? in
            let a = spend?.amount(c.id) ?? 0
            return a > 0 ? (c, a) : nil
        }.sorted { $0.1 > $1.1 }
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text((spend?.monthStart ?? .now).formatted(.dateTime.month(.wide).year()))
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(.secondary)
            Text(Currency.format(s?.total ?? 0, code: currencyCode))
                .font(.tulaHeroAmount)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .monospacedDigit()
                .contentTransition(.numericText())
                .redacted(reason: spend == nil ? .placeholder : [])
            Text(caption(s, count: shown.count))
                .font(.tula(.footnote))
                .foregroundStyle(.secondary)
            if !shown.isEmpty {
                SpendBlocks(amounts: shown.map(\.1), colors: shown.map { Color(hex: $0.0.colorHex) }, height: 12)
                    .padding(.top, 4)
            }
        }
        .padding(Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous).fill(Color.tulaCardSurface))
        .accessibilityElement(children: .combine)
    }

    private func caption(_ s: StatsSnapshot?, count: Int) -> String {
        guard let s else { return " " }
        let cats = "\(count) \(count == 1 ? "category" : "categories")"
        let diff = s.total - s.comparablePreviousTotal
        guard s.comparablePreviousTotal > 0, abs(diff) >= 1 else { return cats }
        let lastMonth = Calendar.current.date(byAdding: .month, value: -1, to: spend?.monthStart ?? .now) ?? .now
        let name = lastMonth.formatted(.dateTime.month(.wide))
        return "\(Currency.format(abs(diff), code: currencyCode)) \(diff < 0 ? "less" : "more") than \(name) by now · \(cats)"
    }
}

/// Icon, name, change from last month, share of the biggest, amount.
private struct CategorySpendRow: View {
    let category: Category
    let amount: Double
    let change: SpendChange?
    let largest: Double
    let editing: Bool
    let expandable: Bool
    let open: Bool
    let currencyCode: String

    var body: some View {
        HStack(spacing: Spacing.md) {
            CategoryIcon(category: category)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(category.name)
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if SubcategoryReview.pending(category.id) != nil {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 7, height: 7)
                            .accessibilityLabel("Subcategories to review")
                    }
                    if !editing, let change { ChangePill(change: change) }
                }
                if !editing && largest > 0 {
                    FractionBar(fraction: amount / largest, color: Color(hex: category.colorHex).opacity(0.85))
                }
            }
            Spacer(minLength: Spacing.sm)
            if editing {
                Image(systemName: "pencil")
                    .font(.tula(.footnote, weight: .semibold))
                    .foregroundStyle(.tertiary)
            } else {
                Text(Currency.format(amount, code: currencyCode))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(amount > 0 ? HierarchicalShapeStyle.primary : HierarchicalShapeStyle.tertiary)
                Image(systemName: expandable ? "chevron.down" : "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expandable && open ? 180 : 0))
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(editing ? "Edit" : expandable ? (open ? "Hide subcategories" : "Show subcategories") : "Edit")
    }
}

/// Under an opened category: its split by subcategory, then the way to its
/// bills and to its subcategories.
private struct CategorySplitPanel: View {
    let category: Category
    let parts: [(name: String?, amount: Double)]
    let monthStart: Date
    let currencyCode: String

    var body: some View {
        let split = SplitLayout(parts)
        let shown = Array(split.named.prefix(3))
        let more = split.named.dropFirst(3).reduce(0) { $0 + $1.amount }
        let colors = Color.shades(of: Color(hex: category.colorHex), count: max(split.named.count, 1))
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SpendBlocks(amounts: split.barAmounts(), colors: split.barColors(colors))
            if split.restDominates {
                Text("\(Currency.format(split.itemised, code: currencyCode)) of \(Currency.format(split.total, code: currencyCode)) from bill items")
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { i, part in
                line(part.name ?? "", part.amount, colors[min(i, colors.count - 1)])
            }
            if more > 0 { line("\(split.named.count - 3) more", more, colors[min(3, colors.count - 1)]) }
            if split.rest > 0 {
                CategoryRestNote(amount: split.rest, asLine: split.showsRestInBar, currencyCode: currencyCode)
            }
            HStack(spacing: Spacing.sm) {
                NavigationLink {
                    AllExpensesView(presetFilter: filter)
                } label: {
                    Text("All of \(category.name)")
                        .font(.tula(.footnote, weight: .semibold))
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                NavigationLink {
                    SubcategoriesEditorView(category: category)
                } label: {
                    HStack(spacing: 4) {
                        Text("Subcategories").font(.tula(.footnote, weight: .semibold))
                        if SubcategoryReview.pending(category.id) != nil {
                            Circle().fill(Color.orange).frame(width: 6, height: 6)
                        }
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            }
            .tint(Color(hex: category.colorHex))
            .padding(.top, 2)
        }
        .padding(.leading, 36 + Spacing.md)
        .padding(.bottom, 4)
    }

    private var filter: ExpenseFilter {
        var f = ExpenseFilter.empty
        f.dateRange = .custom(start: monthStart, end: Calendar.current.date(byAdding: .month, value: 1, to: monthStart) ?? .now)
        f.categoryIDs = [category.id]
        return f
    }

    private func line(_ name: String, _ amount: Double, _ color: Color) -> some View {
        HStack(spacing: Spacing.sm) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 8, height: 8)
            Text(name)
                .font(.tula(.footnote, weight: name == "Everything else" ? .regular : .medium))
                .foregroundStyle(name == "Everything else" ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
                .lineLimit(1)
            Spacer()
            Text(Currency.format(amount, code: currencyCode))
                .font(.tula(.footnote))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// "Everything else" under a split: a swatch line when it's drawn in the
/// bar, otherwise just text, since it's most of the money and would drown the
/// subcategories.
struct CategoryRestNote: View {
    let amount: Double
    /// Drawn as a line with a swatch (it's in the bar).
    let asLine: Bool
    let currencyCode: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: Spacing.sm) {
                if asLine {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color(.systemGray4))
                        .frame(width: 8, height: 8)
                }
                Text("Everything else")
                    .font(.tula(.footnote))
                Spacer()
                Text(Currency.format(amount, code: currencyCode))
                    .font(.tula(.footnote))
                    .monospacedDigit()
            }
            .foregroundStyle(.secondary)
            Text("Bills saved without item details, or items not sorted.")
                .font(.tula(.caption))
                .foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Form

struct CategoryFormView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    let existingCategory: Category?

    @State private var name: String
    @State private var iconKey: String
    @State private var colorHex: String

    @State private var showingDeleteConfirm = false
    /// Set by Delete; the delete runs once the sheet has gone. Deleting while it's still on screen
    /// lets SwiftUI re-render it (and the presenter's `item:` binding) from a deleted model, which
    /// crashes.
    @State private var deletePending = false

    init(category: Category? = nil) {
        self.existingCategory = category
        if let c = category {
            _name = State(initialValue: c.name)
            _iconKey = State(initialValue: c.iconKey)
            _colorHex = State(initialValue: c.colorHex)
        } else {
            _name = State(initialValue: "")
            _iconKey = State(initialValue: "tag.fill")
            _colorHex = State(initialValue: "#4A90E2")
        }
    }

    private var isEditing: Bool { existingCategory != nil }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var canDelete: Bool {
        existingCategory?.expenses.isEmpty ?? false
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("e.g. Subscriptions", text: $name)
                        .limitText($name, to: TextLimits.name)
                        .textInputAutocapitalization(.words)
                }

                Section("Color") { colorPicker }
                Section("Icon") { iconPicker }

                if let existingCategory {
                    Section {
                        NavigationLink {
                            SubcategoriesEditorView(category: existingCategory)
                        } label: {
                            HStack {
                                Text("Subcategories")
                                Spacer()
                                if SubcategoryReview.pending(existingCategory.id) != nil {
                                    Text("Review")
                                        .font(.tula(.caption, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.orange))
                                } else {
                                    Text("\(existingCategory.subcategoryNames.count)")
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                        }
                    } footer: {
                        Text("Bill items are sorted into these.")
                            .font(.tula(.footnote))
                    }
                }

                if isEditing {
                    Section {
                        Button("Archive Category") {
                            archive()
                        }
                        .foregroundStyle(.orange)

                        if canDelete {
                            Button("Delete Category") {
                                showingDeleteConfirm = true
                            }
                            .foregroundStyle(.red)
                            .confirmationDialog(
                                "Delete \(name)?",
                                isPresented: $showingDeleteConfirm,
                                titleVisibility: .visible
                            ) {
                                Button("Delete", role: .destructive) { delete() }
                                Button("Cancel", role: .cancel) { }
                            }
                        }
                    } footer: {
                        Group {
                            Text(canDelete
                                 ? "Archive hides it from pickers; delete removes it entirely."
                                 : "This category has expenses — only archive is available.")
                        }
                        .font(.tula(.footnote))
                    }
                }
            }
            .navigationTitle(isEditing ? "Edit Category" : "New Category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!canSave)
                        .fontWeight(.semibold)
                }
            }
        }
        .onDisappear(perform: finishPendingDelete)
    }

    @Query(sort: \Category.sortOrder) private var allCategoriesForColor: [Category]
    @State private var showCustomColorPicker = false
    @State private var customColor: Color = .blue

    private static let palette = [
        "#E03E3E", "#2D9CDB", "#27AE60", "#F2994A", "#9B51E0",
        "#EB5757", "#219653", "#2F80ED", "#F2C94C", "#BB6BD9",
        "#56CCF2", "#6FCF97", "#F78DA7", "#4A90D9", "#D35400",
        "#1ABC9C", "#E74C8B", "#8E44AD", "#3498DB", "#E67E22"
    ]

    private var usedColorHexes: Set<String> {
        let others = allCategoriesForColor
            .filter { $0.id != existingCategory?.id && !$0.isArchived }
            .map { $0.colorHex.uppercased().replacingOccurrences(of: "#", with: "") }
        return Set(others)
    }

    private func isColorUsed(_ hex: String) -> Bool {
        let clean = hex.uppercased().replacingOccurrences(of: "#", with: "")
        return usedColorHexes.contains(clean)
    }

    private var colorPicker: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.md) {
                    ForEach(Self.palette, id: \.self) { hex in
                        let used = isColorUsed(hex)
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 32, height: 32)
                            .opacity(used && colorHex != hex ? 0.35 : 1)
                            .overlay(
                                Circle().stroke(
                                    colorHex == hex ? Color.primary : .clear,
                                    lineWidth: 2
                                )
                                .padding(-3)
                            )
                            .overlay {
                                if used && colorHex != hex {
                                    Image(systemName: "checkmark")
                                        .font(.tula(.caption2, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                            .onTapGesture { colorHex = hex }
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
            }
            .scrollClipDisabled(false)
            .mask(
                Capsule()
                    .padding(.vertical, -2)
            )
            ColorPicker("Custom color", selection: $customColor, supportsOpacity: false)
                .onChange(of: customColor) { _, newValue in
                    colorHex = newValue.toHex()
                }
        }
    }

    private static let iconSections: [(title: String, icons: [String])] = [
        ("Food & Drink", [
            "fork.knife", "cup.and.saucer", "takeoutbag.and.cup.and.straw",
            "wineglass", "carrot"
        ]),
        ("Home & Utilities", [
            "house", "lightbulb", "drop", "flame",
            "wifi", "tv", "trash", "wrench.and.screwdriver"
        ]),
        ("Transport", [
            "car", "fuelpump", "parkingsign.circle",
            "bus", "tram", "airplane", "bicycle"
        ]),
        ("Shopping", [
            "cart", "bag", "tshirt", "shoe.2", "gift"
        ]),
        ("Health & Wellness", [
            "cross.case", "pills", "heart", "bandage",
            "figure.run", "scissors", "comb"
        ]),
        ("Entertainment", [
            "ticket", "gamecontroller", "music.note",
            "party.popper", "popcorn"
        ]),
        ("Education & Work", [
            "book.closed", "graduationcap", "briefcase",
            "desktopcomputer", "folder"
        ]),
        ("Finance", [
            "banknote", "creditcard", "building.columns",
            "chart.pie", "lock", "arrow.up.right.circle",
            "arrow.down.left.circle", "indianrupeesign.circle"
        ]),
        ("People & Family", [
            "person", "person.2", "figure.2.and.child.holdinghands",
            "pawprint"
        ]),
        ("Other", [
            "calendar", "bell", "tag", "signature",
            "shippingbox", "hands.sparkles", "leaf",
            "questionmark.circle"
        ])
    ]

    private static let categoryIcons: [String] = iconSections.flatMap(\.icons)

    @State private var customIconSearch = ""

    private var iconPicker: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 6)
        let color = Color(hex: colorHex)
        return VStack(alignment: .leading, spacing: 14) {
            ForEach(Self.iconSections, id: \.title) { section in
                VStack(alignment: .leading, spacing: 8) {
                    Text(section.title)
                        .font(.tula(.footnote, weight: .semibold))
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(section.icons, id: \.self) { icon in
                            iconCell(icon: icon, color: color)
                        }
                    }
                }
            }

            // Custom SF Symbol search
            VStack(alignment: .leading, spacing: 8) {
                Text("Custom icon")
                    .font(.tula(.footnote, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    TextField("SF Symbol name, e.g. globe", text: $customIconSearch)
                        .font(.tula(.subheadline))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !customIconSearch.trimmingCharacters(in: .whitespaces).isEmpty {
                        let symbolName = customIconSearch.trimmingCharacters(in: .whitespaces)
                        if UIImage(systemName: symbolName) != nil {
                            Button {
                                Haptics.selection()
                                iconKey = symbolName
                            } label: {
                                iconCell(icon: symbolName, color: color)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Image(systemName: "xmark.circle")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func iconCell(icon: String, color: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(iconKey == icon ? color : color.opacity(0.12))
                .frame(height: 44)
            Image(systemName: icon)
                .font(.tula(.body))
                .foregroundStyle(iconKey == icon ? .white : color)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            Haptics.selection()
            iconKey = icon
        }
    }

    private func save() {
        if let cat = existingCategory {
            cat.name = name
            cat.iconKey = iconKey
            cat.colorHex = colorHex
        } else {
            // Place new categories at the end of the active list.
            let cat = Category(
                name: name,
                iconKey: iconKey,
                colorHex: colorHex,
                sortOrder: nextSortOrder()
            )
            context.insert(cat)
        }
        context.safeSave()
        Haptics.success()
        dismiss()
    }

    /// Find the next sortOrder slot — append after the highest existing.
    private func nextSortOrder() -> Int {
        let descriptor = FetchDescriptor<Category>(
            sortBy: [SortDescriptor(\.sortOrder, order: .reverse)]
        )
        let last = (try? context.fetch(descriptor))?.first
        return (last?.sortOrder ?? 0) + 10
    }

    private func archive() {
        existingCategory?.isArchived = true
        context.safeSave()
        dismiss()
    }

    private func delete() {
        deletePending = true
        dismiss()
    }

    private func finishPendingDelete() {
        guard deletePending, let cat = existingCategory else { return }
        deletePending = false
        ModelDeletion.delete(cat, in: context)
        context.safeSave()
        WidgetRefresh.refresh(using: context)
    }
}
