import WidgetKit
import SwiftUI
import Charts
import AppIntents

// MARK: - Setup
//
// Widget Extension target. Required setup:
//   1. Add these files to Widget target membership:
//        - WidgetSnapshot.swift, Currency.swift, SharedAppearance.swift
//   2. Both targets need App Group `group.com.app.tula_native`
//
// Widget gallery:
//   Home screen
//     • Today (small)               — today's spend + sparkline + month progress
//     • Category Breakdown (medium) — top 3 categories with proportional bars
//     • Monthly Comparison (small)  — this month vs last, directional change
//     • Month Overview (medium)     — month spend, budget, donut of categories
//     • Upcoming (medium)           — recurring expenses due soon
//     • Quick Add (small)           — scan / add / voice shortcuts
//   Lock screen
//     • Today Inline                — one-line banner
//     • Today Circular              — budget burn ring
//     • Today Rectangular           — today + sparkline + month %
//     • Quick Add Circular          — one-tap add
//
// Accessibility notes:
//   • Every finance figure is wrapped in `.privacySensitive()` so the
//     Lock Screen / StandBy redact it when the device is locked.
//   • Fonts are text styles (Dynamic Type). `minimumScaleFactor` is kept
//     only on hero amounts.
//   • Rings are `Gauge`s; bars are `WidgetBar`s with an explicit
//     accessibility value (linear Gauges render their label in widgets).
//   • The decorative "तु" watermark lives in the container background and
//     is hidden from VoiceOver.

// MARK: - Change Formatting

/// Widget-target mirror of the app's `formatDeltaPercent` (Insights.swift).
/// Percentages up to 100% read fine as-is; above 100% switches to a
/// one-decimal multiplier ("2.5x" instead of "250%").
private func formatDeltaLabel(_ change: Double) -> String {
    let absChange = abs(change)
    let percent = Int((absChange * 100).rounded())
    if percent > 100 {
        let multiplier = (absChange * 10).rounded() / 10 // one decimal
        if multiplier == multiplier.rounded() {
            return "\(Int(multiplier))x" // drop trailing .0 → "3x"
        }
        return String(format: "%.1fx", multiplier)
    }
    return "\(percent)%"
}

/// "12% more" / "12% less" — direction is carried in the words, not only
/// in the arrow glyph and colour, so VoiceOver and colour-blind users get
/// the same information.
private func formatDirectionalDelta(_ change: Double) -> String {
    "\(formatDeltaLabel(change)) \(change >= 0 ? "more" : "less")"
}

/// Percent string for progress values, clamped to 0…100 and rounded.
private func percentString(_ fraction: Double) -> String {
    "\(Int((min(max(fraction, 0), 1) * 100).rounded()))%"
}

// MARK: - Sample data

private extension WidgetSnapshot {
    /// Realistic numbers for the widget gallery (`context.isPreview`) so
    /// the picker never shows ₹0 to a prospective user.
    static let sample: WidgetSnapshot = {
        let food = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let transport = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let shopping = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
        let rent = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        return WidgetSnapshot(
            currencyCode: "INR",
            todayTotal: 1_240,
            monthTotal: 18_650,
            monthlyBudgetCap: 30_000,
            topBudgets: [],
            dailyTotals: [900, 450, 1_600, 300, 1_100, 720, 1_240],
            upcomingRecurrings: [
                .init(id: rent, name: "Rent", amount: 12_000,
                      dueDate: Calendar.current.date(byAdding: .day, value: 2, to: .now) ?? .now,
                      colorHex: "#2563EB", iconKey: "house.fill"),
                .init(id: shopping, name: "Internet", amount: 999,
                      dueDate: Calendar.current.date(byAdding: .day, value: 5, to: .now) ?? .now,
                      colorHex: "#7C3AED", iconKey: "wifi"),
            ],
            categoryBreakdown: [
                .init(id: food, name: "Food", amount: 7_460, colorHex: "#C2410C",
                      iconKey: "fork.knife", percentage: 0.40),
                .init(id: transport, name: "Transport", amount: 4_660, colorHex: "#0F766E",
                      iconKey: "car.fill", percentage: 0.25),
                .init(id: shopping, name: "Shopping", amount: 3_730, colorHex: "#7C3AED",
                      iconKey: "bag.fill", percentage: 0.20),
            ],
            lastMonthTotal: 24_100,
            lastMonthSameDayTotal: 980,
            lastMonthTillDayTotal: 16_200,
            generatedAt: .now
        )
    }()
}

// MARK: - Provider

struct TulaWidgetProvider: TimelineProvider {

    func placeholder(in context: Context) -> TulaWidgetEntry {
        TulaWidgetEntry(date: .now, snapshot: .sample)
    }

    func getSnapshot(
        in context: Context,
        completion: @escaping (TulaWidgetEntry) -> Void
    ) {
        if context.isPreview {
            completion(TulaWidgetEntry(date: .now, snapshot: .sample))
        } else {
            completion(TulaWidgetEntry(date: .now, snapshot: WidgetStorage.read()))
        }
    }

    /// Two entries: now, and the next midnight with today's figures zeroed
    /// so the widget never shows yesterday's total after the day rolls
    /// over. Data changes are pushed by the app via `reloadAllTimelines()`,
    /// so there is no need to burn the reload budget on quarter-hour
    /// entries.
    func getTimeline(
        in context: Context,
        completion: @escaping (Timeline<TulaWidgetEntry>) -> Void
    ) {
        let snapshot = WidgetStorage.read()
        let now = Date.now
        let cal = Calendar.current

        var entries: [TulaWidgetEntry] = [
            TulaWidgetEntry(date: now, snapshot: snapshot)
        ]

        let nextMidnight = cal.nextDate(
            after: now,
            matching: DateComponents(hour: 0, minute: 0),
            matchingPolicy: .nextTime
        ) ?? cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now

        var midnightSnapshot = snapshot
        midnightSnapshot.todayTotal = 0
        midnightSnapshot.dailyTotals = Array(midnightSnapshot.dailyTotals.dropFirst()) + [0]
        if !cal.isDate(nextMidnight, equalTo: now, toGranularity: .month) {
            // A new month starts from zero too.
            midnightSnapshot.monthTotal = 0
            midnightSnapshot.categoryBreakdown = []
        }
        midnightSnapshot.generatedAt = nextMidnight
        entries.append(TulaWidgetEntry(date: nextMidnight, snapshot: midnightSnapshot))

        completion(Timeline(entries: entries, policy: .after(nextMidnight)))
    }
}

struct TulaWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

// MARK: - Bundle

@main
struct TulaWidgetBundle: WidgetBundle {
    var body: some Widget {
        TulaTodayWidget()
        TulaCategoryWidget()
        TulaMonthCompareWidget()
        TulaMonthSpendWidget()
        TulaUpcomingWidget()
        TulaQuickActionsWidget()
    }
}

// MARK: - Shared chrome

/// Brand-tinted container background with the decorative "तु" watermark.
/// Lives in the `containerBackground` so it is never part of the content
/// accessibility tree and so the system can drop it in accented/tinted
/// rendering and on the Lock Screen.
private struct TulaWidgetBackground: View {
    var watermarkOpacity: Double = 0.10
    /// Vertical offset of the glyph. The default lifts its head bar above
    /// the top edge (it read as a flat band behind header text in the
    /// medium widgets); the Today widget passes a lower value so the full
    /// "तु", head bar included, is visible.
    var watermarkYOffset: CGFloat = -62

    var body: some View {
        // Overlay (not a ZStack sibling): the 150pt glyph is taller than a
        // small widget, and as a ZStack child it would grow the stack past
        // the widget bounds and shift the tinted fill off-centre.
        Rectangle()
            .fill(Color.tulaBrandFallback.opacity(0.08).gradient)
            .overlay(alignment: .topTrailing) {
                // Lifted far enough that the glyph's horizontal head bar sits
                // above the top edge: at this size, in a small/medium widget,
                // that bar otherwise read as a flat tinted rectangle behind
                // the top-right text.
                Text("तु")
                    .font(.system(size: 150, weight: .bold))
                    .foregroundStyle(Color.tulaBrandFallback.opacity(watermarkOpacity))
                    .fixedSize()
                    .offset(x: 34, y: watermarkYOffset)
                    .accessibilityHidden(true)
            }
            .clipped()
    }
}

/// Category / rule icon on a coloured square. In accented rendering the
/// square would flatten to the same tint as the glyph, so it is replaced by
/// a translucent tile and the glyph alone carries the accent.
private struct CategoryGlyph: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    @ScaledMetric(relativeTo: .caption2) private var side: CGFloat = 20

    let iconKey: String
    let color: Color

    var body: some View {
        if renderingMode == .accented {
            Image(systemName: iconKey)
                .font(.caption2.weight(.semibold))
                .frame(width: side, height: side)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .widgetAccentable()
        } else {
            Image(systemName: iconKey)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(color.contrastingForeground)
                .frame(width: side, height: side)
                .background(color, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
    }
}

/// Slim capsule progress bar.
///
/// Replaces `Gauge(...).gaugeStyle(.linearCapacity)`: in widgets that style
/// renders its label as a body-size line above the bar even with
/// `.labelsHidden()`, and its thick track squeezed every row — together they
/// pushed content past the widget edges. The value is still exposed to
/// VoiceOver at the call sites through `.accessibilityValue`.
private struct WidgetBar: View {
    let value: Double
    var tint: Color = .tulaBrandFallback
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            let fraction = min(max(value, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(tint)
                    // Keep a visible nub for tiny non-zero values.
                    .frame(width: fraction > 0 ? max(geo.size.width * fraction, height) : 0)
                    .widgetAccentable()
            }
        }
        .frame(height: height)
        .accessibilityElement()
    }
}

/// Up/down arrow carrying the colour of a spend delta. The words next to it
/// carry the direction, so the glyph is hidden from VoiceOver.
private struct DeltaArrow: View {
    let isMore: Bool
    var font: Font = .caption2.weight(.bold)

    var body: some View {
        Image(systemName: isMore ? "arrow.up.right" : "arrow.down.right")
            .font(font)
            .foregroundStyle(isMore ? Color.red : Color.green)
            .accessibilityHidden(true)
    }
}

// ═══════════════════════════════════════════════════════════════════
// MARK: - Today Widget
// ═══════════════════════════════════════════════════════════════════

struct TulaTodayWidget: Widget {
    let kind: String = "TulaTodayWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: kind,
            provider: TulaWidgetProvider()
        ) { entry in
            TodayWidgetEntryView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) {
                    TulaWidgetBackground(watermarkOpacity: 0.12, watermarkYOffset: -26)
                }
        }
        .configurationDisplayName("Today")
        .description("Today's spend with trend and month budget pace.")
        .supportedFamilies([
            .systemSmall,
            .accessoryInline,
            .accessoryCircular,
            .accessoryRectangular,
        ])
    }
}

struct TodayWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WidgetSnapshot

    var body: some View {
        switch family {
        case .accessoryInline:      InlineTodayView(snapshot: snapshot)
        case .accessoryCircular:    CircularTodayView(snapshot: snapshot)
        case .accessoryRectangular: RectangularTodayView(snapshot: snapshot)
        default:                    HomeTodayView(snapshot: snapshot)
        }
    }
}

// MARK: - Today: home screen (small)

struct HomeTodayView: View {
    @ScaledMetric(relativeTo: .caption2) private var chartHeight: CGFloat = 26

    let snapshot: WidgetSnapshot

    private var monthProgress: Double {
        guard snapshot.monthlyBudgetCap > 0 else { return 0 }
        return min(snapshot.monthTotal / snapshot.monthlyBudgetCap, 1.0)
    }

    private var isOverMonthBudget: Bool {
        snapshot.monthlyBudgetCap > 0
        && snapshot.monthTotal > snapshot.monthlyBudgetCap
    }

    private var dayChangePercent: Double? {
        guard snapshot.lastMonthSameDayTotal > 0 else { return nil }
        return (snapshot.todayTotal - snapshot.lastMonthSameDayTotal) / snapshot.lastMonthSameDayTotal
    }

    private var isSpendingMoreToday: Bool {
        snapshot.todayTotal > snapshot.lastMonthSameDayTotal
    }

    /// `dailyTotals` is oldest-first and ends on today; pair each with its
    /// date for the wave's weekday labels.
    private var weekDays: [(day: Date, total: Double)] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        let totals = snapshot.dailyTotals
        return totals.enumerated().map { i, total in
            let offset = i - (totals.count - 1)
            return (cal.date(byAdding: .day, value: offset, to: today) ?? today, total)
        }
    }

    private var trendDescription: String {
        let peak = snapshot.dailyTotals.max() ?? 0
        return "Last 7 days. Highest day \(Currency.format(peak, code: snapshot.currencyCode)), today \(Currency.format(snapshot.todayTotal, code: snapshot.currencyCode))."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Today")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Text(Currency.format(snapshot.todayTotal, code: snapshot.currencyCode))
                .font(.title.weight(.semibold))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .accessibilityLabel("Spent today \(Currency.format(snapshot.todayTotal, code: snapshot.currencyCode))")

            Spacer(minLength: 0)

            // Same spend wave as the app's Home hero card, drawn statically
            // (widgets render a snapshot; there's no draw-in animation).
            TulaSpendWave(
                days: weekDays,
                tint: Color.tulaBrandFallback,
                waveHeight: chartHeight,
                animated: false,
                surface: Color(uiColor: .systemBackground),
                inset: 5
            )
            .accessibilityElement()
            .accessibilityLabel("Spending trend")
            .accessibilityValue(trendDescription)

            if let pct = dayChangePercent {
                HStack(spacing: 2) {
                    DeltaArrow(isMore: isSpendingMoreToday)
                    Text("\(formatDirectionalDelta(pct)) than same day last month")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        // The wording grew ("more than" vs "vs") and caption2
                        // is 11pt (was 9pt); 0.7 truncated it in a small widget.
                        .minimumScaleFactor(0.55)
                }
            }

            if snapshot.monthlyBudgetCap > 0 {
                VStack(alignment: .leading, spacing: 2) {
                    WidgetBar(
                        value: monthProgress,
                        tint: isOverMonthBudget ? Color.red : Color.tulaBrandFallback
                    )
                    .accessibilityLabel("Month budget used")
                    .accessibilityValue(percentString(monthProgress))

                    Text("\(Currency.compact(snapshot.monthTotal, code: snapshot.currencyCode)) of \(Currency.compact(snapshot.monthlyBudgetCap, code: snapshot.currencyCode))")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
    }
}

// MARK: - Today: lockscreen inline

struct InlineTodayView: View {
    let snapshot: WidgetSnapshot

    private var budgetTrail: String? {
        guard snapshot.monthlyBudgetCap > 0 else { return nil }
        let pct = max(0, 1 - (snapshot.monthTotal / snapshot.monthlyBudgetCap))
        return "\(Int((pct * 100).rounded()))% left"
    }

    var body: some View {
        Group {
            if let trail = budgetTrail {
                Text("Today \(Currency.format(snapshot.todayTotal, code: snapshot.currencyCode)) · \(trail)")
            } else {
                Text("Today \(Currency.format(snapshot.todayTotal, code: snapshot.currencyCode))")
            }
        }
        .privacySensitive()
    }
}

// MARK: - Today: lockscreen circular

struct CircularTodayView: View {
    let snapshot: WidgetSnapshot

    private var progress: Double {
        guard snapshot.monthlyBudgetCap > 0 else { return 0 }
        return min(snapshot.monthTotal / snapshot.monthlyBudgetCap, 1.0)
    }

    var body: some View {
        Group {
            if snapshot.monthlyBudgetCap > 0 {
                Gauge(value: progress) {
                    Text("Month budget used")
                } currentValueLabel: {
                    Text(percentString(progress))
                        .font(.footnote.weight(.semibold))
                        .monospacedDigit()
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .widgetAccentable()
                .accessibilityLabel("Month budget used")
                .accessibilityValue(percentString(progress))
            } else {
                ZStack {
                    AccessoryWidgetBackground()
                    VStack(spacing: 0) {
                        Text("Today")
                            .font(.caption2.weight(.medium))
                            .opacity(0.7)
                        Text(Currency.compact(snapshot.todayTotal, code: snapshot.currencyCode))
                            .font(.footnote.weight(.semibold))
                            .monospacedDigit()
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)
                            .widgetAccentable()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Spent today \(Currency.format(snapshot.todayTotal, code: snapshot.currencyCode))")
            }
        }
        .privacySensitive()
    }
}

// MARK: - Today: lockscreen rectangular

struct RectangularTodayView: View {
    @ScaledMetric(relativeTo: .caption2) private var sparklineHeight: CGFloat = 14

    let snapshot: WidgetSnapshot

    private var monthProgress: Double {
        guard snapshot.monthlyBudgetCap > 0 else { return 0 }
        return min(snapshot.monthTotal / snapshot.monthlyBudgetCap, 1.0)
    }

    private var trendDescription: String {
        let peak = snapshot.dailyTotals.max() ?? 0
        return "Last 7 days. Highest day \(Currency.format(peak, code: snapshot.currencyCode))."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Today")
                .font(.caption.weight(.medium))
                .opacity(0.8)

            Text(Currency.format(snapshot.todayTotal, code: snapshot.currencyCode))
                .font(.headline)
                .monospacedDigit()
                .widgetAccentable()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityLabel("Spent today \(Currency.format(snapshot.todayTotal, code: snapshot.currencyCode))")

            SparklineView(
                values: snapshot.dailyTotals,
                color: .primary,
                accessibilityDescription: trendDescription
            )
            // Yields height first: the caption/headline/caption2 stack is
            // taller than the old 11/17/9pt one and the rectangular slot
            // is only ~72pt, so a fixed sparkline clipped the budget row.
            .frame(minHeight: 6, maxHeight: sparklineHeight)
            .widgetAccentable()

            if snapshot.monthlyBudgetCap > 0 {
                HStack(spacing: 4) {
                    WidgetBar(value: monthProgress, tint: .primary, height: 4)
                    .accessibilityLabel("Month budget used")
                    .accessibilityValue(percentString(monthProgress))

                    Text(percentString(monthProgress))
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .opacity(0.85)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
    }
}

// ═══════════════════════════════════════════════════════════════════
// MARK: - Category Breakdown Widget (medium)
// ═══════════════════════════════════════════════════════════════════

struct TulaCategoryWidget: Widget {
    let kind: String = "TulaCategoryWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: kind,
            provider: TulaWidgetProvider()
        ) { entry in
            CategoryWidgetView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) {
                    TulaWidgetBackground(watermarkOpacity: 0.10)
                }
        }
        .configurationDisplayName("Spending")
        .description("This month's spending by category.")
        .supportedFamilies([.systemMedium])
    }
}

struct CategoryWidgetView: View {
    let snapshot: WidgetSnapshot

    private var categories: [WidgetSnapshot.CategorySpend] {
        Array(snapshot.categoryBreakdown.prefix(3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Spending")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(Currency.format(snapshot.monthTotal, code: snapshot.currencyCode))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Spending this month \(Currency.format(snapshot.monthTotal, code: snapshot.currencyCode))")

            if categories.isEmpty {
                categoryEmptyView
            } else {
                let maxAmount = categories.first?.amount ?? 1

                Spacer(minLength: 4)

                VStack(spacing: 0) {
                    ForEach(Array(categories.enumerated()), id: \.element.id) { index, cat in
                        CategoryWidgetRow(
                            entry: cat,
                            maxAmount: maxAmount,
                            currencyCode: snapshot.currencyCode
                        )
                        .padding(.vertical, 5)
                        if index < categories.count - 1 {
                            Divider().opacity(0.3)
                        }
                    }
                }

                if snapshot.categoryBreakdown.count > 3 {
                    Spacer(minLength: 2)
                    Text("+\(snapshot.categoryBreakdown.count - 3) more")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
    }

    private var categoryEmptyView: some View {
        VStack(spacing: 4) {
            Text("No expenses yet")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text("Start logging in Tula.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .accessibilityElement(children: .combine)
    }
}

private struct CategoryWidgetRow: View {
    @ScaledMetric(relativeTo: .caption) private var barWidth: CGFloat = 40
    @ScaledMetric(relativeTo: .caption2) private var percentWidth: CGFloat = 30

    let entry: WidgetSnapshot.CategorySpend
    let maxAmount: Double
    let currencyCode: String

    private var color: Color { Color(hex: entry.colorHex) }

    private var barFraction: Double {
        guard maxAmount > 0 else { return 0 }
        return min(max(entry.amount / maxAmount, 0), 1)
    }

    var body: some View {
        HStack(spacing: 8) {
            CategoryGlyph(iconKey: entry.iconKey, color: color)
                .accessibilityHidden(true)

            Text(entry.name)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            WidgetBar(value: barFraction, tint: color)
            .frame(width: barWidth)
            .accessibilityHidden(true)

            Text(percentString(entry.percentage))
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: percentWidth, alignment: .trailing)

            Text(Currency.compact(entry.amount, code: currencyCode))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.name), \(percentString(entry.percentage)), \(Currency.format(entry.amount, code: currencyCode))")
    }
}

// ═══════════════════════════════════════════════════════════════════
// MARK: - Monthly Comparison Widget (small)
// ═══════════════════════════════════════════════════════════════════

struct TulaMonthCompareWidget: Widget {
    let kind: String = "TulaMonthCompareWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: kind,
            provider: TulaWidgetProvider()
        ) { entry in
            MonthCompareWidgetView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) {
                    TulaWidgetBackground(watermarkOpacity: 0.10)
                }
        }
        .configurationDisplayName("Monthly")
        .description("This month vs last month at a glance.")
        .supportedFamilies([.systemSmall])
    }
}

struct MonthCompareWidgetView: View {
    let snapshot: WidgetSnapshot

    private var monthName: String {
        Date.now.formatted(.dateTime.month(.abbreviated))
    }

    private var lastMonthName: String {
        let cal = Calendar.current
        let lastMonth = cal.date(byAdding: .month, value: -1, to: .now) ?? .now
        return lastMonth.formatted(.dateTime.month(.abbreviated))
    }

    private var changePercent: Double? {
        guard snapshot.lastMonthTillDayTotal > 0 else { return nil }
        return (snapshot.monthTotal - snapshot.lastMonthTillDayTotal) / snapshot.lastMonthTillDayTotal
    }

    private var isSpendingMore: Bool {
        snapshot.monthTotal > snapshot.lastMonthTillDayTotal
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(monthName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Spacer(minLength: 4)

            // Hero amount
            Text(Currency.format(snapshot.monthTotal, code: snapshot.currencyCode))
                .font(.system(.title, design: .rounded, weight: .semibold))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .accessibilityLabel("Spent in \(monthName) \(Currency.format(snapshot.monthTotal, code: snapshot.currencyCode))")

            Spacer(minLength: 6)

            // Change indicator
            if let pct = changePercent {
                let dayNumber = Calendar.current.component(.day, from: Date.now)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 3) {
                        DeltaArrow(isMore: isSpendingMore, font: .caption.weight(.bold))
                        Text(formatDirectionalDelta(pct))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                    }

                    Text("than \(Currency.compact(snapshot.lastMonthTillDayTotal, code: snapshot.currencyCode)) by \(lastMonthName) \(dayNumber)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text("No prior month data")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
    }
}

// ═══════════════════════════════════════════════════════════════════
// MARK: - Upcoming Widget (medium)
// ═══════════════════════════════════════════════════════════════════

struct TulaUpcomingWidget: Widget {
    let kind: String = "TulaUpcomingWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: kind,
            provider: TulaWidgetProvider()
        ) { entry in
            UpcomingWidgetView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) {
                    TulaWidgetBackground(watermarkOpacity: 0.10)
                }
        }
        .configurationDisplayName("Upcoming")
        .description("Recurring expenses due soon.")
        .supportedFamilies([.systemMedium])
    }
}

struct UpcomingWidgetView: View {
    let snapshot: WidgetSnapshot

    private var items: [WidgetSnapshot.UpcomingRecurring] {
        Array(snapshot.upcomingRecurrings.prefix(3))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Upcoming")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !snapshot.upcomingRecurrings.isEmpty {
                    Text("\(totalLabel) due")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .accessibilityLabel("Total due \(totalLabel)")
                }
            }
            .accessibilityElement(children: .combine)

            if items.isEmpty {
                VStack(spacing: 4) {
                    Text("Nothing upcoming")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Set up rules in Tula → Recurring.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .accessibilityElement(children: .combine)
            } else {
                // Rows hang from the header rather than floating mid-widget;
                // with only one or two rules the free space goes below.
                Spacer(minLength: 4)
                    .frame(maxHeight: 10)
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        UpcomingWidgetRow(
                            item: item,
                            currencyCode: snapshot.currencyCode
                        )
                        .padding(.vertical, 7)
                        if index < items.count - 1 {
                            Divider().opacity(0.3)
                                .padding(.leading, 28)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
    }

    /// Full figure, not compact: "₹12K" for ₹12,999 understated the bill.
    private var totalLabel: String {
        let total = snapshot.upcomingRecurrings.reduce(0) { $0 + $1.amount }
        return Currency.format(total, code: snapshot.currencyCode)
    }
}

private struct UpcomingWidgetRow: View {
    let item: WidgetSnapshot.UpcomingRecurring
    let currencyCode: String

    private var dueLabel: String {
        let cal = Calendar.current
        let days = cal.dateComponents(
            [.day],
            from: cal.startOfDay(for: .now),
            to: cal.startOfDay(for: item.dueDate)
        ).day ?? 0
        switch days {
        case ..<0:  return "overdue"
        case 0:     return "today"
        case 1:     return "tomorrow"
        case 2...6: return "in \(days) days"
        default:    return item.dueDate.formatted(.dateTime.day().month(.abbreviated))
        }
    }

    private var color: Color { Color(hex: item.colorHex) }
    private var isOverdue: Bool { item.dueDate < Date.now }

    var body: some View {
        HStack(spacing: 8) {
            CategoryGlyph(iconKey: item.iconKey, color: color)

            Text(item.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack(spacing: 2) {
                if isOverdue {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
                Text(dueLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Text(Currency.format(item.amount, code: currencyCode))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.name), \(Currency.format(item.amount, code: currencyCode)), due \(dueLabel)")
    }
}

// ═══════════════════════════════════════════════════════════════════
// MARK: - Quick Actions Widget (small + lockscreen circular)
// ═══════════════════════════════════════════════════════════════════

// `OpenTulaActionIntent` lives in Tula/OpenTulaActionIntent.swift, shared
// with the app target so tapping a tile launches the app and runs there.

struct TulaQuickActionsWidget: Widget {
    let kind: String = "TulaQuickActionsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: kind,
            provider: TulaWidgetProvider()
        ) { entry in
            QuickActionsEntryView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) {
                    // No watermark: it shows through the translucent tiles
                    // and makes their fills look patchy.
                    TulaWidgetBackground(watermarkOpacity: 0)
                }
        }
        .configurationDisplayName("Quick Add")
        .description("Quickly add, scan, or voice-log an expense.")
        .supportedFamilies([
            .systemSmall,
            .accessoryCircular,
        ])
    }
}

struct QuickActionsEntryView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WidgetSnapshot

    var body: some View {
        switch family {
        case .accessoryCircular: LockScreenAddButton()
        default:                 HomeQuickActionsView()
        }
    }
}

// MARK: - Quick Actions: home screen (small)

struct HomeQuickActionsView: View {
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var tileFill: Color {
        renderingMode == .accented
            ? Color.primary.opacity(0.12)
            : Color.tulaBrandFallback.opacity(0.16)
    }

    var body: some View {
        VStack(spacing: 8) {
            Button(intent: OpenTulaActionIntent(action: "scan")) {
                HStack(spacing: 8) {
                    Image(systemName: "text.viewfinder")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Color.tulaBrandFallback)
                        .widgetAccentable()
                    Text("Scan")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(tileFill)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Scan receipt")

            HStack(spacing: 8) {
                Button(intent: OpenTulaActionIntent(action: "add")) {
                    QuickActionTileLabel(title: "Add", systemImage: "plus")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(tileFill)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add expense")

                Button(intent: OpenTulaActionIntent(action: "voice")) {
                    QuickActionTileLabel(title: "Voice", systemImage: "mic.fill")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(tileFill)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Voice log")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Icon over a short caption, so the Add and Voice tiles read as clearly
/// as the labelled Scan tile.
private struct QuickActionTileLabel: View {
    let title: String
    let systemImage: String

    /// Fixed icon box so "+" and the taller mic glyph put their captions
    /// on the same baseline.
    @ScaledMetric(relativeTo: .title3) private var iconHeight: CGFloat = 24

    var body: some View {
        VStack(spacing: 2) {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .widgetAccentable()
                .frame(height: iconHeight)
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}

// MARK: - Quick Actions: lockscreen circular

struct LockScreenAddButton: View {
    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            Image(systemName: "plus.circle.fill")
                .font(.title.weight(.medium))
                .widgetAccentable()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Add expense")
        .accessibilityAddTraits(.isButton)
        .widgetURL(URL(string: "tula://add"))
    }
}

// ═══════════════════════════════════════════════════════════════════
// MARK: - Month Spend Widget (medium)
// ═══════════════════════════════════════════════════════════════════

struct TulaMonthSpendWidget: Widget {
    let kind: String = "TulaMonthSpendWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(
            kind: kind,
            provider: TulaWidgetProvider()
        ) { entry in
            MonthSpendWidgetView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) {
                    TulaWidgetBackground(watermarkOpacity: 0.08)
                }
        }
        .configurationDisplayName("Month Overview")
        .description("Monthly spend, budget progress, and top categories.")
        .supportedFamilies([.systemMedium])
    }
}

struct MonthSpendWidgetView: View {
    @ScaledMetric(relativeTo: .caption2) private var legendDot: CGFloat = 6

    let snapshot: WidgetSnapshot

    private var hasBudget: Bool { snapshot.monthlyBudgetCap > 0 }

    private var budgetProgress: Double {
        guard hasBudget else { return 0 }
        return min(snapshot.monthTotal / snapshot.monthlyBudgetCap, 1.0)
    }

    private var isOverBudget: Bool {
        hasBudget && snapshot.monthTotal > snapshot.monthlyBudgetCap
    }

    private var remaining: Double {
        max(snapshot.monthlyBudgetCap - snapshot.monthTotal, 0)
    }

    private var topCategories: [WidgetSnapshot.CategorySpend] {
        Array(snapshot.categoryBreakdown.prefix(3))
    }

    private var monthName: String {
        Date.now.formatted(.dateTime.month(.wide))
    }

    private var dayOfMonth: Int {
        Calendar.current.component(.day, from: .now)
    }

    private var daysInMonth: Int {
        Calendar.current.range(of: .day, in: .month, for: .now)?.count ?? 30
    }

    private var dailyAverage: Double {
        guard dayOfMonth > 0 else { return 0 }
        return snapshot.monthTotal / Double(dayOfMonth)
    }

    private var projectedTotal: Double {
        guard dayOfMonth > 0 else { return snapshot.monthTotal }
        return snapshot.monthTotal / Double(dayOfMonth) * Double(daysInMonth)
    }

    private var hasLastMonthData: Bool {
        snapshot.lastMonthTillDayTotal > 0
    }

    /// The ring's slices are category shares, so its centre names the
    /// biggest one. Budget use already has its own bar on the left; showing
    /// it here too made the donut read as a budget gauge.
    private var donutCenterLabel: (String, String)? {
        if let top = snapshot.categoryBreakdown.first {
            return (percentString(top.percentage), top.name)
        } else if hasLastMonthData {
            return ("~\(Currency.compact(projectedTotal, code: snapshot.currencyCode))", "month end")
        } else {
            return nil
        }
    }

    private var monthChangePercent: Double? {
        guard snapshot.lastMonthTillDayTotal > 0 else { return nil }
        return (snapshot.monthTotal - snapshot.lastMonthTillDayTotal) / snapshot.lastMonthTillDayTotal
    }

    private var isSpendingMore: Bool {
        snapshot.monthTotal > snapshot.lastMonthTillDayTotal
    }

    private var lastMonthName: String {
        let cal = Calendar.current
        let lastMonth = cal.date(byAdding: .month, value: -1, to: .now) ?? .now
        return lastMonth.formatted(.dateTime.month(.abbreviated))
    }

    private var donutDescription: String {
        var parts = topCategories.map { "\($0.name) \(percentString($0.percentage))" }
        if let label = donutCenterLabel {
            parts.insert("\(label.0) \(label.1)", at: 0)
        }
        return "Top categories. " + parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Spent in \(monthName)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Text(Currency.format(snapshot.monthTotal, code: snapshot.currencyCode))
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .padding(.top, 2)
                        .accessibilityLabel("Spent in \(monthName) \(Currency.format(snapshot.monthTotal, code: snapshot.currencyCode))")

                    Spacer(minLength: 4)

                    if hasBudget {
                        VStack(alignment: .leading, spacing: 3) {
                            WidgetBar(
                                value: budgetProgress,
                                tint: isOverBudget ? Color.red : Color.tulaBrandFallback
                            )
                            .accessibilityLabel("Month budget used")
                            .accessibilityValue(percentString(budgetProgress))

                            if isOverBudget {
                                HStack(spacing: 3) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                        .accessibilityHidden(true)
                                    Text("Over by \(Currency.compact(snapshot.monthTotal - snapshot.monthlyBudgetCap, code: snapshot.currencyCode))")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.primary)
                                }
                            } else {
                                Text("\(Currency.compact(remaining, code: snapshot.currencyCode)) left of \(Currency.compact(snapshot.monthlyBudgetCap, code: snapshot.currencyCode))")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else if let pct = monthChangePercent {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 4) {
                                DeltaArrow(isMore: isSpendingMore)
                                Text("\(formatDirectionalDelta(pct)) than \(lastMonthName)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            }

                            Text("\(Currency.compact(snapshot.lastMonthTillDayTotal, code: snapshot.currencyCode)) by day \(dayOfMonth) last month")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(Currency.compact(dailyAverage, code: snapshot.currencyCode))/day avg")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)

                            Text("\(daysInMonth - dayOfMonth) days left in \(monthName.prefix(3))")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }

                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !topCategories.isEmpty {
                    DonutChartView(
                        categories: topCategories,
                        centerLabel: donutCenterLabel
                    )
                    .frame(width: 100, height: 100)
                    .padding(.leading, 4)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(donutDescription)
                }
            }

            // Bottom: horizontal category legend
            if !topCategories.isEmpty {
                HStack(spacing: 0) {
                    ForEach(Array(topCategories.enumerated()), id: \.element.id) { index, cat in
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color(hex: cat.colorHex))
                                .frame(width: legendDot, height: legendDot)
                                .widgetAccentable()
                                .accessibilityHidden(true)
                            Text(cat.name)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(percentString(cat.percentage))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                        if index < topCategories.count - 1 {
                            Spacer(minLength: 0)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
    }
}

// MARK: - Donut Chart

/// SectorMark-based donut chart matching the style used in BudgetsView.
private struct DonutChartView: View {
    let categories: [WidgetSnapshot.CategorySpend]
    let centerLabel: (String, String)?

    private struct Slice: Identifiable {
        /// Stable across renders: the category id, or a fixed key for the
        /// "everything else" remainder slice. A fresh `UUID()` per render
        /// would make Charts tear down and re-create every sector.
        let id: String
        let amount: Double
        let color: Color
    }

    private var slices: [Slice] {
        var result = categories.map {
            Slice(id: $0.id.uuidString, amount: $0.percentage, color: Color(hex: $0.colorHex))
        }
        let used = categories.reduce(0.0) { $0 + $1.percentage }
        let rest = max(0, 1.0 - used)
        if rest > 0.01 {
            result.append(Slice(id: "rest", amount: rest, color: Color.gray.opacity(0.18)))
        }
        if result.isEmpty {
            result.append(Slice(id: "empty", amount: 1, color: Color.gray.opacity(0.18)))
        }
        return result
    }

    var body: some View {
        ZStack {
            Chart(slices) { slice in
                SectorMark(
                    angle:        .value("Amount", slice.amount),
                    innerRadius:  .ratio(0.70),
                    angularInset: 1.5
                )
                .foregroundStyle(slice.color)
                .cornerRadius(3)
            }
            .chartLegend(.hidden)

            if let label = centerLabel {
                VStack(spacing: 1) {
                    Text(label.1)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(label.0)
                        .font(.system(.callout, design: .rounded, weight: .bold))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                }
            }
        }
    }
}

// ═══════════════════════════════════════════════════════════════════
// MARK: - Sparkline
// ═══════════════════════════════════════════════════════════════════

struct SparklineView: View {
    let values: [Double]
    let color: Color
    /// One-sentence summary read by VoiceOver in place of the raw paths.
    var accessibilityDescription: String = "Last 7 days spending trend"

    var body: some View {
        GeometryReader { geo in
            let maxValue = values.max() ?? 0
            let safeMax = maxValue > 0 ? maxValue : 1
            let normalized = values.map { $0 / safeMax }
            let stepX = values.count > 1
            ? geo.size.width / CGFloat(values.count - 1)
            : 0

            ZStack {
                Path { path in
                    guard !values.isEmpty else { return }
                    for (i, v) in normalized.enumerated() {
                        let x = CGFloat(i) * stepX
                        let y = geo.size.height * (1 - CGFloat(v))
                        if i == 0 {
                            path.move(to: CGPoint(x: x, y: geo.size.height))
                            path.addLine(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                    path.addLine(to: CGPoint(
                        x: CGFloat(values.count - 1) * stepX,
                        y: geo.size.height
                    ))
                    path.closeSubpath()
                }
                .fill(color.opacity(0.18))

                Path { path in
                    guard !values.isEmpty else { return }
                    for (i, v) in normalized.enumerated() {
                        let x = CGFloat(i) * stepX
                        let y = geo.size.height * (1 - CGFloat(v))
                        if i == 0 {
                            path.move(to: CGPoint(x: x, y: y))
                        } else {
                            path.addLine(to: CGPoint(x: x, y: y))
                        }
                    }
                }
                .stroke(color, style: StrokeStyle(
                    lineWidth: 1.5,
                    lineCap: .round,
                    lineJoin: .round
                ))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityDescription)
    }
}
