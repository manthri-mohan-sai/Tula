//
//  SubcategoriesEditorView.swift
//  Tula
//
//  A category's subcategories. Spending: this month's split, each one a tap
//  from its bills. Manage: add your own, rename them in place, delete them,
//  hide the fixed ones, and merge names that came from another phone.
//  Changes apply straight away (they move items and remembered choices with
//  them). Android's `SubcategoriesScreen` follows the same rules.
//

import SwiftUI
import SwiftData

/// Changes to a category's subcategories, with the items and remembered
/// choices that use them.
@MainActor
enum SubcategoryEditing {
    /// Items and remembered choices that end up in `category` under a subcategory.
    private static func items(in category: Category, context: ModelContext) -> [LineItem] {
        let id = category.id
        let all = (try? context.fetch(FetchDescriptor<LineItem>(predicate: #Predicate { $0.subcategory != nil }))) ?? []
        return all.filter { ($0.categoryID ?? $0.expense?.category?.id) == id }
    }

    private static func rules(in category: Category, context: ModelContext) -> [ItemRule] {
        let id = category.id
        return ((try? context.fetch(FetchDescriptor<ItemRule>(predicate: #Predicate { $0.subcategory != nil }))) ?? [])
            .filter { $0.categoryID == id }
    }

    /// How many items sit under each subcategory, by lowercased name.
    static func usage(of category: Category, context: ModelContext) -> [String: Int] {
        items(in: category, context: context).reduce(into: [:]) { counts, item in
            if let sub = item.subcategory { counts[sub.lowercased(), default: 0] += 1 }
        }
    }

    /// Items per subcategory on bills dated in `start..<end`, by lowercased name.
    static func usage(of category: Category, from start: Date, to end: Date, context: ModelContext) -> [String: Int] {
        items(in: category, context: context).reduce(into: [:]) { counts, item in
            guard let sub = item.subcategory, let date = item.expense?.date, date >= start, date < end else { return }
            counts[sub.lowercased(), default: 0] += 1
        }
    }

    /// Moves items and remembered choices from `old` to `new` (nil = no subcategory).
    private static func move(_ old: String, to new: String?, in category: Category, context: ModelContext) {
        let key = old.lowercased()
        for item in items(in: category, context: context) where item.subcategory?.lowercased() == key {
            item.subcategory = new
        }
        for rule in rules(in: category, context: context) where rule.subcategory?.lowercased() == key {
            rule.subcategory = new
            rule.updatedAt = .now
        }
    }

    /// Why a name can't be used, or nil when it can.
    static func problem(with name: String, in category: Category, except current: String? = nil) -> String? {
        guard let clean = Subcategories.clean(name) else { return "Enter a name." }
        let taken = category.subcategoryNames.contains {
            $0.caseInsensitiveCompare(clean) == .orderedSame && $0.caseInsensitiveCompare(current ?? "") != .orderedSame
        }
        return taken ? "\(category.name) already has \(clean)." : nil
    }

    static func add(_ name: String, to category: Category, context: ModelContext) {
        category.addSubcategory(name)
        context.safeSave()
    }

    /// Only the person's own can be renamed; a fixed one is hidden instead.
    static func rename(_ old: String, to name: String, in category: Category, context: ModelContext) {
        guard let clean = Subcategories.clean(name), problem(with: clean, in: category, except: old) == nil,
              let index = category.customSubcategories.firstIndex(where: { $0.caseInsensitiveCompare(old) == .orderedSame })
        else { return }
        category.customSubcategories[index] = clean
        // Another phone may still have the old name: removing it keeps a merge from bringing it back.
        if old.caseInsensitiveCompare(clean) != .orderedSame { category.removedSubcategories.append(old) }
        category.removedSubcategories.removeAll { $0.caseInsensitiveCompare(clean) == .orderedSame }
        move(old, to: clean, in: category, context: context)
        context.safeSave()
    }

    /// The person's own: gone, its items to "Other" (no subcategory).
    static func delete(_ name: String, from category: Category, context: ModelContext) {
        category.customSubcategories.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        if !category.removedSubcategories.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            category.removedSubcategories.append(name)
        }
        move(name, to: nil, in: category, context: context)
        context.safeSave()
    }

    /// `name`'s items and remembered choices go to `target`, then `name` goes:
    /// deleted when it's the person's own, hidden when it's a fixed one.
    static func merge(_ name: String, into target: String, in category: Category, context: ModelContext) {
        move(name, to: target, in: category, context: context)
        category.customSubcategories.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        if !category.removedSubcategories.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            category.removedSubcategories.append(name)
        }
        context.safeSave()
    }

    /// The name in `candidates` that most looks like `name`: one contains the
    /// other, they share a word, or they're a typo apart. Nil when none does.
    static func lookalike(of name: String, in candidates: [String]) -> String? {
        let key = name.lowercased()
        let words = Set(key.split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count > 2 })
        func score(_ other: String) -> Int? {
            let o = other.lowercased()
            if o.contains(key) || key.contains(o) { return 0 }
            let shared = words.intersection(o.split(whereSeparator: { !$0.isLetter }).map(String.init))
            if !shared.isEmpty { return 1 }
            let d = distance(key, o)
            return d <= 2 ? 1 + d : nil
        }
        return candidates.compactMap { c in score(c).map { (c, $0) } }.min { $0.1 < $1.1 }?.0
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]
            row[0] = i
            for j in stride(from: 1, through: b.count, by: 1) {
                let current = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = current
            }
        }
        return row[b.count]
    }

    /// A fixed one: hidden from pickers and new sorting. Its items keep the
    /// name (they show as Other), so showing it again brings them back.
    static func hide(_ name: String, in category: Category, context: ModelContext) {
        guard !category.removedSubcategories.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        category.removedSubcategories.append(name)
        context.safeSave()
    }

    static func show(_ name: String, in category: Category, context: ModelContext) {
        category.removedSubcategories.removeAll { $0.caseInsensitiveCompare(name) == .orderedSame }
        context.safeSave()
    }
}

struct SubcategoriesEditorView: View {
    @Environment(\.modelContext) private var context
    @AppStorage("primaryCurrencyCode") private var currencyCode: String = "INR"
    @Bindable var category: Category

    private enum Mode: Hashable { case spending, manage }

    @State private var mode: Mode = .spending
    @State private var spend: CategoryMonthSpend?
    @State private var usage: [String: Int] = [:]
    @State private var monthCounts: [String: Int] = [:]
    @State private var review: [String]?
    @State private var adding = false
    @State private var draft = ""
    @State private var renames: [String: String] = [:]
    @State private var deleting: String?
    @FocusState private var renaming: String?

    private var color: Color { Color(hex: category.colorHex) }
    private var fixed: [String] { ItemTaxonomy.subcategories(of: category.name) }
    private var hidden: [String] {
        Subcategories.sortedForDisplay(fixed).filter { name in category.removedSubcategories.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
    }
    private func isOwn(_ name: String) -> Bool {
        category.customSubcategories.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    var body: some View {
        List {
            Section {
                header
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
            }
            switch mode {
            case .spending: spendingSections
            case .manage: manageSections
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .navigationTitle(category.name)
        .navigationBarTitleDisplayMode(.large)
        .modifier(CategorySpendLoader(spend: $spend))
        .onAppear {
            refresh()
            // Something to sort out first: open where it can be done.
            if review != nil { mode = .manage }
        }
        .onChange(of: spend?.monthStart) { _, _ in refreshCounts() }
        // Leaving a name field keeps what was typed, as Return does.
        .onChange(of: renaming) { previous, _ in if let previous { commitRename(previous) } }
        .alert("New subcategory", isPresented: $adding) {
            TextField("Name", text: $draft).textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) {}
            Button("Add") { SubcategoryEditing.add(draft, to: category, context: context); refresh() }
                .disabled(SubcategoryEditing.problem(with: draft, in: category) != nil)
        } message: {
            Text(SubcategoryEditing.problem(with: draft, in: category).flatMap { draft.isEmpty ? nil : $0 } ?? "In \(category.name).")
        }
        .confirmationDialog(
            deleting.map { "Delete \($0)?" } ?? "",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                if let name = deleting { SubcategoryEditing.delete(name, from: category, context: context) }
                refresh()
            }
        } message: {
            if let name = deleting, let count = usage[name.lowercased()], count > 0 {
                Text("\(count) \(count == 1 ? "item moves" : "items move") to Everything else.")
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(alignment: .firstTextBaseline) {
                Text(Currency.format(spend?.amount(category.id) ?? 0, code: currencyCode))
                    .font(.tulaHeroAmount)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .monospacedDigit()
                    .redacted(reason: spend == nil ? .placeholder : [])
                Text("this month")
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            Picker("View", selection: $mode.animation(AppAnimation.gentle)) {
                Text("Spending").tag(Mode.spending)
                Text("Manage").tag(Mode.manage)
            }
            .pickerStyle(.segmented)
            .onChange(of: mode) { _, _ in Haptics.selection(); renaming = nil }
        }
        .padding(.horizontal, Spacing.xs)
    }

    // MARK: Spending

    @ViewBuilder
    private var spendingSections: some View {
        let parts = spend?.parts(of: category) ?? []
        let before = spend?.partsBefore(of: category) ?? []
        let named = parts.filter { $0.name != nil }
        let itemised = named.reduce(0) { $0 + $1.amount }
        let total = spend?.amount(category.id) ?? 0
        let colors = Color.shades(of: color, count: named.count)
        if named.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Text("Nothing sorted into subcategories this month.")
                        .font(.tula(.subheadline, weight: .semibold))
                    Text("Add items when you save a \(category.name) bill, or scan the receipt, and they're sorted here.")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        } else {
            Section {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    let split = SplitLayout(parts)
                    SpendBlocks(amounts: split.barAmounts(), colors: split.barColors(colors), height: 14)
                    Text("\(Currency.format(itemised, code: currencyCode)) of \(Currency.format(total, code: currencyCode)) came from bill items. Tap one to see its bills.")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            Section {
                ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                    NavigationLink {
                        AllExpensesView(presetFilter: filter(part.name))
                    } label: {
                        spendRow(part, before: before.first { $0.name == part.name }?.amount ?? 0,
                                 color: part.name == nil ? Color(.systemGray4) : colors[i], itemised: itemised)
                    }
                }
            }
        }
    }

    private func spendRow(_ part: (name: String?, amount: Double), before: Double, color: Color, itemised: Double) -> some View {
        let isRest = part.name == nil
        let count = part.name.flatMap { monthCounts[$0.lowercased()] } ?? 0
        let share = itemised > 0 ? Int((part.amount / itemised * 100).rounded()) : 0
        return HStack(spacing: Spacing.md) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(color)
                .frame(width: 14, height: 14)
                .overlay {
                    if isRest { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color(.systemGray3), lineWidth: 1) }
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(part.name ?? "Everything else")
                        .font(.tula(.subheadline, weight: isRest ? .regular : .semibold))
                        .foregroundStyle(isRest ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
                        .lineLimit(1)
                    if !isRest, let change = CategoryMonthSpend.change(part.amount, before) { ChangePill(change: change) }
                }
                Text(isRest ? "Bills saved without item details" : "\(count) \(count == 1 ? "item" : "items") · \(share)% of itemised")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: Spacing.sm)
            Text(Currency.format(part.amount, code: currencyCode))
                .font(.tula(.subheadline, weight: .semibold))
                .monospacedDigit()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    /// This month's bills with items in the subcategory (nil: the category's everything else).
    private func filter(_ name: String?) -> ExpenseFilter {
        let start = spend?.monthStart ?? Calendar.current.dateInterval(of: .month, for: .now)?.start ?? .now
        var f = ExpenseFilter.empty
        f.dateRange = .custom(start: start, end: Calendar.current.date(byAdding: .month, value: 1, to: start) ?? .now)
        f.subcategory = .init(categoryID: category.id, categoryName: category.name, name: name, known: category.subcategoryNames)
        return f
    }

    // MARK: Manage

    @ViewBuilder
    private var manageSections: some View {
        if let review { reviewSection(review) }

        Section {
            ForEach(category.subcategoryNames, id: \.self) { name in
                manageRow(name)
            }
            Button {
                draft = ""
                adding = true
            } label: {
                Label("Add subcategory", systemImage: "plus.circle.fill")
                    .font(.tula(.subheadline, weight: .semibold))
            }
        } footer: {
            Text("Bill items are sorted into these. Rename your own in place; deleting one moves its items to Everything else.")
                .font(.tula(.footnote))
        }

        if !hidden.isEmpty {
            Section {
                ForEach(hidden, id: \.self) { name in
                    HStack {
                        Text(name)
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            Haptics.tap()
                            SubcategoryEditing.show(name, in: category, context: context)
                            refresh()
                        } label: {
                            Image(systemName: "eye.slash")
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Show \(name)")
                    }
                }
            } header: {
                Text("Hidden")
            } footer: {
                Text("Tap the eye to bring one back. Hidden ones aren't offered or used for sorting.")
                    .font(.tula(.footnote))
            }
        }
    }

    private func manageRow(_ name: String) -> some View {
        let count = usage[name.lowercased()] ?? 0
        let own = isOwn(name)
        return HStack(spacing: Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                if own {
                    TextField("Name", text: renameBinding(name))
                        .font(.tula(.subheadline, weight: .medium))
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .focused($renaming, equals: name)
                        .onSubmit { commitRename(name) }
                        .accessibilityLabel("Rename \(name)")
                } else {
                    Text(name).font(.tula(.subheadline, weight: .medium))
                }
                HStack(spacing: 6) {
                    Text(count == 0 ? "No items yet" : "\(count) \(count == 1 ? "item" : "items")")
                    if own {
                        Text("Yours")
                            .font(.tula(.caption2, weight: .semibold))
                            .foregroundStyle(Color.tulaBrandFallback)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.tulaBrandFallback.opacity(0.12)))
                    }
                }
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Haptics.tap()
                if own {
                    deleting = name
                } else {
                    SubcategoryEditing.hide(name, in: category, context: context)
                    refresh()
                }
            } label: {
                Image(systemName: own ? "trash" : "eye")
                    .foregroundStyle(own ? Color.red : Color.secondary)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(own ? "Delete \(name)" : "Hide \(name)")
        }
        .padding(.vertical, 2)
    }

    private func renameBinding(_ name: String) -> Binding<String> {
        Binding(get: { renames[name] ?? name }, set: { renames[name] = String($0.prefix(TextLimits.name)) })
    }

    private func commitRename(_ old: String) {
        guard let new = renames[old] else { return }
        renames[old] = nil
        guard new != old,
              SubcategoryEditing.problem(with: new, in: category, except: old) == nil else { return }
        SubcategoryEditing.rename(old, to: new, in: category, context: context)
        Haptics.success()
        refresh()
    }

    /// Names that arrived from two phones at once: merge each into one that
    /// looks the same, or keep them all.
    private func reviewSection(_ names: [String]) -> some View {
        Section {
            ForEach(names, id: \.self) { name in
                let others = category.subcategoryNames.filter { $0.caseInsensitiveCompare(name) != .orderedSame && !names.contains($0) }
                let guess = SubcategoryEditing.lookalike(of: name, in: others)
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    Label {
                        Text(LocalizedStringKey(guess.map { "**\(name)** came from your other phone and looks like **\($0)**." }
                             ?? "**\(name)** came from your other phone."))
                            .font(.tula(.subheadline))
                    } icon: {
                        Image(systemName: "arrow.triangle.merge").foregroundStyle(Color.orange)
                    }
                    HStack(spacing: Spacing.sm) {
                        if let guess {
                            Button("Merge into \(guess)") { merge(name, into: guess) }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                                .tint(Color.tulaBrandFallback)
                        }
                        Menu(guess == nil ? "Merge into…" : "Other…") {
                            ForEach(others, id: \.self) { target in
                                Button(target) { merge(name, into: target) }
                            }
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .disabled(others.isEmpty)
                    }
                    .font(.tula(.footnote, weight: .semibold))
                }
                .padding(.vertical, 4)
            }
            Button("Keep both") {
                Haptics.tap()
                SubcategoryReview.resolve(category.id)
                refresh()
            }
            .font(.tula(.subheadline, weight: .semibold))
        } header: {
            Text("From your other phone")
        }
    }

    private func merge(_ name: String, into target: String) {
        Haptics.success()
        withAnimation(AppAnimation.gentle) {
            SubcategoryEditing.merge(name, into: target, in: category, context: context)
            refresh()
        }
    }

    private func refresh() {
        usage = SubcategoryEditing.usage(of: category, context: context)
        refreshCounts()
        review = SubcategoryReview.pending(category.id).flatMap { names in
            let live = names.filter { name in category.subcategoryNames.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
            if live.isEmpty { SubcategoryReview.resolve(category.id); return nil }
            return live
        }
    }

    private func refreshCounts() {
        let start = spend?.monthStart ?? Calendar.current.dateInterval(of: .month, for: .now)?.start ?? .now
        let end = Calendar.current.date(byAdding: .month, value: 1, to: start) ?? .now
        monthCounts = SubcategoryEditing.usage(of: category, from: start, to: end, context: context)
    }
}
