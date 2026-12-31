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
//   • The decorative mark watermark lives in the container background and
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
            monthDailyTotals: {
                let pattern: [Double] = [620, 1_450, 300, 980, 2_100, 450, 760]
                let today = Calendar.current.component(.day, from: .now)
                return (0..<today).map { pattern[$0 % pattern.count] }
            }(),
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
    /// over. The stored snapshot may be from an earlier day (the reload at
    /// midnight, or a day without opening Tula), so both entries are rolled
    /// forward to their own date. Data changes are pushed by the app via
    /// `reloadAllTimelines()`, so there is no need to burn the reload budget
    /// on quarter-hour entries.
    func getTimeline(
        in context: Context,
        completion: @escaping (Timeline<TulaWidgetEntry>) -> Void
    ) {
        let snapshot = WidgetStorage.read()
        let now = Date.now
        let cal = Calendar.current

        var entries: [TulaWidgetEntry] = [
            TulaWidgetEntry(date: now, snapshot: snapshot.asOf(now, calendar: cal))
        ]

        let nextMidnight = cal.nextDate(
            after: now,
            matching: DateComponents(hour: 0, minute: 0),
            matchingPolicy: .nextTime
        ) ?? cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now

        entries.append(TulaWidgetEntry(date: nextMidnight, snapshot: snapshot.asOf(nextMidnight, calendar: cal)))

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
    /// The widgets use the app's type (Manrope, Instrument Serif), bundled here too.
    init() { TulaType.register() }

    var body: some Widget {
        TulaTodayWidget()
        TulaCategoryWidget()
        TulaMonthSpendWidget()
        TulaUpcomingWidget()
        TulaQuickActionsWidget()
    }
}

// MARK: - Shared chrome

/// Brand-tinted container background with the decorative mark watermark.
/// Lives in the `containerBackground` so it is never part of the content
/// accessibility tree and so the system can drop it in accented/tinted
/// rendering and on the Lock Screen.
private struct TulaWidgetBackground: View {
    var watermarkOpacity: Double = 0.06
    /// Vertical offset of the mark. The default lifts it partly above the
    /// top edge so it stays clear of header text; the Today widget passes a
    /// lower value so more of the mark shows.
    var watermarkYOffset: CGFloat = -40

    var body: some View {
        // Overlay (not a ZStack sibling): the mark is large next to a small
        // widget, and as a ZStack child it would grow the stack past the
        // widget bounds and shift the tinted fill off-centre.
        Rectangle()
            .fill(Color.tulaBrandFallback.opacity(0.08).gradient)
            .overlay(alignment: .topTrailing) {
                Image("TulaMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 150)
                    .foregroundStyle(Color.tulaBrandFallback.opacity(watermarkOpacity))
                    .offset(x: 40, y: watermarkYOffset)
                    .accessibilityHidden(true)
            }
            .clipped()
    }
}

/// Category / rule icon on a tinted circle. In accented rendering the
/// tint would flatten to the same tint as the glyph, so it is replaced by
/// a translucent tile and the glyph alone carries the accent.
private struct CategoryGlyph: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    @ScaledMetric(relativeTo: .caption2) private var baseSide: CGFloat = 20

    let iconKey: String
    let color: Color
    var scale: CGFloat = 1

    private var side: CGFloat { baseSide * scale }

    var body: some View {
        if renderingMode == .accented {
            Image(systemName: iconKey)
                .font(.tula(.caption2, weight: .semibold))
                .frame(width: side, height: side)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .widgetAccentable()
        } else {
            // As in the app's lists: the glyph in the category's colour on a soft tint of it.
            Image(systemName: iconKey)
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: side, height: side)
                .background(color.opacity(0.16), in: Circle())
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
                    TulaWidgetBackground(watermarkOpacity: 0.07, watermarkYOffset: -10)
                }
        }
        .configurationDisplayName("Today")
        .description("Today's spend and the week's trend.")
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
    @ScaledMetric(relativeTo: .caption2) private var chartHeight: CGFloat = 40

    let snapshot: WidgetSnapshot

    private var dayChange: Double? {
        guard snapshot.lastMonthSameDayTotal > 0 else { return nil }
        return (snapshot.todayTotal - snapshot.lastMonthSameDayTotal) / snapshot.lastMonthSameDayTotal
    }

    private var sameDayLastMonth: String {
        let date = Calendar.current.date(byAdding: .month, value: -1, to: .now) ?? .now
        return date.formatted(.dateTime.day().month(.abbreviated))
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

    private var weekAverage: Double {
        snapshot.dailyTotals.isEmpty ? 0 : snapshot.dailyTotals.reduce(0, +) / Double(snapshot.dailyTotals.count)
    }

    private var trendDescription: String {
        let code = snapshot.currencyCode
        return "Last 7 days, averaging \(Currency.format(weekAverage, code: code)) a day. Today \(Currency.format(snapshot.todayTotal, code: code))."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Today")
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(.secondary)

            Text(Currency.format(snapshot.todayTotal, code: snapshot.currencyCode))
                .font(.tula(.title, weight: .bold))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .foregroundStyle(.primary)
                .monospacedDigit()
                .widgetAccentable()
                .accessibilityLabel("Spent today \(Currency.format(snapshot.todayTotal, code: snapshot.currencyCode))")

            if let dayChange {
                ChangeBadge(change: dayChange, label: "vs \(sameDayLastMonth)")
                    .accessibilityLabel("\(formatDirectionalDelta(dayChange)) than \(sameDayLastMonth)")
                    .padding(.top, 3)
            }

            Spacer(minLength: 4)

            TulaSpendWave(
                days: weekDays,
                tint: Color.tulaBrandFallback,
                waveHeight: chartHeight,
                animated: false,
                surface: Color(uiColor: .systemBackground),
                inset: 7,
                sizedBeads: true,
                referenceTotal: weekAverage,
                compactLabels: true
            )
            .widgetAccentable()
            .accessibilityElement()
            .accessibilityLabel("Spending trend")
            .accessibilityValue(trendDescription)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
    }
}

/// "↗ 18% vs 22 Nov" pill: red when spending more, green when less.
private struct ChangeBadge: View {
    let change: Double
    let label: String

    var body: some View {
        let tint = change > 0 ? Color.red : Color.green
        HStack(spacing: 2) {
            DeltaArrow(isMore: change > 0)
            Text("\(formatDeltaLabel(change)) \(label)")
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(tint)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(tint.opacity(0.12), in: Capsule())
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
                        .font(.tula(.footnote, weight: .semibold))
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
                            .font(.tula(.caption2, weight: .medium))
                            .opacity(0.7)
                        Text(Currency.compact(snapshot.todayTotal, code: snapshot.currencyCode))
                            .font(.tula(.footnote, weight: .semibold))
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
                .font(.tula(.caption, weight: .medium))
                .opacity(0.8)

            Text(Currency.format(snapshot.todayTotal, code: snapshot.currencyCode))
                .font(.tula(.headline))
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
                        .font(.tula(.caption2, weight: .medium))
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
        .description("This month's spend, how it compares, and where it went.")
        .supportedFamilies([.systemMedium])
    }
}

struct CategoryWidgetView: View {
    let snapshot: WidgetSnapshot

    private var categories: [WidgetSnapshot.CategorySpend] {
        Array(snapshot.categoryBreakdown.prefix(3))
    }

    private var monthName: String { Date.now.formatted(.dateTime.month(.wide)) }

    /// Month to date against last month to the same day.
    private var change: Double? {
        guard snapshot.lastMonthTillDayTotal > 0 else { return nil }
        return (snapshot.monthTotal - snapshot.lastMonthTillDayTotal) / snapshot.lastMonthTillDayTotal
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Spent in \(monthName)")
                        .font(.tula(.caption, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text(Currency.format(snapshot.monthTotal, code: snapshot.currencyCode))
                        .font(.tula(.title3, weight: .bold))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .widgetAccentable()
                }
                Spacer(minLength: 8)
                if let change {
                    HStack(spacing: 2) {
                        DeltaArrow(isMore: change > 0)
                        Text(percentString(abs(change)))
                            .font(.tula(.caption2, weight: .semibold))
                            .foregroundStyle(change > 0 ? Color.red : Color.green)
                            .monospacedDigit()
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background((change > 0 ? Color.red : Color.green).opacity(0.12), in: Capsule())
                    .accessibilityLabel("\(percentString(abs(change))) \(change > 0 ? "more" : "less") than last month so far")
                }
            }
            .accessibilityElement(children: .combine)

            if categories.isEmpty {
                categoryEmptyView
            } else {
                SpendingSplitBar(categories: Array(snapshot.categoryBreakdown.prefix(5)))
                    .accessibilityHidden(true)

                VStack(spacing: 6) {
                    ForEach(categories) { cat in
                        HStack(spacing: 7) {
                            Circle()
                                .fill(Color(hex: cat.colorHex))
                                .frame(width: 7, height: 7)
                                .widgetAccentable()
                            Text(cat.name)
                                .font(.tula(.caption, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(percentString(cat.percentage))
                                .font(.tula(.caption2, weight: .medium))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            Text(Currency.compact(cat.amount, code: snapshot.currencyCode))
                                .font(.tula(.caption, weight: .semibold))
                                .foregroundStyle(.primary)
                                .monospacedDigit()
                                .frame(minWidth: 44, alignment: .trailing)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(cat.name), \(percentString(cat.percentage)), \(Currency.format(cat.amount, code: snapshot.currencyCode))")
                    }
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
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(.primary)
            Text("Start logging in Tula.")
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .accessibilityElement(children: .combine)
    }
}

/// The month as one bar: each top category its share, the rest in grey.
private struct SpendingSplitBar: View {
    let categories: [WidgetSnapshot.CategorySpend]

    var body: some View {
        GeometryReader { geo in
            let gap: CGFloat = 2
            let shares = categories.map { max($0.percentage, 0) }
            let rest = max(1 - shares.reduce(0, +), 0)
            let parts = shares.count + (rest > 0.005 ? 1 : 0)
            let usable = geo.size.width - gap * CGFloat(max(parts - 1, 0))
            HStack(spacing: gap) {
                ForEach(categories) { cat in
                    Capsule()
                        .fill(Color(hex: cat.colorHex))
                        .frame(width: max(usable * CGFloat(max(cat.percentage, 0)), 3))
                }
                if rest > 0.005 {
                    Capsule().fill(Color.secondary.opacity(0.2))
                }
            }
            .widgetAccentable()
        }
        .frame(height: 8)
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
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            WidgetBar(value: barFraction, tint: color)
            .frame(width: barWidth)
            .accessibilityHidden(true)

            Text(percentString(entry.percentage))
                .font(.tula(.caption2, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(width: percentWidth, alignment: .trailing)

            Text(Currency.compact(entry.amount, code: currencyCode))
                .font(.tula(.caption, weight: .semibold))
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
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(.secondary)

            Spacer(minLength: 4)

            // Hero amount
            Text(Currency.format(snapshot.monthTotal, code: snapshot.currencyCode))
                .font(.tulaSystem(.title, design: .rounded, weight: .semibold))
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
                            .font(.tula(.footnote, weight: .semibold))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                    }

                    Text("than \(Currency.compact(snapshot.lastMonthTillDayTotal, code: snapshot.currencyCode)) by \(lastMonthName) \(dayNumber)")
                        .font(.tula(.caption2, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .accessibilityElement(children: .combine)
            } else {
                Text("No prior month data")
                    .font(.tula(.caption2))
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
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !snapshot.upcomingRecurrings.isEmpty {
                    Text("\(totalLabel) due")
                        .font(.tula(.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .accessibilityLabel("Total due \(totalLabel)")
                }
            }
            .accessibilityElement(children: .combine)

            if items.isEmpty {
                VStack(spacing: 4) {
                    Text("Nothing upcoming")
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("Set up rules in Tula → Recurring.")
                        .font(.tula(.caption))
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
        guard total > 0 else { return "" }
        let varies = snapshot.upcomingRecurrings.contains { $0.amount <= 0 }
        return Currency.format(total, code: snapshot.currencyCode) + (varies ? "+" : "")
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
    /// Due by tomorrow: worth logging from the widget.
    private var isDueSoon: Bool {
        let cal = Calendar.current
        let tomorrow = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: .now)) ?? .now
        return cal.startOfDay(for: item.dueDate) <= tomorrow
    }

    var body: some View {
        HStack(spacing: 8) {
            CategoryGlyph(iconKey: item.iconKey, color: color)

            Text(item.name)
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            HStack(spacing: 2) {
                if isOverdue {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.tula(.caption2))
                        .foregroundStyle(.red)
                }
                Text(dueLabel)
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Text(amountLabel)
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(varies ? .secondary : .primary)
                .monospacedDigit()

            if isDueSoon {
                if varies {
                    Link(destination: RecurringAmountRouter.url(ruleID: item.id, due: item.dueDate)) { action("plus") }
                        .widgetAccentable()
                        .accessibilityLabel("Enter the amount for \(item.name)")
                } else {
                    Button(intent: LogRecurringIntent(ruleID: item.id, dueDate: item.dueDate)) { action("checkmark") }
                        .buttonStyle(.plain)
                        .widgetAccentable()
                        .accessibilityLabel("Mark \(item.name) paid")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.name), \(varies ? "amount varies" : amountLabel), due \(dueLabel)")
    }

    private var varies: Bool { item.amount <= 0 }
    private var amountLabel: String { varies ? "Varies" : Currency.format(item.amount, code: currencyCode) }

    private func action(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.tula(.caption2, weight: .bold))
            .foregroundStyle(Color.tulaBrandFallback)
            .frame(width: 24, height: 24)
            .background(Color.tulaBrandFallback.opacity(0.14), in: Circle())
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
                        .font(.tula(.title2, weight: .semibold))
                        .foregroundStyle(Color.tulaBrandFallback)
                        .widgetAccentable()
                    Text("Scan")
                        .font(.tula(.callout, weight: .semibold))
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
                .font(.tula(.title3, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .widgetAccentable()
                .frame(height: iconHeight)
            Text(title)
                .font(.tula(.caption2, weight: .semibold))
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
                .font(.tula(.title, weight: .medium))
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
            MonthSpendEntryView(snapshot: entry.snapshot)
                .containerBackground(for: .widget) {
                    TulaWidgetBackground(watermarkOpacity: 0.06)
                }
        }
        .configurationDisplayName("Month Overview")
        .description("This month's spend against your budget and last month.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

/// Small: this month against last (the former Monthly widget). Medium: spend,
/// budget and top categories. Large: the medium card, the week and every top category.
struct MonthSpendEntryView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WidgetSnapshot

    var body: some View {
        switch family {
        case .systemSmall: MonthCompareWidgetView(snapshot: snapshot)
        case .systemLarge: MonthOverviewLargeView(snapshot: snapshot)
        default: MonthSpendWidgetView(snapshot: snapshot)
        }
    }
}

struct MonthOverviewLargeView: View {
    let snapshot: WidgetSnapshot

    private var categories: [WidgetSnapshot.CategorySpend] { Array(snapshot.categoryBreakdown.prefix(5)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            MonthSpendWidgetView(snapshot: snapshot, showsCategories: false)
                .frame(height: 140)

            if !categories.isEmpty {
                let maxAmount = categories.first?.amount ?? 1
                VStack(spacing: 0) {
                    ForEach(Array(categories.enumerated()), id: \.element.id) { index, cat in
                        CategoryWidgetRow(entry: cat, maxAmount: maxAmount, currencyCode: snapshot.currencyCode)
                            .padding(.vertical, 5)
                        if index < categories.count - 1 { Divider().opacity(0.3) }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .privacySensitive()
    }
}

/// Medium: the month's total and top categories beside a calendar of daily spend.
struct MonthSpendWidgetView: View {
    let snapshot: WidgetSnapshot
    /// The large widget lists categories under this card, so it hides them here.
    var showsCategories = true

    private var spent: Double { snapshot.monthTotal }
    private var monthName: String { Date.now.formatted(.dateTime.month(.wide)) }
    private var categories: [WidgetSnapshot.CategorySpend] { Array(snapshot.categoryBreakdown.prefix(3)) }

    private var change: Double? {
        guard snapshot.lastMonthTillDayTotal > 0 else { return nil }
        return (spent - snapshot.lastMonthTillDayTotal) / snapshot.lastMonthTillDayTotal
    }

    private var lastMonthShort: String {
        let last = Calendar.current.date(byAdding: .month, value: -1, to: .now) ?? .now
        return last.formatted(.dateTime.month(.abbreviated))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text(monthName)
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)

                // Whole rupees: paise don't help at a glance.
                Text(Currency.format(spent.rounded(), code: snapshot.currencyCode))
                    .font(.tulaSystem(size: 24, weight: .bold, design: .rounded))
                    .tracking(-0.5)
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .widgetAccentable()

                if let change {
                    ChangeBadge(change: change, label: "vs \(lastMonthShort)")
                        .accessibilityLabel("\(formatDirectionalDelta(change)) than \(lastMonthShort) so far")
                        .padding(.top, 3)
                }

                if showsCategories && !categories.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(categories) { cat in
                            MonthCategoryLine(entry: cat, currencyCode: snapshot.currencyCode)
                        }
                    }
                    .padding(.top, 8)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            MonthDotCalendar(totals: snapshot.monthDailyTotals)
                .frame(width: 140)
                .frame(maxHeight: .infinity)
        }
        .privacySensitive()
    }
}

/// One top category: icon, name, amount.
private struct MonthCategoryLine: View {
    let entry: WidgetSnapshot.CategorySpend
    let currencyCode: String

    var body: some View {
        HStack(spacing: 6) {
            CategoryGlyph(iconKey: entry.iconKey, color: Color(hex: entry.colorHex), scale: 0.8)
            Text(entry.name)
                .font(.tula(.caption2, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(Currency.compact(entry.amount, code: currencyCode))
                .font(.tula(.caption2, weight: .bold))
                .foregroundStyle(.primary)
                .monospacedDigit()
        }
    }
}

/// The current month as a grid of dots, one per day. A dot's size and depth
/// follow that day's spend against the month's biggest day; days still to
/// come are empty rings and today is circled.
private struct MonthDotCalendar: View {
    let totals: [Double]

    private let calendar = Calendar.current

    private var monthStart: Date { calendar.dateInterval(of: .month, for: .now)?.start ?? .now }
    private var daysInMonth: Int { calendar.range(of: .day, in: .month, for: .now)?.count ?? 30 }
    private var today: Int { calendar.component(.day, from: .now) }

    /// Blank cells before the 1st, following the locale's first weekday.
    private var leading: Int {
        (calendar.component(.weekday, from: monthStart) - calendar.firstWeekday + 7) % 7
    }

    private var weekdaySymbols: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    /// Day numbers laid out in weeks; `nil` pads the first and last week.
    private var weeks: [[Int?]] {
        let cells: [Int?] = Array(repeating: nil, count: leading) + (1...daysInMonth).map { $0 }
        let padded = cells + Array(repeating: nil, count: (7 - cells.count % 7) % 7)
        return stride(from: 0, to: padded.count, by: 7).map { Array(padded[$0..<$0 + 7]) }
    }

    var body: some View {
        let rows = weeks
        let peak = max(totals.max() ?? 0, 1)
        VStack(spacing: 3) {
            HStack(spacing: 0) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.tula(.caption2, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            GeometryReader { geo in
                let cellW = geo.size.width / 7
                let cellH = geo.size.height / CGFloat(rows.count)
                let full = max(min(cellW, cellH) - 3, 6)
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, week in
                        HStack(spacing: 0) {
                            ForEach(Array(week.enumerated()), id: \.offset) { _, day in
                                dot(day, peak: peak, full: full)
                                    .frame(width: cellW, height: cellH)
                            }
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Spending by day this month")
    }

    @ViewBuilder
    private func dot(_ day: Int?, peak: Double, full: CGFloat) -> some View {
        let brand = Color.tulaBrandFallback
        if let day {
            if day > today {
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1)
                    .frame(width: full * 0.4, height: full * 0.4)
            } else {
                let amount = totals.indices.contains(day - 1) ? totals[day - 1] : 0
                let share = amount / peak
                // Area, not width, tracks spend, so a day twice as big doesn't look four times as big.
                let side = amount > 0 ? full * (0.4 + 0.6 * sqrt(share)) : full * 0.3
                Circle()
                    .fill(brand.opacity(amount > 0 ? 0.35 + 0.65 * share : 0.15))
                    .frame(width: side, height: side)
                    .widgetAccentable()
                    .overlay {
                        if day == today {
                            Circle()
                                .strokeBorder(brand, lineWidth: 1.5)
                                .frame(width: full + 1, height: full + 1)
                        }
                    }
            }
        } else {
            Color.clear
        }
    }
}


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
