//
//  SpendVisuals.swift
//  Tula
//
//  Small pieces shared by the Categories screen, Stats and Subcategories:
//  the change pill and its rule, proportional bars drawn with Layout (no
//  GeometryReader, so rows don't re-measure while they animate), and how a
//  category's subcategory split is laid out. Android's CategorySpending and
//  categories composables follow the same rules.
//

import SwiftUI

// MARK: - Change against an earlier period

/// "▲ 18%" or, past +200%, "▲ 2.4×". Shown only when the earlier amount is
/// big enough to compare with: at least 500 and at least a tenth of now, so a
/// ₹199 month doesn't turn the next into "▲ 3,460%".
nonisolated struct SpendChange: Equatable, Sendable {
    let percent: Int
    let ratio: Double

    static let minimumBase: Double = 500

    var isUp: Bool { percent > 0 }

    var label: String {
        guard percent > 200 else { return "\(abs(percent))%" }
        if ratio >= 10 { return "\(Int(ratio.rounded()))×" }
        let tenths = (ratio * 10).rounded() / 10
        return tenths == tenths.rounded() ? "\(Int(tenths))×" : String(format: "%.1f×", tenths)
    }

    static func between(_ now: Double, _ then: Double) -> SpendChange? {
        guard now > 0, then >= minimumBase, then >= now * 0.1 else { return nil }
        let pct = Int(((now - then) / then * 100).rounded())
        guard abs(pct) >= 3 else { return nil }
        return SpendChange(percent: pct, ratio: now / then)
    }
}

/// Up is spending more (warm), down is less (cool).
struct ChangePill: View {
    let change: SpendChange

    var body: some View {
        let tint: Color = change.isUp ? .orange : .blue
        Text("\(change.isUp ? "▲" : "▼") \(change.label)")
            .font(.tula(.caption2, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.14)))
            .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        let direction = change.isUp ? "Up" : "Down"
        return change.percent > 200 ? "\(direction) \(change.label.dropLast()) times" : "\(direction) \(abs(change.percent)) percent"
    }
}

// MARK: - Bars

/// Places its child at a fraction of the offered width.
struct FractionalWidth: Layout {
    var fraction: Double
    var minimumWidth: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let width = min(bounds.width, max(minimumWidth, bounds.width * CGFloat(max(0, min(1, fraction)))))
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: width, height: bounds.height))
    }
}

/// Lays children side by side, each as wide as its share of the weights.
struct ProportionalStack: Layout {
    var weights: [Double]
    var spacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let total = max(weights.reduce(0, +), .ulpOfOne)
        let available = max(0, bounds.width - spacing * CGFloat(max(subviews.count - 1, 0)))
        var x = bounds.minX
        for (i, subview) in subviews.enumerated() {
            let weight = i < weights.count ? weights[i] : 0
            let width = max(2, available * CGFloat(weight / total))
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + spacing
        }
    }
}

/// A thin share bar: a coloured part over a faint track.
struct FractionBar: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 4

    var body: some View {
        FractionalWidth(fraction: fraction, minimumWidth: fraction > 0 ? height : 0) {
            Capsule().fill(color)
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .background(Capsule().fill(Color(.tertiarySystemFill)))
        .accessibilityHidden(true)
    }
}

/// One bar split into blocks by amount.
struct SpendBlocks: View {
    let amounts: [Double]
    let colors: [Color]
    var height: CGFloat = 10

    var body: some View {
        ProportionalStack(weights: amounts, spacing: 2) {
            ForEach(amounts.indices, id: \.self) { i in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(colors.isEmpty ? Color(.systemGray4) : colors[min(i, colors.count - 1)])
            }
        }
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
        .clipShape(RoundedRectangle(cornerRadius: height / 2.5, style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: - A category's split

/// How a category's subcategory split is drawn. When "everything else" is
/// most of it, the bar shows only the itemised part and the rest becomes a
/// line of text, so small subcategories stay readable.
struct SplitLayout {
    let named: [(name: String?, amount: Double)]
    let rest: Double

    init(_ parts: [(name: String?, amount: Double)]) {
        named = parts.filter { $0.name != nil }
        rest = parts.first { $0.name == nil }?.amount ?? 0
    }

    var itemised: Double { named.reduce(0) { $0 + $1.amount } }
    var total: Double { itemised + rest }
    var restDominates: Bool { total > 0 && rest / total > 0.7 }
    var showsRestInBar: Bool { rest > 0 && !restDominates }

    func barAmounts() -> [Double] { named.map(\.amount) + (showsRestInBar ? [rest] : []) }

    func barColors(_ shades: [Color]) -> [Color] {
        Array(shades.prefix(named.count)) + (showsRestInBar ? [Color(.systemGray4)] : [])
    }
}
