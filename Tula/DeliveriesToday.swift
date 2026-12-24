//
//  DeliveriesToday.swift
//  Tula
//
//  Today's deliveries at a glance: one ring per delivery (tap for came or
//  didn't, hold for a count), and the single glyph that stands for all of
//  them in Home's header. Home and the Deliveries screen share the rings,
//  so a tick means the same thing in both places.
//

import SwiftUI
import SwiftData

// MARK: - A day's state

nonisolated enum DeliveryDayState: Equatable, Sendable {
    /// Not a scheduled day and nothing logged.
    case notToday
    case skipped
    case came(Int)

    var cameCount: Int {
        if case .came(let count) = self { return count }
        return 0
    }

    var note: String {
        switch self {
        case .notToday: "not today"
        case .skipped: "skipped"
        case .came(let count): count == 1 ? "came" : "came ×\(count)"
        }
    }
}

extension DeliveryDayState {
    var color: Color {
        switch self {
        case .notToday: Color(.systemGray3)
        case .skipped: .red
        case .came: .green
        }
    }
}

extension Supplier {
    func state(on day: Date) -> DeliveryDayState {
        let count = quantity(on: day)
        if count > 0 { return .came(count) }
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

// MARK: - One ring

struct DeliveryRing: View {
    @Environment(\.modelContext) private var context
    let supplier: Supplier
    let category: Category?
    var day: Date = .now
    @State private var taps = 0
    /// Squeezed for a moment on each tap, then let go on a bouncy spring.
    @State private var squeezed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tint: Color { supplier.tint(category: category) }

    var body: some View {
        let state = supplier.state(on: day)
        let came = state.cameCount > 0
        Button {
            set(came ? 0 : 1)
        } label: {
            VStack(spacing: 5) {
                // Filled in its colour once it came; a quiet outline until then.
                Image(systemName: supplier.symbol(category: category))
                    .symbolVariant(.fill)
                    .symbolEffect(.bounce, value: taps)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(came ? Color.white : (state == .notToday ? Color.secondary : tint))
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(came ? tint : tint.opacity(state == .notToday ? 0.08 : 0.22)))
                    .overlay(Circle().strokeBorder(tint.opacity(came || state == .notToday ? 0 : 0.7), lineWidth: 1.5))
                    .overlay(alignment: .bottomTrailing) { badge(state).offset(x: 4, y: 3) }
                    .scaleEffect(squeezed ? 0.88 : 1)
                    .padding(.bottom, 2)
                Text(supplier.shortTitle)
                    .font(.tula(.footnote, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(state.note)
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableScaleStyle(scale: 0.94))
        .contextMenu {
            Button("Came once") { set(1) }
            Button("Came twice") { set(2) }
            Button("Came 3 times") { set(3) }
            Button("Came 4 times") { set(4) }
            Divider()
            Button("Didn't come", role: .destructive) { set(0) }
        }
        .animation(AppAnimation.adaptive(AppAnimation.snappy), value: state)
        .accessibilityLabel("\(supplier.shortTitle), \(state.note)")
        .accessibilityHint("Double-tap to change. Hold for a count.")
    }

    private func bounce() {
        guard !reduceMotion else { return }
        withAnimation(.easeOut(duration: 0.06)) { squeezed = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(70))
            withAnimation(.spring(duration: 0.28, bounce: 0.35)) { squeezed = false }
        }
    }

    /// A tick once it came (or the count, past one); nothing otherwise.
    @ViewBuilder
    private func badge(_ state: DeliveryDayState) -> some View {
        if case .came(let count) = state {
            Group {
                if count > 1 {
                    Text("×\(count)").font(.tula(.caption2, weight: .bold))
                } else {
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy))
                }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 4)
            .frame(minWidth: 18, minHeight: 18)
            .background(Capsule().fill(.white))
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .transition(.scale.combined(with: .opacity))
            .accessibilityHidden(true)
        }
    }

    private func set(_ count: Int) {
        Haptics.impact()
        taps += 1
        bounce()
        supplier.setQuantity(count, on: day)
        context.safeSave()
    }
}

// MARK: - The row of rings

/// Rings for the deliveries ticked day by day. Up to four share the width;
/// more scroll sideways.
struct DeliveryRingsRow: View {
    let suppliers: [Supplier]
    /// False while Home's card is closed: the rings wait small and clear,
    /// and pop in one after another as it opens.
    var revealed = true
    @Query private var categories: [Category]

    /// Rings sit in this many columns, so two rings don't stretch across the row.
    private static let columns = 4

    var body: some View {
        if suppliers.count <= Self.columns {
            HStack(alignment: .top, spacing: Spacing.xs) {
                rings
                ForEach(0..<(Self.columns - suppliers.count), id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                }
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Spacing.xs) { rings }
            }
        }
    }

    private var rings: some View {
        ForEach(Array(suppliers.enumerated()), id: \.element.id) { index, supplier in
            DeliveryRing(supplier: supplier, category: categories.first { $0.id == supplier.categoryID })
                .frame(minWidth: 64)
                .scaleEffect(revealed ? 1 : 0.4)
                .opacity(revealed ? 1 : 0)
                .animation(revealed
                           ? AppAnimation.adaptive(.spring(duration: 0.28, bounce: 0.2)).delay(0.02 + Double(index) * 0.03)
                           : AppAnimation.adaptive(.easeOut(duration: 0.1)),
                           value: revealed)
        }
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
            print("[DELIV-DEBUG] button action, showing was \(showing)")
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
            .onAppear { print("[DELIV-DEBUG] popover appeared") }
            .onDisappear { print("[DELIV-DEBUG] popover disappeared") }
        }
        .onChange(of: showing) { old, new in print("[DELIV-DEBUG] showing \(old) -> \(new)") }
    }
}

// MARK: - Home's card

/// What the card from Home's glyph holds: today's rings, what's on the tab,
/// and the way into the full screen. The surface comes from whoever shows it.
struct DeliveriesTodayContent: View {
    let suppliers: [Supplier]
    /// The rings pop in when this turns true.
    let revealed: Bool
    let onManage: () -> Void
    @PrimaryCurrency private var currencyCode

    var body: some View {
        let daily = suppliers.filter(\.isTickedDaily)
        let owed = suppliers.reduce(0) { $0 + $1.tally().due }
        VStack(alignment: .leading, spacing: Spacing.md) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Today · \(Date.now.formatted(.dateTime.weekday(.abbreviated).day()))")
                        .textCase(.uppercase)
                        .font(.tula(.caption, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    if !daily.isEmpty {
                        Text("Tap to tick, hold for a count")
                            .font(.tula(.caption2))
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                Text("\(Currency.format(owed, code: currencyCode)) on the tab")
                    .font(.tula(.footnote, weight: .bold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .monospacedDigit()
                    .contentTransition(.numericText(value: owed))
                    .animation(AppAnimation.adaptive(AppAnimation.snappy), value: owed)
            }
            if daily.isEmpty {
                Text("Nothing to tick today.")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
            } else {
                DeliveryRingsRow(suppliers: daily, revealed: revealed)
            }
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
/// owns the surface and how it opens and closes; this only lets the rings
/// pop in.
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
