import SwiftUI

/// One row of the items editor: a name and an optional price, both as typed.
/// Kept as plain values (not `LineItem`) so the form can edit freely and only
/// write the relationship on Save.
struct EditableItem: Identifiable, Equatable {
    let id: UUID
    var name: String
    var priceText: String

    init(id: UUID = UUID(), name: String, priceText: String = "") {
        self.id = id
        self.name = name
        self.priceText = priceText
    }

    init(name: String, price: Double?) {
        self.init(name: name, priceText: price.map(EditableItem.editable) ?? "")
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The typed price, or nil when blank or not a number (voice and quick-log items have none).
    var price: Double? {
        let raw = priceText.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        guard let value = Double(raw), value > 0 else { return nil }
        return value
    }

    /// "60" for whole amounts, "60.5" otherwise, so the field reads as typed.
    static func editable(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
    }

    /// A receipt line as an item: quantity folded into the name, as Android does.
    init(receiptName name: String, price: Double, quantity: Int) {
        self.init(name: quantity > 1 ? "\(name) ×\(quantity)" : name, price: price > 0 ? price : nil)
    }
}

/// How the priced items add up against the expense, with its tax and discount.
/// Nil when no item has a price (voice and quick-log items), so there is nothing to check.
struct ItemsTally: Equatable {
    let items: Double
    let tax: Double
    let discount: Double
    let expense: Double

    static func of(_ rows: [EditableItem], tax: Double, discount: Double, expense: Double) -> ItemsTally? {
        let priced = rows.compactMap(\.price)
        guard !priced.isEmpty else { return nil }
        return ItemsTally(items: priced.reduce(0, +), tax: tax, discount: discount, expense: expense)
    }

    /// What the receipt says the expense should be.
    var expected: Double { items + tax - discount }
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
    let onDone: ([EditableItem]) -> Void

    private enum Field: Hashable { case name(UUID), price(UUID) }

    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode
    @State private var rows: [EditableItem] = []
    @FocusState private var focus: Field?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($rows) { $row in
                        itemRow($row)
                    }
                    .onDelete { rows.remove(atOffsets: $0) }
                }
                if let tally = ItemsTally.of(rows, tax: tax, discount: discount, expense: amount) {
                    Section { tallyRows(tally) }
                }
            }
            .listStyle(.insetGrouped)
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
                // The number pad has no return key: this moves on to the next item.
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    if case .price(let id) = focus {
                        Button("Next item") { advance(from: id) }
                            .font(.tula(.subheadline, weight: .semibold))
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { addButton }
        }
        .onAppear {
            guard rows.isEmpty else { return }
            rows = initial.isEmpty ? [EditableItem(name: "")] : initial
            if initial.isEmpty, let first = rows.first { focus = .name(first.id) }
        }
    }

    private func itemRow(_ row: Binding<EditableItem>) -> some View {
        let id = row.wrappedValue.id
        let name = row.wrappedValue.trimmedName
        return HStack(spacing: Spacing.md) {
            TextField("Item name", text: row.name)
                .limitText(row.name, to: TextLimits.note)
                .textInputAutocapitalization(.words)
                .submitLabel(.next)
                .focused($focus, equals: .name(id))
                .onSubmit { focus = .price(id) }
            HStack(spacing: 2) {
                Text(Currency.symbol(for: currencyCode))
                    .foregroundStyle(.secondary)
                TextField("0", text: row.priceText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .focused($focus, equals: .price(id))
            }
            .padding(.horizontal, 10)
            .frame(width: 104, height: 34)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.tertiarySystemFill)))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Price for \(name.isEmpty ? "item" : name)")
        }
        .font(.tula(.subheadline))
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func tallyRows(_ tally: ItemsTally) -> some View {
        tallyRow("Items", tally.items)
        if tally.tax > 0 { tallyRow("Tax", tally.tax) }
        if tally.discount > 0 { tallyRow("Discount", -tally.discount) }
        if tally.expense > 0 {
            tallyRow("Expense", tally.expense, bold: true)
            ItemsTallyBadge(tally: tally)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private func tallyRow(_ label: String, _ value: Double, bold: Bool = false) -> some View {
        HStack {
            Text(label).foregroundStyle(bold ? .primary : .secondary)
            Spacer()
            Text((value < 0 ? "−" : "") + Currency.format(abs(value), code: currencyCode, showDecimals: true))
                .monospacedDigit()
        }
        .font(.tula(.subheadline, weight: bold ? .semibold : .regular))
    }

    private var addButton: some View {
        Button {
            let row = EditableItem(name: "")
            rows.append(row)
            focus = .name(row.id)
        } label: {
            Label("Add item", systemImage: "plus")
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(Color.onBrand)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Capsule().fill(Color.tulaBrandFallback))
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.sm)
        .background(.bar)
    }

    /// From a row's price to the next row's name, adding a row at the end.
    private func advance(from id: UUID) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        if index + 1 < rows.count {
            focus = .name(rows[index + 1].id)
        } else {
            let row = EditableItem(name: "")
            rows.append(row)
            focus = .name(row.id)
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
