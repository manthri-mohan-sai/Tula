//
//  DeliveriesTimeline.swift
//  Tula
//
//  Today as a timeline: who comes when, in time order, each with what
//  happened ("came 8:04", "due by 10:00", "didn't come"), a line at the
//  current time, and what the month comes to underneath.
//

import SwiftUI
import SwiftData

// MARK: - Status colours

extension Color {
    /// A day that came, or a person present.
    static let deliveryCame = Color(hex: "#5FB98A")
    /// A day that didn't come, or a leave.
    static let deliveryMissed = Color(hex: "#E8735A")
}

// MARK: - Today's status

nonisolated enum TimelineStatus: Equatable, Sendable {
    /// Marked as come, with the moment it was marked when known.
    case came(at: Date?, count: Int)
    case missed
    /// Not marked yet.
    case due
}

extension Supplier {
    func timelineStatus(on day: Date) -> TimelineStatus {
        guard isMarked(day) else { return .due }
        let count = quantity(on: day)
        if count > 0 { return .came(at: markTime(on: day), count: count) }
        return isAsNeeded ? .due : .missed
    }

    /// "came 8:04", "on leave", "due by 10:00", "tap when it comes".
    func timelineSubtitle(on day: Date) -> String {
        switch timelineStatus(on: day) {
        case .came(let at, let count):
            let word = isAsNeeded ? cameWord : isService ? "Present" : "Came"
            let times = count > 1 ? " ×\(count)" : ""
            return at.map { "\(word)\(times) \($0.formatted(date: .omitted, time: .shortened))" } ?? "\(word)\(times)"
        case .missed:
            return isService ? "On leave" : "Didn't come"
        case .due where isAsNeeded:
            return asNeededLine(through: day) ?? (isService ? "Tap if they come" : "Tap if you take it")
        case .due:
            switch timingValue {
            // The time column already shows a fixed time, so the line gives the day's rate instead.
            case .fixed: return dailyRateLabel
            case .window: return "By \(DeliveryCheckIns.clock(windowEnd ?? 0))"
            case .varies: return isService ? "Tap when they come" : "Tap when it comes"
            }
        }
    }

    /// "₹31 · 1 L": the day's price and what comes.
    private var dailyRateLabel: String {
        let code = UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let rate = price > 0 ? Currency.format(price, code: code) : nil
        let parts = [rate, item.isEmpty ? nil : item].compactMap { $0 }
        return parts.isEmpty ? "Today" : parts.joined(separator: " · ")
    }

    /// The time column: its time, its window's start, or "Any time".
    var timelineTimeLabel: String {
        expectedMinute.map(DeliveryCheckIns.clock) ?? "Any time"
    }

    /// Forgets what was said about a day: it goes back to the usual.
    func clearMark(on day: Date) {
        let key = DayKey.string(from: day)
        marks[key] = nil
        markTimes[key] = nil
        updatedAt = .now
    }

    /// Where an unmarked "any time" one sorts: after every minute of the
    /// day, so it sits below the NOW line until it comes.
    static let unmarkedSortMinute = 24 * 60 + 1

    /// Its time or window's start; an "any time" one sorts at the minute it
    /// was marked, else last. Android's `DeliveryLedger.sortMinute`.
    func timelineSortMinute(on day: Date) -> Int {
        if let expectedMinute { return expectedMinute }
        guard let marked = markTime(on: day) else { return Self.unmarkedSortMinute }
        let parts = Calendar.current.dateComponents([.hour, .minute], from: marked)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    /// By sort minute, then by name.
    static func timelineOrder(on day: Date) -> (Supplier, Supplier) -> Bool {
        { a, b in
            let am = a.timelineSortMinute(on: day)
            let bm = b.timelineSortMinute(on: day)
            return am != bm ? am < bm : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
}

// MARK: - Status mark

/// Solid green check once it came, a coral ring when it didn't, a dashed
/// ring while it's still due.
struct DeliveryStatusMark: View {
    let status: TimelineStatus
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 26

    var body: some View {
        ZStack {
            switch status {
            case .came(_, let count):
                Circle().fill(Color.deliveryCame)
                if count > 1 {
                    Text("×\(count)").font(.tula(.caption2, weight: .bold)).foregroundStyle(Color.tulaBackground)
                } else {
                    Image(systemName: "checkmark").font(.system(size: size * 0.42, weight: .heavy)).foregroundStyle(Color.tulaBackground)
                }
            case .missed:
                Circle().fill(Color.deliveryMissed.opacity(0.18))
                Circle().strokeBorder(Color.deliveryMissed, lineWidth: 2)
            case .due:
                Circle().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 24-hour strip

/// The day from midnight to midnight with the time, or the window, marked on it.
struct DayTimeStrip: View {
    let start: Int
    let end: Int?
    let tint: Color

    private static let minutesInDay = 24 * 60
    private static let ticks = [0, 6 * 60, 12 * 60, 18 * 60]

    var body: some View {
        VStack(spacing: Spacing.xs) {
            GeometryReader { proxy in
                let width = proxy.size.width
                let x = width * fraction(start)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(.tertiarySystemFill))
                    if let end, end > start {
                        Capsule().fill(tint.opacity(0.55))
                            .frame(width: max(6, width * (fraction(end) - fraction(start))))
                            .offset(x: x)
                    } else {
                        Circle().fill(tint)
                            .frame(width: 12, height: 12)
                            .offset(x: min(max(0, x - 6), width - 12))
                    }
                }
            }
            .frame(height: 12)
            HStack {
                ForEach(Self.ticks, id: \.self) { tick in
                    Text(DeliveryCheckIns.clock(tick))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.tula(.caption2))
            .foregroundStyle(.secondary)
        }
        .accessibilityElement()
        .accessibilityLabel(end.map { "From \(DeliveryCheckIns.clock(start)) to \(DeliveryCheckIns.clock($0))" }
                            ?? "At \(DeliveryCheckIns.clock(start))")
    }

    private func fraction(_ minute: Int) -> CGFloat {
        CGFloat(min(max(0, minute), Self.minutesInDay)) / CGFloat(Self.minutesInDay)
    }
}

// MARK: - Today's timeline

struct DeliveriesTimelineCard: View {
    @Environment(\.modelContext) private var context
    let suppliers: [Supplier]
    /// Home's popover: no card of its own (the popover is the surface) and
    /// smaller tiles.
    var compact = false
    @Query private var categories: [Category]
    @Query private var accounts: [Account]
    @PrimaryCurrency private var currencyCode
    @ScaledMetric(relativeTo: .caption) private var timeColumn: CGFloat = 64
    @State private var settling: Supplier?
    @State private var payingTab: Account?

    private var timeWidth: CGFloat { compact ? timeColumn * 0.8 : timeColumn }

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            content(now: timeline.date)
        }
        .sheet(item: $settling) { supplier in
            SettleSupplierSheet(supplier: supplier, suggested: supplier.tally().due)
                .presentationDetents([.medium])
        }
        .sheet(item: $payingTab) { CardPaymentSheet(account: $0) }
    }

    private func content(now: Date) -> some View {
        let today = Calendar.current.startOfDay(for: now)
        let rows = suppliers
            .filter { $0.isScheduled(today) || $0.isMarked(today) || $0.isAsNeeded && !$0.isPaused }
            .sorted(by: Supplier.timelineOrder(on: today))
        let parts = Calendar.current.dateComponents([.hour, .minute], from: now)
        let nowMinute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let nowIndex = rows.firstIndex { $0.timelineSortMinute(on: today) > nowMinute } ?? rows.count
        return surface {
            VStack(alignment: .leading, spacing: 0) {
                if rows.isEmpty {
                    Text("No one is due today.")
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                        .padding(.bottom, Spacing.md)
                }
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, supplier in
                    if index == nowIndex { nowLine(now) }
                    row(supplier, today: today)
                }
                if nowIndex == rows.count, !rows.isEmpty { nowLine(now) }
                footer(now)
            }
        }
    }

    @ViewBuilder
    private func surface<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if compact {
            content()
        } else {
            Card(padding: Spacing.lg, cornerRadius: SettingsMetrics.cardRadius) { content() }
        }
    }

    private func row(_ supplier: Supplier, today: Date) -> some View {
        let category = categories.first { $0.id == supplier.categoryID }
        let tint = supplier.tint(category: category)
        let status = supplier.timelineStatus(on: today)
        let tile: CGFloat = compact ? 32 : 40
        let title = supplier.isService ? supplier.name : supplier.shortTitle
        return Button { toggle(supplier, status: status, day: today) } label: {
            HStack(spacing: Spacing.md) {
                Text(supplier.timelineTimeLabel)
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: timeWidth, alignment: .leading)
                Image(systemName: supplier.symbol(category: category))
                    .symbolVariant(.fill)
                    .font(.system(size: compact ? 15 : 17, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: tile, height: tile)
                    .background(RoundedRectangle(cornerRadius: tile * 0.28, style: .continuous).fill(tint.opacity(0.17)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(supplier.timelineSubtitle(on: today))
                        .font(.tula(.caption))
                        .foregroundStyle(status == .missed ? Color.deliveryMissed : Color.secondary)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                }
                Spacer(minLength: Spacing.sm)
                DeliveryStatusMark(status: status)
            }
            .padding(.vertical, compact ? Spacing.xs : Spacing.sm)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
        // Deliveries only, as on Android: a service is present or on leave.
        .modifier(CountMenu(enabled: !supplier.isService) { mark(supplier, $0, day: today) })
        .animation(AppAnimation.adaptive(AppAnimation.snappy), value: status)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(supplier.timelineTimeLabel), \(supplier.timelineSubtitle(on: today))")
        .accessibilityHint(Self.tapLabel(supplier, status: status))
        .accessibilityActions {
            if !supplier.isService {
                ForEach(CountMenu.choices) { choice in
                    Button(choice.title) { mark(supplier, choice.count, day: today) }
                }
                Button("Didn't come") { mark(supplier, 0, day: today) }
            }
        }
    }

    /// What a tap does, worded as Android's click label.
    private static func tapLabel(_ supplier: Supplier, status: TimelineStatus) -> String {
        if supplier.isAsNeeded, case .came = status { return "Undo" }
        if case .came = status { return supplier.isService ? "Mark on leave" : "Mark as didn't come" }
        return supplier.isService ? "Mark present" : "Mark as came"
    }

    private func nowLine(_ now: Date) -> some View {
        HStack(spacing: Spacing.sm) {
            Text(now.formatted(date: .omitted, time: .shortened))
                .font(.tula(.caption2, weight: .bold))
                .tracking(0.6)
                .foregroundStyle(Color.tulaBrandFallback)
                .frame(width: timeWidth, alignment: .leading)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Rectangle().fill(Color.tulaBrandFallback).frame(height: 1.5)
        }
        .padding(.vertical, Spacing.xs)
        .accessibilityElement()
        .accessibilityLabel("Now, \(now.formatted(date: .omitted, time: .shortened))")
    }

    private func footer(_ now: Date) -> some View {
        let month = suppliers.reduce(0) { $0 + $1.tally(through: now).due + $1.loggedThisMonth(through: now).due }
        return VStack(spacing: Spacing.sm) {
            Divider().padding(.top, Spacing.sm)
            HStack {
                Text("\(now.formatted(.dateTime.month(.wide))) so far")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                Text(Currency.format(month, code: currencyCode))
                    .font(.tula(.subheadline, weight: .bold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: month))
                Spacer()
            }
            .frame(minHeight: 44)
            settleButton(DeliveryDues(suppliers, accounts: accounts, today: now))
        }
    }

    /// The card's one filled button, shown only when someone is owed, with the amount on it.
    @ViewBuilder
    private func settleButton(_ dues: DeliveryDues) -> some View {
        let label = Text("Settle Up · \(Currency.format(dues.total, code: currencyCode))")
            .font(.tula(.subheadline, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(Color.onBrand)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Capsule().fill(Color.tulaBrandFallback))
            .contentShape(Capsule())
        switch (dues.unsettled.count, dues.tabs.count) {
        case (0, 0):
            EmptyView()
        case (1, 0):
            Button { settling = dues.unsettled[0].supplier } label: { label }
                .buttonStyle(PressableScaleStyle(scale: 0.98))
        case (0, 1):
            Button { payingTab = dues.tabs[0].account } label: { label }
                .buttonStyle(PressableScaleStyle(scale: 0.98))
        default:
            Menu {
                ForEach(dues.unsettled, id: \.supplier.id) { due in
                    Button("\(due.supplier.name) · \(Currency.format(due.owed, code: currencyCode))") { settling = due.supplier }
                }
                ForEach(dues.tabs) { tab in
                    Button("\(tab.account.name) · \(Currency.format(tab.owed, code: currencyCode))") { payingTab = tab.account }
                }
            } label: { label }
        }
    }

    // MARK: Marking

    /// Due or didn't come → came now; came → didn't come (Android's
    /// `onAnswer(!came)`). Marking today stamps the time.
    private func toggle(_ supplier: Supplier, status: TimelineStatus, day: Date) {
        if case .came = status { mark(supplier, 0, day: day) } else { mark(supplier, 1, day: day) }
    }

    private func mark(_ supplier: Supplier, _ count: Int, day: Date) {
        Haptics.impact()
        DeliveryBook.change(supplier, days: [day], in: context) { $0.setQuantity(count, on: day) }
    }
}

// MARK: - Count menu

/// Hold on a delivery for how many times it came, or that it didn't.
/// Android's `COUNT_CHOICES` and order.
struct CountMenu: ViewModifier {
    struct Choice: Identifiable {
        let title: String
        let count: Int
        var id: Int { count }
    }

    static let choices = [
        Choice(title: "Came once", count: 1), Choice(title: "Came twice", count: 2),
        Choice(title: "Came 3 times", count: 3), Choice(title: "Came 4 times", count: 4),
    ]

    let enabled: Bool
    let mark: (Int) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.contextMenu {
                ForEach(Self.choices) { choice in
                    Button(choice.title) { mark(choice.count) }
                }
                Divider()
                Button("Didn't come", role: .destructive) { mark(0) }
            }
        } else {
            content
        }
    }
}
