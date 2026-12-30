import SwiftUI

/// The share sheet for text: every expense that was found, each with its own amount, shop, category and account.
struct SharedExpensesView: View {
    let review: SharedTextReview
    let brand: Color
    let onBrand: Color
    let currencyCode: String
    let onSave: () -> Void
    let onCancel: () -> Void
    @FocusState private var focused: SharedTextReview.Row.ID?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    if let notice = review.notice { message(notice) }
                    if review.rows.count > 1 { heading }
                    ForEach(review.rows) { row in
                        SharedExpenseCard(row: row, review: review, brand: brand, currencyCode: row.draft.account?.currencyCode ?? currencyCode,
                                          focused: $focused)
                    }
                    if review.rows.isEmpty {
                        quietButton("Add it anyway", icon: "plus") { review.addByHand() }
                    } else if !review.alternative.isEmpty {
                        quietButton(review.alternative.count == 1 ? "Make it one expense" : "Make it \(review.alternative.count) expenses",
                                    icon: "arrow.triangle.branch") { review.switchReading() }
                    }
                    Label(SensitiveDataCopy.message, systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            actionBar
        }
        .task { await review.suggestAmount(ask: EnrichmentReader.pickAmount) }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focused = nil }
            }
        }
    }

    private var heading: some View {
        HStack {
            Text("^[\(review.rows.count) expense](inflect: true)").font(.headline)
            Spacer()
            Text(Currency.format(review.rows.reduce(0) { $0 + $1.draft.amount }, code: currencyCode))
                .font(.headline)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func message(_ text: String) -> some View {
        Label(text, systemImage: "info.circle.fill")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func quietButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(brand)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var actionBar: some View {
        let count = review.ready.count
        return VStack(spacing: 4) {
            if review.waitingCount > 0, !review.rows.isEmpty {
                Text("^[\(review.waitingCount) expense](inflect: true) to check first")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                focused = nil
                onSave()
            } label: {
                Text(count > 1 ? "Add \(count) Expenses" : "Add Expense")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(count > 0 ? onBrand : .secondary)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(count > 0 ? brand : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .disabled(count == 0)
            .accessibilityValue(count > 0 ? Currency.format(review.readyTotal, code: currencyCode) : "")
            Button(action: onCancel) {
                Text("Cancel")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

private struct SharedExpenseCard: View {
    let row: SharedTextReview.Row
    let review: SharedTextReview
    let brand: Color
    let currencyCode: String
    var focused: FocusState<SharedTextReview.Row.ID?>.Binding
    @State private var amountText = ""

    private var draft: ExpenseDraft { row.draft }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(Currency.symbol(for: currencyCode))
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Amount", text: $amountText)
                    .keyboardType(.decimalPad)
                    .font(.title2.weight(.bold))
                    .monospacedDigit()
                    .focused(focused, equals: row.id)
                    .accessibilityLabel("Amount")
                Button { withAnimation(.snappy) { review.remove(row.id) } } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                        .frame(width: 44, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove this expense")
            }
            if let question = row.question { ask(question) }
            TextField("Where", text: Binding(get: { draft.merchant ?? "" }, set: { name in review.edit(row.id) { $0.merchant = name.isEmpty ? nil : name } }))
                .font(.subheadline)
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .frame(minHeight: 32)
                .accessibilityLabel("Shop or person")
            if !draft.items.isEmpty {
                Text(draft.items.map(\.title).joined(separator: ", ")).font(.subheadline).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { choices }
                VStack(alignment: .leading, spacing: 8) { choices }
            }
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onAppear { showAmount() }
        .onChange(of: draft.amount) { if focused.wrappedValue != row.id { showAmount() } }
        .onChange(of: amountText) { _, typed in
            guard focused.wrappedValue == row.id else { return }
            let value = Self.number(typed)
            if value != draft.amount { review.setAmount(value, for: row.id) }
        }
    }

    /// The day when it isn't today, and the words an order's amount was read from.
    private var detail: String? {
        let day = Calendar.current.isDateInToday(draft.date) ? nil : draft.date.formatted(.dateTime.day().month(.abbreviated).year())
        let source = draft.amountEvidence.flatMap { $0.role == .spoken || $0.excerpt.isEmpty || draft.amount != row.readAmount ? nil : "Read from “\($0.excerpt)”" }
        let parts = [day, source].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func ask(_ question: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(question, systemImage: "questionmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ForEach(draft.amountChoices.filter { $0 != draft.amount }, id: \.self) { amount in
                    pill(Currency.plainFormat(amount, code: currencyCode)) { review.setAmount(amount, for: row.id) }
                }
                if draft.isValid {
                    pill(draft.amountChoices.isEmpty ? "Yes, add it" : Currency.plainFormat(draft.amount, code: currencyCode)) { review.confirm(row.id) }
                }
            }
        }
    }

    private func pill(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            focused.wrappedValue = nil
            action()
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.orange)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Capsule().fill(Color.orange.opacity(0.15)))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var choices: some View {
        Menu {
            ForEach(review.categories, id: \.id) { category in
                Button { review.edit(row.id) { $0.pick(category) } } label: { Label(category.name, systemImage: category.iconKey) }
            }
        } label: {
            menuLabel(draft.category?.name ?? "Category", icon: draft.category?.iconKey ?? "tag")
        }
        .accessibilityLabel("Category, \(draft.category?.name ?? "not set")")
        Menu {
            ForEach(review.accounts, id: \.id) { account in
                Button { review.edit(row.id) { $0.account = account } } label: { Label(account.name, systemImage: account.iconKey) }
            }
        } label: {
            menuLabel(draft.account?.name ?? "Account", icon: draft.account?.iconKey ?? "creditcard")
        }
        .accessibilityLabel("Account, \(draft.account?.name ?? "not set")")
    }

    private func menuLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(brand)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(Capsule().fill(brand.opacity(0.12)))
    }

    private func showAmount() {
        amountText = draft.amount == 0 ? "" : draft.amount == draft.amount.rounded() ? String(Int64(draft.amount)) : String(format: "%.2f", locale: .current, draft.amount)
    }

    /// 0 when it isn't an amount, which keeps the expense from being saved.
    private static func number(_ typed: String) -> Double {
        let plain = typed.replacingOccurrences(of: Locale.current.groupingSeparator ?? ",", with: "")
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
            .trimmingCharacters(in: .whitespaces)
        guard let value = Double(plain), AmountLimits.isAcceptable(value) else { return 0 }
        return (value * 100).rounded() / 100
    }
}
