//
//  DeliveriesToday.swift
//  Tula
//
//  Today's deliveries at a glance: the glyph that stands for all of them in
//  Home's header, and the popover behind it. The popover shows the same
//  timeline as the Deliveries screen, so a tap means the same in both.
//

import SwiftUI
import SwiftData

// MARK: - A day's state

nonisolated enum DeliveryDayState: Equatable, Sendable {
    /// Not a scheduled day and nothing logged.
    case notToday
    case skipped
    /// Due, but nobody has said whether it came. Only where each day is logged; elsewhere it counts as came.
    case unanswered
    case came(Int)

    var cameCount: Int {
        if case .came(let count) = self { return count }
        return 0
    }
}

extension DeliveryDayState {
    var color: Color {
        switch self {
        case .notToday, .unanswered: Color(.systemGray3)
        case .skipped: .red
        case .came: .green
        }
    }
}

extension Supplier {
    func state(on day: Date) -> DeliveryDayState {
        let count = quantity(on: day)
        if count > 0 { return .came(count) }
        if isLogged(day), !isMarked(day), isScheduled(day) { return .unanswered }
        return usualQuantity(on: day) > 0 ? .skipped : .notToday
    }

    /// Symbols offered when adding a delivery, by plain name: views draw
    /// them filled, and Android's `IconCatalog.deliveryIcons` has the same
    /// names in the same order.
    static let iconChoices = [
        "waterbottle", "newspaper", "drop", "house", "person", "sparkles",
        "carrot", "leaf", "basket", "cup.and.saucer", "fork.knife", "birthday.cake",
        "flame", "tshirt", "car", "pawprint", "trash", "shippingbox",
    ]

    /// Colours offered for a delivery's icon.
    static let colorChoices = [
        "#F2994A", "#EB5757", "#E74C8B", "#9B51E0", "#2F80ED",
        "#56CCF2", "#1ABC9C", "#27AE60", "#F2C94C", "#8E8E93",
    ]

    /// The picked symbol, else the category's, else a box.
    func symbol(category: Category?) -> String {
        iconKey ?? category?.iconKey ?? "shippingbox"
    }

    /// The picked colour, else the category's, else the brand's.
    func tint(category: Category?) -> Color {
        (colorHex ?? category?.colorHex).map { Color(hex: $0) } ?? .tulaBrandFallback
    }

    /// "Milk" from "Milk, 1 L": short enough to sit under a ring.
    var shortTitle: String {
        let what = item.split(whereSeparator: { ",·(".contains($0) }).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        return what.isEmpty ? name : what
    }
}

// MARK: - Home's glyph

/// All of today's deliveries in one mark: the arc fills as they come, and
/// the dots underneath are the deliveries themselves (green came, red
/// skipped, grey not today).
struct DeliveriesGlyph: View {
    let states: [DeliveryDayState]
    var size: CGFloat = 34

    var body: some View {
        let expected = states.filter { $0 != .notToday }
        let came = expected.filter { $0.cameCount > 0 }.count
        let fraction = expected.isEmpty ? 0 : Double(came) / Double(expected.count)
        ZStack {
            arc(1).stroke(Color.primary.opacity(0.3), style: stroke)
            arc(fraction).stroke(states.contains(.skipped) ? Color.orange : Color.green, style: stroke)
            Image(systemName: "shippingbox.fill")
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(.primary)
                .offset(y: -size * 0.04)
            HStack(spacing: 2) {
                ForEach(Array(states.prefix(4).enumerated()), id: \.offset) { _, state in
                    Circle().fill(state.color).frame(width: 3.5, height: 3.5)
                }
            }
            .offset(y: size * 0.44)
        }
        .frame(width: size, height: size)
        .animation(AppAnimation.adaptive(AppAnimation.snappy), value: states)
        .accessibilityHidden(true)
    }

    private var stroke: StrokeStyle { StrokeStyle(lineWidth: 2.5, lineCap: .round) }

    /// Three quarters of a circle, open at the bottom where the dots sit.
    private func arc(_ fraction: Double) -> some Shape {
        Circle().trim(from: 0, to: 0.75 * fraction).rotation(.degrees(135))
    }
}

// MARK: - Home's bar button

/// Home's deliveries bar button. Owns its popover so opening, closing and
/// ticking don't re-render Home and rebuild the button under the popover.
struct DeliveriesToolbarButton: View {
    let onManage: () -> Void
    @Query(sort: \Supplier.createdAt) private var suppliers: [Supplier]
    @State private var showing = false

    var body: some View {
        Button {
            Haptics.tap()
            showing = true
        } label: {
            DeliveriesGlyph(states: suppliers.filter(\.isTickedDaily).map { $0.state(on: .now) }, size: 30)
                .contentShape(Rectangle())
        }
        .tint(.primary)
        .accessibilityLabel("Today's deliveries")
        .popover(isPresented: $showing) {
            DeliveriesTodayPopover(suppliers: suppliers) {
                showing = false
                onManage()
            }
        }
    }
}

// MARK: - Home's card

/// What the card from Home's glyph holds: today's timeline with the month's
/// total and Settle up, and the way into the full screen. The surface comes
/// from whoever shows it.
struct DeliveriesTodayContent: View {
    let suppliers: [Supplier]
    /// The timeline fades up when this turns true.
    let revealed: Bool
    let onManage: () -> Void
    @Environment(\.modelContext) private var context

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Today · \(Date.now.formatted(.dateTime.weekday(.abbreviated).day()))")
                    .textCase(.uppercase)
                    .font(.tula(.caption, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Text("Tap when it comes, hold for a count")
                    .font(.tula(.caption2))
                    .foregroundStyle(.tertiary)
            }
            DeliveriesTimelineCard(suppliers: suppliers, compact: true)
                .onAppear { DeliveryBook.refresh(in: context) }
                .opacity(revealed ? 1 : 0)
                .offset(y: revealed ? 0 : 6)
                .animation(AppAnimation.adaptive(AppAnimation.snappy), value: revealed)
            ForEach(suppliers.filter(\.hasEarlierDue)) { EarlierDueCard(supplier: $0) }
            VStack(spacing: 0) {
                Divider()
                Button(action: onManage) {
                    HStack(spacing: Spacing.xs) {
                        Text("View all and manage")
                        Image(systemName: "chevron.right")
                            .font(.tula(.caption2, weight: .bold))
                            .accessibilityHidden(true)
                        Spacer()
                    }
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        // Generous enough to clear the popover's large corners.
        .padding(.horizontal, Spacing.xl)
        .padding(.top, Spacing.xl)
        .padding(.bottom, Spacing.sm)
    }
}

/// What the system popover for Home's deliveries button shows. The system
/// owns the surface and how it opens and closes; this only lets the
/// timeline fade up.
struct DeliveriesTodayPopover: View {
    let suppliers: [Supplier]
    let onManage: () -> Void
    @State private var revealed = false

    var body: some View {
        DeliveriesTodayContent(suppliers: suppliers, revealed: revealed, onManage: onManage)
            .frame(width: 320)
            .onAppear { revealed = true }
            .presentationCompactAdaptation(.popover)
    }
}
