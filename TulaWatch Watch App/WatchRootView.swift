import SwiftUI

/// The glance: today's total up top, a week trail, then today's entries.
/// One button to log, swipe a row to delete. Everything else lives on the
/// iPhone.
struct WatchRootView: View {
    @Environment(WatchSessionStore.self) private var store
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var showingLog = false

    private var currencyCode: String { store.snapshot.currencyCode }
    private var accent: Color { store.snapshot.accentColor }

    var body: some View {
        NavigationStack {
            List {
                // Header and the Log button get their own sections so the
                // list's section spacing keeps them from crowding each other
                // on the 41mm screen.
                Section {
                    TodayHeaderView(
                        todayTotal: store.displayedTodayTotal,
                        monthTotal: store.displayedMonthTotal,
                        dailyTotals: store.displayedDailyTotals,
                        currencyCode: currencyCode,
                        accent: accent
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 6, trailing: 6))
                }

                // Status / connectivity sits directly under the Log button
                // (as the section footer) so a failure is visible without
                // scrolling to the bottom of the list.
                Section {
                    Button {
                        showingLog = true
                    } label: {
                        Label("Log expense", systemImage: "plus.circle.fill")
                            .font(.system(.body, design: .rounded, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 38)
                    }
                    .tint(accent)
                    .listRowBackground(
                        RoundedRectangle(cornerRadius: 12)
                            .fill(accent.opacity(0.22))
                    )
                } footer: {
                    statusFooter
                }

                Section {
                    let entries = store.displayedToday
                    if entries.isEmpty {
                        Text(emptyMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(entries) { entry in
                            ExpenseRowView(
                                entry: entry,
                                currencyCode: currencyCode,
                                isPending: store.pendingIDs.contains(entry.id)
                            )
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    store.delete(entryID: entry.id)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .accessibilityLabel("Delete \(entry.title)")
                            }
                        }
                    }
                } header: {
                    Text("Today")
                }
            }
            // Always-on display: hide every amount (marked `.privacySensitive`)
            // so a glance at a dimmed wrist doesn't expose spending.
            .redacted(reason: isLuminanceReduced ? .privacy : [])
            .navigationTitle("Tula")
            .sheet(isPresented: $showingLog) {
                QuickLogView()
            }
            .onAppear { store.requestRefresh() }
            // Tapping the watch-face complication opens `tulawatch://log`
            // so the user lands on the amount pad, not the list.
            .onOpenURL { url in
                guard url.scheme == "tulawatch", url.host == "log" else { return }
                showingLog = true
            }
        }
    }

    private var emptyMessage: String {
        if !store.isCompanionInstalled {
            return "Install Tula on your iPhone to sync."
        }
        return store.snapshot.isPlaceholder
            ? "Open Tula on your iPhone to sync."
            : "Nothing logged yet today."
    }

    /// One line, in priority order: outcome of the last action, companion
    /// missing, items waiting for an unreachable phone, last sync time.
    @ViewBuilder
    private var statusFooter: some View {
        let waiting = store.waitingCount
        if let status = store.status {
            StatusLine(status: status)
        } else if !store.isCompanionInstalled {
            Label("Install Tula on iPhone", systemImage: "iphone.slash")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if waiting > 0 && !store.isReachable {
            Label("^[\(waiting) item](inflect: true) waiting for iPhone", systemImage: "clock")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if !store.isReachable && store.snapshot.isPlaceholder {
            Label("iPhone not reachable", systemImage: "iphone.slash")
                .font(.caption2)
                .foregroundStyle(.secondary)
        } else if !store.snapshot.isPlaceholder {
            Text("Updated \(store.snapshot.generatedAt, style: .relative) ago")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

/// Success, failure and queued outcomes each get their own glyph and
/// colour; the text stays `.primary`/`.secondary` so colour is never the
/// only carrier of meaning.
private struct StatusLine: View {
    let status: WatchSessionStore.Status

    private var symbol: String {
        switch status {
        case .success: return "checkmark.circle.fill"
        case .error:   return "exclamationmark.triangle.fill"
        case .queued:  return "clock.badge.checkmark"
        }
    }

    private var glyphColor: Color {
        switch status {
        case .success: return .green
        case .error:   return .red
        case .queued:  return .secondary
        }
    }

    private var prefix: String {
        switch status {
        case .success: return "Saved"
        case .error:   return "Failed"
        case .queued:  return "Queued"
        }
    }

    var body: some View {
        Label {
            Text(status.message)
                .foregroundStyle(status.isError ? .primary : .secondary)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(glyphColor)
        }
        .font(status.isError ? .caption2.weight(.semibold) : .caption2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(prefix). \(status.message)")
    }
}

// MARK: - Header

private struct TodayHeaderView: View {
    let todayTotal: Double
    let monthTotal: Double
    let dailyTotals: [Double]
    let currencyCode: String
    let accent: Color

    private var trailDescription: String {
        let peak = dailyTotals.max() ?? 0
        return "Last 7 days, highest day \(Currency.format(peak, code: currencyCode))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Currency.format(todayTotal, code: currencyCode))
                .font(.system(.title2, design: .rounded, weight: .bold))
                .minimumScaleFactor(0.6)
                .lineLimit(1)
                .foregroundStyle(.primary)
                .privacySensitive()

            Text("spent today")
                .font(.caption2)
                .foregroundStyle(.secondary)

            WeekTrailView(dailyTotals: dailyTotals, accent: accent)
                .frame(height: 22)
                .padding(.top, 4)
                .accessibilityLabel(trailDescription)
                .privacySensitive()

            Text("\(Currency.format(monthTotal, code: currencyCode)) this month")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.top, 2)
                .privacySensitive()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Spent today \(Currency.format(todayTotal, code: currencyCode)). \(Currency.format(monthTotal, code: currencyCode)) this month. \(trailDescription)."
        )
    }
}

/// Seven slim bars, oldest on the left, today highlighted. Fixed bar width
/// and a small corner radius so a tall bar reads as a bar, not a blob.
private struct WeekTrailView: View {
    let dailyTotals: [Double]
    let accent: Color

    var body: some View {
        let peak = max(dailyTotals.max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(Array(dailyTotals.enumerated()), id: \.offset) { index, value in
                let isToday = index == dailyTotals.count - 1
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(isToday ? accent : Color.secondary.opacity(0.4))
                    .frame(width: 8, height: max(3, 22 * value / peak))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Last 7 days")
        .accessibilityValue(
            "Today \(Int((100 * (dailyTotals.last ?? 0) / peak).rounded())) percent of the week's highest day"
        )
    }
}

// MARK: - Row

private struct ExpenseRowView: View {
    let entry: WatchSnapshot.Entry
    let currencyCode: String
    let isPending: Bool

    private var subtitle: String {
        isPending ? "Syncing…" : entry.date.formatted(date: .omitted, time: .shortened)
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.iconKey)
                .font(.caption)
                .foregroundStyle(Color(hex: entry.colorHex))
                .frame(width: 20)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title)
                    .font(.footnote)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)

            Text(Currency.format(entry.amount, code: currencyCode))
                .font(.system(.footnote, design: .rounded, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(isPending ? .secondary : .primary)
                .privacySensitive()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.title), \(Currency.format(entry.amount, code: currencyCode)), \(subtitle)")
    }
}

#Preview {
    WatchRootView()
        .environment(WatchSessionStore.shared)
}
