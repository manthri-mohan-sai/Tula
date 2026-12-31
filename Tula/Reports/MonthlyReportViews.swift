//
//  MonthlyReportViews.swift
//  Tula
//
//  Home "Your <Month> in Tula" card, the report detail, Stats › Reports
//  (last 12 months, local) and Settings › Reports (email opt-in).
//

import SwiftUI
import SwiftData

// MARK: - Tone styling

extension ReportVerdict.Tone {
    var color: Color {
        switch self {
        case .great, .good: return .green
        case .steady: return Color.tulaBrandFallback
        case .watch: return .orange
        }
    }

    var systemImage: String {
        switch self {
        case .great: return "party.popper.fill"
        case .good: return "hand.thumbsup.fill"
        case .steady: return "equal.circle.fill"
        case .watch: return "eye.fill"
        }
    }

    var celebrates: Bool { self == .great || self == .good }
}

extension MonthlyReport {
    /// Tone for reports built before the v1.4 story existed.
    var displayTone: ReportVerdict.Tone { verdict?.tone ?? .steady }

    /// "November: 16% less than October" — the Home card title.
    var homeTitle: String {
        let month = ReportFormat.shortMonthName(self.month)
        if let change = changePct, let previous = ReportFormat.previousMonthName(self.month) {
            let pct = Int(abs(change).rounded())
            if pct == 0 { return "\(month): about the same as \(previous)" }
            return "\(month): \(pct)% \(change < 0 ? "less" : "more") than \(previous)"
        }
        return "Your \(month) in Tula"
    }
}

// MARK: - Home card

struct MonthlyReportHomeCard: View {
    private var center: MonthlyReportCenter { MonthlyReportCenter.shared }

    /// Pushes onto Home's navigation stack (the detail is a page, not a sheet).
    var body: some View {
        if let report = center.homeCardReport() {
            NavigationLink {
                MonthlyReportDetailView(report: report, autoRecap: true)
            } label: {
                card(report)
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
            .task(id: SpendingIndex.shared.version) { await center.refreshChanged() }
        }
    }

    private func card(_ report: MonthlyReport) -> some View {
        let tone = report.displayTone
        return HStack(alignment: .top, spacing: Spacing.md) {
            Image(systemName: tone.systemImage)
                .font(.tula(.title3, weight: .semibold))
                .foregroundStyle(tone.color)
                .frame(width: 44, height: 44)
                .background(tone.color.opacity(0.16), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(report.homeTitle)
                    .font(.tula(.subheadline, weight: .bold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(report.verdict.map { ReportFormat.text($0.sub, currency: report.currency) } ?? "\(ReportFormat.money(report.total, currency: report.currency)) spent")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                Text("See your \(ReportFormat.shortMonthName(report.month)) report")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(tone.color)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
            Button {
                withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
                    center.dismissHomeCard(report)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss report card")
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
        .overlay(alignment: .leading) {
            // Tone accent bar.
            UnevenRoundedRectangle(topLeadingRadius: CornerRadius.medium,
                                   bottomLeadingRadius: CornerRadius.medium,
                                   style: .continuous)
                .fill(tone.color)
                .frame(width: 4)
        }
    }
}

// MARK: - Detail

struct MonthlyReportDetailView: View {
    let report: MonthlyReport
    /// Opens the recap first, once per month (the Home card's path).
    var autoRecap = false

    @Query private var budgets: [Budget]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showConfetti = false
    @State private var budgetPrefill: BudgetPrefill?
    @State private var keptBudget = false
    @State private var showRecap = false
    /// Budget action chosen in the recap; opened once its cover has closed.
    @State private var pendingBudgetStep: ReportNextStep?

    private var recapSeenKey: String { "reports.recapSeen.\(report.month)" }

    private func money(_ paise: Int) -> String {
        ReportFormat.money(paise, currency: report.currency)
    }

    private var tone: ReportVerdict.Tone { report.displayTone }
    private var monthName: String { ReportFormat.shortMonthName(report.month) }
    private var previousName: String { ReportFormat.previousMonthName(report.month) ?? "the month before" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                hero
                if let next = report.nextStep { nextStepCard(next) }
                if !stoodOut.isEmpty { stoodOutSection }
                if !report.topCategories.isEmpty { categoriesSection }
                numbersSection
                if let biggest = report.biggestExpense { biggestSection(biggest) }
                if let setAside = report.setAside, setAside.total > 0 { setAsideSection(setAside) }
                if let paidBack = report.paidBack { paidBackSection(paidBack) }
                Text("Built on this iPhone from your own entries. Nothing is shared unless you turn on the monthly email.")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            .adaptiveContentWidth(compactPadding: Spacing.md)
            .padding(.vertical, Spacing.md)
        }
        .background(Color.tulaBackground)
        .navigationTitle(ReportFormat.monthName(report.month))
        .navigationBarTitleDisplayMode(.inline)
        .overlay(alignment: .top) {
            if showConfetti {
                ConfettiBurst(colors: [tone.color, Color.tulaBrandFallback, .yellow, .pink, .blue])
                    .frame(height: 320)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showRecap = true
                } label: {
                    Label("Recap", systemImage: "play.fill")
                        .labelStyle(.titleAndIcon)
                }
                .accessibilityLabel("Replay recap")
            }
        }
        .onAppear {
            if autoRecap, !UserDefaults.standard.bool(forKey: recapSeenKey) {
                UserDefaults.standard.set(true, forKey: recapSeenKey)
                // No slide-up: the recap should be what the Home card opens.
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { showRecap = true }
            } else {
                celebrateOnce()
            }
        }
        .fullScreenCover(isPresented: $showRecap, onDismiss: recapClosed) {
            MonthlyRecapView(report: report, onSetBudget: { pendingBudgetStep = $0 })
        }
        .sheet(item: $budgetPrefill) { prefill in
            BudgetFormView(existingBudget: prefill.existing,
                           prefillCategoryName: prefill.categoryName,
                           prefillAmount: prefill.amount)
        }
    }

    // MARK: Hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(ReportFormat.monthName(report.month).uppercased())
                .font(.tula(.caption, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(RecapStyle.amber)
            if let verdict = report.verdict {
                Text(ReportFormat.text(verdict.headline, currency: report.currency))
                    .font(.tula(.title2, weight: .bold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                Text(money(report.total))
                    .font(.tulaHeroAmount)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                if let change = report.changePct, Int(abs(change).rounded()) != 0 {
                    heroChip(change)
                }
            }
            if report.previousTotal > 0 {
                compareBars
                    .padding(.top, Spacing.xs)
            }
            Text(vsLine)
                .font(.tula(.footnote))
                .foregroundStyle(RecapStyle.soft)
        }
        .foregroundStyle(RecapStyle.cream)
        .padding(Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RecapStyle.ink, in: RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func heroChip(_ change: Double) -> some View {
        Text(verbatim: "\(change < 0 ? "↓" : "↑")\(Int(abs(change).rounded()))%")
            .font(.tula(.caption, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(RecapStyle.ink)
            .padding(.horizontal, Spacing.sm)
            .padding(.vertical, 3)
            .background(change < 0 ? RecapStyle.green : RecapStyle.orange, in: Capsule())
            .accessibilityLabel("\(change < 0 ? "Down" : "Up") \(Int(abs(change).rounded())) percent")
    }

    /// This month over last month, to the same scale.
    private var compareBars: some View {
        let top = CGFloat(max(report.total, report.previousTotal, 1))
        return GeometryReader { proxy in
            VStack(alignment: .leading, spacing: 6) {
                Capsule()
                    .fill(RecapStyle.amber)
                    .frame(width: max(10, proxy.size.width * CGFloat(report.total) / top), height: 10)
                Capsule()
                    .fill(RecapStyle.track)
                    .frame(width: max(10, proxy.size.width * CGFloat(report.previousTotal) / top), height: 10)
            }
        }
        .frame(height: 26)
        .accessibilityHidden(true)
    }

    private var vsLine: String {
        if let sub = report.verdict?.sub, report.previousTotal > 0 {
            return "spent · \(ReportFormat.text(sub, currency: report.currency))"
        }
        if report.previousTotal > 0 {
            return "spent · \(money(report.previousTotal)) in \(previousName)"
        }
        return "spent in \(monthName)"
    }

    // MARK: Numbers

    private var numbersSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "The month in numbers")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Spacing.sm), count: 3),
                      spacing: Spacing.sm) {
                numberTile(money(report.dailyAverage), "per day")
                numberTile("\(report.transactions)", "expenses")
                numberTile("\(report.streakDays)", "day streak")
                numberTile("\(report.noSpendDays)", "no-spend days")
                numberTile("\(report.billsPaid)", "bills paid")
                if report.budgets.total > 0 {
                    numberTile("\(report.budgets.within) of \(report.budgets.total)", "budgets kept")
                }
            }
        }
    }

    private func numberTile(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.tulaSystem(.headline, design: .rounded, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
        .accessibilityElement(children: .combine)
    }

    // MARK: Biggest expense

    private func biggestSection(_ biggest: MonthlyReport.BiggestExpense) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "Biggest expense")
            Card {
                HStack(spacing: Spacing.md) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(biggest.merchant ?? biggest.category ?? "One purchase")
                            .font(.tula(.subheadline, weight: .semibold))
                        Text([biggest.merchant == nil ? nil : biggest.category, ReportFormat.dayLabel(biggest.date)]
                            .compactMap { $0 }
                            .joined(separator: " · "))
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text(money(biggest.amount))
                        .font(.tula(.subheadline, weight: .semibold))
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    // MARK: What stood out

    private struct StoodOutRow: Identifiable {
        let id: Int
        let insight: ReportInsight
        let isWin: Bool
    }

    /// Wins first, then things worth a look, as one list.
    private var stoodOut: [StoodOutRow] {
        let wins = (report.wins ?? []).map { ($0, true) }
        let watch = (report.watch ?? []).map { ($0, false) }
        return (wins + watch).enumerated().map { StoodOutRow(id: $0.offset, insight: $0.element.0, isWin: $0.element.1) }
    }

    private var stoodOutSection: some View {
        let rows = stoodOut
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "What stood out")
            Card(padding: 0) {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        HStack(alignment: .top, spacing: Spacing.md) {
                            Image(systemName: row.isWin ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .font(.tula(.body))
                                .foregroundStyle(row.isWin ? Color.green : Color.orange)
                                .frame(width: 24)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ReportFormat.text(row.insight.title, currency: report.currency))
                                    .font(.tula(.subheadline, weight: .semibold))
                                Text(ReportFormat.text(row.insight.detail, currency: report.currency))
                                    .font(.tula(.caption))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(Spacing.md)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(row.isWin ? "Win" : "Worth a look"): \(ReportFormat.text(row.insight.title, currency: report.currency)). \(ReportFormat.text(row.insight.detail, currency: report.currency))")
                        if row.id < rows.count - 1 {
                            Divider().padding(.leading, 52)
                        }
                    }
                }
            }
        }
    }

    // MARK: Categories

    private func categoryColor(_ index: Int) -> Color {
        RecapStyle.ramp[min(index, RecapStyle.ramp.count - 2)]
    }

    private var categoriesSection: some View {
        let lines = Array(report.topCategories.enumerated())
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "Where it went")
            Card {
                VStack(spacing: Spacing.md) {
                    // One bar for the whole month; the grey tail is everything
                    // outside the top categories.
                    GeometryReader { proxy in
                        HStack(spacing: 2) {
                            ForEach(lines, id: \.element.name) { index, line in
                                categoryColor(index)
                                    .frame(width: max(2, proxy.size.width * min(max(line.share / 100, 0), 1) - 2))
                            }
                            Color.secondary.opacity(0.25)
                        }
                    }
                    .frame(height: 14)
                    .clipShape(Capsule())
                    .accessibilityHidden(true)

                    ForEach(lines, id: \.element.name) { index, line in
                        HStack(spacing: Spacing.sm) {
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(categoryColor(index))
                                .frame(width: 10, height: 10)
                                .accessibilityHidden(true)
                            Text(line.name)
                                .font(.tula(.subheadline, weight: .medium))
                                .lineLimit(1)
                            if let change = line.changePct {
                                changeChip(change, isLoan: ReportRules.kind(ofCategory: line.name) == .loan)
                            }
                            Spacer(minLength: Spacing.xs)
                            Text(verbatim: "\(Int(line.share.rounded()))%")
                                .font(.tula(.caption))
                                .foregroundStyle(.secondary)
                            Text(money(line.amount))
                                .font(.tula(.subheadline, weight: .semibold))
                                .monospacedDigit()
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    /// Down = green, up = amber (red when ≥ 20%). Loans stay neutral.
    private func changeChip(_ change: Double, isLoan: Bool) -> some View {
        let pct = Int(abs(change).rounded())
        let color: Color
        if isLoan || pct == 0 {
            color = .secondary
        } else if change < 0 {
            color = .green
        } else {
            color = change >= ReportRules.categoryUpPct ? .red : .orange
        }
        let arrow = pct == 0 ? "" : (change < 0 ? "↓" : "↑")
        return Text(verbatim: "\(arrow)\(pct)%")
            .font(.tula(.caption2, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .accessibilityLabel(pct == 0 ? "No change" : "\(change < 0 ? "Down" : "Up") \(pct) percent")
    }

    // MARK: Set aside

    private func setAsideSection(_ setAside: ReportSetAside) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "Set aside")
            Card {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    HStack {
                        Image(systemName: "leaf.fill")
                            .foregroundStyle(.green)
                            .accessibilityHidden(true)
                        Text("\(money(setAside.total)) for your future self")
                            .font(.tula(.subheadline, weight: .semibold))
                    }
                    ForEach(setAside.categories, id: \.name) { line in
                        HStack {
                            Text(line.name)
                            Spacer()
                            Text(money(line.amount)).monospacedDigit()
                        }
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                    }
                    Text("Not counted as spending.")
                        .font(.tula(.caption))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }

    // MARK: Paid back

    private func paidBackSection(_ paidBack: MonthlyReport.PaidBack) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "Paid back")
            Card {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    if paidBack.received > 0 {
                        paidBackRow("Came back for \(paidBack.bills) \(paidBack.bills == 1 ? "bill" : "bills")", nil,
                                    icon: "arrow.uturn.backward.circle.fill", tint: .green, amount: paidBack.received)
                    }
                    if paidBack.waiting > 0 {
                        paidBackRow("Still waiting", "Counts as spending until it comes back.",
                                    icon: "clock.fill", tint: .orange, amount: paidBack.waiting)
                    }
                }
            }
        }
    }

    private func paidBackRow(_ title: String, _ subtitle: String?, icon: String, tint: Color, amount: Int) -> some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: icon)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.tula(.subheadline, weight: .semibold))
                if let subtitle {
                    Text(subtitle).font(.tula(.caption)).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text(money(amount))
                .font(.tula(.subheadline, weight: .semibold))
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Next month

    private func nextStepCard(_ step: ReportNextStep) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "Next month")
            Card {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    HStack(alignment: .top, spacing: Spacing.md) {
                        Image(systemName: step.kind == "keepGoing" ? "flame.fill" : "target")
                            .font(.tula(.title3))
                            .foregroundStyle(Color.tulaBrandFallback)
                            .accessibilityHidden(true)
                        Text(ReportFormat.text(step.title, currency: report.currency))
                            .font(.tula(.subheadline, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    switch step.kind {
                    case "budget":
                        actionButton("Set budget") { openBudget(step) }
                    case "budgetReview":
                        if keptBudget {
                            Text("Keeping it as is. You've got this.")
                                .font(.tula(.caption))
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: Spacing.sm) {
                                actionButton(step.amount.map { "Raise to \(money($0))" } ?? "Raise") { openBudget(step) }
                                Button("Keep it") {
                                    withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { keptBudget = true }
                                }
                                .font(.tula(.subheadline, weight: .semibold))
                                .foregroundStyle(Color.tulaBrandFallback)
                                .frame(minHeight: 44)
                            }
                        }
                    default:
                        EmptyView()
                    }
                }
            }
        }
    }

    private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(title)
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(Color.onBrand)
                .padding(.horizontal, Spacing.lg)
                .frame(minHeight: 44)
                .background(Color.tulaBrandFallback, in: Capsule())
        }
        .buttonStyle(PressableScaleStyle(scale: 0.97))
    }

    /// Opens the budget form: the existing monthly budget for the category
    /// if there is one, otherwise a new one with the category preselected.
    private func openBudget(_ step: ReportNextStep) {
        let existing = budgets.first { budget in
            budget.isActive && budget.period == .monthly
                && budget.category?.name.caseInsensitiveCompare(step.category ?? "") == .orderedSame
        }
        budgetPrefill = BudgetPrefill(existing: existing,
                                      categoryName: step.category,
                                      amount: step.amount.map { Double($0) / 100 })
    }

    // MARK: Recap

    private func recapClosed() {
        if let step = pendingBudgetStep {
            pendingBudgetStep = nil
            openBudget(step)
        } else {
            celebrateOnce()
        }
    }

    // MARK: Confetti

    private func celebrateOnce() {
        guard tone.celebrates, !reduceMotion else { return }
        let key = "reports.celebrated.\(report.month)"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        showConfetti = true
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            showConfetti = false
        }
    }
}

struct BudgetPrefill: Identifiable {
    let id = UUID()
    let existing: Budget?
    let categoryName: String?
    let amount: Double?
}

// MARK: - Confetti

/// A single, lightweight burst: ~40 pieces fly out, fall and fade. No
/// timers after it ends; callers remove it.
struct ConfettiBurst: View {
    let colors: [Color]

    private struct Piece: Identifiable {
        let id: Int
        let color: Color
        let dx: CGFloat
        let dy: CGFloat
        let rotation: Double
        let size: CGSize
        let delay: Double
    }

    @State private var pieces: [Piece] = []
    @State private var fired = false

    var body: some View {
        ZStack {
            ForEach(pieces) { piece in
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(piece.color)
                    .frame(width: piece.size.width, height: piece.size.height)
                    .rotationEffect(.degrees(fired ? piece.rotation : 0))
                    .offset(x: fired ? piece.dx : 0, y: fired ? piece.dy : -20)
                    .opacity(fired ? 0 : 1)
                    .animation(.easeOut(duration: 1.8).delay(piece.delay), value: fired)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear {
            pieces = (0..<40).map { index in
                Piece(
                    id: index,
                    color: colors.isEmpty ? .orange : colors[index % colors.count],
                    dx: CGFloat.random(in: -170...170),
                    dy: CGFloat.random(in: 120...300),
                    rotation: Double.random(in: -540...540),
                    size: CGSize(width: CGFloat.random(in: 5...9), height: CGFloat.random(in: 8...14)),
                    delay: Double.random(in: 0...0.15)
                )
            }
            DispatchQueue.main.async { fired = true }
        }
    }
}

extension ReportFormat {
    static func dayLabel(_ dayKey: String) -> String? {
        DayKey.date(from: dayKey).map { $0.formatted(.dateTime.day().month(.abbreviated)) }
    }

    /// "October" for "2026-11".
    static func previousMonthName(_ monthKey: String) -> String? {
        guard let start = DayKey.date(from: monthKey + "-01"),
              let previous = Calendar.current.date(byAdding: .month, value: -1, to: start),
              let mid = Calendar.current.date(byAdding: .day, value: 14, to: previous) else { return nil }
        return mid.formatted(.dateTime.month(.wide))
    }
}

// MARK: - Stats › Reports

struct MonthlyReportsListView: View {
    private var center: MonthlyReportCenter { MonthlyReportCenter.shared }

    var body: some View {
        List {
            if center.reports.isEmpty {
                ContentUnavailableView(
                    "No reports yet",
                    systemImage: "calendar",
                    description: Text("On the 1st of each month Tula sums up the month before. Your first report arrives next month.")
                )
            } else {
                Section {
                    ForEach(center.reports) { report in
                        NavigationLink {
                            MonthlyReportDetailView(report: report)
                        } label: {
                            HStack {
                                Text(ReportFormat.monthName(report.month))
                                Spacer()
                                Text(ReportFormat.money(report.total, currency: report.currency))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    }
                } footer: {
                    Text("The last 12 months, kept on this iPhone.")
                        .font(.tula(.footnote))
                }
            }
        }
        .navigationTitle("Reports")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: SpendingIndex.shared.version) { await center.refreshChanged() }
    }
}

// MARK: - Settings › Reports

struct ReportSettingsView: View {
    @State private var isUpdating = false
    @State private var errorMessage: String?

    private var center: MonthlyReportCenter { MonthlyReportCenter.shared }
    private var account: AccountSummary { AppServices.shared.account }

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(
                    get: { center.emailEnabled },
                    set: { update($0) }
                )) {
                    Text("Email Me a Monthly Report")
                }
                .tint(Color.tulaBrandFallback)
                .disabled(!account.canReceiveReportEmail || isUpdating)
            } footer: {
                Group {
                    VStack(alignment: .leading, spacing: Spacing.sm) {
                        if account.canReceiveReportEmail, let email = account.email {
                            Text("Sent to \(email) on the 1st of each month.")
                        } else {
                            Text("Sign in with Apple in Settings › Account to get the report by email.")
                        }
                        Text("Only the summary totals go to Tula's server to send the email, then they're deleted.")
                    }
                }
                .font(.tula(.footnote))
            }

            Section {
                NavigationLink {
                    MonthlyReportsListView()
                } label: {
                    Text("Past Reports")
                }
            } footer: {
                Text("Free on every plan.")
                    .font(.tula(.footnote))
            }
        }
        .tulaSettingsList("Reports")
        .alert("Couldn't change the email setting", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func update(_ enabled: Bool) {
        isUpdating = true
        Task {
            errorMessage = await center.setEmailEnabled(enabled)
            isUpdating = false
        }
    }
}
