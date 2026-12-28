import SwiftUI
import SwiftData

/// A line item as plain values, for display in `ExpenseItemsSheet`. Comes from
/// `Expense.items`, or, for receipts saved before items had their own field,
/// from the note parsed by `ExpenseItemParser`.
struct ExpenseItem: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let price: Double
    var quantity: Int = 1
    /// Where the item was sorted: "Dairy & Eggs", or "Personal Care › Skin & Face"
    /// outside the bill's category; nil when it's in no subcategory.
    var group: String? = nil
}

/// Parses items out of an Expense's note string. Returns the parsed
/// items + the trailing total (when present), or empty/nil when the
/// note doesn't match the structured format older versions wrote.
///
/// Receipt items now save to `Expense.items`; this reads notes saved before
/// that, in the format the form, ReceiptStorage and the share extension wrote:
///
///     "Item Name ₹PRICE · Item Name ₹PRICE · ... (Total ₹TOTAL)"
///
/// Or for long lists:
///
///     "Item1 ₹X · ... · Item5 ₹X · and N more items (Total ₹TOTAL)"
///
/// **Parsing strategy**: split on " · ", inspect each chunk for a
/// trailing currency value. Chunks that don't match (the "and N more"
/// suffix, freehand-edited notes) are dropped from the items list but
/// don't break parsing. The "(Total ₹X)" suffix is extracted
/// separately and removed before chunk-splitting.
///
/// **Failure mode**: if zero structured items can be extracted, returns
/// `(items: [], total: nil)` — caller treats the note as plain text.
enum ExpenseItemParser {

    /// Parse a note string into items + total. See type docs for format.
    static func parse(_ note: String?) -> (items: [ExpenseItem], total: Double?) {
        guard let note, !note.isEmpty else { return ([], nil) }

        var working = note
        var parsedTotal: Double? = nil

        // Extract the "(Total ₹X)" suffix if present. Match anywhere
        // near the end; we anchor on "(Total" so freehand parentheses
        // earlier in the note don't trigger.
        if let totalRange = working.range(of: #"\(Total\s+[^)]+\)"#,
                                           options: [.regularExpression, .backwards]) {
            let totalSubstring = String(working[totalRange])
            parsedTotal = extractFirstCurrencyValue(in: totalSubstring)
            working.removeSubrange(totalRange)
            working = working.trimmingCharacters(in: .whitespaces)
        }

        // Split on the " · " separator that all three formatters use.
        // ALSO accept " - " and " | " as legacy separators in case
        // older notes used different formatting.
        let chunks = working
            .components(separatedBy: CharacterSet(charactersIn: "·|"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var items: [ExpenseItem] = []
        for chunk in chunks {
            // Skip the "and N more items" suffix — it's a count line,
            // not a real item.
            if isCountLine(chunk) { continue }
            guard let parsed = parseChunk(chunk) else { continue }
            items.append(parsed)
        }

        return (items, parsedTotal)
    }

    /// Items from a note in the old receipt format, to move into the items list.
    /// Nil unless the whole note is in that format (every chunk an item or the
    /// "and N more" line, plus a "(Total …)" suffix or at least two items), so a
    /// freehand note like "Lunch 200" is never taken apart.
    static func legacyItems(_ note: String?) -> [ExpenseItem]? {
        guard let note, !note.isEmpty else { return nil }
        let (items, total) = parse(note)
        var working = note
        if let range = working.range(of: #"\(Total\s+[^)]+\)"#, options: [.regularExpression, .backwards]) {
            working.removeSubrange(range)
        }
        let chunks = working
            .components(separatedBy: CharacterSet(charactersIn: "·|"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let countLines = chunks.filter(isCountLine).count
        guard !items.isEmpty, items.count + countLines == chunks.count, total != nil || items.count >= 2 else { return nil }
        return items
    }

    /// The "and N more items" line the formatters add to long lists.
    private static func isCountLine(_ chunk: String) -> Bool {
        let lower = chunk.lowercased()
        return lower.hasPrefix("and ") && (lower.hasSuffix("items") || lower.hasSuffix("item") || lower.contains("more"))
    }

    /// Parse a single chunk like "Masala Dosa ₹80" into an item.
    /// Returns nil for chunks that don't match (no currency value
    /// present, name part empty, etc).
    ///
    /// **Algorithm**: scan backwards from the end of the chunk looking
    /// for the rightmost currency value. The text before that value is
    /// the name. Currency value can be prefixed by ₹, Rs, or nothing;
    /// can have commas and decimals; ends at the last digit.
    private static func parseChunk(_ chunk: String) -> ExpenseItem? {
        // Try to match: anything (greedy) + optional ₹/Rs + digits with
        // commas + optional decimal portion, at the end of the chunk.
        let pattern = #"^(.+?)\s*[₹Rs.]*\s*([\d,]+(?:\.\d+)?)\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(chunk.startIndex..<chunk.endIndex, in: chunk)
        guard let match = regex.firstMatch(in: chunk, range: range),
              match.numberOfRanges >= 3 else { return nil }

        let nameRange = match.range(at: 1)
        let priceRange = match.range(at: 2)
        guard let nameSubrange = Range(nameRange, in: chunk),
              let priceSubrange = Range(priceRange, in: chunk) else { return nil }

        let name = String(chunk[nameSubrange])
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "₹Rs."))
            .trimmingCharacters(in: .whitespaces)

        let priceString = String(chunk[priceSubrange]).replacingOccurrences(of: ",", with: "")
        guard let price = Double(priceString), !name.isEmpty else { return nil }
        return ExpenseItem(name: name, price: price)
    }

    /// Extract the first currency-shaped number from a substring.
    /// Used to pull the total out of "(Total ₹140)".
    private static func extractFirstCurrencyValue(in text: String) -> Double? {
        let pattern = #"[\d,]+(?:\.\d+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let matchedRange = Range(match.range, in: text) else { return nil }
        let raw = String(text[matchedRange]).replacingOccurrences(of: ",", with: "")
        return Double(raw)
    }
}

// MARK: - Items Sheet

/// Bottom-sheet UI for browsing the items in an expense. Shown when
/// the user taps the "items" chip on an expense row.
///
/// **Why a sheet, not a navigation push**: items are SECONDARY context.
/// The user came to look at expenses; the items breakdown is an aside.
/// A sheet preserves their place in the list and dismisses with a swipe.
///
/// **Why plain values instead of an `Expense` model**: SwiftData
/// `@Model` instances are tied to a `ModelContext` and constructing
/// transient ones (e.g., to preview unsaved form state) can deadlock
/// the main thread under @Query observation pressure. Plain
/// String/Double/Date/Data inputs make the sheet a pure view —
/// nothing observes anything, nothing can hang. The caller pulls the
/// needed values off of whichever Expense/form-state it has.
struct ExpenseItemsSheet: View {
    let merchantName: String?
    let amount: Double
    let date: Date
    let categoryName: String?
    let receiptImageData: Data?
    let items: [ExpenseItem]
    let total: Double?

    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode
    @State private var showingPricePaywall = false
    @Environment(\.modelContext) private var context
    /// How many times each item (by ItemTaxonomy key) was bought in the last year, loaded once.
    @State private var timesBought: [String: Int] = [:]
    @State private var openItemName: String?

    /// Price memory: a priced item opens what you paid for it before (Plus).
    private var pricesUnlocked: Bool { EntitlementsStore.shared.access(.receiptItems).isGranted }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    headerCard
                    itemsList
                    if let receiptImageData,
                       let image = UIImage(data: receiptImageData) {
                        receiptThumbnail(image)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground))
            .paywallSheet(isPresented: $showingPricePaywall, highlight: .plus)
            .navigationDestination(item: $openItemName) { PriceItemView(itemName: $0) }
            .task {
                guard pricesUnlocked, timesBought.isEmpty else { return }
                var counts: [String: Int] = [:]
                for point in PriceMemoryStore.points(in: context) { counts[point.key, default: 0] += 1 }
                timesBought = counts
            }
            .navigationTitle("Items")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .font(.tula(.subheadline, weight: .semibold))
                }
            }
        }
    }

    /// Header card with merchant + date + total amount. Reads like the
    /// expense's identity at a glance, so the items below are framed
    /// in the right context.
    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let merchantName, !merchantName.isEmpty {
                Text(merchantName)
                    .font(.tula(.headline))
            } else {
                Text(categoryName ?? "Expense")
                    .font(.tula(.headline))
            }
            HStack(spacing: 8) {
                Text(date.formatted(.dateTime.day().month(.abbreviated).year()))
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                Text("·")
                    .font(.tula(.caption))
                    .foregroundStyle(.tertiary)
                Text(Currency.format(amount, code: currencyCode))
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    /// Items under their subcategories, in the order they first appear; items in
    /// none come last. A single group with no name keeps the plain list.
    private var groups: [(title: String?, items: [ExpenseItem])] {
        var order: [String?] = []
        var byGroup: [String?: [ExpenseItem]] = [:]
        for item in items {
            if byGroup[item.group] == nil { order.append(item.group) }
            byGroup[item.group, default: []].append(item)
        }
        if order.count > 1, let index = order.firstIndex(where: { $0 == nil }) { order.append(order.remove(at: index)) }
        return order.map { key in (key ?? (order.count > 1 ? "Other items" : nil), byGroup[key] ?? []) }
    }

    /// Items list, grouped by subcategory when items have one, with the total
    /// last so the user can check the items add up to the expense.
    private var itemsList: some View {
        VStack(spacing: 0) {
            ForEach(Array(groups.enumerated()), id: \.offset) { groupIndex, group in
                if let title = group.title {
                    groupHeader(title, items: group.items)
                        .padding(.top, groupIndex == 0 ? 0 : 4)
                }
                itemRows(group.items)
                if groupIndex < groups.count - 1 { Divider() }
            }
            totalRow
        }
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    private func groupHeader(_ title: String, items: [ExpenseItem]) -> some View {
        let subtotal = items.reduce(0) { $0 + $1.price }
        return HStack {
            Text(title)
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if subtotal > 0 {
                Text(Currency.format(subtotal, code: currencyCode))
                    .font(.tula(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 2)
        .accessibilityAddTraits(.isHeader)
    }

    private func itemRows(_ items: [ExpenseItem]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                // Only items bought more than once have a price history worth opening. A Button rather
                // than a NavigationLink, which drew a second chevron of its own.
                if item.price > 0 && pricesUnlocked && (timesBought[ItemTaxonomy.key(item.name)] ?? 0) > 1 {
                    Button { openItemName = item.name } label: { itemRow(item, chevron: true) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows what you paid for it before")
                } else if item.price > 0 && !pricesUnlocked {
                    Button { showingPricePaywall = true } label: { itemRow(item, chevron: false) }
                        .buttonStyle(.plain)
                } else {
                    itemRow(item, chevron: false)
                }
                if index < items.count - 1 {
                    Divider().padding(.leading, 16)
                }
            }
        }
    }

    private func itemRow(_ item: ExpenseItem, chevron: Bool) -> some View {
        HStack {
            Text(item.quantity > 1 ? "\(item.name) ×\(item.quantity)" : item.name)
                .font(.tula(.subheadline))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            // Voice / quick-log items have no per-item price — show the
            // amount only when it's known (receipts).
            if item.price > 0 {
                Text(Currency.format(item.price, code: currencyCode))
                    .font(.tula(.subheadline, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var totalRow: some View {
            if let total {
                Divider().padding(.leading, 16)
                HStack {
                    Text("Total")
                        .font(.tula(.subheadline, weight: .semibold))
                    Spacer()
                    Text(Currency.format(total, code: currencyCode))
                        .font(.tula(.subheadline, weight: .bold))
                        .monospacedDigit()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
    }

    /// Receipt thumbnail. Same treatment as the share-extension preview
    /// — soft shadow, rounded corners, "Tap to view full receipt" hint.
    /// Currently informational only; tapping doesn't open a full viewer
    /// (could be added later).
    private func receiptThumbnail(_ image: UIImage) -> some View {
        VStack(spacing: 6) {
            Text("Receipt")
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
            // A fixed box the photo fills, so a wide photo can't widen the sheet.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 300)
                .overlay { Image(uiImage: image).resizable().scaledToFill() }
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
        }
    }
}
