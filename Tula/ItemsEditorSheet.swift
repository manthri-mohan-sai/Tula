import SwiftUI
import SwiftData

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
        let raw = priceText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        guard let value = Double(raw), value > 0 else { return nil }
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
            self.subcategories = subcategories ?? ItemTaxonomy.subcategories(of: name)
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

    private enum Field: Hashable { case name(UUID), price(UUID) }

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
    /// "Not sorted" last. A row being typed stays put until its field loses
    /// focus, so it doesn't jump sections mid-word.
    private var groups: [ItemGroup] {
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
            guard let ids = byKey[key], !ids.isEmpty else { return nil }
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

    /// Group a row stays in while its name is being typed.
    @State private var frozen: [UUID: ItemPlacement] = [:]
    /// The last placement chosen here, shown above the bottom button with Undo.
    @State private var notice: PlacementNotice?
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

    private struct PlacementNotice: Equatable {
        let rowID: UUID
        let text: String
        let previous: ItemPlacement
        let previousByUser: Bool
    }

    var body: some View {
        let groups = self.groups
        return NavigationStack {
            List {
                ForEach(groups) { group in
                    Section {
                        ForEach(group.ids, id: \.self) { id in
                            if let row = binding(for: id) { itemRow(row) }
                        }
                        .onDelete { offsets in
                            let doomed = Set(offsets.map { group.ids[$0] })
                            withAnimation { rows.removeAll { doomed.contains($0.id) } }
                        }
                    } header: {
                        if let title = group.title { groupHeader(title, ids: group.ids) }
                    }
                }
                Section {
                    Button(action: addRow) {
                        Label("Add item", systemImage: "plus.circle.fill")
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.tulaBrandFallback)
                    }
                }
                if let tally = ItemsTally.of(rows, tax: tax, discount: discount, expense: projectedAmount) {
                    Section { tallyRows(tally) }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .background(KeyboardDismissOnTap())
            .navigationTitle("Items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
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
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: Spacing.sm) {
                    if let notice { noticeBanner(notice) }
                    if let focus { keyboardBar(focus) }
                }
                .animation(.snappy(duration: 0.25), value: notice)
            }
        }
        .onAppear {
            guard rows.isEmpty else { return }
            rows = initial.isEmpty ? [EditableItem(name: "")] : initial
            startTally = ItemsTally.of(initial, tax: tax, discount: discount, expense: amount)
            refreshPlacements()
            if initial.isEmpty, let first = rows.first { focus = .name(first.id) }
        }
        .onChange(of: rows.map(PlacementInput.init)) { refreshPlacements() }
                .onChange(of: focus) { old, new in
            // Keep a row in its group while its name is typed; regroup (animated) once it's done.
            if case .name(let id) = old, new != .name(id) {
                withAnimation(.snappy(duration: 0.3)) { _ = frozen.removeValue(forKey: id) }
            }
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
        .alert("New subcategory", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $newSubcategoryName)
                .textInputAutocapitalization(.words)
            Button("Cancel", role: .cancel) { newSubcategoryName = "" }
            Button("Add") { createSubcategory() }
        } message: {
            Text(naming.map { "In \($0.category.name). Items you move here go here next time too." } ?? "")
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

    /// Name on top, full width; then where it goes, quantity and price.
    private func itemRow(_ row: Binding<EditableItem>) -> some View {
        let id = row.wrappedValue.id
        let name = row.wrappedValue.trimmedName
        let canMove = !sortContext.categories.isEmpty && !name.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Item name", text: row.name, axis: .vertical)
                .lineLimit(1...2)
                .limitText(row.name, to: TextLimits.note)
                .textInputAutocapitalization(.words)
                .submitLabel(.next)
                .focused($focus, equals: .name(id))
                .onSubmit { focus = .price(id) }
                .font(.tula(.subheadline, weight: .semibold))
            // Quantity sits under the name when there's nothing to move, so the line never starts with a gap.
            HStack(spacing: Spacing.sm) {
                if canMove { moveMenu(row) }
                QuantityStepper(quantity: row.wrappedValue.quantity, itemName: name) { row.wrappedValue = row.wrappedValue.withQuantity($0) }
                Spacer(minLength: Spacing.sm)
                priceField(row, id: id, name: name)
            }
            .font(.tula(.subheadline))
            if let change = priceChange(row.wrappedValue) {
                priceHint(change)
            }
        }
        .padding(.vertical, 4)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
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
        .frame(minWidth: 92, minHeight: 34)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.tertiarySystemFill)))
        .contentShape(Rectangle())
        .onTapGesture { focus = .price(id) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Price for \(name.isEmpty ? "item" : name)")
    }

    /// Moves the item to another subcategory or category. The group it's in
    /// already says where it is, so this stays a quiet button.
    private func moveMenu(_ row: Binding<EditableItem>) -> some View {
        let item = row.wrappedValue
        let current = sortContext.resolve(item)
        return Menu {
            Section("Move to") {
                ForEach(sortContext.choices) { choice in
                    Menu(choice.category.name) {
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
                            Divider()
                            Button {
                                newSubcategoryName = ""
                                naming = (item.id, choice.category)
                            } label: {
                                Label("New subcategory…", systemImage: "plus")
                            }
                        }
                    }
                }
            }
            Button(role: .destructive) {
                withAnimation { rows.removeAll { $0.id == item.id } }
            } label: {
                Label("Delete item", systemImage: "trash")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 11, weight: .semibold))
                Text("Move")
            }
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(Capsule().fill(Color(.tertiarySystemFill)))
        }
        // In a List row a plain menu also takes the row's tap, so it opened twice.
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityLabel("Move \(item.trimmedName), now in \(sortContext.label(current) ?? "not sorted")")
    }

    /// One line above the bottom button: where the item went and that it'll
    /// go there next time, with Undo. Fades after a few seconds.
    private func noticeBanner(_ notice: PlacementNotice) -> some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.tulaBrandFallback)
            Text(notice.text)
                .font(.tula(.footnote, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Undo") { undo(notice) }
                .font(.tula(.footnote, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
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
        withAnimation(.snappy(duration: 0.3)) {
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

    private func undo(_ notice: PlacementNotice) {
        if let i = rows.firstIndex(where: { $0.id == notice.rowID }) {
            withAnimation(.snappy(duration: 0.3)) {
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
        .frame(height: 34)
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
                .frame(width: 26, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.4))
        .disabled(!enabled)
    }
}

/// Hides the keyboard when a tap lands on an empty part of a list, without
/// swallowing the tap. Installed on the window while the view is on screen.
private struct KeyboardDismissOnTap: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Host {
        let view = Host()
        view.coordinator = context.coordinator
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: Host, context: Context) {}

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
        private var recognizer: UITapGestureRecognizer?

        func attach(to window: UIWindow) {
            guard recognizer?.view !== window else { return }
            detach()
            let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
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

        /// Only taps on the list's empty parts (headers, gaps, below the rows). A tap on a row, a
        /// field or a button outside the list (Next item, Done) keeps the keyboard, so moving to
        /// another field doesn't close and reopen it.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView || current is UICollectionViewCell { return false }
                if current is UICollectionView { return true }
                view = current.superview
            }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
