import SwiftUI
import SwiftData

/// The items on a bill that a search found, and what they cost.
struct ItemMatch: Equatable {
    /// "Milk ×2, Curd +3"
    let names: String
    /// Nil when any of them has no price: part of the cost would read as all of it.
    let amount: Double?

    init(items: [(name: String, quantity: Int, price: Double?)]) {
        let shown = items.prefix(2).map { $0.quantity > 1 ? "\($0.name) ×\($0.quantity)" : $0.name }.joined(separator: ", ")
        names = items.count > 2 ? "\(shown) +\(items.count - 2)" : shown
        let prices = items.compactMap { item in item.price.flatMap { $0 > 0 ? $0 : nil } }
        amount = !items.isEmpty && prices.count == items.count ? prices.reduce(0, +) : nil
    }

    func text(currencyCode: String) -> String {
        guard let amount else { return names }
        return "\(names) · \(Currency.format(amount, code: currencyCode))"
    }
}

/// Single-line representation of an expense. Used on the home screen's recent
/// activity, account/category detail screens, etc.
struct ExpenseRow: View {
    let expense: Expense
    var showTimeOnly: Bool = false
    /// In search results: the items that matched, shown on their own line.
    var itemMatch: ItemMatch? = nil
    @PrimaryCurrency private var currencyCode
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Category disc scales with the row's text so it never dwarfs — or is
    /// dwarfed by — the title at accessibility sizes.
    @ScaledMetric(relativeTo: .subheadline) private var iconDiscSize: CGFloat = 38

    /// True when the backing model has been deleted from SwiftData but
    /// SwiftUI is still animating the row's exit. Reading properties of
    /// an invalidated model crashes — this guard short-circuits the body.
    private var isInvalidated: Bool { expense.modelContext == nil }

    private var categoryColor: Color {
        guard let hex = expense.category?.colorHex else { return .gray }
        return Color(hex: hex)
    }

    /// Primary display label for the row title. Merchant-first hierarchy:
    /// the merchant is the aggregatable unit ("₹3,200 at Ramachandra this
    /// month") so it earns the title slot. Specific items appear in the
    /// subtitle as context.
    ///
    /// **Why merchant-first** (not item-first): at scale, users scan
    /// expense lists to find patterns ("where am I spending too much?").
    /// A list titled by item — "Masala Dosa, Chai, Lunch, Lunch, Chai" —
    /// hides those patterns; a list titled by merchant — "Ramachandra,
    /// Swiggy, Chai Point, Chai Point" — surfaces them immediately.
    /// Apple's own data-driven apps (Wallet, Health, Calendar) all use
    /// this pattern: the aggregatable group is primary, the specific
    /// instance is supporting detail.
    ///
    /// Fallback chain when no merchant exists:
    /// 1. Item (note) — for quick entries with just a dish name
    /// 2. Category — last-resort label so the row isn't blank
    /// 3. "Uncategorized" placeholder
    private var primaryLabel: String {
        if let merchant = expense.merchant, !merchant.isEmpty { return merchant }
        if let note = expense.note, !note.isEmpty { return note }
        if !expense.items.isEmpty { return itemsSummary }
        if let category = expense.category { return category.name }
        return "Uncategorized"
    }

    /// Comma-joined item names from the structured `items` relationship.
    /// Strips stray array-literal punctuation from any older/mislabelled data
    /// (e.g. a name saved as `["Chicken Biryani"]`).
    private var itemsSummary: String {
        expense.orderedItems
            .map { item -> String in
                let name = item.name.trimmingCharacters(in: CharacterSet(charactersIn: "[]\"' ")).capitalized
                return name.isEmpty || item.quantity <= 1 ? name : "\(name) ×\(item.quantity)"
            }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// Subtitle stack. When the title is the merchant, the subtitle leads
    /// with the item (so the user still sees what was bought at a glance),
    /// then category, then account. When the title is the item (no merchant),
    /// the subtitle drops the item prefix to avoid showing it twice.
    private var subtitleParts: [String] {
        var parts: [String] = []
        let titleIsMerchant = !(expense.merchant ?? "").isEmpty

        if titleIsMerchant {
            // Item(s) appear in the subtitle when the title is the merchant —
            // surfaces "Milk, Curd" alongside "Raithu Kendra" in one glance.
            // Prefer the structured items; fall back to a freehand note.
            if !expense.items.isEmpty {
                parts.append(itemsSummary)
            } else if let note = expense.note, !note.isEmpty,
                      note.lowercased() != expense.merchant?.lowercased() {
                parts.append(note)
            }
        }
        if let category = expense.category {
            // "Groceries · Groceries": an item or note that just repeats the category.
            if parts.last?.caseInsensitiveCompare(category.name) == .orderedSame { parts.removeLast() }
            parts.append(category.name)
        }
        if let account = expense.account {
            parts.append(account.name)
        }
        return parts
    }

    private var needsReview: Bool {
        expense.needsReview
    }

    /// Parsed items + total from the note string, when the note is in
    /// the structured format we emit from receipt/share-extension parsing.
    /// Empty when the note is freehand text or absent. Computed inline —
    /// cheap parse (~microseconds), no need to cache.
    private var parsedItems: (items: [ExpenseItem], total: Double?) {
        ExpenseItemParser.parse(expense.note)
    }

    /// Items to display: the structured `items` relationship when present,
    /// otherwise items parsed from an older receipt note.
    private var displayItems: [ExpenseItem] {
        if !expense.items.isEmpty {
            return expense.orderedItems.map { ExpenseItem(name: $0.name, price: $0.price ?? 0, quantity: $0.quantity) }
        }
        return parsedItems.items
    }

    /// The sheet's items with where each was sorted, worked out the way Stats
    /// counts them (CategoryShare), so the two always agree. Built only when
    /// the sheet opens.
    private func sheetItems() -> [ExpenseItem] {
        guard !expense.items.isEmpty else { return parsedItems.items }
        let bill = expense.category
        var names: [UUID: String] = [:]
        if let context = expense.modelContext {
            let other = Set(expense.items.compactMap(\.categoryID)).subtracting([bill?.id].compactMap { $0 })
            for id in other {
                var descriptor = FetchDescriptor<Category>(predicate: #Predicate { $0.id == id })
                descriptor.fetchLimit = 1
                if let category = try? context.fetch(descriptor).first { names[id] = category.name }
            }
        }
        return expense.orderedItems.map { item in
            let elsewhere = item.categoryID.flatMap { $0 == bill?.id ? nil : $0 }
            let subcategory = item.subcategory ?? (elsewhere == nil
                ? ItemTaxonomy.classify(item.name, billCategory: bill?.name, available: [])?.subcategory
                : nil)
            let group: String? = if let elsewhere, let name = names[elsewhere] {
                subcategory.map { "\(name) › \($0)" } ?? name
            } else {
                subcategory
            }
            return ExpenseItem(name: item.name, price: item.price ?? 0, quantity: item.quantity, group: group)
        }
    }

    /// Total shown in the items sheet: the expense amount once items carry prices.
    private var itemsTotal: Double? {
        guard !expense.items.isEmpty else { return parsedItems.total }
        return expense.items.contains { ($0.price ?? 0) > 0 } ? expense.amount : nil
    }

    /// Whether this expense has enough items to be worth a sheet.
    private var hasItemsBreakdown: Bool {
        displayItems.count >= 2
    }

    /// Controls presentation of the items breakdown sheet. Triggered by
    /// tapping the items chip on the row title line, or via the row's
    /// "Show items" accessibility action.
    ///
    /// The sheet stays on the row (rather than being hoisted to the three
    /// host lists) because the row owns the parsed-items data and one of
    /// the hosts, `AllExpensesView`, is outside this change's scope.
    @State private var showingItemsSheet: Bool = false

    var body: some View {
        // A row redraws from its model's deletion before the list drops it; never read a deleted model.
        if expense.isGone {
            EmptyView()
        } else {
            liveBody
        }
    }

    @ViewBuilder private var liveBody: some View {
        if isInvalidated {
            EmptyView()
        } else {
            rowContent
        }
    }

    /// At accessibility text sizes the row stacks vertically (icon + text
    /// above, amount below) and the chip strip wraps into a column, so
    /// nothing is squeezed into a single clipped line.
    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

    private var rowContent: some View {
        let rowLayout = isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.sm))
            : AnyLayout(HStackLayout(spacing: Spacing.md))
        let chipLayout = isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.xs))
            : AnyLayout(HStackLayout(spacing: 6))

        return rowLayout {
            // Centered like before at standard sizes; top-aligned only when
            // the text wraps at accessibility sizes.
            HStack(alignment: isAccessibilitySize ? .top : .center, spacing: Spacing.md) {
                ZStack {
                    Circle()
                        .fill(categoryColor.opacity(0.18))
                        .frame(width: iconDiscSize, height: iconDiscSize)
                    Image(systemName: expense.category?.iconKey ?? "questionmark.circle")
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(categoryColor)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    chipLayout {
                        Text(primaryLabel)
                            .font(.tula(.subheadline, weight: .semibold))
                            .lineLimit(isAccessibilitySize ? 2 : 1)
                        statusChips
                    }
                    if !subtitleParts.isEmpty {
                        Text(subtitleParts.joined(separator: " · "))
                            .font(.tula(.footnote))
                            .foregroundStyle(.secondary)
                            .lineLimit(isAccessibilitySize ? 3 : 1)
                    }
                    if let itemMatch {
                        // The amount keeps its room; long names are cut first.
                        HStack(spacing: 4) {
                            Text(itemMatch.names).lineLimit(1)
                            if let amount = itemMatch.amount {
                                Text("· \(Currency.format(amount, code: currencyCode))")
                                    .monospacedDigit()
                                    .fixedSize()
                            }
                        }
                        .font(.tula(.footnote, weight: .semibold))
                        .foregroundStyle(Color.tulaBrandFallback)
                    }
                }
            }

            if !isAccessibilitySize {
                Spacer(minLength: Spacing.xs)
            }

            VStack(alignment: isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                Text(Currency.format(expense.amount, code: currencyCode))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                if let tax = expense.tax, tax > 0 {
                    Text("+\(Currency.format(tax, code: currencyCode)) tax")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                }
                if let discount = expense.discount, discount > 0 {
                    Text("-\(Currency.format(discount, code: currencyCode)) off")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                }
                ReimbursementTag(expense: expense)
                Text(relativeDateString(for: expense.date))
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: isAccessibilitySize ? .infinity : nil, alignment: .leading)
            // The amount is the one thing that must never truncate; the
            // merchant title yields first. (Priority must sit on the
            // column that competes in the row, not on the Text inside it.)
            .layoutPriority(1)
        }
        .padding(.vertical, Spacing.md)
        .frame(minHeight: 64)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
        .modifier(
            ItemsAccessibilityAction(count: displayItems.count, enabled: hasItemsBreakdown) {
                showingItemsSheet = true
            }
        )
        .sheet(isPresented: $showingItemsSheet) {
            ExpenseItemsSheet(
                merchantName: expense.merchant ?? primaryLabel,
                amount: expense.amount,
                date: expense.date,
                categoryName: expense.category?.name ?? "Uncategorized",
                receiptImageData: expense.receiptImageData,
                items: sheetItems(),
                total: itemsTotal
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    /// Status chips on the title line: EMI / recurring, AI-parsed, receipt,
    /// items count, review. Each is a plain view (no nested `Button` — the
    /// row itself is wrapped in a `Button` by Home/Cards, and nested buttons
    /// don't reliably receive taps). The items chip gets a tap gesture with
    /// a 44pt hit area instead.
    @ViewBuilder
    private var statusChips: some View {
        // Only reachable while revealed (or inside the vault): private rows
        // are filtered out of lists otherwise.
        if PrivacySession.shared.isPrivate(expense) {
            Image(systemName: "lock.fill")
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Private")
        }
        if let emi = expense.emiLabel {
            Text(emi)
                .font(.tula(.caption2, weight: .semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color.tulaBrandFallback.opacity(0.15))
                .foregroundStyle(Color.tulaBrandFallback)
                .clipShape(Capsule())
                .fixedSize()
                .accessibilityLabel(emi)
        } else if expense.recurringRule != nil {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Recurring")
        }
        if expense.source == .smartParsed {
            Image(systemName: SFSymbols.appleIntelligence)
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .accessibilityLabel("Parsed by Apple Intelligence")
        }
        if expense.receiptImageData != nil {
            Image(systemName: "paperclip")
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Receipt attached")
        }
        if hasItemsBreakdown {
            HStack(spacing: 3) {
                Image(systemName: "list.bullet.rectangle.portrait.fill")
                    .font(.tula(.caption2, weight: .semibold))
                Text("\(displayItems.count)")
                    .font(.tula(.caption2, weight: .semibold))
                    .monospacedDigit()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Color.tulaBrandFallback.opacity(0.15))
            .foregroundStyle(Color.tulaBrandFallback)
            .clipShape(Capsule())
            .fixedSize()
            // Expand the hit area to 44pt without changing the layout
            // footprint: pad, make the padded rect tappable, then undo
            // the padding so the chip still sits inline with the title.
            .padding(.vertical, 14)
            .padding(.horizontal, Spacing.sm)
            .contentShape(Rectangle())
            .onTapGesture {
                Haptics.tap()
                showingItemsSheet = true
            }
            .padding(.vertical, -14)
            .padding(.horizontal, -Spacing.sm)
            .accessibilityLabel("\(displayItems.count) items")
        }
        if needsReview {
            Text("Review")
                .font(.tula(.caption2, weight: .semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color.orange.opacity(0.18))
                .foregroundStyle(.primary)
                .clipShape(Capsule())
                .fixedSize()
                .accessibilityLabel("Needs review")
        }
    }

    /// Complete VoiceOver summary — everything the sighted user sees,
    /// including the status chips the previous override dropped.
    private var accessibilitySummary: String {
        var parts: [String] = [primaryLabel]
        parts.append(Currency.format(expense.amount, code: currencyCode))
        if let itemMatch { parts.append("Found \(itemMatch.text(currencyCode: currencyCode))") }
        if let tax = expense.tax, tax > 0 {
            parts.append("\(Currency.format(tax, code: currencyCode)) tax")
        }
        if let discount = expense.discount, discount > 0 {
            parts.append("\(Currency.format(discount, code: currencyCode)) discount")
        }
        if expense.isAwaitingReimbursement {
            parts.append("waiting to be paid back \(Currency.format(expense.reimburseExpectedAmount, code: currencyCode))")
        } else if let back = expense.reimbursedAmount, expense.reimbursedAt != nil {
            parts.append("\(Currency.format(back, code: currencyCode)) paid back")
        }
        if let cat = expense.category { parts.append(cat.name) } else { parts.append("Needs review") }
        if let acc = expense.account { parts.append(acc.name) }
        if let emi = expense.emiLabel {
            parts.append(emi)
        } else if expense.recurringRule != nil {
            parts.append("Recurring")
        }
        if expense.source == .smartParsed { parts.append("Parsed by Apple Intelligence") }
        if expense.receiptImageData != nil { parts.append("Receipt attached") }
        if hasItemsBreakdown { parts.append("\(displayItems.count) items") }
        parts.append(relativeDateString(for: expense.date))
        return parts.joined(separator: ", ")
    }

    /// Context-aware date/time label.
    /// - `showTimeOnly`: just the clock time (for views already grouped by day).
    /// - Default: time for today, "Yesterday, time" for yesterday, "date, time" for older.
    private func relativeDateString(for date: Date) -> String {
        let time = date.formatted(.dateTime.hour().minute())
        if showTimeOnly { return time }
        let cal = Calendar.current
        if cal.isDateInToday(date) { return time }
        if cal.isDateInYesterday(date) { return String(localized: "Yesterday, \(time)") }
        return date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }
}

/// Adds the "Show N items" VoiceOver action only for rows that actually
/// have an items breakdown, so other rows don't advertise an empty action.
private struct ItemsAccessibilityAction: ViewModifier {
    let count: Int
    let enabled: Bool
    let action: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.accessibilityAction(named: Text("Show ^[\(count) item](inflect: true)"), action)
        } else {
            content
        }
    }
}

// MARK: - Color hex init
//
// Color(hex:) is defined in SharedAppearance.swift (shared with the widget
// extension target) so all of the app can use it without target-specific
// duplication.

// MARK: - Context Preview

/// Rich preview shown above the iOS context menu when long-pressing an
/// expense row. Larger amount, full merchant/category/account, date —
/// gives confirmation of what action will affect.
struct ExpenseContextPreview: View {
    let expense: Expense
    @PrimaryCurrency private var currencyCode
    @ScaledMetric(relativeTo: .title2) private var iconDiscSize: CGFloat = 56

    private var isInvalidated: Bool { expense.modelContext == nil }

    private var categoryColor: Color {
        guard let hex = expense.category?.colorHex else { return .gray }
        return Color(hex: hex)
    }

    var body: some View {
        if isInvalidated {
            EmptyView()
        } else {
            previewContent
        }
    }

    private var previewContent: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack(spacing: Spacing.md) {
                ZStack {
                    Circle()
                        .fill(categoryColor.opacity(0.20))
                        .frame(width: iconDiscSize, height: iconDiscSize)
                    Image(systemName: expense.category?.iconKey ?? "questionmark.circle")
                        .font(.tula(.title2, weight: .medium))
                        .foregroundStyle(categoryColor)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    // Merchant-first headline. Mirrors the compact row's
                    // hierarchy — see `primaryLabel` for the rationale.
                    // Fallback chain: merchant → item → category.
                    if let merchant = expense.merchant, !merchant.isEmpty {
                        Text(merchant)
                            .font(.tula(.headline))
                        if let note = expense.note, !note.isEmpty,
                           note.lowercased() != merchant.lowercased() {
                            Text(note)
                                .font(.tula(.subheadline))
                                .foregroundStyle(.secondary)
                        } else if let category = expense.category {
                            Text(category.name)
                                .font(.tula(.subheadline))
                                .foregroundStyle(.secondary)
                        }
                    } else if let note = expense.note, !note.isEmpty {
                        Text(note)
                            .font(.tula(.headline))
                        if let category = expense.category {
                            Text(category.name)
                                .font(.tula(.subheadline))
                                .foregroundStyle(.secondary)
                        }
                    } else if !expense.items.isEmpty {
                        Text(expense.items.map { $0.name.capitalized }.joined(separator: ", "))
                            .font(.tula(.headline))
                            .lineLimit(2)
                        if let category = expense.category {
                            Text(category.name)
                                .font(.tula(.subheadline))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text(expense.category?.name ?? "Uncategorized")
                            .font(.tula(.headline))
                    }
                }
                Spacer()
            }

            Text(Currency.format(expense.amount, code: currencyCode))
                .font(.tulaSystem(.largeTitle, design: .rounded, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)

            HStack {
                if let account = expense.account {
                    HStack(spacing: 4) {
                        Image(systemName: account.iconKey)
                            .font(.tula(.caption2))
                            .accessibilityHidden(true)
                        Text(account.name)
                            .font(.tula(.caption))
                    }
                    .padding(.horizontal, Spacing.sm)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.tulaCardSurface))
                }
                Spacer()
                Text(expense.date.formatted(.dateTime.day().month(.wide).hour().minute()))
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
            }

            // Original input that was parsed into this expense. Surfaced
            // here so users can verify what the speech recognizer (or
            // typed text, or Siri) actually delivered — when the saved
            // amount looks wrong, this tells you whether the audio came
            // in correctly and the parser misinterpreted, or the audio
            // itself was missing key information.
            //
            // Hidden when rawInput is the same as merchant (typed-only
            // case where rawInput is just "merchant 250" repeating data
            // already visible above) to avoid clutter on simple entries.
            if let raw = expense.rawInput,
               !raw.isEmpty,
               raw.lowercased() != expense.merchant?.lowercased() {
                HStack(spacing: 4) {
                    Image(systemName: "quote.opening")
                        .font(.tula(.caption2))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(raw)
                        .font(.tula(.caption2))
                        .foregroundStyle(.secondary)
                        .italic()
                        .lineLimit(2)
                }
                .padding(.top, 2)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Original input: \(raw)")
            }
        }
        .padding(Spacing.lg)
        .frame(width: 320)
    }
}
