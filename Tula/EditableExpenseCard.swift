import SwiftUI

// MARK: - Expense Draft
//
// Mutable staging value used by every "review before save" surface (voice
// overlay, quick-log). Holds parsed data WITHOUT touching SwiftData — the real
// `Expense` is created only when the user commits, so Discard/Start Over leave
// no trace in the store.

/// Editable, non-persistent representation of a parsed expense plus the
/// confidence the parser assigned to each field.
struct ExpenseDraft: Equatable {
    var amount: Double
    var date: Date
    var merchant: String?
    var note: String?
    /// Individual purchased items ("apples", "tomatoes", "ginger garlic paste").
    var items: [ItemDraft] = []
    var category: Category?
    var account: Account?
    var rawInput: String
    var confidence: ParseConfidence
    /// What the parser is unsure about. Shown on every review surface; an entry with one is never saved unseen.
    var question: String? = nil
    /// Other amounts it could be, best first.
    var amountChoices: [Double] = []
    /// Categories it could be, likeliest first. Empty when there is no doubt.
    var categoryChoices: [Category] = []
    /// The person chose the category, so it is worth remembering.
    var categoryPicked = false

    mutating func pick(_ category: Category) {
        self.category = category
        confidence.category = .high
        categoryChoices = []
        categoryPicked = true
    }

    /// The person has said what the amount is.
    mutating func settle(amount: Double) {
        self.amount = amount
        if items.count == 1, items[0].linePrice != nil { items[0].linePrice = amount }
        confidence.amount = .high
        amountChoices = []
        question = nil
    }

    static func == (lhs: ExpenseDraft, rhs: ExpenseDraft) -> Bool {
        lhs.amount == rhs.amount &&
        lhs.date == rhs.date &&
        lhs.merchant == rhs.merchant &&
        lhs.note == rhs.note &&
        lhs.items == rhs.items &&
        lhs.category?.id == rhs.category?.id &&
        lhs.account?.id == rhs.account?.id &&
        lhs.confidence == rhs.confidence &&
        lhs.question == rhs.question &&
        lhs.amountChoices == rhs.amountChoices &&
        lhs.categoryChoices.map(\.id) == rhs.categoryChoices.map(\.id) &&
        lhs.categoryPicked == rhs.categoryPicked
    }

    var isValid: Bool { AmountLimits.isAcceptable(amount) && account != nil }
}

// MARK: - Editable Expense Card
//
// SRP: renders a parsed draft and lets the user correct it inline. It owns no
// save/discard logic — hosts compose it with `ResultActionBar`. Every field is
// tap-to-edit; fields the parser wasn't confident about wear an amber ring so
// the user knows exactly what to glance at, which is how we hold the line on
// ≥90% accurate saved data without slowing down the confident path.

struct EditableExpenseCard: View {
    @Binding var draft: ExpenseDraft
    let accounts: [Account]
    let categories: [Category]
    let currencyCode: String
    /// Plays the scramble/roll reveal the first time the card appears.
    var animateIn: Bool = true

    @State private var editingAmount = false
    @State private var editingMerchant = false
    @State private var showDatePicker = false
    @State private var amountText = ""
    @State private var merchantText = ""
    @FocusState private var amountFocused: Bool
    @FocusState private var merchantFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 48
    @ScaledMetric(relativeTo: .title) private var categoryGlyphSize: CGFloat = 26

    /// Items paired with a stable identity. `id: \.offset` made SwiftUI
    /// reuse the row at a given position after a removal, so deleting one
    /// chip animated the wrong one away.
    private struct IndexedItem: Identifiable {
        let index: Int
        let item: ItemDraft
        var id: String { "\(index)-\(item.title)" }
    }
    private var indexedItems: [IndexedItem] {
        draft.items.enumerated().map { IndexedItem(index: $0.offset, item: $0.element) }
    }

    private var activeAccounts: [Account] { accounts.filter { !$0.isArchived } }
    private var activeCategories: [Category] { categories.filter { !$0.isArchived } }
    private var catColor: Color { draft.category.map { Color(hex: $0.colorHex) } ?? .green }

    var body: some View {
        VStack(spacing: 0) {
            confidenceSummary
            categoryBanner
            divider(catColor.opacity(0.12), inset: Spacing.xxl)
            amountField
            DraftQuestion(draft: $draft, currencyCode: currencyCode)
                .padding(.horizontal, Spacing.lg)
                .padding(.bottom, Spacing.sm)
            CategoryQuestion(choices: draft.categoryChoices) { draft.pick($0) }
                .padding(.horizontal, Spacing.lg)
                .padding(.bottom, Spacing.sm)
            itemsSection
            detailsSection
        }
        .padding(.bottom, Spacing.md)
        .background(cardBackground)
    }

    // MARK: Items

    /// Purchased items as removable chips. Hidden when the parse found none.
    @ViewBuilder
    private var itemsSection: some View {
        if !draft.items.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Items")
                    .font(.tula(.caption2, weight: .bold))
                    .textCase(.uppercase)
                    .tracking(1.2)
                    .foregroundStyle(.white.opacity(0.6))
                    .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(indexedItems) { item in
                            itemChip(item.item, at: item.index)
                        }
                    }
                }
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.bottom, Spacing.sm)
        }
    }

    private func itemLabel(_ item: ItemDraft) -> String {
        var label = item.title
        if item.count > 1 { label += " × \(item.count)" }
        if let price = item.linePrice, draft.items.count > 1 { label += " · \(Currency.format(price, code: currencyCode))" }
        return label
    }

    private func itemChip(_ item: ItemDraft, at index: Int) -> some View {
        HStack(spacing: 0) {
            Text(itemLabel(item))
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(.white.opacity(0.9))
                .padding(.leading, 12)
            Button {
                Haptics.selection()
                // Guard against a stale index if the list changed under us.
                if draft.items.indices.contains(index), draft.items[index] == item {
                    draft.items.remove(at: index)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.tula(.caption2, weight: .bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(item.title)")
        }
        .background(Capsule().fill(.white.opacity(0.08)))
    }

    // MARK: Confidence summary

    private var confidenceSummary: some View {
        let needsReview = draft.confidence.needsReview || draft.question != nil
        return HStack(spacing: 6) {
            Image(systemName: needsReview ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                .font(.tula(.caption2))
            Text(needsReview ? "Tap highlighted fields to confirm" : "High confidence")
                .font(.tula(.caption2, weight: .semibold))
            Spacer()
            Text("\(Int((draft.confidence.overall * 100).rounded()))%")
                .font(.tula(.caption2, weight: .bold))
                .monospacedDigit()
        }
        .foregroundStyle(needsReview ? Color.orange : Color.green)
        .padding(.horizontal, Spacing.lg)
        .padding(.top, Spacing.md)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            needsReview
                ? "Confidence \(Int((draft.confidence.overall * 100).rounded())) percent. Tap highlighted fields to confirm."
                : "High confidence, \(Int((draft.confidence.overall * 100).rounded())) percent."
        )
    }

    // MARK: Category banner

    private var categoryBanner: some View {
        Menu {
            categoryMenuItems
        } label: {
            VStack(spacing: Spacing.sm) {
                ZStack {
                    Circle().fill(catColor.opacity(0.15)).frame(width: 56, height: 56)
                    Circle().fill(catColor.opacity(0.06)).frame(width: 72, height: 72).blur(radius: 10)
                    Image(systemName: draft.category?.iconKey ?? "questionmark.circle.fill")
                        .font(.system(size: categoryGlyphSize, weight: .medium))
                        .foregroundStyle(catColor)
                }
                .reviewRing(active: draft.confidence.category < .high)

                HStack(spacing: 4) {
                    Text(draft.category?.name ?? "Pick category")
                        .font(.tula(.caption, weight: .bold))
                        .textCase(.uppercase)
                        .tracking(1.5)
                    Image(systemName: "chevron.down")
                        .font(.tula(.caption2, weight: .bold))
                }
                .foregroundStyle(catColor)
            }
        }
        .padding(.top, Spacing.lg)
        .padding(.bottom, Spacing.md)
        .accessibilityLabel("Category, \(draft.category?.name ?? "not set"). Tap to change.")
        .accessibilityHint(draft.confidence.category < .high ? "Low confidence, please verify" : "")
    }

    private var categoryMenuItems: some View {
        ForEach(activeCategories, id: \.id) { category in
            Button {
                Haptics.selection()
                draft.pick(category)
            } label: {
                Label(category.name, systemImage: category.iconKey)
            }
        }
    }

    // MARK: Amount

    /// One TextField that is always in the hierarchy. While not editing it
    /// is transparent and the formatted amount (with roll-in) is drawn on
    /// top; tapping anywhere focuses the field, which flips `editingAmount`
    /// and swaps the styling. Keeping a single identity means focus is
    /// never lost mid-transition, and the keyboard toolbar below gives the
    /// decimal pad a way to resign.
    private var amountField: some View {
        ZStack {
            TextField("0", text: $amountText)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.center)
                .font(.tulaSystem(size: heroSize, weight: .heavy, design: .rounded))
                .foregroundStyle(Color.tulaBrandFallback)
                .focused($amountFocused)
                .opacity(editingAmount ? 1 : 0)
                .onSubmit(commitAmount)
                .onChange(of: amountFocused) { _, focused in
                    if focused {
                        beginEditingAmount()
                    } else {
                        commitAmount()
                    }
                }
                .accessibilityLabel("Amount")
                .accessibilityValue(Currency.format(draft.amount, code: currencyCode))
                .accessibilityHint(draft.confidence.amount < .high ? "Low confidence, please verify" : "Double tap to edit")
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { amountFocused = false }
                    }
                }

            if !editingAmount {
                Group {
                    if animateIn {
                        RollingAmount(value: draft.amount, currencyCode: currencyCode,
                                      color: Color.tulaBrandFallback)
                    } else {
                        Text(Currency.format(draft.amount, code: currencyCode))
                            .font(.tulaSystem(size: heroSize, weight: .heavy, design: .rounded))
                            .foregroundStyle(Color.tulaBrandFallback)
                    }
                }
                .reviewRing(active: draft.confidence.amount < .high)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !editingAmount else { return }
            Haptics.tap()
            amountFocused = true
        }
        .shadow(color: Color.tulaBrandFallback.opacity(0.25), radius: 18, y: 4)
        .padding(.vertical, Spacing.lg)
    }

    private func beginEditingAmount() {
        amountText = draft.amount > 0 ? trimmedAmount(draft.amount) : ""
        editingAmount = true
    }

    // MARK: Details

    private var detailsSection: some View {
        VStack(spacing: Spacing.md) {
            merchantRow
            accountRow
            dateRow
        }
        .padding(.vertical, Spacing.md)
    }

    private var merchantRow: some View {
        HStack(spacing: Spacing.sm) {
            rowIcon("mappin.circle.fill", color: .blue.opacity(0.7))
            Text("Merchant").font(.tula(.subheadline)).foregroundStyle(.white.opacity(0.65))
            Spacer()
            if editingMerchant {
                TextField("Merchant", text: $merchantText)
                    .limitText($merchantText, to: TextLimits.merchant)
                    .multilineTextAlignment(.trailing)
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(.white)
                    .focused($merchantFocused)
                    .onSubmit(commitMerchant)
                    .onChange(of: merchantFocused) { _, focused in
                        if !focused { commitMerchant() }
                    }
            } else {
                Button {
                    Haptics.tap()
                    merchantText = draft.merchant ?? ""
                    editingMerchant = true
                    merchantFocused = true
                } label: {
                    Text(draft.merchant?.isEmpty == false ? draft.merchant! : "Add merchant")
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(draft.merchant?.isEmpty == false ? .white : .white.opacity(0.6))
                        .reviewRing(active: draft.confidence.merchant < .high && draft.merchant?.isEmpty == false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Merchant, \(draft.merchant ?? "not set"). Tap to edit.")
                .accessibilityHint(draft.confidence.merchant < .high && draft.merchant?.isEmpty == false ? "Low confidence, please verify" : "")
            }
        }
        .padding(.horizontal, Spacing.lg)
        .frame(minHeight: 44)
    }

    private var accountRow: some View {
        HStack(spacing: Spacing.sm) {
            rowIcon(draft.account.map(Self.icon(for:)) ?? "creditcard",
                    color: draft.account.map { Color(hex: $0.colorHex) } ?? .white.opacity(0.6))
            Text("Account").font(.tula(.subheadline)).foregroundStyle(.white.opacity(0.65))
            Spacer()
            Menu {
                ForEach(activeAccounts, id: \.id) { account in
                    Button {
                        Haptics.selection()
                        draft.account = account
                        draft.confidence.account = .high
                        // With the amount certain, the account was what the question was about.
                        if draft.confidence.amount == .high { draft.question = nil }
                    } label: {
                        Label(account.name, systemImage: Self.icon(for: account))
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(draft.account?.name ?? "Select account")
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(draft.account == nil ? .white.opacity(0.6) : .white)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.tula(.caption2, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .reviewRing(active: draft.confidence.account == .low)
            }
            .accessibilityLabel("Account, \(draft.account?.name ?? "not set"). Tap to change.")
            .accessibilityHint(draft.confidence.account == .low ? "Low confidence, please verify" : "")
        }
        .padding(.horizontal, Spacing.lg)
        .frame(minHeight: 44)
    }

    private var dateRow: some View {
        HStack(spacing: Spacing.sm) {
            rowIcon("calendar", color: .white.opacity(0.65))
            Text("Date").font(.tula(.subheadline)).foregroundStyle(.white.opacity(0.65))
            Spacer()
            Button {
                Haptics.tap()
                showDatePicker = true
            } label: {
                HStack(spacing: 4) {
                    Text(dateLabel)
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(.white)
                    Image(systemName: "chevron.down")
                        .font(.tula(.caption2, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Date, \(dateLabel). Tap to change.")
        }
        .padding(.horizontal, Spacing.lg)
        .frame(minHeight: 44)
        .sheet(isPresented: $showDatePicker) { datePickerSheet }
    }

    /// Human-readable date — "Today" / "Yesterday" / "3 Jun 2026".
    private var dateLabel: String {
        let cal = Calendar.current
        if cal.isDateInToday(draft.date) { return "Today" }
        if cal.isDateInYesterday(draft.date) { return "Yesterday" }
        return draft.date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// Graphical date picker on a standard (readable) sheet background.
    private var datePickerSheet: some View {
        NavigationStack {
            DatePicker("Date", selection: $draft.date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .tint(Color.tulaBrandFallback)
                .padding()
                .navigationTitle("Date")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showDatePicker = false }
                    }
                }
        }
        .presentationDetents([.medium])
    }

    // MARK: Building blocks

    private func rowIcon(_ name: String, color: Color) -> some View {
        Image(systemName: name)
            .font(.tula(.caption))
            .foregroundStyle(color)
            .frame(width: 20, alignment: .center)
    }

    private func divider(_ color: Color, inset: CGFloat) -> some View {
        Rectangle().fill(color).frame(height: 1).padding(.horizontal, inset)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: CornerRadius.xLarge, style: .continuous)
            .fill(.ultraThinMaterial.opacity(0.35))
            .overlay(
                RoundedRectangle(cornerRadius: CornerRadius.xLarge, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [catColor.opacity(0.2), .white.opacity(0.04), catColor.opacity(0.08)],
                            startPoint: .topLeading, endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
            )
            .shadow(color: catColor.opacity(0.08), radius: 30, y: 10)
    }

    // MARK: Commit helpers

    private func commitAmount() {
        let cleaned = amountText.replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        if let value = Double(cleaned), value > 0 {
            // The field also commits when it only loses focus; that settles nothing.
            if value != draft.amount { draft.settle(amount: value) }
        }
        editingAmount = false
    }

    private func commitMerchant() {
        let trimmed = merchantText.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.merchant = trimmed.isEmpty ? nil : trimmed
        if !trimmed.isEmpty { draft.confidence.merchant = .high }
        editingMerchant = false
    }

    private func trimmedAmount(_ value: Double) -> String {
        value == value.rounded()
            ? String(Int(value))
            : String(format: "%.2f", value)
    }

    nonisolated static func icon(for account: Account) -> String {
        switch account.kind {
        case .creditCard: return "creditcard.fill"
        case .bank:       return "building.columns.fill"
        case .cash:       return "banknote.fill"
        case .wallet:     return "wallet.bifold.fill"
        }
    }
}

// MARK: - Review Ring

/// Amber pulsing outline that marks a field the parser wasn't sure about.
/// Draws attention without blocking — the value is still usable as-is.
/// The ring is the *visual* channel only; every field that wears it also
/// exposes a "Low confidence, please verify" accessibility hint so the
/// information isn't carried by colour + motion alone.
private struct ReviewRing: ViewModifier {
    var active: Bool
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ringOpacity: Double {
        guard active else { return 0 }
        if reduceMotion { return 0.6 }      // steady, no pulse
        return pulse ? 0.7 : 0.3
    }

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, active ? 8 : 0)
            .padding(.vertical, active ? 4 : 0)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.orange.opacity(ringOpacity), lineWidth: 1.5)
            )
            .onAppear {
                guard active, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
    }
}

private extension View {
    func reviewRing(active: Bool) -> some View {
        modifier(ReviewRing(active: active))
    }
}

// MARK: - Result Action Bar
//
// The four-verb control row shared by every review surface: Discard the parse,
// Start Over (re-capture), open the full Edit form, or Save. Hosts supply the
// closures; the bar owns only its layout and enabled state.

struct ResultActionBar: View {
    var canSave: Bool
    /// "Edit" opens the full form — only meaningful for a single expense, so
    /// hosts hide it when reviewing a multi-expense list.
    var showEdit: Bool = true
    var saveTitle: String = "Save"
    var onDiscard: () -> Void
    var onStartOver: () -> Void
    var onEdit: () -> Void
    var onSave: () -> Void

    var body: some View {
        VStack(spacing: Spacing.sm) {
            HStack(spacing: Spacing.md) {
                secondary(title: "Discard", icon: "trash", action: onDiscard)
                secondary(title: "Start Over", icon: "arrow.counterclockwise", action: onStartOver)
                if showEdit {
                    secondary(title: "Edit", icon: "pencil", action: onEdit)
                }
            }

            Button {
                onSave()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark").font(.tula(.caption, weight: .bold))
                    Text(saveTitle).font(.tula(.headline, weight: .semibold))
                }
                .foregroundStyle(canSave ? Color.onBrand : .white.opacity(0.6))
                .frame(maxWidth: .infinity)
                .frame(minHeight: 54)
                .background(canSave ? Color.tulaBrandFallback : Color.tulaBrandFallback.opacity(0.2),
                           in: Capsule())
                .shadow(color: canSave ? Color.tulaBrandFallback.opacity(0.4) : .clear, radius: 18, y: 6)
            }
            .disabled(!canSave)
        }
    }

    private func secondary(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.tula(.subheadline, weight: .medium))
                Text(title).font(.tula(.caption2, weight: .medium))
            }
            .foregroundStyle(.white.opacity(0.7))
            .frame(maxWidth: .infinity)
            .frame(minHeight: 54)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        }
    }
}
