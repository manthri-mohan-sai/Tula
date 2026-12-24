//
//  StatsCategoryCards.swift
//  Tula
//
//  Stats' "By Category" and "By Subcategory" cards: a share strip, rows with
//  change pills against the previous period, and each category's subcategory
//  split one tap away. Android's StatsScreen draws the same.
//

import SwiftUI

/// A category's parts by its current subcategories, named ones largest first
/// and the rest (nil) last. A name since deleted counts as the rest. Shared
/// by Stats and the Categories screen so both read alike.
enum SubcategoryParts {
    static func merge(_ raw: [(name: String?, amount: Double)]?, of category: Category) -> [(name: String?, amount: Double)] {
        guard let raw else { return [] }
        let names = Set(category.subcategoryNames)
        var merged: [String?: Double] = [:]
        for part in raw { merged[part.name.flatMap { names.contains($0) ? $0 : nil }, default: 0] += part.amount }
        guard merged.keys.contains(where: { $0 != nil }) else { return [] }
        return merged.map { (name: $0.key, amount: $0.value) }
            .sorted { ($0.name == nil ? 1 : 0, -$0.amount) < ($1.name == nil ? 1 : 0, -$1.amount) }
    }
}

// MARK: - By category

struct StatsCategoryRowData: Identifiable {
    let category: Category
    let amount: Double
    /// The previous period up to the same point; nil when there's nothing to compare.
    let before: Double?
    var id: UUID { category.id }
    var isPrivate: Bool { category.id == PrivateAggregate.sliceID }
}

struct StatsCategoryCard: View {
    let rows: [StatsCategoryRowData]
    let total: Double
    let currencyCode: String
    /// Plus: subcategory splits come from bill items.
    let unlocked: Bool
    let parts: (Category) -> [(name: String?, amount: Double)]
    let onOpenCategory: (Category) -> Void
    let onOpenSubcategory: (Category, String?) -> Void
    let onRevealPrivate: () -> Void

    @State private var expanded: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Card(padding: 0, cornerRadius: CornerRadius.medium) {
            VStack(spacing: 0) {
                StatsShareStrip(rows: rows, total: total)
                    .padding(Spacing.md)
                Divider()
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    rowView(row)
                    if index != rows.count - 1 {
                        Divider().padding(.leading, Spacing.md + 36 + Spacing.md)
                    }
                }
            }
            // Only this card animates when a category opens, not all of Stats.
            .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: expanded)
        }
    }

    private var largest: Double { rows.map(\.amount).max() ?? 0 }

    @ViewBuilder
    private func rowView(_ row: StatsCategoryRowData) -> some View {
        let split = unlocked && !row.isPrivate ? parts(row.category) : []
        let open = expanded == row.category.id && !split.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            Button {
                tap(row, expandable: !split.isEmpty, open: open)
            } label: {
                StatsCategoryRow(row: row, total: total, largest: largest,
                                 expandable: !split.isEmpty, open: open, currencyCode: currencyCode)
            }
            .buttonStyle(.plain)

            if open {
                StatsSplitPanel(category: row.category, parts: split, currencyCode: currencyCode,
                                onOpenCategory: onOpenCategory, onOpenSubcategory: onOpenSubcategory)
                    .transition(.opacity)
            }
        }
    }

    private func tap(_ row: StatsCategoryRowData, expandable: Bool, open: Bool) {
        if row.isPrivate {
            Haptics.tap()
            onRevealPrivate()
        } else if expandable {
            Haptics.tap()
            expanded = open ? nil : row.category.id
        } else {
            onOpenCategory(row.category)
        }
    }
}

/// One bar of every category's share, then the top three by name.
private struct StatsShareStrip: View {
    let rows: [StatsCategoryRowData]
    let total: Double

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SpendBlocks(amounts: rows.map(\.amount),
                        colors: rows.map { Color(hex: $0.category.colorHex) },
                        height: 12)
            HStack(spacing: Spacing.md) {
                ForEach(rows.prefix(3)) { row in
                    legend(row)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func legend(_ row: StatsCategoryRowData) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color(hex: row.category.colorHex))
                .frame(width: 8, height: 8)
            Text(row.category.name)
                .font(.tula(.caption, weight: .medium))
                .lineLimit(1)
            Text("\(StatsShare.percent(row.amount, of: total))%")
                .font(.tula(.caption2))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}

enum StatsShare {
    static func percent(_ amount: Double, of total: Double) -> Int {
        total > 0 ? Int((amount / total * 100).rounded()) : 0
    }
}

/// Icon, name, change pill, share bar against the biggest; amount and share.
private struct StatsCategoryRow: View {
    let row: StatsCategoryRowData
    let total: Double
    let largest: Double
    let expandable: Bool
    let open: Bool
    let currencyCode: String

    var body: some View {
        HStack(spacing: Spacing.md) {
            CategoryIcon(category: row.category)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(row.category.name)
                        .font(.tula(.subheadline, weight: .semibold))
                        .lineLimit(1)
                    if let change { ChangePill(change: change) }
                }
                FractionBar(fraction: largest > 0 ? row.amount / largest : 0,
                            color: Color(hex: row.category.colorHex).opacity(0.85))
            }
            Spacer(minLength: Spacing.sm)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Currency.format(row.amount, code: currencyCode))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                Text("\(StatsShare.percent(row.amount, of: total))%")
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Image(systemName: chevron)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(expandable && open ? 180 : 0))
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(hint)
    }

    private var change: SpendChange? {
        guard !row.isPrivate, let before = row.before else { return nil }
        return CategoryMonthSpend.change(row.amount, before)
    }

    private var chevron: String { expandable ? "chevron.down" : "chevron.right" }

    private var hint: String {
        if row.isPrivate { return "Shows private spending" }
        if expandable { return open ? "Hides subcategories" : "Shows subcategories" }
        return "Shows these bills"
    }

}

/// Under an opened category: its split by subcategory, then its bills and
/// its subcategories.
private struct StatsSplitPanel: View {
    let category: Category
    let parts: [(name: String?, amount: Double)]
    let currencyCode: String
    let onOpenCategory: (Category) -> Void
    let onOpenSubcategory: (Category, String?) -> Void

    private var split: SplitLayout { SplitLayout(parts) }
    private var named: [(name: String?, amount: Double)] { split.named }
    private var more: Double { named.dropFirst(3).reduce(0) { $0 + $1.amount } }
    private var colors: [Color] { Color.shades(of: Color(hex: category.colorHex), count: max(named.count, 1)) }

    var body: some View {
        let split = self.split
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SpendBlocks(amounts: split.barAmounts(), colors: split.barColors(colors))
            if split.restDominates {
                Text("\(Currency.format(split.itemised, code: currencyCode)) of \(Currency.format(split.total, code: currencyCode)) from bill items")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(named.prefix(3).enumerated()), id: \.offset) { i, part in
                line(part.name ?? "", part.amount, colors[min(i, colors.count - 1)]) {
                    onOpenSubcategory(category, part.name)
                }
            }
            if more > 0 {
                line("\(named.count - 3) more", more, colors[min(3, colors.count - 1)]) { onOpenCategory(category) }
            }
            if split.rest > 0 {
                Button { onOpenSubcategory(category, nil) } label: {
                    CategoryRestNote(amount: split.rest, asLine: split.showsRestInBar, currencyCode: currencyCode)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows these bills")
            }
            buttons
        }
        .padding(.leading, Spacing.md + 36 + Spacing.md)
        .padding(.trailing, Spacing.md)
        .padding(.bottom, Spacing.md)
    }

    private var buttons: some View {
        HStack(spacing: Spacing.sm) {
            Button {
                onOpenCategory(category)
            } label: {
                Text("All of \(category.name)")
                    .font(.tula(.footnote, weight: .semibold))
                    .lineLimit(1)
            }
            NavigationLink {
                SubcategoriesEditorView(category: category)
            } label: {
                Text("Subcategories")
                    .font(.tula(.footnote, weight: .semibold))
            }
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(Color(hex: category.colorHex))
        .padding(.top, 2)
    }

    private func line(_ name: String, _ amount: Double, _ color: Color, action: @escaping () -> Void) -> some View {
        let muted = name == "Everything else"
        return Button(action: action) {
            HStack(spacing: Spacing.sm) {
                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 8, height: 8)
                Text(name)
                    .font(.tula(.footnote, weight: muted ? .regular : .medium))
                    .foregroundStyle(muted ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
                    .lineLimit(1)
                Spacer()
                Text(Currency.format(amount, code: currencyCode))
                    .font(.tula(.footnote))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Shows these bills")
    }
}

// MARK: - By subcategory

struct StatsSubcategoryRowData: Identifiable {
    let name: String
    let category: Category
    let amount: Double
    let before: Double?
    /// Lighter for each further subcategory of the same category.
    let rankInCategory: Int
    var id: String { category.id.uuidString + "/" + name }
}

struct StatsSubcategoryCard: View {
    let rows: [StatsSubcategoryRowData]
    /// Spending not sorted into a subcategory.
    let unsorted: Double
    let currencyCode: String
    let onOpen: (Category, String) -> Void

    private var itemised: Double { rows.reduce(0) { $0 + $1.amount } }

    var body: some View {
        Card(padding: 0, cornerRadius: CornerRadius.medium) {
            if rows.isEmpty {
                Text("Add items to your bills, or scan receipts, to see spending by subcategory.")
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.md)
            } else {
                VStack(spacing: 0) {
                    header
                    ForEach(rows) { row in
                        Divider().padding(.leading, Spacing.md + 12 + Spacing.md)
                        Button { onOpen(row.category, row.name) } label: {
                            StatsSubcategoryRow(row: row, itemised: itemised, currencyCode: currencyCode)
                        }
                        .buttonStyle(.plain)
                    }
                    if unsorted > 0 {
                        Divider()
                        StatsEverythingElseRow(amount: unsorted, currencyCode: currencyCode)
                    }
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            // When most spending isn't itemised, the bar shows only the itemised part.
            let showRest = unsorted > 0 && unsorted / max(itemised + unsorted, 1) <= 0.7
            SpendBlocks(amounts: rows.map(\.amount) + (showRest ? [unsorted] : []),
                        colors: rows.map(StatsSubcategoryRow.color) + (showRest ? [Color(.systemGray4)] : []),
                        height: 12)
            Text("\(Currency.format(itemised, code: currencyCode)) of \(Currency.format(itemised + unsorted, code: currencyCode)) came from bill items. Tap one to see its bills.")
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
        }
        .padding(Spacing.md)
    }
}

private struct StatsSubcategoryRow: View {
    let row: StatsSubcategoryRowData
    let itemised: Double
    let currencyCode: String

    static func color(_ row: StatsSubcategoryRowData) -> Color {
        Color(hex: row.category.colorHex).opacity(max(0.32, 1 - Double(row.rankInCategory) * 0.2))
    }

    var body: some View {
        HStack(spacing: Spacing.md) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(Self.color(row))
                .frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.name)
                        .font(.tula(.subheadline, weight: .semibold))
                        .lineLimit(1)
                    if let change { ChangePill(change: change) }
                }
                Text("\(row.category.name) · \(StatsShare.percent(row.amount, of: itemised))% of itemised")
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: Spacing.sm)
            Text(Currency.format(row.amount, code: currencyCode))
                .font(.tula(.subheadline, weight: .semibold))
                .monospacedDigit()
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows these bills")
    }

    private var change: SpendChange? { row.before.flatMap { CategoryMonthSpend.change(row.amount, $0) } }
}

private struct StatsEverythingElseRow: View {
    let amount: Double
    let currencyCode: String

    var body: some View {
        HStack(spacing: Spacing.md) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(Color(.systemGray3), lineWidth: 1)
                .frame(width: 12, height: 12)
            VStack(alignment: .leading, spacing: 2) {
                Text("Everything else")
                    .font(.tula(.subheadline, weight: .medium))
                Text("Bills saved without item details, or items not sorted")
                    .font(.tula(.caption2))
                    .lineLimit(2)
            }
            .foregroundStyle(.secondary)
            Spacer(minLength: Spacing.sm)
            Text(Currency.format(amount, code: currencyCode))
                .font(.tula(.subheadline, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}
