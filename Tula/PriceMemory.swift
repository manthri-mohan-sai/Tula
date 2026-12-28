//
//  PriceMemory.swift
//  Tula
//
//  Price memory (Plus, with bill items): what you paid for the same item over
//  time and where it's cheaper, worked out from the items on your bills — no
//  stored model. Items match by `ItemTaxonomy.key`; lines without a price are
//  left out. Android's `PriceMemory` has the same rules.
//

import SwiftUI
import SwiftData

/// One priced purchase: what one unit cost, where and when. Amounts in paise.
struct PricePoint: Equatable, Sendable {
    let key: String
    let name: String
    let date: Date
    let merchant: String?
    let unit: Int
    let quantity: Int
}

nonisolated enum PriceMemory {
    static let regularPurchases = 3
    static let historyDays = 180
    static let compareDays = 90

    struct Input: Sendable {
        let name: String
        let price: Double?
        let quantity: Int
        let date: Date
        let merchant: String?
    }

    static func points(_ inputs: [Input]) -> [PricePoint] {
        inputs.compactMap(point).sorted { $0.date < $1.date }
    }

    private static func point(_ i: Input) -> PricePoint? {
        guard let price = i.price, price > 0 else { return nil }
        let key = ItemTaxonomy.key(i.name)
        guard !key.isEmpty else { return nil }
        let qty = max(i.quantity, 1)
        let total = Int((price * 100).rounded())
        let merchant = i.merchant?.trimmingCharacters(in: .whitespacesAndNewlines)
        return PricePoint(key: key, name: i.name.trimmingCharacters(in: .whitespacesAndNewlines), date: i.date,
                          merchant: merchant?.isEmpty == false ? merchant : nil,
                          unit: Int((Double(total) / Double(qty)).rounded()), quantity: qty)
    }

    static func percent(from: Int, to: Int) -> Int {
        guard from > 0 else { return 0 }
        return Int((Double(to - from) * 100 / Double(from)).rounded())
    }

    struct MerchantPrice: Equatable {
        let merchant: String
        let lastPrice: Int
        let lastDate: Date
        let purchases: Int
    }

    struct ItemSummary {
        let key: String
        let name: String
        let history: [PricePoint]
        let last: PricePoint
        /// The earliest purchase in the last 6 months: what "since July" compares with.
        let baseline: PricePoint
        let change: Int
        let changePercent: Int
        /// Your last price at each shop in the last 6 months, cheapest first.
        let shops: [MerchantPrice]
        let usualShop: String?
        /// About how much a year buying at the cheapest shop would save; nil when the usual shop is cheapest.
        let yearlySaving: Int?
        var purchases: Int { history.count }
        var cheapest: MerchantPrice? { shops.first }
    }

    private static func ago(_ days: Int, from now: Date) -> Date { now.addingTimeInterval(-Double(days) * 86_400) }

    static func summary(key: String, points: [PricePoint], now: Date) -> ItemSummary? {
        let history = points.filter { $0.key == key }.sorted { $0.date < $1.date }
        guard let last = history.last else { return nil }
        let recent = history.filter { $0.date >= ago(historyDays, from: now) }
        let baseline = recent.first ?? history[0]
        let shops = shops(recent.isEmpty ? [last] : recent)
        let usual = shops.max { ($0.purchases, $0.lastDate) < ($1.purchases, $1.lastDate) }
        return ItemSummary(key: key, name: last.name, history: history, last: last, baseline: baseline,
                           change: last.unit - baseline.unit, changePercent: percent(from: baseline.unit, to: last.unit),
                           shops: shops, usualShop: usual?.merchant,
                           yearlySaving: yearlySaving(recent, usual: usual, cheapest: shops.first))
    }

    private static func shops(_ points: [PricePoint]) -> [MerchantPrice] {
        Dictionary(grouping: points.filter { $0.merchant != nil }) { $0.merchant!.lowercased() }.values.map { list in
            let latest = list.max { $0.date < $1.date }!
            return MerchantPrice(merchant: latest.merchant!, lastPrice: latest.unit, lastDate: latest.date, purchases: list.count)
        }
        .sorted { $0.lastPrice != $1.lastPrice ? $0.lastPrice < $1.lastPrice : $0.purchases > $1.purchases }
    }

    /// Units a month over the last 6 months × (usual shop's price − cheapest) × 12.
    private static func yearlySaving(_ recent: [PricePoint], usual: MerchantPrice?, cheapest: MerchantPrice?) -> Int? {
        guard let usual, let cheapest, cheapest.merchant.lowercased() != usual.merchant.lowercased() else { return nil }
        let gap = usual.lastPrice - cheapest.lastPrice
        guard gap > 0 else { return nil }
        let perMonth = Double(recent.reduce(0) { $0 + $1.quantity }) / 6
        let saving = Int((perMonth * Double(gap) * 12).rounded())
        return saving > 0 ? saving : nil
    }

    // MARK: Basket

    struct Move: Equatable {
        let key: String
        let name: String
        let then: Int
        let now: Int
        var percent: Int { PriceMemory.percent(from: then, to: now) }
    }

    struct Basket {
        /// The first day of the month "then" prices come from.
        let since: Date
        let items: Int
        let then: Int
        let now: Int
        let up: [Move]
        let down: [Move]
        /// Regular items whose cheapest recent shop beats what you last paid.
        let cheaperElsewhere: Int
        let cheaperShop: String?
        let usualShop: String?
        /// On this month's purchases of those items, paid over the cheapest shop.
        let monthSaving: Int
        var change: Int { now - then }
        var percent: Int { PriceMemory.percent(from: then, to: now) }
    }

    /// Items bought at least `regularPurchases` times: their latest price against the latest
    /// one at least 90 days ago (or the earliest in the last 6 months). Nil when there's nothing to compare.
    static func basket(_ points: [PricePoint], now: Date, calendar: Calendar = .current) -> Basket? {
        let since = ago(historyDays, from: now)
        let cutoff = ago(compareDays, from: now)
        let regular = Dictionary(grouping: points) { $0.key }.filter { $0.value.count >= regularPurchases }
        let moves: [Move] = regular.compactMap { key, list in
            let sorted = list.sorted { $0.date < $1.date }
            let latest = sorted.last!
            guard let then = sorted.last(where: { $0.date <= cutoff && $0.date >= since })
                    ?? sorted.first(where: { $0.date >= since && $0.date < latest.date }) else { return nil }
            return Move(key: key, name: latest.name, then: then.unit, now: latest.unit)
        }
        guard !moves.isEmpty else { return nil }
        let recent = points.filter { $0.date >= cutoff && regular[$0.key] != nil }
        var cheaper = 0, saving = 0
        var cheapShops: [String] = []
        for list in Dictionary(grouping: recent, by: { $0.key }).values {
            guard let cheapest = shops(list).first, let last = list.max(by: { $0.date < $1.date }) else { continue }
            if cheapest.lastPrice < last.unit { cheaper += 1; cheapShops.append(cheapest.merchant) }
            saving += list.filter { calendar.isDate($0.date, equalTo: now, toGranularity: .month) }
                .reduce(0) { $0 + max(0, $1.unit - cheapest.lastPrice) * $1.quantity }
        }
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: cutoff)) ?? cutoff
        return Basket(since: monthStart, items: moves.count,
                      then: moves.reduce(0) { $0 + $1.then }, now: moves.reduce(0) { $0 + $1.now },
                      up: Array(moves.filter { $0.percent > 0 }.sorted { $0.percent > $1.percent }.prefix(3)),
                      down: Array(moves.filter { $0.percent < 0 }.sorted { $0.percent < $1.percent }.prefix(3)),
                      cheaperElsewhere: cheaper, cheaperShop: mostCommon(cheapShops),
                      usualShop: mostCommon(recent.compactMap(\.merchant)), monthSaving: saving)
    }

    private static func mostCommon(_ names: [String]) -> String? {
        Dictionary(grouping: names) { $0 }.max { $0.value.count < $1.value.count }?.key
    }

    /// The previous price when it differs from `unit`, for "₹33 → ₹35".
    static func previous(name: String, unit: Int, points: [PricePoint]) -> Int? {
        let key = ItemTaxonomy.key(name)
        guard !key.isEmpty, let last = points.last(where: { $0.key == key }), last.unit != unit else { return nil }
        return last.unit
    }
}

// MARK: - Loading

/// Every priced line item from bills in the last year, as price points.
@MainActor
enum PriceMemoryStore {
    static func points(in context: ModelContext, now: Date = .now, excluding expenseID: UUID? = nil) -> [PricePoint] {
        let since = now.addingTimeInterval(-365 * 86_400)
        let descriptor = FetchDescriptor<LineItem>(predicate: #Predicate { $0.price != nil })
        let items = (try? context.fetch(descriptor)) ?? []
        return PriceMemory.points(items.compactMap { li in
            guard let e = li.expense, e.date >= since, e.id != expenseID else { return nil }
            return PriceMemory.Input(name: li.name, price: li.price, quantity: li.quantity, date: e.date, merchant: e.merchant)
        })
    }

    /// The last unit price (paise) of every item, by `ItemTaxonomy` key: built once
    /// when the items editor opens, so typing only does a dictionary lookup.
    static func lastUnits(in context: ModelContext, excluding expenseID: UUID?) -> [String: Int] {
        var last: [String: Int] = [:]
        for p in points(in: context, excluding: expenseID) { last[p.key] = p.unit } // sorted by date: later wins
        return last
    }
}

private func paise(_ value: Int, _ code: String) -> String {
    let amount = Double(value) / 100
    return Currency.format(amount, code: code, showDecimals: value % 100 != 0)
}

// MARK: - One item

struct PriceItemView: View {
    let itemName: String
    @Environment(\.modelContext) private var context
    @PrimaryCurrency private var currencyCode
    @State private var summary: PriceMemory.ItemSummary?
    @State private var loaded = false

    var body: some View {
        ScrollView {
            if let summary {
                content(summary)
                    .padding(.horizontal, Spacing.lg)
                    .padding(.vertical, Spacing.md)
            } else if loaded {
                ContentUnavailableView("No price yet", systemImage: "tag",
                                       description: Text("Prices show up here once bills with this item have prices."))
                    .padding(.top, 60)
            }
        }
        .background(Color.tulaBackground)
        .navigationTitle(summary?.name ?? itemName)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            summary = PriceMemory.summary(key: ItemTaxonomy.key(itemName), points: PriceMemoryStore.points(in: context), now: .now)
            loaded = true
        }
    }

    private func content(_ s: PriceMemory.ItemSummary) -> some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .lastTextBaseline, spacing: 10) {
                    Text(paise(s.last.unit, currencyCode))
                        .font(.tulaHeroAmount)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .monospacedDigit()
                    if s.change != 0 {
                        Text("\(s.change > 0 ? "+" : "−")\(paise(abs(s.change), currencyCode)) · \(abs(s.changePercent))% since \(s.baseline.date.formatted(.dateTime.month(.wide)))")
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(s.change > 0 ? Color.red : Color.green)
                    }
                }
                Text("Bought \(s.purchases) \(s.purchases == 1 ? "time" : "times") · last on \(s.last.date.formatted(.dateTime.day().month(.abbreviated)))\(s.last.merchant.map { " at \($0)" } ?? "")")
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
            }
            if s.history.count >= 2 { chart(s) }
            if s.shops.count >= 2 { shops(s) }
            if let saving = s.yearlySaving, let cheapest = s.cheapest {
                Text("Buying this at \(cheapest.merchant) would save you about \(paise(saving, currencyCode)) a year.")
                    .font(.tula(.subheadline))
                    .padding(Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous).fill(Color.green.opacity(0.12)))
            }
        }
    }

    private func chart(_ s: PriceMemory.ItemSummary) -> some View {
        let since = Date.now.addingTimeInterval(-Double(PriceMemory.historyDays) * 86_400)
        let recent = s.history.filter { $0.date >= since }
        return Card(padding: Spacing.lg, cornerRadius: CornerRadius.large) {
            VStack(alignment: .leading, spacing: 8) {
                Text("What you paid · 6 months")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                PriceLine(points: recent.count >= 2 ? recent : s.history)
                    .frame(height: 110)
            }
        }
    }

    private func shops(_ s: PriceMemory.ItemSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Where it's cheaper")
                .font(.tula(.caption, weight: .bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.horizontal, 4)
            Card(padding: 0, cornerRadius: CornerRadius.large) {
                VStack(spacing: 0) {
                    ForEach(Array(s.shops.enumerated()), id: \.offset) { index, shop in
                        if index > 0 { Divider().padding(.leading, Spacing.lg) }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(shop.merchant).font(.tula(.subheadline, weight: .medium))
                                let usual = shop.merchant.lowercased() == s.usualShop?.lowercased() && shop.purchases > 1
                                Text(shop.lastDate.formatted(.dateTime.day().month(.abbreviated)) + (usual ? " · you buy it here most" : ""))
                                    .font(.tula(.footnote))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if index == 0 {
                                Text("Cheapest")
                                    .font(.tula(.caption2, weight: .bold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Capsule().fill(Color.green.opacity(0.14)))
                            }
                            Text(paise(shop.lastPrice, currencyCode))
                                .font(.tula(.subheadline, weight: .semibold))
                                .monospacedDigit()
                        }
                        .padding(Spacing.lg)
                    }
                }
            }
            Text("Your last price at each shop.")
                .font(.tula(.caption))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 4)
        }
    }
}

/// A small line of unit prices over time.
private struct PriceLine: View {
    let points: [PricePoint]

    var body: some View {
        Canvas { ctx, size in
            guard let first = points.first, let last = points.last,
                  let lo = points.map(\.unit).min(), let hi = points.map(\.unit).max() else { return }
            let pad: CGFloat = 8
            let span = Double(max(hi - lo, 1))
            let width = max(last.date.timeIntervalSince(first.date), 1)
            func at(_ p: PricePoint) -> CGPoint {
                CGPoint(x: pad + (size.width - 2 * pad) * p.date.timeIntervalSince(first.date) / width,
                        y: pad + (size.height - 2 * pad) * (1 - Double(p.unit - lo) / span))
            }
            for f in [0.0, 0.5, 1.0] {
                let y = pad + (size.height - 2 * pad) * f
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                           with: .color(Color(.separator)), lineWidth: 0.5)
            }
            var line = Path()
            for (i, p) in points.enumerated() { i == 0 ? line.move(to: at(p)) : line.addLine(to: at(p)) }
            ctx.stroke(line, with: .color(Color.tulaBrandFallback), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            for p in points {
                let c = at(p)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7)), with: .color(Color.tulaBrandFallback))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Price over time")
        .accessibilityValue(points.map { "\($0.date.formatted(.dateTime.day().month(.abbreviated))) \(Double($0.unit) / 100)" }.joined(separator: ", "))
    }
}

// MARK: - Basket in Stats

/// Stats card: what your usual items cost now against three months ago. A locked teaser on Free.
struct PricesStatsCard: View {
    @Environment(\.modelContext) private var context
    @PrimaryCurrency private var currencyCode
    @State private var points: [PricePoint] = []
    @State private var basket: PriceMemory.Basket?
    @State private var open = false
    @State private var paywall = false

    private var unlocked: Bool { EntitlementsStore.shared.access(.receiptItems).isGranted }

    var body: some View {
        Group {
            if let basket {
                Button {
                    if unlocked { open = true } else { paywall = true }
                } label: {
                    HStack(spacing: Spacing.md) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Prices you pay")
                                .font(.tula(.subheadline, weight: .semibold))
                                .foregroundStyle(.primary)
                            Text(unlocked
                                 ? "\(signed(basket.percent))% since \(basket.since.formatted(.dateTime.month(.abbreviated))) · \(basket.items) items you buy often"
                                 : "See how prices of your usual items move, and where they're cheaper")
                                .font(.tula(.caption))
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer()
                        Image(systemName: unlocked ? "chevron.right" : "lock.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(Spacing.lg)
                    .background(RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous).fill(Color.tulaCardSurface))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(unlocked ? "Opens your basket prices" : "Plus feature")
            }
        }
        .task {
            points = PriceMemoryStore.points(in: context)
            basket = PriceMemory.basket(points, now: .now)
        }
        .sheet(isPresented: $open) {
            if let basket { NavigationStack { PriceBasketView(basket: basket) } }
        }
        .paywallSheet(isPresented: $paywall, highlight: .plus)
    }
}

private func signed(_ p: Int) -> String { p > 0 ? "+\(p)" : p < 0 ? "−\(-p)" : "0" }

struct PriceBasketView: View {
    let basket: PriceMemory.Basket
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                Card(padding: Spacing.lg, cornerRadius: CornerRadius.large) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(headline)
                            .font(.tula(.headline))
                        Text("The same \(basket.items) items you buy most: \(paise(basket.now, currencyCode)) now, \(paise(basket.then, currencyCode)) in \(basket.since.formatted(.dateTime.month(.wide))).")
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                    }
                }
                moves("Went up most", basket.up)
                moves("Got cheaper", basket.down)
                if basket.cheaperElsewhere > 0, let shop = basket.cheaperShop { cheaper(shop) }
                Text("Worked out from the items on your bills, per unit bought.")
                    .font(.tula(.caption))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.md)
        }
        .background(Color.tulaBackground)
        .navigationTitle("Prices you pay")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }

    private var headline: String {
        switch basket.change {
        case let c where c > 0: return "Your usual basket costs \(paise(c, currencyCode)) more"
        case let c where c < 0: return "Your usual basket costs \(paise(-c, currencyCode)) less"
        default: return "Your usual basket costs the same"
        }
    }

    @ViewBuilder
    private func moves(_ title: String, _ list: [PriceMemory.Move]) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.tula(.caption, weight: .bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .padding(.horizontal, 4)
                Card(padding: 0, cornerRadius: CornerRadius.large) {
                    VStack(spacing: 0) {
                        ForEach(Array(list.enumerated()), id: \.offset) { index, m in
                            if index > 0 { Divider().padding(.leading, Spacing.lg) }
                            NavigationLink {
                                PriceItemView(itemName: m.name)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(m.name).font(.tula(.subheadline, weight: .medium)).foregroundStyle(.primary)
                                        Text("was \(paise(m.then, currencyCode))").font(.tula(.caption)).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(signed(m.percent))%")
                                        .font(.tula(.caption, weight: .semibold))
                                        .foregroundStyle(m.percent > 0 ? Color.red : Color.green)
                                    Text(paise(m.now, currencyCode))
                                        .font(.tula(.subheadline, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(.primary)
                                }
                                .padding(Spacing.lg)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private func cheaper(_ shop: String) -> some View {
        let vs = basket.usualShop.flatMap { $0.lowercased() == shop.lowercased() ? nil : " than at \($0)" } ?? ""
        let month = basket.monthSaving > 0 ? " On what you bought this month, that's \(paise(basket.monthSaving, currencyCode))." : ""
        let noun = basket.cheaperElsewhere == 1 ? "item costs" : "items cost"
        return VStack(alignment: .leading, spacing: 4) {
            Text("Cheaper elsewhere").font(.tula(.subheadline, weight: .semibold))
            Text("\(basket.cheaperElsewhere) of your regular \(noun) less at \(shop)\(vs).\(month)")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
        }
        .padding(Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous).fill(Color.green.opacity(0.12)))
    }
}
