import SwiftUI

/// Two taps to a logged expense: amount on a digit pad, then a category
/// chip. "Paid with" defaults to the last account used on the iPhone and
/// can be changed from the category screen. Dictation is one tap away for
/// "coffee 120"-style entries, which the iPhone parses with the same
/// interpreter as Siri and voice.
struct QuickLogView: View {
    @Environment(WatchSessionStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var amountText = ""
    @State private var pickingCategory = false
    @State private var accountID: UUID?

    private var amount: Double { Double(amountText) ?? 0 }
    private var currencyCode: String { store.snapshot.currencyCode }
    private var accent: Color { store.snapshot.accentColor }

    var body: some View {
        NavigationStack {
            AmountPadView(
                amountText: $amountText,
                currencyCode: currencyCode,
                accent: accent,
                onDictate: { text in
                    store.log(WatchLogRequest(text: text, accountID: accountID))
                    dismiss()
                },
                onNext: { pickingCategory = true }
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
            .navigationDestination(isPresented: $pickingCategory) {
                CategoryPickView(
                    amount: amount,
                    currencyCode: currencyCode,
                    accent: accent,
                    categories: store.snapshot.categories,
                    accounts: store.snapshot.accounts,
                    accountID: $accountID
                ) { category in
                    store.log(WatchLogRequest(
                        amount: amount,
                        categoryID: category?.id,
                        accountID: accountID
                    ))
                    dismiss()
                }
            }
        }
        .onAppear {
            if accountID == nil { accountID = store.snapshot.defaultAccountID }
        }
    }
}

// MARK: - Amount pad

/// Everything lives inside the scrolling content — no floating toolbar
/// buttons, which on the 41mm face sat on top of the bottom key row.
private struct AmountPadView: View {
    @Binding var amountText: String
    let currencyCode: String
    let accent: Color
    let onDictate: (String) -> Void
    let onNext: () -> Void

    /// Minimum tap-target height for keys; Apple's watchOS guidance is
    /// roughly 38pt for anything the finger has to land on.
    static let keyHeight: CGFloat = 38

    private static let deleteKey = "⌫"
    private static let decimalKey = "."

    private let keys: [[String]] = [
        ["1", "2", "3"],
        ["4", "5", "6"],
        ["7", "8", "9"],
        [decimalKey, "0", deleteKey],
    ]

    private var amount: Double { Double(amountText) ?? 0 }

    var body: some View {
        ScrollView {
            VStack(spacing: 4) {
                Text(display)
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 2)
                    .accessibilityLabel("Amount \(Currency.format(amount, code: currencyCode))")
                    .accessibilityAddTraits(.updatesFrequently)

                ForEach(keys, id: \.self) { row in
                    HStack(spacing: 4) {
                        ForEach(row, id: \.self) { key in
                            PadKey(
                                title: key,
                                accessibilityLabel: Self.accessibilityLabel(for: key),
                                fill: key == Self.deleteKey ? Color.red.opacity(0.25) : Color.gray.opacity(0.22)
                            ) { tap(key) }
                            .disabled(key == Self.decimalKey && amountText.contains(Self.decimalKey))
                        }
                    }
                }

                HStack(spacing: 4) {
                    TextFieldLink(prompt: Text("e.g. coffee 120")) {
                        Image(systemName: "mic.fill")
                            .font(.system(.body, design: .rounded, weight: .semibold))
                            .frame(minWidth: 44, maxWidth: 44, minHeight: Self.keyHeight)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.gray.opacity(0.22))
                            )
                            .accessibilityHidden(true)
                    } onSubmit: { text in
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        onDictate(trimmed)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dictate expense")
                    .accessibilityHint("Say an amount and what it was for, like coffee 120")

                    Button(action: onNext) {
                        Label("Next", systemImage: "arrow.right")
                            .font(.system(.body, design: .rounded, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: Self.keyHeight)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(accent.opacity(amount > 0 ? 0.9 : 0.25))
                            )
                            .foregroundStyle(amount > 0 ? Color.black : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(amount <= 0)
                    .accessibilityHint("Choose a category")
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 2)
        }
    }

    private var display: String {
        let symbol = Currency.symbol(for: currencyCode)
        return symbol + (amountText.isEmpty ? "0" : amountText)
    }

    private static func accessibilityLabel(for key: String) -> String {
        switch key {
        case deleteKey:  return "Delete"
        case decimalKey: return "Decimal point"
        default:         return key
        }
    }

    private func tap(_ key: String) {
        switch key {
        case Self.deleteKey:
            if !amountText.isEmpty { amountText.removeLast() }
        case Self.decimalKey:
            if amountText.isEmpty { amountText = "0." }
            else if !amountText.contains(".") { amountText.append(".") }
        default:
            // Cap length and keep to two decimal places.
            if let dot = amountText.firstIndex(of: "."),
               amountText.distance(from: dot, to: amountText.endIndex) > 2 { return }
            guard amountText.count < 9 else { return }
            if amountText == "0" { amountText = key } else { amountText.append(key) }
        }
    }
}

private struct PadKey: View {
    let title: String
    let accessibilityLabel: String
    let fill: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(.body, design: .rounded, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: AmountPadView.keyHeight)
                .background(RoundedRectangle(cornerRadius: 8).fill(fill))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

// MARK: - Category picker

private struct CategoryPickView: View {
    let amount: Double
    let currencyCode: String
    let accent: Color
    let categories: [WatchSnapshot.Chip]
    let accounts: [WatchSnapshot.Chip]
    @Binding var accountID: UUID?
    let onPick: (WatchSnapshot.Chip?) -> Void

    private let columns = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]

    private var selectedAccount: WatchSnapshot.Chip? {
        accounts.first { $0.id == accountID } ?? accounts.first
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                // Payment method. One row, tap to change; the categories
                // below log immediately with whatever is selected here.
                if !accounts.isEmpty {
                    NavigationLink {
                        AccountPickView(accounts: accounts, accent: accent, accountID: $accountID)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: selectedAccount?.iconKey ?? "creditcard")
                                .font(.caption)
                                .foregroundStyle(Color(hex: selectedAccount?.colorHex ?? "#888888"))
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Paid with")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(selectedAccount?.name ?? "Default")
                                    .font(.footnote.weight(.semibold))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: AmountPadView.keyHeight)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.gray.opacity(0.18)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Paid with \(selectedAccount?.name ?? "Default")")
                    .accessibilityHint("Change payment account")
                }

                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(categories) { chip in
                        chipButton(
                            title: chip.name,
                            icon: chip.iconKey,
                            color: Color(hex: chip.colorHex)
                        ) { onPick(chip) }
                    }
                    chipButton(title: "No category", icon: "tag.slash", color: .secondary) {
                        onPick(nil)
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .navigationTitle(Currency.format(amount, code: currencyCode))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func chipButton(title: String, icon: String, color: Color,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.body)
                    .foregroundStyle(color)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.caption2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.18)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint("Log \(Currency.format(amount, code: currencyCode))")
    }
}

// MARK: - Account picker

private struct AccountPickView: View {
    let accounts: [WatchSnapshot.Chip]
    let accent: Color
    @Binding var accountID: UUID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List(accounts) { account in
            let isSelected = account.id == accountID
            Button {
                accountID = account.id
                dismiss()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: account.iconKey)
                        .font(.caption)
                        .foregroundStyle(Color(hex: account.colorHex))
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    Text(account.name)
                        .font(.footnote)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(accent)
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityLabel(account.name)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .navigationTitle("Paid with")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    QuickLogView()
        .environment(WatchSessionStore.shared)
}
