import WidgetKit
import SwiftUI

// MARK: - Timeline

struct TodaySpendEntry: TimelineEntry {
    let date: Date
    let snapshot: WatchSnapshot

    /// Sample numbers for the complication picker and redacted placeholder.
    static let sample = TodaySpendEntry(
        date: .now,
        snapshot: WatchSnapshot(
            currencyCode: "INR",
            todayTotal: 1_240,
            monthTotal: 18_650,
            dailyTotals: [900, 450, 1_600, 300, 1_100, 720, 1_240],
            todayExpenses: [],
            categories: [],
            accounts: [],
            defaultAccountID: nil,
            processedRequestIDs: [],
            generatedAt: .now
        )
    )
}

/// Reads the snapshot the watch app wrote to the App Group. Two entries:
/// now, and midnight with today's figures zeroed so the face doesn't show
/// yesterday's total after the day rolls over before the phone syncs.
struct TodaySpendProvider: TimelineProvider {

    func placeholder(in context: Context) -> TodaySpendEntry {
        .sample
    }

    func getSnapshot(in context: Context, completion: @escaping (TodaySpendEntry) -> Void) {
        if context.isPreview {
            completion(.sample)
        } else {
            completion(TodaySpendEntry(date: .now, snapshot: WatchSharedStorage.read()))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TodaySpendEntry>) -> Void) {
        let now = Date.now
        let snapshot = WatchSharedStorage.read()
        var entries = [TodaySpendEntry(date: now, snapshot: snapshot)]

        let calendar = Calendar.current
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) {
            var rolled = snapshot
            rolled.todayTotal = 0
            rolled.todayExpenses = []
            if rolled.dailyTotals.count == 7 {
                rolled.dailyTotals.removeFirst()
                rolled.dailyTotals.append(0)
            }
            // A new month starts at zero too.
            if !calendar.isDate(tomorrow, equalTo: now, toGranularity: .month) {
                rolled.monthTotal = 0
            }
            entries.append(TodaySpendEntry(date: tomorrow, snapshot: rolled))
        }

        completion(Timeline(entries: entries, policy: .atEnd))
    }
}

// MARK: - Formatting

/// Compact amount for the tiny faces. `Currency.compact` truncates to the
/// nearest thousand ("₹1,999" → "₹1K"), which misreads on a watch face, so
/// below 10K we keep one decimal ("₹1.2K", "₹2K", "₹250") and only hand
/// off to `Currency.compact` for lakh / crore / million figures.
private func compactAmount(_ amount: Double, code: String) -> String {
    if PrivacyDisplay.shared.hideNumbers { return PrivacyDisplay.masked(code: code) }
    guard Swift.abs(amount) < 10_000 else {
        return Currency.compact(amount, code: code)
    }
    // en_US so the thousands suffix is always "K" (en_IN would emit "T").
    let number = amount.formatted(
        .number
            .notation(.compactName)
            .precision(.fractionLength(0...1))
            .locale(Locale(identifier: "en_US"))
    )
    return Currency.symbol(for: code) + number
}

/// SF Symbol for the user's currency; a neutral card glyph for currencies
/// that have no dedicated symbol.
private func currencyGlyph(for code: String) -> String {
    switch code {
    case "INR": return "indianrupeesign.circle.fill"
    case "USD", "AUD", "CAD", "SGD": return "dollarsign.circle.fill"
    case "EUR": return "eurosign.circle.fill"
    case "GBP": return "sterlingsign.circle.fill"
    case "JPY": return "yensign.circle.fill"
    default:    return "creditcard.circle.fill"
    }
}

// MARK: - Views

struct TodaySpendComplicationView: View {
    @Environment(\.widgetFamily) private var family

    let entry: TodaySpendEntry

    private var snapshot: WatchSnapshot { entry.snapshot }
    private var code: String { snapshot.currencyCode }

    var body: some View {
        switch family {
        case .accessoryCircular:
            circular
        case .accessoryCorner:
            corner
        case .accessoryInline:
            inline
        default:
            rectangular
        }
    }

    private var compactToday: String {
        compactAmount(snapshot.todayTotal, code: code)
    }

    private var todayLabel: String {
        "Spent today \(Currency.format(snapshot.todayTotal, code: code))"
    }

    private var monthLabel: String {
        "\(Currency.format(snapshot.monthTotal, code: code)) this month"
    }

    /// One glanceable number. The face already says what the complication
    /// is in the picker; an icon and a caption just shrink the figure.
    private var circular: some View {
        ZStack {
            AccessoryWidgetBackground()
            Text(compactToday)
                .font(.system(.body, design: .rounded, weight: .bold))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .widgetAccentable()
                .padding(4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(todayLabel)
        .privacySensitive()
    }

    private var corner: some View {
        Text(compactToday)
            .font(.system(.body, design: .rounded, weight: .bold))
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .widgetAccentable()
            .widgetLabel {
                Text("Today · \(compactAmount(snapshot.monthTotal, code: code)) mo")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(todayLabel). \(monthLabel)")
            .privacySensitive()
    }

    private var inline: some View {
        Label {
            Text("\(Currency.format(snapshot.todayTotal, code: code)) today")
        } icon: {
            Image(systemName: currencyGlyph(for: code))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(todayLabel)
        .privacySensitive()
    }

    private var rectangular: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Tula · Today")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .widgetAccentable()
                Text(Currency.format(snapshot.todayTotal, code: code))
                    .font(.system(.title3, design: .rounded, weight: .bold))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                    .widgetAccentable()
                Text("\(compactAmount(snapshot.monthTotal, code: code)) this month")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            WeekBars(dailyTotals: snapshot.dailyTotals, accent: snapshot.accentColor)
                .frame(width: 40, height: 28)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(todayLabel). \(monthLabel). \(WeekBars.description(for: snapshot.dailyTotals, code: code))")
        .privacySensitive()
    }
}

/// Seven bars, today highlighted. Mirrors the trail on the watch app's
/// home screen so the complication and the app read as one thing.
private struct WeekBars: View {
    let dailyTotals: [Double]
    let accent: Color

    static func description(for dailyTotals: [Double], code: String) -> String {
        let peak = dailyTotals.max() ?? 0
        return "Last 7 days, highest day \(Currency.format(peak, code: code))"
    }

    var body: some View {
        let peak = max(dailyTotals.max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Array(dailyTotals.enumerated()), id: \.offset) { index, value in
                let isToday = index == dailyTotals.count - 1
                Capsule()
                    .fill(isToday ? accent : Color.secondary.opacity(0.45))
                    .frame(maxWidth: .infinity)
                    .frame(height: max(3, 28 * value / peak))
                    .widgetAccentable(isToday)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Last 7 days")
    }
}

// MARK: - Widget

struct TulaWatchComplication: Widget {
    let kind: String = "com.app.Tula.watch.todaySpend"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: TodaySpendProvider()) { entry in
            TodaySpendComplicationView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                // Tapping the complication lands straight on the amount
                // pad — the fastest route from wrist to logged expense.
                .widgetURL(URL(string: "tulawatch://log"))
        }
        .configurationDisplayName("Today's Spend")
        .description("How much you've spent today, with a week trail.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

#Preview(as: .accessoryRectangular) {
    TulaWatchComplication()
} timeline: {
    TodaySpendEntry.sample
}

#Preview(as: .accessoryCircular) {
    TulaWatchComplication()
} timeline: {
    TodaySpendEntry.sample
}
