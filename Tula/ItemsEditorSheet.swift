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

/// Edit an expense's items: a name and an optional price per row, matching
/// Android's `ItemsEditorSheet`. Changes apply only on Done.
struct ItemsEditorSheet: View {
    let initial: [EditableItem]
    let amount: Double
    let onDone: ([EditableItem]) -> Void

    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode
    @State private var rows: [EditableItem] = []
    @FocusState private var focused: UUID?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($rows) { $row in
                        HStack(spacing: Spacing.md) {
                            TextField("Item", text: $row.name)
                                .limitText($row.name, to: TextLimits.note)
                                .textInputAutocapitalization(.words)
                                .focused($focused, equals: row.id)
                            HStack(spacing: 2) {
                                Text(Currency.symbol(for: currencyCode))
                                    .foregroundStyle(.secondary)
                                TextField("Price", text: $row.priceText)
                                    .keyboardType(.decimalPad)
                                    .multilineTextAlignment(.trailing)
                                    .monospacedDigit()
                            }
                            .frame(width: 104)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel("Price for \(row.trimmedName.isEmpty ? "item" : row.trimmedName)")
                        }
                        .font(.tula(.subheadline))
                    }
                    .onDelete { rows.remove(atOffsets: $0) }

                    Button {
                        let row = EditableItem(name: "")
                        rows.append(row)
                        focused = row.id
                    } label: {
                        Label("Add item", systemImage: "plus.circle.fill")
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.tulaBrandFallback)
                    }
                } footer: {
                    if let summary { Text(summary).font(.tula(.footnote)) }
                }
            }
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
        }
        .onAppear {
            guard rows.isEmpty else { return }
            rows = initial.isEmpty ? [EditableItem(name: "")] : initial
            if initial.isEmpty { focused = rows.first?.id }
        }
    }

    /// The priced items' sum against the expense, so a misread receipt line stands out.
    private var summary: String? {
        let priced = rows.compactMap(\.price)
        guard !priced.isEmpty else { return nil }
        let sum = priced.reduce(0, +)
        let items = Currency.format(sum, code: currencyCode, showDecimals: true)
        guard amount > 0 else { return "Items add up to \(items)." }
        let expense = Currency.format(amount, code: currencyCode, showDecimals: true)
        return abs(sum - amount) < 0.5
            ? "Items add up to \(items), the expense total."
            : "Items add up to \(items); the expense is \(expense). Tax and discounts can explain the gap."
    }
}
