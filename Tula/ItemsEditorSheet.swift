import SwiftUI
import SwiftData
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// One row of the items editor: a name and an optional price, both as typed.
/// Kept as plain values (not `LineItem`) so the form can edit freely and only
/// write the relationship on Save.
struct EditableItem: Identifiable, Equatable {
    let id: UUID
    var name: String
    /// The line total as typed: all `quantity` units together.
    var priceText: String
    var quantity: Int
    /// Where the item goes, as saved or as the person chose it.
    var placement: ItemPlacement = .none
    /// The person picked the placement here: it's kept on save and remembered
    /// for the next time an item of this name turns up. Otherwise items are
    /// sorted afresh on save (remembered choices first, then keywords).
    var placedByUser = false

    init(id: UUID = UUID(), name: String, priceText: String = "", quantity: Int = 1) {
        self.id = id
        self.name = name
        self.priceText = priceText
        self.quantity = max(quantity, 1)
    }

    /// An item as saved or read from a receipt. A quantity written into the
    /// name by older versions ("Milk 1L ×2") moves into `quantity`.
    init(name: String, price: Double?, quantity: Int = 1, placement: ItemPlacement = .none) {
        let split: (name: String, quantity: Int) = quantity <= 1 ? EditableItem.splitQuantity(from: name) : (name, quantity)
        self.init(name: split.name, priceText: price.map(EditableItem.editable) ?? "", quantity: split.quantity)
        self.placement = placement
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The typed line total, or nil when blank or not a number (voice and quick-log items have none).
    var price: Double? {
        guard let value = typedAmount(priceText), value > 0 else { return nil }
        return value
    }

    /// A new quantity, with the line total scaled by the unit price when there is one.
    func withQuantity(_ newQuantity: Int) -> EditableItem {
        var next = self
        next.quantity = min(max(newQuantity, 1), EditableItem.maxQuantity)
        if let total = price {
            next.priceText = EditableItem.editable((total / Double(quantity) * Double(next.quantity) * 100).rounded() / 100)
        }
        return next
    }

    static let maxQuantity = 999

    /// "60" for whole amounts, "60.5" otherwise, so the field reads as typed.
    static func editable(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
    }

    /// "Milk 1L ×2" or "Milk 1L x 2" → ("Milk 1L", 2); any other name stays whole with 1.
    static func splitQuantity(from name: String) -> (name: String, quantity: Int) {
        guard let match = name.range(of: #"\s*[×xX]\s?(\d{1,3})\s*$"#, options: .regularExpression) else { return (name, 1) }
        let digits = name[match].filter(\.isNumber)
        let base = name[..<match.lowerBound].trimmingCharacters(in: .whitespaces)
        guard let quantity = Int(digits), quantity > 1, !base.isEmpty else { return (name, 1) }
        return (base, quantity)
    }
}

// MARK: - Item placement

/// Where an item goes: its own category (nil = the bill's) and one of that
/// category's subcategories.
struct ItemPlacement: Equatable, Hashable, Sendable {
    var categoryID: UUID?
    var subcategory: String?
    static let none = ItemPlacement(categoryID: nil, subcategory: nil)
}

/// What sorting a bill's items needs, as plain values so the share extension
/// can build it from its own store.
struct ItemSortContext: Sendable {
    struct CategoryRef: Hashable, Sendable {
        let id: UUID
        let name: String
        /// Where its items can go: fixed ones first, then the person's own.
        var subcategories: [String]

        init(id: UUID, name: String, subcategories: [String]? = nil) {
            self.id = id
            self.name = name
            self.subcategories = subcategories ?? Subcategories.sortedForDisplay(ItemTaxonomy.subcategories(of: name))
        }
    }
    struct RuleRef: Sendable { let pattern: String; let categoryID: UUID?; let subcategory: String? }

    var bill: CategoryRef?
    var categories: [CategoryRef]
    var rules: [RuleRef]

    static let empty = ItemSortContext(bill: CategoryRef?.none, categories: [CategoryRef](), rules: [RuleRef]())

    init(bill: CategoryRef?, categories: [CategoryRef], rules: [RuleRef]) {
        self.bill = bill
        self.categories = categories
        self.rules = rules
    }

    @MainActor
    init(bill: Category?, categories: [Category], rules: [ItemRule]) {
        self.bill = bill.map { CategoryRef(id: $0.id, name: $0.name, subcategories: $0.subcategoryNames) }
        self.categories = categories.filter { !$0.isArchived }.map { CategoryRef(id: $0.id, name: $0.name, subcategories: $0.subcategoryNames) }
        self.rules = rules.map { RuleRef(pattern: $0.pattern, categoryID: $0.categoryID, subcategory: $0.subcategory) }
    }

    /// A remembered choice first (the longest one found in the name), then the
    /// receipt reader's own reading, then the keywords.
    func place(_ name: String, suggestedCategory: String? = nil, suggestedSubcategory: String? = nil) -> ItemPlacement {
        let key = ItemTaxonomy.key(name)
        guard !key.isEmpty else { return .none }
        let padded = " \(key) "
        if let rule = rules.filter({ padded.contains(" \($0.pattern) ") }).max(by: { $0.pattern.count < $1.pattern.count }) {
            return placement(category: rule.categoryID.flatMap(category(id:)) ?? bill, subcategory: rule.subcategory)
        }
        if let sub = suggestedSubcategory, let target = category(named: suggestedCategory) ?? bill,
           target.subcategories.contains(sub), allowsMove(to: target) {
            return placement(category: target, subcategory: sub)
        }
        guard let found = ItemTaxonomy.classify(name, billCategory: bill?.name, available: categories.map(\.name)) else { return .none }
        return placement(category: category(named: found.category) ?? bill, subcategory: found.subcategory)
    }

    /// The bill's own category is stored as nil; a subcategory must belong to
    /// the category it ends up in.
    func placement(category: CategoryRef?, subcategory: String?) -> ItemPlacement {
        let effective = category ?? bill
        let sub = subcategory.flatMap { (effective?.subcategories ?? []).contains($0) ? $0 : nil }
        return ItemPlacement(categoryID: effective?.id == bill?.id ? nil : effective?.id, subcategory: sub)
    }

    /// Where an item goes now: the person's choice; else where it was, while
    /// that still fits the bill's category; else sorted afresh.
    func resolve(_ item: EditableItem) -> ItemPlacement {
        if item.placedByUser { return item.placement }
        let kept = placement(category: category(of: item.placement), subcategory: item.placement.subcategory)
        return kept.subcategory != nil ? kept : place(item.name)
    }

    /// The category an item ends up in: its own, else the bill's.
    func category(of placement: ItemPlacement) -> CategoryRef? { placement.categoryID.flatMap(category(id:)) ?? bill }

    /// "Dairy & Eggs", or "Personal Care › Skin & Face" outside the bill's category.
    func label(_ p: ItemPlacement) -> String? {
        let other = p.categoryID.flatMap(category(id:))
        switch (other, p.subcategory) {
        case let (c?, s?): return "\(c.name) › \(s)"
        case let (c?, nil): return c.name
        case let (nil, s?): return s
        default: return nil
        }
    }

    struct Choice: Identifiable {
        let category: CategoryRef
        let subcategories: [String]
        var id: UUID { category.id }
    }

    /// The bill's category first, then the rest, each with its subcategories.
    var choices: [Choice] {
        let ordered = (bill.map { [$0] } ?? []) + categories.filter { $0.id != bill?.id }
        return ordered.map { Choice(category: $0, subcategories: $0.subcategories) }
    }

    private func category(id: UUID) -> CategoryRef? { categories.first { $0.id == id } }

    private func category(named name: String?) -> CategoryRef? {
        guard let key = name?.lowercased() else { return nil }
        return categories.first { $0.name.lowercased() == key }
    }

    /// Only bills from stores that sell across departments hold other categories' items.
    private func allowsMove(to target: CategoryRef) -> Bool {
        guard let bill, target.id != bill.id else { return true }
        return ItemTaxonomy.multiDepartment.contains(bill.name.lowercased())
            && ItemTaxonomy.multiDepartment.contains(target.name.lowercased())
    }
}

@MainActor
enum ItemRules {
    /// Remembers where items named like `name` go, replacing an earlier choice
    /// for the same item. The id is the same on every phone for the same item.
    static func remember(_ name: String, category: UUID?, subcategory: String?, in context: ModelContext) {
        let pattern = ItemTaxonomy.key(name)
        guard !pattern.isEmpty else { return }
        let id = StableID.itemRule(pattern)
        var descriptor = FetchDescriptor<ItemRule>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        if let rule = try? context.fetch(descriptor).first {
            rule.categoryID = category
            rule.subcategory = subcategory
            rule.updatedAt = .now
        } else {
            let rule = ItemRule(pattern: pattern, categoryID: category, subcategory: subcategory)
            rule.id = id
            context.insert(rule)
        }
    }
}

/// How the priced items add up against the expense, with its tax and discount.
/// Nil when no item has a price (voice and quick-log items), so there is nothing to check.
struct ItemsTally: Equatable {
    let items: Double
    let tax: Double
    let discount: Double
    let expense: Double
    /// Whether tax and discount are added to the items, or already in their
    /// prices. Many bills print each line after discount (MRP 99, selling price
    /// 97) and inclusive of GST, then list the discount and tax as totals:
    /// counting those again would make a matching bill look short.
    var countsTax = true
    var countsDiscount = true

    static func of(_ rows: [EditableItem], tax: Double, discount: Double, expense: Double) -> ItemsTally? {
        let priced = rows.compactMap(\.price)
        guard !priced.isEmpty else { return nil }
        let full = ItemsTally(items: priced.reduce(0, +), tax: tax, discount: discount, expense: expense)
        guard expense > 0, !full.matches else { return full }
        // The first reading of the bill that adds up; as printed when none does.
        let readings = [(true, false), (false, true), (false, false)]
            .filter { (tax > 0 || !$0.0) && (discount > 0 || !$0.1) }
            .map { ItemsTally(items: full.items, tax: tax, discount: discount, expense: expense, countsTax: $0.0, countsDiscount: $0.1) }
        return readings.first(where: \.matches) ?? full
    }

    /// What the receipt says the expense should be.
    var expected: Double { items + (countsTax ? tax : 0) - (countsDiscount ? discount : 0) }
    /// Positive when the items fall short of the expense, negative when they exceed it.
    var gap: Double { expense - expected }
    /// Within a rupee: receipts round, and prices are often read without paise.
    var matches: Bool { abs(gap) < 1 }
}

/// Edit an expense's items: a name and an optional price per row, with how
/// they add up against the expense. Changes apply only on Done.
struct ItemsEditorSheet: View {
    let initial: [EditableItem]
    let amount: Double
    var tax: Double = 0
    var discount: Double = 0
    /// Sorts items into categories as they're typed; empty shows no chips.
    var sortContext: ItemSortContext = .empty
    let onDone: ([EditableItem]) -> Void

    private enum Field: Hashable {
        case name(UUID), price(UUID)

        var row: UUID {
            switch self {
            case .name(let id), .price(let id): id
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode
    @State private var rows: [EditableItem] = []
    /// How the items added up when the sheet opened; nil when they didn't.
    @State private var startTally: ItemsTally?
    @FocusState private var focus: Field?

    /// The expense as the items now make it: while every item has a price and
    /// they added up to begin with, the total moves with them (tax, discount and
    /// rounding stay as they were). Otherwise the amount as entered.
    private var projectedAmount: Double {
        guard !rows.isEmpty, rows.allSatisfy({ $0.trimmedName.isEmpty || $0.price != nil }) else { return amount }
        let sum = rows.compactMap(\.price).reduce(0, +)
        if amount <= 0 { return sum }
        guard let startTally, startTally.matches else { return amount }
        return ((amount + sum - startTally.items) * 100).rounded() / 100
    }

    /// Rows grouped by where they go, in the order the categories offer them;
    /// "Not sorted" last. A row being typed in stays put until the keyboard
    /// leaves it: moving to another group rebuilds it, which closes the keyboard.
    private var groups: [ItemGroup] { groupList(includeEmpty: false) }

    /// `includeEmpty` (while dragging): the bill's own subcategories and "Not sorted" are listed
    /// even with nothing in them, so there's somewhere to drop.
    private func groupList(includeEmpty: Bool) -> [ItemGroup] {
        var byKey: [ItemPlacement: [UUID]] = [:]
        for row in rows {
            let placement = frozen[row.id] ?? resolved[row.id]?.placement ?? .none
            byKey[placement, default: []].append(row.id)
        }
        var order: [ItemPlacement] = []
        for choice in sortContext.choices {
            let categoryID = choice.category.id == sortContext.bill?.id ? nil : choice.category.id
            order += choice.subcategories.map { ItemPlacement(categoryID: categoryID, subcategory: $0) }
            order.append(ItemPlacement(categoryID: categoryID, subcategory: nil))
        }
        // Names chosen here that the lists don't have yet (just created).
        order += byKey.keys.filter { !order.contains($0) && $0 != .none }.sorted { (sortContext.label($0) ?? "") < (sortContext.label($1) ?? "") }
        // The bill's own category without a subcategory is the same key as "not sorted": list it once, last.
        var seen = Set<ItemPlacement>()
        order = order.filter { $0 != .none && seen.insert($0).inserted } + [.none]
        return order.compactMap { key in
            let ids = byKey[key] ?? []
            let keepEmpty = includeEmpty && key.categoryID == nil && (key == .none || !sortContext.categories.isEmpty)
            guard !ids.isEmpty || keepEmpty else { return nil }
            let title = key == .none ? (sortContext.categories.isEmpty ? nil : "Not sorted") : (sortContext.label(key) ?? sortContext.bill?.name)
            return ItemGroup(placement: key, title: title, ids: ids)
        }
    }

    private struct ItemGroup: Identifiable {
        let placement: ItemPlacement
        let title: String?
        let ids: [UUID]
        var id: ItemPlacement { placement }
    }

    /// Group a row stays in while its name or price is being typed.
    @State private var frozen: [UUID: ItemPlacement] = [:]
    /// The item being dragged (long-press, then move), if any.
    @State private var drag: DragState?
    /// Where the finger is, read only by the lifted copy, so a move redraws that copy and not the list.
    @State private var tracker = DragTracker()
    @State private var scroller = EdgeScroller()
    @State private var frames = DragFrames()
    @State private var cue = HoldCue()
    @State private var landing = Landing()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The last placement chosen here, shown above the bottom button with Undo.
    @State private var notice: PlacementNotice?
    /// The item whose delete is waiting for a yes.
    @State private var confirmingDelete: EditableItem?
    /// Category a new subcategory is being named for.
    @State private var naming: (row: UUID, category: ItemSortContext.CategoryRef)?
    @State private var newSubcategoryName = ""
    /// The focused price's cursor. A tap usually lands left of the right-aligned
    /// digits and would put the cursor before them; it goes to the end instead.
    @State private var priceSelection: TextSelection?
    /// Creates a subcategory on the category (the host saves it); nil hides the option.
    var onNewSubcategory: ((UUID, String) -> Void)? = nil
    /// Last unit price in paise by `ItemTaxonomy` key, for "₹33 → ₹35 since last time".
    /// Empty (the share extension, Free) shows no hint.
    var lastUnitPrices: [String: Int] = [:]
    /// True when pushed onto the host's navigation stack rather than presented as its own sheet.
    var pushed = false

    private struct PlacementNotice: Equatable {
        let rowID: UUID
        let text: String
        let previous: ItemPlacement
        let previousByUser: Bool
        /// A deleted item and where it was, for Undo to put it back.
        var restore: EditableItem? = nil
        var restoreIndex = 0
    }

    private var editor: some View {
        ScrollView { editorStack }
            // The lifted copy is drawn over the scroll view, in screen terms: picking a row up adds the
            // empty groups and moves the content, but the copy stays exactly under the finger.
            .overlay(alignment: .topLeading) { liftedRow }
            .coordinateSpace(.named(Self.viewport))
            .scrollDisabled(drag != nil)
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .background(KeyboardDismissOnTap(isKept: isOnPriceBox))
            .navigationTitle("Items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: Spacing.sm) {
                    if let notice { noticeBanner(notice) }
                    if let focus { keyboardBar(focus) }
                }
                .animation(AppAnimation.snappy, value: notice)
            }
    }

    var body: some View {
        Group {
            // Pushed inside the host's own stack (Add expense) instead of a sheet on a sheet; Cancel replaces Back.
            if pushed {
                editor.navigationBarBackButtonHidden(true)
            } else {
                NavigationStack { editor }
            }
        }
        .onAppear {
            guard rows.isEmpty else { return }
            rows = initial.isEmpty ? [EditableItem(name: "")] : initial
            startTally = ItemsTally.of(initial, tax: tax, discount: discount, expense: amount)
            refreshPlacements()
            if initial.isEmpty, let first = rows.first {
                // After the sheet has settled: raising the keyboard during the presentation made it stutter.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(450))
                    focus = .name(first.id)
                }
            }
        }
        .onDisappear { scroller.end() }
        .onChange(of: rows.map(PlacementInput.init)) { refreshPlacements() }
        .onChange(of: focus) { old, new in focusChanged(from: old, to: new) }
        .alert(confirmingDelete.map { "Delete \($0.trimmedName)?" } ?? "Delete item?",
               isPresented: Binding(get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }),
               presenting: confirmingDelete) { item in
            Button("Delete", role: .destructive) { delete(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            if let price = item.price, price > 0 {
                Text("\(Currency.format(price, code: currencyCode, showDecimals: price.rounded() != price)) comes off the items total.")
            }
        }
        .alert("New subcategory", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $newSubcategoryName)
                .textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) { newSubcategoryName = "" }
            Button("Add") { createSubcategory() }
        } message: {
            Text(naming.map { "In \($0.category.name). Items you move here go here next time too." } ?? "")
        }
    }

    // MARK: Editor

    private static let space = "itemsEditor"
    private static let viewport = "itemsViewport"

    /// Groups as cards, then Add item and the tally. Laid out in the content's own coordinate
    /// space, so row frames stay put while scrolling and a drag can be matched against them.
    private var editorStack: some View {
        // The groups don't change during a drag; only the gap moves.
        let shown = drag == nil ? groupList(includeEmpty: false) : frames.groups0
        let options = sortContext.choices
            .map { "\($0.category.id)\($0.category.name)\($0.subcategories.joined(separator: ","))" }
            .joined(separator: "|")
        return VStack(alignment: .leading, spacing: Spacing.md) {
            ForEach(shown) { group in groupCard(group, options: options) }
            card { addItemRow.padding(.horizontal, 16).frame(minHeight: 48) }
                .padding(.top, 4)
            if let tally = ItemsTally.of(rows, tax: tax, discount: discount, expense: projectedAmount) {
                card {
                    VStack(spacing: 10) { tallyRows(tally) }
                        .padding(16)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, Spacing.sm)
        .background(ScrollViewFinder { scroller.scrollView = $0 })
        .coordinateSpace(.named(Self.space))
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    /// One group: its header, then its rows in a card. While dragging every card shows a soft
    /// dashed outline, and the one under the finger goes solid and makes room for the item.
    private func groupCard(_ group: ItemGroup, options: String) -> some View {
        let visible = group.ids.filter { $0 != drag?.id }
        let isTarget = drag?.target == group.placement
        let gapAt: Int? = isTarget ? drag?.index : nil
        return VStack(alignment: .leading, spacing: 6) {
            if let title = group.title {
                groupHeader(title, ids: visible).padding(.horizontal, 16)
            }
            VStack(spacing: 0) {
                ForEach(group.ids, id: \.self) { id in
                    groupRow(id, visible: visible, gapAt: gapAt, options: options)
                }
                if let gapAt, gapAt >= visible.count { dropGap }
                if visible.isEmpty, gapAt == nil, drag != nil { emptyDropZone }
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
            .overlay { dropOutline(active: drag != nil, target: isTarget) }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frame in
            frames.groups[group.placement] = frame
            keepAnchorStill(group.placement, frame)
        }
    }

    @ViewBuilder
    private func groupRow(_ id: UUID, visible: [UUID], gapAt: Int?, options: String) -> some View {
        if let row = binding(for: id) {
            let position = visible.firstIndex(of: id)
            if let gapAt, let position, position == gapAt { dropGap }
            itemRow(row, divider: position.map { $0 > 0 } ?? false, options: options)
        }
    }

    private func dropOutline(active: Bool, target: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let style = StrokeStyle(lineWidth: target ? 2 : 1.5, dash: target ? [] : [6, 4])
        return shape
            .fill(Color.tulaBrandFallback.opacity(target ? 0.06 : 0))
            .overlay(shape.strokeBorder(Color.tulaBrandFallback.opacity(active ? (target ? 1 : 0.45) : 0), style: style))
            .allowsHitTesting(false)
    }

    /// The room an item will land in, about the size of the item being dragged.
    private var dropGap: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.tulaBrandFallback.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.tulaBrandFallback.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            )
            .frame(height: max(36, (drag?.size.height ?? 48) - 12))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.gap = $0 }
            .padding(6)
            .transition(.opacity)
    }

    /// An empty group while dragging: short, so the list doesn't grow much.
    private var emptyDropZone: some View {
        Text("Drop here")
            .font(.tula(.footnote, weight: .semibold))
            .foregroundStyle(Color.tulaBrandFallback.opacity(0.8))
            .frame(maxWidth: .infinity, minHeight: 40)
            .transition(.opacity)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") {
                onDone(rows.filter { !$0.trimmedName.isEmpty })
                dismiss()
            }
            .font(.tula(.subheadline, weight: .semibold))
        }
    }

    private func focusChanged(from old: Field?, to new: Field?) {
            // Keep a row in its group from its name through its price; regroup once it's left.
            if let row = old?.row, new?.row != row { regroup(row, after: new == nil ? .milliseconds(300) : .zero) }
            if case .name(let id) = new, frozen[id] == nil {
                frozen[id] = resolved[id]?.placement ?? .none
            }
            if case .price(let id) = new {
                // After the tap has placed its cursor.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(60))
                    guard focus == .price(id), let text = rows.first(where: { $0.id == id })?.priceText else { return }
                    priceSelection = TextSelection(insertionPoint: text.endIndex)
                }
            }
    }

    /// The wait covers a focus that passes through nothing on its way to the row's other field.
    private func regroup(_ row: UUID, after delay: Duration) {
        guard frozen[row] != nil else { return }
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard focus?.row != row else { return }
            withAnimation(AppAnimation.snappy) { _ = frozen.removeValue(forKey: row) }
        }
    }

    /// What a row's placement depends on: re-sorted only when one of these changes, not on every price keystroke.
    private struct PlacementInput: Equatable {
        let id: UUID
        let name: String
        let placement: ItemPlacement
        let placedByUser: Bool
        init(_ row: EditableItem) { id = row.id; name = row.trimmedName; placement = row.placement; placedByUser = row.placedByUser }
    }

    /// Each row's placement and the input it was worked out from.
    @State private var resolved: [UUID: (input: PlacementInput, placement: ItemPlacement)] = [:]

    private func refreshPlacements() {
        var next: [UUID: (input: PlacementInput, placement: ItemPlacement)] = [:]
        for row in rows {
            let input = PlacementInput(row)
            if let cached = resolved[row.id], cached.input == input {
                next[row.id] = cached
            } else {
                next[row.id] = (input, input.name.isEmpty ? .none : sortContext.resolve(row))
            }
        }
        resolved = next
    }

    /// Above the keyboard while typing: hide it, and move on (to the price, or the next item).
    private func keyboardBar(_ field: Field) -> some View {
        HStack(spacing: Spacing.sm) {
            Button {
                focus = nil
            } label: {
                Image(systemName: "keyboard.chevron.compact.down")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: 40)
                    .background(.regularMaterial, in: Capsule())
            }
            .accessibilityLabel("Hide keyboard")
            Spacer()
            Button {
                switch field {
                case .name(let id): focus = .price(id)
                case .price(let id): advance(from: id)
                }
            } label: {
                Text({ if case .name = field { "Next" } else { "Next item" } }())
                    .font(.tula(.subheadline, weight: .semibold))
                    .padding(.horizontal, Spacing.lg)
                    .frame(height: 40)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .foregroundStyle(Color.tulaBrandFallback)
        .buttonStyle(.plain)
        .padding(.horizontal, Spacing.lg)
        .padding(.top, Spacing.sm)
        .padding(.bottom, Spacing.md)
    }

    private func addRow() {
        let row = EditableItem(name: "")
        rows.append(row)
        focus = .name(row.id)
    }

    private func binding(for id: UUID) -> Binding<EditableItem>? {
        guard rows.contains(where: { $0.id == id }) else { return nil }
        return Binding(get: { rows.first { $0.id == id } ?? EditableItem(id: id, name: "") },
                       set: { new in if let i = rows.firstIndex(where: { $0.id == id }) { rows[i] = new } })
    }

    /// "Dairy & Eggs · 3 ········ ₹168"
    private var addItemRow: some View {
        Button(action: addRow) {
            Label("Add item", systemImage: "plus.circle.fill")
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
        }
    }

    private func groupHeader(_ title: String, ids: [UUID]) -> some View {
        let members = rows.filter { ids.contains($0.id) }
        let subtotal = members.compactMap(\.price).reduce(0, +)
        return HStack(spacing: 6) {
            Text(title)
                .font(.tula(.footnote, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("\(members.count)")
                .font(.tula(.caption, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color(.tertiarySystemFill)))
            Spacer()
            if subtotal > 0 {
                Text(Currency.format(subtotal, code: currencyCode, showDecimals: subtotal.rounded() != subtotal))
                    .font(.tula(.footnote, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .textCase(nil)
        .accessibilityElement(children: .combine)
    }

    /// Name on top, full width; then quantity, where it goes and price. Hold a named item to
    /// drag it to another place or group. While it's dragged its own slot folds away; the view
    /// stays in place (hidden) because it owns the gesture.
    private func itemRow(_ row: Binding<EditableItem>, divider: Bool, options: String) -> some View {
        let id = row.wrappedValue.id
        let dragged = drag?.id == id
        return StableRow(key: rowKey(row.wrappedValue, options: options)) { itemRowContent(row) }
            .equatable()
            // Inside the measured frame, so pressing in doesn't change the size the row lifts at.
            .modifier(HoldFeedback(id: id, cue: cue, reduceMotion: reduceMotion))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .overlay(alignment: .top) {
                if divider && !dragged { Divider().padding(.leading, 16) }
            }
            .contentShape(Rectangle())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.rows[id] = $0 }
            .frame(height: dragged ? 0 : nil, alignment: .top)
            .opacity(dragged ? 0 : 1)
            .clipped()
            .jolted(by: landing.pushes[AnyHashable(id)])
            // A UIKit recognizer: it fails as soon as the finger moves, so a swipe always scrolls.
            .gesture(LongPressDrag(enabled: canDrag(row.wrappedValue), space: Self.space, viewport: Self.viewport,
                                   onPress: { point in
                                       // Holding a control is that control's: the group chip opens its menu.
                                       guard drag == nil,
                                             frames.controls[id]?.values.contains(where: { $0.contains(point) }) != true
                                       else { return false }
                                       cue.pressed = id
                                       return true
                                   },
                                   onRelease: { if cue.pressed == id { cue.pressed = nil } },
                                   onBegan: { point, screen in beginDrag(id, at: point, screen: screen) },
                                   onMoved: moveDrag,
                                   onEnded: endDrag, onCancelled: cancelDrag))
    }

    /// Everything a row draws from, so rows that haven't changed are skipped as the gap moves.
    /// Nil while it's being typed in: always redrawn.
    private func rowKey(_ item: EditableItem, options: String) -> String? {
        guard focus != .name(item.id), focus != .price(item.id) else { return nil }
        let placement = resolved[item.id]?.placement ?? .none
        func text(_ place: ItemPlacement) -> String { "\(place.categoryID?.uuidString ?? "")/\(place.subcategory ?? "")" }
        return [item.name, item.priceText, "\(item.quantity)", "\(item.placedByUser)",
                text(item.placement), text(placement), "\(lastUnitPrices.count)", "\(rows.count > 1)",
                currencyCode, options].joined(separator: "\u{1F}")
    }

    /// Remembers where a control is, so a hold on it isn't a drag.
    private func control(_ kind: ControlKind, of id: UUID, _ content: some View) -> some View {
        content.onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.controls[id, default: [:]][kind] = $0 }
    }

    private func itemRowContent(_ row: Binding<EditableItem>) -> some View {
        let id = row.wrappedValue.id
        let name = row.wrappedValue.trimmedName
        let canMove = !sortContext.categories.isEmpty && !name.isEmpty
        let showsTrash = !name.isEmpty && focus != .name(id) && focus != .price(id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 4) {
            TextField("Item name", text: row.name, axis: .vertical)
                .lineLimit(1...2)
                .limitText(row.name, to: TextLimits.note)
                .textInputAutocapitalization(.words)
                .submitLabel(.next)
                .focused($focus, equals: .name(id))
                // A wrapping field types Return as a newline; treat it as "next item" instead.
                .onChange(of: row.wrappedValue.name) { _, new in
                    guard new.contains("\n") else { return }
                    row.wrappedValue.name = new.replacingOccurrences(of: "\n", with: "")
                    advance(from: id)
                }
                .font(.tula(.subheadline, weight: .semibold))
                Button {
                    confirmingDelete = row.wrappedValue
                } label: {
                    Image(systemName: "trash")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Delete item")
                // Hidden, not removed, while typing, so the name line doesn't jump.
                .opacity(showsTrash ? 1 : 0)
                .disabled(!showsTrash)
                .accessibilityHidden(!showsTrash)
                .padding(.top, -6)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames.controls[id, default: [:]][.trash] = $0 }
            }
            HStack(spacing: Spacing.sm) {
                control(.quantity, of: id, QuantityStepper(quantity: row.wrappedValue.quantity, itemName: name) {
                    row.wrappedValue = row.wrappedValue.withQuantity($0)
                })
                if canMove { control(.group, of: id, moveMenu(row)) }
                Spacer(minLength: 0)
                control(.price, of: id, priceField(row, id: id, name: name))
                // A named row deletes from the trash on its name line; only a blank row, which has no trash, gets this.
                if name.isEmpty && rows.count > 1 { control(.delete, of: id, deleteButton(id)) }
            }
            .font(.tula(.subheadline))
            if let change = priceChange(row.wrappedValue) {
                priceHint(change)
            }
        }
    }

    private func deleteButton(_ id: UUID) -> some View {
        Button {
            withAnimation(AppAnimation.snappy) { rows.removeAll { $0.id == id } }
        } label: {
            Image(systemName: "minus.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Color.secondary.opacity(0.6))
                .frame(width: 28, height: 32)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Delete item")
    }

    /// The last unit price and this one, in paise, when they differ.
    private func priceChange(_ row: EditableItem) -> (was: Int, now: Int)? {
        guard !lastUnitPrices.isEmpty, let total = row.price, total > 0,
              let was = lastUnitPrices[ItemTaxonomy.key(row.trimmedName)] else { return nil }
        let now = Int((total * 100 / Double(max(row.quantity, 1))).rounded())
        return was == now ? nil : (was, now)
    }

    private func priceHint(_ change: (was: Int, now: Int)) -> some View {
        func money(_ paise: Int) -> String {
            Currency.format(Double(paise) / 100, code: currencyCode, showDecimals: paise % 100 != 0)
        }
        return Text("\(money(change.was)) → \(money(change.now)) since last time")
            .font(.tula(.caption, weight: .medium))
            .foregroundStyle(change.now > change.was ? Color.red : Color.green)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel("Price \(change.now > change.was ? "up" : "down") from \(money(change.was)) to \(money(change.now)) since last time")
    }

    /// The price box is bigger than the text field in it, so a tap on its empty part looks like a tap
    /// outside: it opened the number pad and closed it again.
    private func isOnPriceBox(_ touch: UITouch) -> Bool {
        guard let scrollView = scroller.scrollView else { return false }
        let point = touch.location(in: scrollView)
        return frames.controls.values.contains { $0[.price]?.insetBy(dx: -4, dy: -6).contains(point) == true }
    }

    /// "₹ 899", the symbol beside the digits; the whole box focuses the field.
    private func priceField(_ row: Binding<EditableItem>, id: UUID, name: String) -> some View {
        HStack(spacing: 3) {
            Spacer(minLength: 0)
            Text(Currency.symbol(for: currencyCode))
                .foregroundStyle(.secondary)
            TextField("0", text: row.priceText, selection: focus == .price(id) ? $priceSelection : .constant(nil))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .fixedSize()
                .focused($focus, equals: .price(id))
        }
        .font(.tula(.subheadline, weight: .semibold))
        .padding(.horizontal, 12)
        .frame(minWidth: 96, maxWidth: 128, minHeight: 32)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.tertiarySystemFill)))
        .contentShape(Rectangle())
        .onTapGesture { focus = .price(id) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Price for \(name.isEmpty ? "item" : name)")
    }

    /// Moves the item to another subcategory or category. The group it's in
    /// already says where it is, so this stays a quiet button.
    /// A category's subcategories (current one ticked), "No subcategory", and "New subcategory…".
    @ViewBuilder
    private func choiceButtons(_ row: Binding<EditableItem>, _ choice: ItemSortContext.Choice, current: ItemPlacement) -> some View {
        let item = row.wrappedValue
        ForEach(choice.subcategories, id: \.self) { sub in
            Button { choose(row, choice.category, sub) } label: {
                if sortContext.category(of: current)?.id == choice.category.id, current.subcategory == sub {
                    Label(sub, systemImage: "checkmark")
                } else {
                    Text(sub)
                }
            }
        }
        Button(choice.subcategories.isEmpty ? choice.category.name : "No subcategory") {
            choose(row, choice.category, nil)
        }
        if onNewSubcategory != nil {
            Button {
                newSubcategoryName = ""
                naming = (item.id, choice.category)
            } label: {
                Label("New subcategory…", systemImage: "plus")
            }
        }
    }

    private func moveMenu(_ row: Binding<EditableItem>) -> some View {
        let item = row.wrappedValue
        let current = sortContext.resolve(item)
        // The item's own category is listed inline, so one tap picks a subcategory;
        // other categories sit one level down.
        let homeID = sortContext.category(of: current)?.id ?? sortContext.bill?.id
        let home = sortContext.choices.first { $0.category.id == homeID }
        // A list to look a name up in: A–Z, "Other" last.
        let others = sortContext.choices.filter { $0.category.id != homeID }
            .sorted { lhs, rhs in
                let l = lhs.category.name, r = rhs.category.name
                if (l == "Other") != (r == "Other") { return r == "Other" }
                return l.localizedStandardCompare(r) == .orderedAscending
            }
        return Menu {
            if let home {
                Section(home.category.name) { choiceButtons(row, home, current: current) }
            }
            if !others.isEmpty {
                Section {
                    Menu {
                        ForEach(others) { choice in
                            Menu(choice.category.name) { choiceButtons(row, choice, current: current) }
                        }
                    } label: {
                        Label("Other categories", systemImage: "folder")
                    }
                }
            }
            Button(role: .destructive) {
                confirmingDelete = item
            } label: {
                Label("Delete item", systemImage: "trash")
            }
        } label: {
            groupChip(current)
        }
        // In a List row a plain menu also takes the row's tap, so it opened twice.
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityLabel("Group for \(item.trimmedName): \(sortContext.label(current) ?? "not sorted"). Double-tap to change.")
    }

    /// Where the item goes, with a chevron; unsorted items invite a tap in the brand colour.
    private func groupChip(_ current: ItemPlacement) -> some View {
        let label = sortContext.label(current)
        let unsorted = current == .none || label == nil
        let tint: Color = unsorted ? Color.tulaBrandFallback : Color.secondary
        let fill: Color = unsorted ? Color.tulaBrandFallback.opacity(0.14) : Color(.tertiarySystemFill)
        return HStack(spacing: 3) {
            Text(unsorted ? "Sort" : chipText(label ?? "", subcategory: current.subcategory))
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .bold))
        }
        .font(.tula(.caption, weight: .semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(fill))
        .contentShape(Capsule())
    }

    /// Short enough for the row: "Personal Care › Skin & Face" shows as "Skin & Face", long names are cut.
    private func chipText(_ label: String, subcategory: String?) -> String {
        let text = label.count > 18 ? (subcategory ?? label) : label
        return text.count > 18 ? String(text.prefix(17)) + "…" : text
    }

    // MARK: Dragging

    private struct DragState: Equatable {
        let id: UUID
        /// The row's frame when it was picked up.
        let origin: CGPoint
        let size: CGSize
        /// Landing: the copy is gliding into the gap, so no new move or drag starts.
        var dropping = false
        var target: ItemPlacement
        /// Where in the target group it would land, among that group's other items.
        var index: Int
    }

    /// The finger, in the content's coordinate space, and where it holds the row (from its top-left).
    @MainActor @Observable
    final class DragTracker {
        /// The finger on screen (the scroll view's space): what the copy follows.
        var location: CGPoint = .zero
        var grab: CGSize = .zero
        /// The finger in the content, for matching against row and group frames. Not drawn from.
        @ObservationIgnored var content: CGPoint = .zero
        /// Screen minus content: turns a content frame (the gap) into a place on screen.
        @ObservationIgnored var shift: CGSize = .zero
        /// `shift.height` plus the scroll offset, which stays the same however far the list scrolls.
        @ObservationIgnored var unscrolledShift: CGFloat = 0
        /// Points per second, for the drop to carry on from.
        @ObservationIgnored private var velocity: CGSize = .zero
        @ObservationIgnored private var movedAt: CFTimeInterval = 0

        func begin(at screen: CGPoint) {
            location = screen
            velocity = .zero
            movedAt = CACurrentMediaTime()
        }

        func move(to screen: CGPoint) {
            let now = CACurrentMediaTime()
            let elapsed = CGFloat(max(now - movedAt, 1.0 / 240))
            velocity.width += ((screen.x - location.x) / elapsed - velocity.width) * 0.4
            velocity.height += ((screen.y - location.y) / elapsed - velocity.height) * 0.4
            movedAt = now
            location = screen
        }

        /// The finger's speed towards `end`, as a share of the remaining distance per second
        /// (what a spring's initial velocity is measured in). Zero once the finger has rested.
        func releaseVelocity(towards end: CGPoint) -> Double {
            let dx = end.x - location.x, dy = end.y - location.y
            let distance = dx * dx + dy * dy
            guard distance > 16, CACurrentMediaTime() - movedAt < 0.06 else { return 0 }
            return Double(min(12, max(-12, (velocity.width * dx + velocity.height * dy) / distance)))
        }
    }

    private enum ControlKind: Hashable { case quantity, group, price, delete, trash }

    /// Row and group frames, read during a drag. A plain object, so measuring doesn't redraw the sheet.
    @MainActor
    private final class DragFrames {
        /// The groups as they were when the drag began; they don't change while it lasts.
        var groups0: [ItemGroup] = []
        /// The gap the item will land in, to glide the copy into on drop.
        var gap: CGRect?
        /// The held row's group and where it was, until the layout with the empty groups is in.
        var anchor: (placement: ItemPlacement, minY: CGFloat)?
        var rows: [UUID: CGRect] = [:]
        /// Each row's buttons and price: a hold there is theirs, not a drag.
        var controls: [UUID: [ControlKind: CGRect]] = [:]
        var groups: [ItemPlacement: CGRect] = [:]
        var retargetedAt: CFTimeInterval = 0
    }

    private func canDrag(_ row: EditableItem) -> Bool {
        !row.trimmedName.isEmpty && focus != .name(row.id) && focus != .price(row.id)
    }

    private var dragAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.85)
    }

    private func beginDrag(_ id: UUID, at point: CGPoint, screen: CGPoint) {
        guard drag == nil, let frame = frames.rows[id] else { return }
        focus = nil
        frozen = [:]
        let placement = resolved[id]?.placement ?? .none
        let others = groups.first { $0.placement == placement }?.ids.filter { $0 != id } ?? []
        let index = others.filter { (frames.rows[$0]?.midY ?? .infinity) < frame.midY }.count
        frames.groups0 = groupList(includeEmpty: true)
        frames.gap = nil
        frames.anchor = frames.groups[placement].map { (placement, $0.minY) }
        tracker.grab = CGSize(width: point.x - frame.minX, height: point.y - frame.minY)
        tracker.begin(at: screen)
        tracker.content = point
        tracker.shift = CGSize(width: screen.x - point.x, height: screen.y - point.y)
        tracker.unscrolledShift = tracker.shift.height + scroller.offset
        scroller.begin(at: point.y - scroller.visibleTop, onScroll: listScrolled)
        Haptics.impact()
        // No animation: the copy appears under the finger at once, and the empty groups come in
        // while the scroll keeps the held row's group where it was (keepAnchorStill).
        drag = DragState(id: id, origin: frame.origin, size: frame.size, target: placement, index: index)
    }

    /// Once the empty groups are laid out, scrolls by however far they pushed the held row's
    /// group, so nothing under the finger appears to move.
    private func keepAnchorStill(_ placement: ItemPlacement, _ frame: CGRect) {
        guard let anchor = frames.anchor, anchor.placement == placement, drag != nil else { return }
        frames.anchor = nil
        let delta = frame.minY - anchor.minY
        guard abs(delta) > 0.5 else { return }
        scroller.shift(by: delta)
        syncContent()
    }

    /// Called for every finger move: only the tracker changes, and the list redraws only when the
    /// target group or place changes.
    private func moveDrag(to screen: CGPoint) {
        guard let current = drag, !current.dropping else { return }
        tracker.move(to: screen)
        syncContent()
        retargetIfDue()
        scroller.fingerMoved(to: tracker.content.y - scroller.visibleTop)
    }

    /// The list moved under a still finger.
    private func listScrolled() {
        guard let current = drag, !current.dropping else { return }
        syncContent()
        retargetIfDue()
    }

    /// Where the finger is in the content, worked out from the live scroll offset. SwiftUI's own
    /// conversion can be a frame behind while the list scrolls.
    private func syncContent() {
        tracker.shift.height = tracker.unscrolledShift - scroller.offset
        tracker.content = CGPoint(x: tracker.location.x - tracker.shift.width,
                                  y: tracker.location.y - tracker.shift.height)
    }

    /// Moving the gap lays the list out again, so while rows fly past it moves about 12 times a second.
    private func retargetIfDue() {
        let now = CACurrentMediaTime()
        guard abs(scroller.velocity) < 700 || now - frames.retargetedAt > 0.08 else { return }
        frames.retargetedAt = now
        retarget()
    }

    /// The group under the finger (or the nearest one) and the place in it.
    private func retarget(animated: Bool = true) {
        guard let current = drag, !current.dropping else { return }
        let shown = frames.groups0
        let y = tracker.content.y
        var best: (placement: ItemPlacement, distance: CGFloat)?
        for group in shown {
            guard let frame = frames.groups[group.placement] else { continue }
            let distance: CGFloat = y < frame.minY ? frame.minY - y : (y > frame.maxY ? y - frame.maxY : 0)
            if best.map({ distance < $0.distance }) ?? true { best = (group.placement, distance) }
        }
        guard let target = best?.placement else { return }
        let others = shown.first { $0.placement == target }?.ids.filter { $0 != current.id } ?? []
        let index = others.filter { (frames.rows[$0]?.midY ?? .infinity) < y }.count
        guard target != current.target || index != current.index else { return }
        if target != current.target { Haptics.selection() }
        frames.anchor = nil
        withAnimation(animated ? dragAnimation : nil) {
            drag?.target = target
            drag?.index = index
        }
    }

    /// Lands the item where the gap is: a new place in its group, or a new group (remembered,
    /// with Undo, as from the group menu).
    private func endDrag() {
        scroller.end()
        guard let held = drag, !held.dropping else { return }
        syncContent()
        // Fast scrolling may have left the gap behind the finger.
        retarget(animated: false)
        guard let done = drag else { return }
        guard !reduceMotion else { return land(done) }
        let gapMoved = done.target != held.target || done.index != held.index
        drag?.dropping = true
        // Glide the copy into the gap, then put the row there; landing in one jump looked like a flicker.
        Task { @MainActor in
            // Let a gap that just moved be laid out, so its frame is the new one.
            if gapMoved { try? await Task.sleep(for: .milliseconds(34)) }
            guard let gap = frames.gap else { return land(done) }
            let end = CGPoint(x: gap.minX - 6 + tracker.grab.width + tracker.shift.width,
                              y: gap.minY - 6 + tracker.grab.height + tracker.shift.height)
            withAnimation(.interpolatingSpring(duration: 0.28, bounce: 0.12, initialVelocity: tracker.releaseVelocity(towards: end))) {
                tracker.location = end
            }
            try? await Task.sleep(for: .milliseconds(270))
            land(done)
        }
    }

    private func land(_ done: DragState) {
        guard drag?.id == done.id else { return }
        let before = resolved[done.id]?.placement ?? .none
        withAnimation(.easeOut(duration: 0.12)) {
            reorder(done.id, into: done.target, at: done.index)
            drag = nil
        }
        if !reduceMotion {
            let group = groupList(includeEmpty: false).first { $0.ids.contains(done.id) }?.ids ?? []
            landing.cameDown(on: done.id, among: group, weight: 0.8)
        }
        if before != done.target, let row = binding(for: done.id) {
            place(row, done.target, label: groupTitle(done.target))
        } else {
            Haptics.success()
        }
    }

    private func cancelDrag() {
        scroller.end()
        guard let current = drag, !current.dropping else { return }
        frames.anchor = nil
        withAnimation(dragAnimation) { drag = nil }
    }

    /// Moves the row in `rows` so it sits at `index` among the target group's items; a group's
    /// order is the order of `rows`.
    private func reorder(_ id: UUID, into target: ItemPlacement, at index: Int) {
        let members = groupList(includeEmpty: true).first { $0.placement == target }?.ids.filter { $0 != id } ?? []
        guard let from = rows.firstIndex(where: { $0.id == id }) else { return }
        let moving = rows.remove(at: from)
        let destination: Int
        if index < members.count, let next = rows.firstIndex(where: { $0.id == members[index] }) {
            destination = next
        } else if let last = members.last, let after = rows.firstIndex(where: { $0.id == last }) {
            destination = after + 1
        } else {
            destination = rows.endIndex
        }
        rows.insert(moving, at: destination)
    }

    private func groupTitle(_ placement: ItemPlacement) -> String {
        placement == .none ? "Not sorted" : (sortContext.label(placement) ?? sortContext.bill?.name ?? "")
    }

    /// The held item, lifted above the list and following the finger.
    @ViewBuilder
    private var liftedRow: some View {
        if let drag, let row = rows.first(where: { $0.id == drag.id }) {
            FollowingFinger(tracker: tracker) {
                rowPreview(row, placement: drag.target)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(width: drag.size.width, height: drag.size.height, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    // One layer, so moving it doesn't redraw the shadow from scratch every frame.
                    .compositingGroup()
                    .modifier(LiftEffect(raised: !drag.dropping, animated: !reduceMotion))
            }
            .allowsHitTesting(false)
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }

    /// A still picture of a row (no fields, so it can't take focus) for the lifted copy.
    private func rowPreview(_ row: EditableItem, placement: ItemPlacement) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.trimmedName)
                .font(.tula(.subheadline, weight: .semibold))
                .lineLimit(2)
            HStack(spacing: Spacing.sm) {
                Text("× \(row.quantity)")
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.tertiarySystemFill)))
                if !sortContext.categories.isEmpty { groupChip(placement) }
                Spacer(minLength: 0)
                Text(row.price.map { Currency.format($0, code: currencyCode, showDecimals: $0.rounded() != $0) } ?? Currency.symbol(for: currencyCode))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .frame(minWidth: 96, minHeight: 32, alignment: .trailing)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.tertiarySystemFill)))
            }
        }
    }

    /// One line above the bottom button: where the item went and that it'll
    /// go there next time, with Undo. Fades after a few seconds.
    private func noticeBanner(_ notice: PlacementNotice) -> some View {
        // Inverted (dark on a light screen, light on a dark one) so it stands out from the cards.
        HStack(spacing: Spacing.sm) {
            Image(systemName: notice.restore == nil ? "checkmark.circle.fill" : "trash.circle.fill")
                .font(.tula(.body))
                .foregroundStyle(Color.tulaBrandFallback)
            Text(notice.text)
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(Color(.systemBackground))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { undo(notice) } label: {
                Text("Undo")
                    .font(.tula(.subheadline, weight: .bold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(Color(.systemBackground).opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, Spacing.md)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        .background(Color(.label), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
        .padding(.horizontal, Spacing.lg)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement(children: .combine)
    }

    private func choose(_ row: Binding<EditableItem>, _ category: ItemSortContext.CategoryRef, _ subcategory: String?) {
        place(row, ItemPlacement(categoryID: category.id == sortContext.bill?.id ? nil : category.id, subcategory: subcategory),
              label: subcategory.map { category.id == sortContext.bill?.id ? $0 : "\(category.name) › \($0)" } ?? category.name)
    }

    private func place(_ row: Binding<EditableItem>, _ placement: ItemPlacement, label: String) {
        Haptics.selection()
        let before = row.wrappedValue
        withAnimation(AppAnimation.snappy) {
            // Moved by hand: it goes at once, even while its fields are in use.
            frozen[before.id] = nil
            row.wrappedValue.placement = placement
            row.wrappedValue.placedByUser = true
            refreshPlacements()
        }
        let shown = PlacementNotice(rowID: before.id, text: "\(before.trimmedName) goes to \(label), now and next time",
                                    previous: before.placement, previousByUser: before.placedByUser)
        notice = shown
        Task {
            try? await Task.sleep(for: .seconds(4))
            if notice == shown { notice = nil }
        }
    }

    private func delete(_ item: EditableItem) {
        confirmingDelete = nil
        guard let index = rows.firstIndex(where: { $0.id == item.id }) else { return }
        let removed = rows[index]
        Haptics.selection()
        withAnimation(AppAnimation.snappy) { rows.remove(at: index) }
        let shown = PlacementNotice(rowID: removed.id, text: "Deleted \(removed.trimmedName)",
                                    previous: removed.placement, previousByUser: removed.placedByUser,
                                    restore: removed, restoreIndex: index)
        notice = shown
        Task {
            try? await Task.sleep(for: .seconds(4))
            if notice == shown { notice = nil }
        }
    }

    private func undo(_ notice: PlacementNotice) {
        if let item = notice.restore {
            withAnimation(AppAnimation.snappy) {
                rows.insert(item, at: min(notice.restoreIndex, rows.count))
                refreshPlacements()
            }
            self.notice = nil
            return
        }
        if let i = rows.firstIndex(where: { $0.id == notice.rowID }) {
            withAnimation(AppAnimation.snappy) {
                rows[i].placement = notice.previous
                rows[i].placedByUser = notice.previousByUser
                refreshPlacements()
            }
        }
        self.notice = nil
    }

    private func createSubcategory() {
        defer { naming = nil; newSubcategoryName = "" }
        guard let naming, let name = Subcategories.clean(newSubcategoryName),
              let row = binding(for: naming.row) else { return }
        onNewSubcategory?(naming.category.id, name)
        place(row, ItemPlacement(categoryID: naming.category.id == sortContext.bill?.id ? nil : naming.category.id, subcategory: name),
              label: name)
    }

    @ViewBuilder
    private func tallyRows(_ tally: ItemsTally) -> some View {
        tallyRow("Items", tally.items)
        // Already in the item prices: shown for reference, not counted again.
        if tally.tax > 0 { tallyRow(tally.countsTax ? "Tax" : "Tax, included in prices", tally.tax, muted: !tally.countsTax) }
        if tally.discount > 0 { tallyRow(tally.countsDiscount ? "Discount" : "Discount, included in prices", tally.countsDiscount ? -tally.discount : tally.discount, muted: !tally.countsDiscount) }
        if tally.expense > 0 {
            tallyRow("Expense", tally.expense, bold: true)
            ItemsTallyBadge(tally: tally)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func tallyRow(_ label: String, _ value: Double, bold: Bool = false, muted: Bool = false) -> some View {
        HStack {
            Text(label).foregroundStyle(bold ? .primary : .secondary)
            Spacer()
            Text((value < 0 ? "−" : "") + Currency.format(abs(value), code: currencyCode, showDecimals: true))
                .monospacedDigit()
                .foregroundStyle(muted ? .tertiary : .primary)
        }
        .font(.tula(.subheadline, weight: bold ? .semibold : .regular))
    }

    /// From a row's price to the next row's name as the list shows them
    /// (grouped), adding a row at the end.
    private func advance(from id: UUID) {
        let order = groups.flatMap(\.ids)
        guard let index = order.firstIndex(of: id) else { return }
        if index + 1 < order.count {
            focus = .name(order[index + 1])
        } else {
            addRow()
        }
    }
}

/// "Matches ₹993" in green, or how far the items are short of or over the expense.
struct ItemsTallyBadge: View {
    let tally: ItemsTally
    @PrimaryCurrency private var currencyCode

    var body: some View {
        let gap = Currency.format(abs(tally.gap), code: currencyCode, showDecimals: true)
        let (text, icon, tint): (String, String, Color) = tally.matches
            ? ("Matches \(Currency.format(tally.expense, code: currencyCode, showDecimals: true))", "checkmark", .green)
            : (tally.gap > 0 ? "\(gap) short" : "\(gap) over", "exclamationmark.triangle", .orange)
        Label(text, systemImage: icon)
            .font(.tula(.caption, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(0.14)))
            .accessibilityLabel(tally.matches ? "Items match the expense total"
                : "Items are \(gap) \(tally.gap > 0 ? "short of" : "over") the expense total")
    }
}

/// − 2 + for an item's quantity. Compact: the row also holds a name and a price.
private struct QuantityStepper: View {
    let quantity: Int
    let itemName: String
    let onChange: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            button("minus", enabled: quantity > 1) { onChange(quantity - 1) }
            Text("\(quantity)")
                .font(.tula(.subheadline, weight: .semibold))
                .monospacedDigit()
                .frame(minWidth: 20)
            button("plus", enabled: quantity < EditableItem.maxQuantity) { onChange(quantity + 1) }
        }
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.tertiarySystemFill)))
        .accessibilityElement()
        .accessibilityLabel("Quantity of \(itemName.isEmpty ? "item" : itemName)")
        .accessibilityValue("\(quantity)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: if quantity < EditableItem.maxQuantity { onChange(quantity + 1) }
            case .decrement: if quantity > 1 { onChange(quantity - 1) }
            @unknown default: break
            }
        }
    }

    private func button(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: { Haptics.selection(); action() }) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 28, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.4))
        .disabled(!enabled)
    }
}

/// Puts its content where the finger is. Reading the tracker here, and only here, keeps finger
/// moves from redrawing the list underneath.
private struct FollowingFinger<Content: View>: View {
    let tracker: ItemsEditorSheet.DragTracker
    @ViewBuilder let content: Content

    var body: some View {
        content.offset(x: tracker.location.x - tracker.grab.width, y: tracker.location.y - tracker.grab.height)
    }
}

/// The held row springs up off the list, and settles back as it lands. The outline is there
/// because the row and the cards are the same colour, and a shadow hardly shows on black.
private struct LiftEffect: ViewModifier {
    let raised: Bool
    let animated: Bool
    @State private var appeared = false

    private var isUp: Bool { raised && appeared }
    private var scale: CGFloat {
        guard animated else { return 1 }
        // Starts from the pressed-in size of the row it replaces.
        return appeared ? (raised ? 1.05 : 1) : HoldFeedback.pressedScale
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.tulaBrandFallback.opacity(isUp ? 0.8 : 0), lineWidth: 1.5)
            }
            .shadow(color: .black.opacity(isUp ? 0.28 : 0.06), radius: 20, y: 10)
            .scaleEffect(scale)
            .animation(animated ? .spring(response: 0.3, dampingFraction: 0.62) : nil, value: isUp)
            .onAppear { appeared = true }
    }
}

/// The row a finger is resting on, before it lifts. Read only by `HoldFeedback`, so a hold
/// doesn't redraw the list.
@MainActor @Observable
private final class HoldCue {
    var pressed: UUID?
}

/// Presses the row in slightly while it's held: the first sign that it can be moved.
private struct HoldFeedback: ViewModifier {
    static let pressedScale: CGFloat = 0.97
    let id: UUID
    let cue: HoldCue
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        let isPressed = cue.pressed == id
        content
            .scaleEffect(isPressed && !reduceMotion ? Self.pressedScale : 1)
            .opacity(isPressed && reduceMotion ? 0.7 : 1)
            .animation(.easeOut(duration: 0.15), value: isPressed)
    }
}

/// Skips redrawing its content while `key` stays the same; a nil key always redraws.
private struct StableRow<Content: View>: View, Equatable {
    nonisolated let key: String?
    @ViewBuilder let content: () -> Content

    var body: some View { content() }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key != nil && lhs.key == rhs.key
    }
}

/// Scrolls the list while an item is held near its top or bottom, faster the closer the finger is
/// to the edge. Moves the UIScrollView itself: going through SwiftUI's `ScrollPosition` redraws the
/// whole editor on every step.
@MainActor
final class EdgeScroller: NSObject {
    weak var scrollView: UIScrollView?
    /// Points per second; negative scrolls up.
    private(set) var velocity: CGFloat = 0
    private var target: CGFloat = 0
    private var link: CADisplayLink?
    private var onScroll: (() -> Void)?
    private var startY: CGFloat = 0
    private var armed = false

    var offset: CGFloat { scrollView?.contentOffset.y ?? 0 }
    /// The content's y at the top of what's visible, below the bars.
    var visibleTop: CGFloat { offset + (scrollView?.adjustedContentInset.top ?? 0) }

    private var visibleHeight: CGFloat {
        guard let scrollView else { return 0 }
        return scrollView.bounds.height - scrollView.adjustedContentInset.top - scrollView.adjustedContentInset.bottom
    }

    private var limits: ClosedRange<CGFloat> {
        guard let scrollView else { return 0...0 }
        let inset = scrollView.adjustedContentInset
        let top = -inset.top
        return top...max(top, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
    }

    /// `y` here and in `fingerMoved` is the finger's distance from the top of the visible list.
    func begin(at y: CGFloat, onScroll: @escaping () -> Void) {
        startY = y
        armed = false
        self.onScroll = onScroll
    }

    func fingerMoved(to y: CGFloat) {
        let speed = Self.speed(at: y, height: visibleHeight)
        // A row picked up near an edge stays put until the finger heads for that edge.
        if !armed {
            guard speed == 0 || (y - startY) * (speed < 0 ? -1 : 1) > 8 else { return }
            armed = true
        }
        target = speed
        guard speed != 0, link == nil, speed < 0 ? offset > limits.lowerBound : offset < limits.upperBound else { return }
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    /// Moves the list at once. Not held to the bottom limit: it's called as the content grows,
    /// before the scroll view has its new height.
    func shift(by delta: CGFloat) {
        scrollView?.contentOffset.y = max(limits.lowerBound, offset + delta)
    }

    /// The drag is over. Also drops the callback, which holds on to the editor's state.
    func end() {
        stop()
        onScroll = nil
    }

    private func stop() {
        link?.invalidate()
        link = nil
        velocity = 0
        target = 0
    }

    /// 80 pt/s on entering the edge zone, rising to 1,600 at the edge and past it.
    private static func speed(at y: CGFloat, height: CGFloat) -> CGFloat {
        let zone = min(120, height * 0.2)
        guard zone > 0 else { return 0 }
        let up = (zone - y) / zone
        let down = (y - (height - zone)) / zone
        let depth = min(1, max(up, down))
        guard depth > 0 else { return 0 }
        return (up > down ? -1 : 1) * (80 + 1_520 * depth * depth)
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let scrollView else { return stop() }
        let elapsed = CGFloat(min(link.targetTimestamp - link.timestamp, 1.0 / 30))
        // Eases towards the target speed, so it glides in and out.
        velocity += (target - velocity) * (1 - exp(-elapsed / 0.12))
        if target == 0, abs(velocity) < 8 { return stop() }
        let old = scrollView.contentOffset.y
        let new = min(limits.upperBound, max(limits.lowerBound, old + velocity * elapsed))
        scrollView.contentOffset.y = new
        if new == limits.lowerBound || new == limits.upperBound { stop() }
        onScroll?()
    }
}

/// Hands over the scroll view its content sits in.
struct ScrollViewFinder: UIViewRepresentable {
    let onFound: (UIScrollView) -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.onFound = onFound
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: Probe, context: Context) {}

    final class Probe: UIView {
        var onFound: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var view = superview
            while let current = view {
                if let scrollView = current as? UIScrollView {
                    onFound?(scrollView)
                    return
                }
                view = current.superview
            }
        }
    }
}

/// Hold, then drag, as a UIKit recognizer. A SwiftUI long press sequenced into a drag takes the
/// touch from the scroll view on iOS 18; this one fails once the finger moves, so swipes scroll.
private struct LongPressDrag: UIGestureRecognizerRepresentable {
    var enabled: Bool
    var space: String
    var viewport: String
    /// The finger has rested on the row, in the content. False if a hold here isn't a drag.
    var onPress: (_ content: CGPoint) -> Bool
    /// The press is over: lifted, moved away or let go.
    var onRelease: () -> Void
    /// The finger in the content and on screen.
    var onBegan: (_ content: CGPoint, _ screen: CGPoint) -> Void
    var onMoved: (_ screen: CGPoint) -> Void
    var onEnded: () -> Void
    var onCancelled: () -> Void

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let content: () -> CGPoint
        let screen: () -> CGPoint

        init(content: @escaping () -> CGPoint, screen: @escaping () -> CGPoint) {
            self.content = content
            self.screen = screen
        }

        /// The name field's own gestures (focus on tap, the loupe on a hold) wait for this hold to
        /// fail. Without it the field took the first hold and focused instead of lifting the row,
        /// so a drag only worked on the second try. A quick tap still focuses: the hold fails on lift.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard let host = gestureRecognizer.view, let view = other.view, view.isDescendant(of: host) else { return false }
            var current: UIView? = view
            while let candidate = current, candidate !== host {
                if candidate is UITextView || candidate is UITextField { return true }
                current = candidate.superview
            }
            return false
        }

        /// The window's keyboard-dismiss tap and the scroll view keep working alongside the hold.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other is UITapGestureRecognizer && other.view is UIWindow
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        let space = space, viewport = viewport
        return Coordinator(content: { converter.location(in: .named(space)) },
                           screen: { converter.location(in: .named(viewport)) })
    }

    func makeUIGestureRecognizer(context: Context) -> HoldRecognizer {
        let hold = HoldRecognizer()
        hold.delegate = context.coordinator
        update(hold, context.coordinator)
        return hold
    }

    func updateUIGestureRecognizer(_ recognizer: HoldRecognizer, context: Context) {
        update(recognizer, context.coordinator)
    }

    private func update(_ hold: HoldRecognizer, _ coordinator: Coordinator) {
        if hold.isEnabled != enabled { hold.isEnabled = enabled }
        hold.onPress = { [onPress] in onPress(coordinator.content()) }
        hold.onRelease = onRelease
        hold.onLift = { [onBegan] in onBegan(coordinator.content(), coordinator.screen()) }
        hold.onMove = { [onMoved] in onMoved(coordinator.screen()) }
        hold.onDrop = onEnded
        hold.onCancel = onCancelled
    }

    /// `HoldRecognizer` reports straight to its closures instead.
    func handleUIGestureRecognizerAction(_ recognizer: HoldRecognizer, context: Context) {}
}

/// Lifts after a still hold, on its own timer. A system long press holds back its "began" while
/// the name field's gestures are undecided, and those only gave up once the finger moved: the row
/// didn't lift until it was dragged. So this reports directly, not through its recognizer state.
@MainActor
private final class HoldRecognizer: UIGestureRecognizer {
    var onPress: () -> Bool = { false }
    var onRelease: () -> Void = {}
    var onLift: () -> Void = {}
    var onMove: () -> Void = {}
    var onDrop: () -> Void = {}
    var onCancel: () -> Void = {}

    private var finger: UITouch?
    private var start: CGPoint = .zero
    private var timer: Task<Void, Never>?
    private var pressed = false
    private var lifted = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, touches.count == 1, let touch = touches.first else {
            // A second finger: not a hold, unless the row is already up.
            if !lifted { state = .failed }
            return
        }
        finger = touch
        start = touch.location(in: nil)
        timer = Task { @MainActor [weak self] in
            // Long enough that a tap or the start of a swipe shows nothing.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, self.press() else { return }
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            self.lift()
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        if lifted {
            onMove()
            state = .changed
        } else {
            let now = finger.location(in: nil)
            if hypot(now.x - start.x, now.y - start.y) > 10 { state = .failed }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        guard lifted else {
            state = .failed
            return
        }
        lifted = false
        onDrop()
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        state = lifted ? .cancelled : .failed
    }

    /// Every way out ends here, including another gesture taking the touch.
    override func reset() {
        super.reset()
        timer?.cancel()
        timer = nil
        finger = nil
        endPress()
        if lifted {
            lifted = false
            onCancel()
        }
    }

    /// Once the row is up, nothing else gets the touch.
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { lifted || super.canPrevent(other) }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { !lifted && super.canBePrevented(by: other) }

    private func press() -> Bool {
        guard finger != nil, state == .possible else { return false }
        guard onPress() else {
            state = .failed
            return false
        }
        pressed = true
        return true
    }

    private func lift() {
        guard finger != nil, state == .possible else { return }
        lifted = true
        onLift()
        endPress()
        state = .began
    }

    private func endPress() {
        guard pressed else { return }
        pressed = false
        onRelease()
    }
}

/// Hides the keyboard when a tap lands on an empty part of a list, without
/// swallowing the tap. Installed on the window while the view is on screen.
///
/// For screens that need their own rule (the share extension, or a tap that opens another field);
/// everywhere else `KeyboardDismissal` covers the whole app.
struct KeyboardDismissOnTap: UIViewRepresentable {
    static let tapName = "tula.keyboardDismissOnTap"
    /// Taps that open another field themselves.
    let isKept: (UITouch) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(isKept: isKept) }

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.coordinator = context.coordinator
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: Host, context: Context) { context.coordinator.isKept = isKept }

    static func dismantleUIView(_ uiView: Host, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Host: UIView {
        weak var coordinator: Coordinator?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { coordinator?.attach(to: window) } else { coordinator?.detach() }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isKept: (UITouch) -> Bool
        private var recognizer: UITapGestureRecognizer?

        init(isKept: @escaping (UITouch) -> Bool) { self.isKept = isKept }

        func attach(to window: UIWindow) {
            guard recognizer?.view !== window else { return }
            detach()
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
            tap.name = KeyboardDismissOnTap.tapName
            tap.cancelsTouchesInView = false
            tap.delegate = self
            window.addGestureRecognizer(tap)
            recognizer = tap
        }

        func detach() {
            if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
            recognizer = nil
        }

        @objc private func tapped(_ tap: UITapGestureRecognizer) {
            tap.view?.endEditing(true)
        }

        /// Only taps inside the editor's scroll view that don't land on a field or control. A tap on
        /// a field, or on a button outside the list (Next item, Done), keeps the keyboard, so moving
        /// to another field doesn't close and reopen it.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView || current is UIControl { return false }
                if current is UIScrollView { return !isKept(touch) }
                view = current.superview
            }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
