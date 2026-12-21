//
//  MonthlyRecapView.swift
//  Tula
//
//  The monthly report as a tap-through recap: one idea per page, drawn only
//  from the stored `MonthlyReport` and its local `recap` numbers. Pages a
//  month has nothing to say on are left out.
//

import SwiftUI

// MARK: - Style

/// Fixed warm-ink palette, so the recap looks the same in light and dark mode.
enum RecapStyle {
    static let ink = Color(hex: "#17120E")
    static let surface = Color(hex: "#241C15")
    static let muted = Color(hex: "#3A2F26")
    static let track = Color(hex: "#4A3C30")
    static let cream = Color(hex: "#FFF7ED")
    static let soft = Color(hex: "#D6C7B5")
    static let amber = Color(hex: "#F59E0B")
    static let green = Color(hex: "#4ADE80")
    static let orange = Color(hex: "#FB923C")

    /// Category fills, largest first. Lightness falls step by step so
    /// neighbours stay distinct without relying on hue.
    static let ramp: [Color] = ["#F59E0B", "#D97706", "#92400E", "#78350F", "#5C2A0C", "#3A2F26"]
        .map { Color(hex: $0) }
}

// MARK: - Pages

enum RecapPage: Hashable {
    case verdict, categories, wins, watch, nextStep

    static func pages(for report: MonthlyReport) -> [RecapPage] {
        var pages: [RecapPage] = [.verdict]
        if report.topCategories.count >= 2 { pages.append(.categories) }
        if !(report.wins ?? []).isEmpty { pages.append(.wins) }
        if !(report.watch ?? []).isEmpty { pages.append(.watch) }
        if report.nextStep != nil { pages.append(.nextStep) }
        return pages
    }
}

extension ReportFormat {
    /// "December" for "2026-11".
    static func nextMonthName(_ monthKey: String) -> String? {
        guard let start = DayKey.date(from: monthKey + "-01"),
              let next = Calendar.current.date(byAdding: .month, value: 1, to: start),
              let mid = Calendar.current.date(byAdding: .day, value: 14, to: next) else { return nil }
        return mid.formatted(.dateTime.month(.wide))
    }
}

// MARK: - Recap

struct MonthlyRecapView: View {
    let report: MonthlyReport
    /// Called before the recap closes; the presenter opens the budget form
    /// once the cover is gone.
    var onSetBudget: (ReportNextStep) -> Void = { _ in }

    @Environment(\.dismiss) private var dismiss
    @State private var index = 0

    var body: some View {
        let pages = RecapPage.pages(for: report)
        let page = pages[min(index, pages.count - 1)]
        VStack(alignment: .leading, spacing: 0) {
            progress(count: pages.count)
            header
            GeometryReader { proxy in
                ScrollView {
                    pageView(page)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .topLeading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.hidden)
                .contentShape(Rectangle())
                // Left third goes back, the rest goes forward. Buttons on a
                // page keep their own taps.
                .onTapGesture { location in
                    step(location.x < proxy.size.width * 0.3 ? -1 : 1, count: pages.count)
                }
                .id(page)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, Spacing.xxl)
        .padding(.bottom, Spacing.lg)
        .background(RecapStyle.ink.ignoresSafeArea())
        .foregroundStyle(RecapStyle.cream)
        .environment(\.colorScheme, .dark)
        .accessibilityAction(named: "Next page") { step(1, count: pages.count) }
        .accessibilityAction(named: "Previous page") { step(-1, count: pages.count) }
    }

    private func step(_ delta: Int, count: Int) {
        let next = index + delta
        guard next >= 0 else { return }
        guard next < count else {
            dismiss()
            return
        }
        Haptics.selection()
        withAnimation(AppAnimation.adaptive(.easeInOut(duration: 0.2))) { index = next }
    }

    private func progress(count: Int) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { position in
                Capsule()
                    .fill(position <= index ? RecapStyle.cream : RecapStyle.cream.opacity(0.25))
                    .frame(height: 3)
            }
        }
        .padding(.top, Spacing.sm)
        .accessibilityElement()
        .accessibilityLabel("Page \(index + 1) of \(count)")
    }

    private var header: some View {
        HStack {
            Text(ReportFormat.monthName(report.month).uppercased())
                .font(.tula(.caption, weight: .bold))
                .tracking(1.5)
                .foregroundStyle(RecapStyle.amber)
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.tula(.body, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Close recap")
        }
        .padding(.trailing, -Spacing.md)
        .padding(.bottom, Spacing.sm)
    }

    @ViewBuilder
    private func pageView(_ page: RecapPage) -> some View {
        switch page {
        case .verdict:
            RecapVerdictPage(report: report)
        case .categories:
            RecapCategoriesPage(report: report)
        case .wins:
            RecapWinsPage(report: report)
        case .watch:
            RecapWatchPage(report: report)
        case .nextStep:
            RecapNextStepPage(
                report: report,
                onSetBudget: { step in
                    onSetBudget(step)
                    dismiss()
                },
                onFullReport: { dismiss() }
            )
        }
    }
}

// MARK: - Shared pieces

/// Plays an element in once when its page appears. With Reduce Motion the
/// element is simply there.
private struct RecapReveal: ViewModifier {
    enum Style { case slide, pop }

    let style: Style
    let delay: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: style == .slide && !shown ? 24 : 0)
            .scaleEffect(style == .pop && !shown ? 0.7 : 1)
            .onAppear {
                guard !shown else { return }
                if reduceMotion {
                    shown = true
                } else {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.72).delay(delay)) { shown = true }
                }
            }
    }
}

private extension View {
    func recapReveal(_ style: RecapReveal.Style = .slide, delay: Double = 0) -> some View {
        modifier(RecapReveal(style: style, delay: delay))
    }

    func recapCard(cornerRadius: CGFloat = 20) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .background(RecapStyle.surface, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

private struct RecapHeadline: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.tula(.largeTitle))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct RecapEyebrow: View {
    let text: String
    var color: Color = RecapStyle.soft

    var body: some View {
        Text(text.uppercased())
            .font(.tula(.caption, weight: .bold))
            .tracking(1.2)
            .foregroundStyle(color)
    }
}

private struct RecapHint: View {
    var body: some View {
        Text("Tap to continue")
            .font(.tula(.footnote))
            .foregroundStyle(RecapStyle.soft)
            .frame(maxWidth: .infinity)
            .padding(.top, Spacing.lg)
            .accessibilityHidden(true)
    }
}

/// This month against last month (two bars), or spend against a limit it
/// crossed (one bar with a marker at the limit).
private struct RecapBarView: View {
    let bar: RecapHighlight.Bar
    let tint: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filled = false

    private var scale: CGFloat { CGFloat(max(bar.current, bar.baseline, 1)) }
    private var animation: Animation? {
        reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.8).delay(0.25)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            if bar.isLimit {
                limitBar
            } else {
                row(bar.baseline, bar.baselineLabel, RecapStyle.track, emphasised: false)
                row(bar.current, bar.currentLabel, tint, emphasised: true)
            }
        }
        .onAppear { filled = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(bar.currentLabel), \(bar.baselineLabel)")
    }

    private func row(_ value: Int, _ label: String, _ color: Color, emphasised: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.tula(.footnote, weight: emphasised ? .semibold : .regular))
                .foregroundStyle(emphasised ? RecapStyle.cream : RecapStyle.soft)
            GeometryReader { proxy in
                Capsule()
                    .fill(color)
                    .frame(width: filled ? max(8, proxy.size.width * CGFloat(value) / scale) : 8)
                    .animation(animation, value: filled)
            }
            .frame(height: 8)
        }
    }

    private var limitBar: some View {
        let limit = CGFloat(bar.baseline) / scale
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RecapStyle.track
                    // Amber up to the limit, orange past it; revealed left to
                    // right so the spill-over is the last thing to land.
                    HStack(spacing: 0) {
                        RecapStyle.amber.frame(width: proxy.size.width * limit)
                        RecapStyle.orange
                    }
                    .frame(width: filled ? proxy.size.width : 0, alignment: .leading)
                    .clipped()
                    .animation(animation, value: filled)
                    RecapStyle.cream
                        .frame(width: 2)
                        .offset(x: proxy.size.width * limit - 1)
                }
                .clipShape(Capsule())
            }
            .frame(height: 20)
            HStack {
                Text(bar.baselineLabel).foregroundStyle(RecapStyle.soft)
                Spacer()
                Text(bar.currentLabel).fontWeight(.semibold)
            }
            .font(.tula(.footnote))
        }
    }
}

// MARK: - 1 · Verdict

private struct RecapVerdictPage: View {
    let report: MonthlyReport

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var risen = false

    private var toneColor: Color {
        switch report.displayTone {
        case .great, .good: return RecapStyle.green
        case .watch: return RecapStyle.orange
        case .steady: return RecapStyle.soft
        }
    }

    private func money(_ paise: Int) -> String {
        ReportFormat.money(paise, currency: report.currency)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RecapHeadline(ReportFormat.text(report.verdict?.headline ?? report.homeTitle, currency: report.currency))
            if let sub = report.verdict?.sub {
                Text(sub)
                    .font(.tula(.body, weight: .semibold))
                    .foregroundStyle(toneColor)
                    .padding(.top, Spacing.md)
                    .recapReveal(delay: 0.5)
            }
            Spacer(minLength: Spacing.xxl)
            columns
            RecapHint()
        }
        .onAppear {
            risen = true
            if report.displayTone.celebrates { Haptics.success() }
        }
    }

    @ViewBuilder
    private var columns: some View {
        if report.previousTotal > 0 {
            let top = max(report.total, report.previousTotal)
            HStack(alignment: .bottom, spacing: 10) {
                column(ReportFormat.previousMonthName(report.month) ?? "Last month", report.previousTotal,
                       of: top, fill: RecapStyle.muted, text: RecapStyle.cream, delay: 0)
                column(ReportFormat.shortMonthName(report.month), report.total,
                       of: top, fill: RecapStyle.amber, text: RecapStyle.ink, delay: 0.2)
            }
            .frame(height: 320)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(money(report.total))
                    .font(.tulaSystem(size: 56, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                Text("spent in \(ReportFormat.shortMonthName(report.month))")
                    .font(.tula(.body))
                    .foregroundStyle(RecapStyle.soft)
            }
            .recapReveal(.pop)
        }
    }

    private func column(_ label: String, _ amount: Int, of top: Int,
                        fill: Color, text: Color, delay: Double) -> some View {
        GeometryReader { proxy in
            let height = max(88, proxy.size.height * CGFloat(amount) / CGFloat(max(top, 1)))
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.tula(.footnote, weight: .semibold))
                Text(money(amount))
                    .font(.tulaSystem(.title2, design: .rounded, weight: .bold))
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(text)
            .padding(Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: height)
            .background(fill, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .scaleEffect(y: risen ? 1 : 0.02, anchor: .bottom)
            .animation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.7).delay(delay), value: risen)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 2 · Where it went

private struct RecapCategoriesPage: View {
    let report: MonthlyReport

    private struct Block: Identifiable {
        let id: Int
        let name: String
        let amount: Int
        let share: Double
        let changePct: Double?
    }

    private var blocks: [Block] {
        var result = report.topCategories.enumerated().map { index, line in
            Block(id: index, name: line.name, amount: line.amount, share: line.share, changePct: line.changePct)
        }
        let rest = report.total - report.topCategories.reduce(0) { $0 + $1.amount }
        if rest > 0, report.total > 0 {
            result.append(Block(id: result.count, name: "Other", amount: rest,
                                share: Double(rest) / Double(report.total) * 100, changePct: nil))
        }
        return result
    }

    /// Largest alone, then two, then the rest, so area tracks share.
    private var rows: [[Block]] {
        let all = blocks
        guard all.count > 3 else { return all.map { [$0] } }
        return [[all[0]], Array(all[1...2]), Array(all[3...])]
    }

    private var summary: String? {
        let top = report.topCategories.prefix(2)
        guard top.count == 2 else { return nil }
        let share = Int(top.reduce(0) { $0 + $1.share }.rounded())
        return "\(top[0].name) and \(top[1].name) were \(share)% of it."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RecapHeadline("Where it went")
            if let summary {
                Text(summary)
                    .font(.tula(.body))
                    .foregroundStyle(RecapStyle.soft)
                    .padding(.top, Spacing.sm)
            }
            GeometryReader { proxy in
                treemap(size: proxy.size)
            }
            .frame(minHeight: 400)
            .padding(.top, Spacing.lg)
            RecapHint()
        }
    }

    private func treemap(size: CGSize) -> some View {
        let rows = self.rows
        let gap: CGFloat = 6
        let heights = Self.weights(rows.map { $0.reduce(0) { $0 + $1.share } }, floor: 0.2)
        let usable = size.height - gap * CGFloat(rows.count - 1)
        return VStack(spacing: gap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                let widths = Self.weights(row.map(\.share), floor: 0.24)
                let rowWidth = size.width - gap * CGFloat(row.count - 1)
                HStack(spacing: gap) {
                    ForEach(Array(row.enumerated()), id: \.element.id) { column, block in
                        blockView(block, large: rowIndex == 0, showsChange: row.count <= 2)
                            .frame(width: rowWidth * widths[column])
                    }
                }
                .frame(height: usable * heights[rowIndex])
            }
        }
    }

    /// Normalised weights with a floor, so a small share still fits its label.
    private static func weights(_ values: [Double], floor: Double) -> [CGFloat] {
        let total = values.reduce(0, +)
        guard total > 0 else { return values.map { _ in 1 / CGFloat(max(values.count, 1)) } }
        let raised = values.map { max($0 / total, floor) }
        let sum = raised.reduce(0, +)
        return raised.map { CGFloat($0 / sum) }
    }

    private func blockView(_ block: Block, large: Bool, showsChange: Bool) -> some View {
        let fill = RecapStyle.ramp[min(block.id, RecapStyle.ramp.count - 1)]
        let text = block.id < 2 ? RecapStyle.ink : RecapStyle.cream
        let amount = ReportFormat.money(block.amount, currency: report.currency)
        let share = Int(block.share.rounded())
        let change = block.changePct.map { Int(abs($0).rounded()) } ?? 0
        return VStack(alignment: .leading, spacing: 2) {
            Text(block.name)
                .font(large ? Font.title3.weight(.bold) : Font.subheadline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(amount)
                .font(.tulaSystem(large ? Font.TextStyle.title : .headline, design: .rounded, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Text(verbatim: large ? "\(share)% of spending" : "\(share)%")
                    .font(.tula(.caption, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if showsChange, change != 0, let raw = block.changePct {
                    Text(verbatim: "\(raw < 0 ? "↓" : "↑") \(change)%")
                        .font(.tula(.caption2, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay(Capsule().strokeBorder(text, lineWidth: 1.5))
                        .fixedSize()
                }
            }
        }
        .foregroundStyle(text)
        .padding(large ? Spacing.lg : Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(fill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .recapReveal(.pop, delay: Double(block.id) * 0.1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(block.name), \(amount), \(share) percent of spending")
    }
}

// MARK: - 3 · Wins

private struct RecapWinsPage: View {
    let report: MonthlyReport

    private struct Tile: Identifiable {
        let id: String
        let figure: String
        let label: String
        var pips: (done: Int, total: Int)?
    }

    /// Wins the tiles and the set-aside strip already show.
    private static let tileKinds: Set<String> = ["budgetsKept", "billsPaid", "noSpend", "streak", "setAside"]
    private static let maxPips = 8

    private var tiles: [Tile] {
        var result: [Tile] = []
        let budgets = report.budgets
        if budgets.total > 0, budgets.within > 0 {
            var tile = Tile(id: "budgetsKept", figure: "\(budgets.within) of \(budgets.total)", label: "budgets kept")
            if budgets.total <= Self.maxPips {
                tile.pips = (done: budgets.within, total: budgets.total)
            }
            result.append(tile)
        }
        if report.billsPaid > 0 {
            result.append(Tile(id: "billsPaid", figure: "\(report.billsPaid)", label: "bills paid"))
        }
        if report.noSpendDays > 0 {
            result.append(Tile(id: "noSpend", figure: "\(report.noSpendDays)", label: "no-spend days"))
        }
        if report.streakDays > 0 {
            result.append(Tile(id: "streak", figure: "\(report.streakDays)", label: "day streak"))
        }
        return result
    }

    var body: some View {
        let highlights = report.recap?.wins ?? []
        let hero = highlights.first
        let tiles = self.tiles.filter { $0.id != hero?.kind }
        let extras = highlights.dropFirst().filter { !Self.tileKinds.contains($0.kind) }.prefix(2)
        VStack(alignment: .leading, spacing: 10) {
            RecapHeadline("Your wins")
                .padding(.bottom, Spacing.sm)
            if let hero {
                heroCard(hero)
            } else {
                // Reports stored before recap numbers existed.
                ForEach(Array((report.wins ?? []).enumerated()), id: \.offset) { index, win in
                    textRow(win.title, win.detail, delay: Double(index) * 0.1)
                }
            }
            if !tiles.isEmpty {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                    ForEach(Array(tiles.enumerated()), id: \.element.id) { index, tile in
                        tileView(tile, delay: 0.15 + Double(index) * 0.1)
                    }
                }
            }
            ForEach(Array(extras.enumerated()), id: \.offset) { index, extra in
                textRow(ReportFormat.text("\(extra.figure) \(extra.caption)", currency: report.currency), ReportFormat.text(extra.detail, currency: report.currency), delay: 0.5 + Double(index) * 0.1)
            }
            if let setAside = report.setAside, setAside.total > 0, hero?.kind != "setAside" {
                setAsideStrip(setAside)
            }
            Spacer(minLength: 0)
            RecapHint()
        }
    }

    private func heroCard(_ hero: RecapHighlight) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            RecapEyebrow(text: "Biggest win")
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.md) {
                    heroFigure(hero)
                    heroCaption(hero)
                }
                VStack(alignment: .leading, spacing: 0) {
                    heroFigure(hero)
                    heroCaption(hero)
                }
            }
            if let bar = hero.bar {
                RecapBarView(bar: bar, tint: RecapStyle.green)
                    .padding(.top, Spacing.md)
            } else {
                Text(ReportFormat.text(hero.detail, currency: report.currency))
                    .font(.tula(.subheadline))
                    .foregroundStyle(RecapStyle.soft)
            }
        }
        .padding(Spacing.lg)
        .recapCard(cornerRadius: 22)
        .recapReveal(.pop)
        .accessibilityElement(children: .combine)
    }

    private func heroFigure(_ hero: RecapHighlight) -> some View {
        Text(ReportFormat.text(hero.figure, currency: report.currency))
            .font(.tulaSystem(size: 56, weight: .bold, design: .rounded))
            .foregroundStyle(RecapStyle.green)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }

    private func heroCaption(_ hero: RecapHighlight) -> some View {
        Text(hero.caption)
            .font(.tula(.title3, weight: .bold))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func tileView(_ tile: Tile, delay: Double) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(ReportFormat.text(tile.figure, currency: report.currency))
                .font(.tulaSystem(.title, design: .rounded, weight: .bold))
                .foregroundStyle(RecapStyle.green)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(tile.label)
                .font(.tula(.subheadline, weight: .semibold))
            if let pips = tile.pips {
                HStack(spacing: 4) {
                    ForEach(0..<pips.total, id: \.self) { position in
                        Capsule()
                            .fill(position < pips.done ? RecapStyle.green : RecapStyle.track)
                            .frame(height: 6)
                    }
                }
                .padding(.top, Spacing.xs)
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .recapCard()
        .recapReveal(delay: delay)
        .accessibilityElement(children: .combine)
    }

    private func textRow(_ title: String, _ detail: String, delay: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.tula(.subheadline, weight: .semibold))
            Text(detail)
                .font(.tula(.footnote))
                .foregroundStyle(RecapStyle.soft)
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .recapCard()
        .recapReveal(delay: delay)
        .accessibilityElement(children: .combine)
    }

    private func setAsideStrip(_ setAside: ReportSetAside) -> some View {
        HStack(spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Set aside")
                    .font(.tula(.subheadline, weight: .semibold))
                Text("Not counted as spending")
                    .font(.tula(.footnote))
                    .foregroundStyle(RecapStyle.soft)
            }
            Spacer(minLength: 0)
            Text(ReportFormat.money(setAside.total, currency: report.currency))
                .font(.tulaSystem(.title3, design: .rounded, weight: .bold))
                .foregroundStyle(RecapStyle.green)
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .recapCard()
        .recapReveal(delay: 0.6)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 4 · Worth a look

private struct RecapWatchPage: View {
    let report: MonthlyReport

    var body: some View {
        let items = report.watch ?? []
        let top = report.recap?.watch.first
        VStack(alignment: .leading, spacing: 0) {
            RecapEyebrow(text: "Worth a look", color: RecapStyle.orange)
                .padding(.bottom, Spacing.sm)
            RecapHeadline(ReportFormat.text(items.first?.title ?? "", currency: report.currency))
            Spacer(minLength: Spacing.xxl)
            if let top {
                Text(ReportFormat.text(top.figure, currency: report.currency))
                    .font(.tulaSystem(size: 64, weight: .bold, design: .rounded))
                    .foregroundStyle(RecapStyle.orange)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .recapReveal(.pop)
                Text(top.caption)
                    .font(.tula(.body))
                    .foregroundStyle(RecapStyle.soft)
                if let bar = top.bar {
                    RecapBarView(bar: bar, tint: RecapStyle.orange)
                        .padding(.top, Spacing.xxl)
                } else {
                    Text(ReportFormat.text(top.detail, currency: report.currency))
                        .font(.tula(.subheadline))
                        .padding(.top, Spacing.md)
                }
            } else if let first = items.first {
                Text(ReportFormat.text(first.detail, currency: report.currency))
                    .font(.tula(.body))
                    .foregroundStyle(RecapStyle.soft)
            }
            ForEach(Array(items.dropFirst().prefix(2).enumerated()), id: \.offset) { index, item in
                VStack(alignment: .leading, spacing: 2) {
                    Text(ReportFormat.text(item.title, currency: report.currency))
                        .font(.tula(.subheadline, weight: .semibold))
                    Text(ReportFormat.text(item.detail, currency: report.currency))
                        .font(.tula(.footnote))
                        .foregroundStyle(RecapStyle.soft)
                }
                .padding(.horizontal, Spacing.lg)
                .padding(.vertical, Spacing.md)
                .recapCard()
                .padding(.top, index == 0 ? Spacing.xxl : Spacing.sm)
                .recapReveal(delay: 0.4 + Double(index) * 0.1)
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: Spacing.lg)
            RecapHint()
        }
        .onAppear { Haptics.warning() }
    }
}

// MARK: - 5 · Next month

private struct RecapNextStepPage: View {
    let report: MonthlyReport
    let onSetBudget: (ReportNextStep) -> Void
    let onFullReport: () -> Void

    private var eyebrow: String {
        ReportFormat.nextMonthName(report.month).map { "One thing for \($0)" } ?? "One thing for next month"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            RecapEyebrow(text: eyebrow, color: RecapStyle.amber)
                .padding(.bottom, Spacing.sm)
            if let step = report.nextStep {
                RecapHeadline(ReportFormat.text(step.title, currency: report.currency))
                Spacer(minLength: Spacing.xxl)
                if let title = actionTitle(for: step) {
                    Button {
                        Haptics.tap()
                        onSetBudget(step)
                    } label: {
                        Text(title)
                            .font(.tula(.headline))
                            .foregroundStyle(RecapStyle.ink)
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background(RecapStyle.amber, in: Capsule())
                    }
                    .buttonStyle(PressableScaleStyle(scale: 0.97))
                    .recapReveal(.pop, delay: 0.3)
                }
            }
            Button {
                onFullReport()
            } label: {
                Text("See the full report")
                    .font(.tula(.subheadline, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .contentShape(Rectangle())
            }
            .padding(.top, Spacing.xs)
        }
    }

    private func actionTitle(for step: ReportNextStep) -> String? {
        switch step.kind {
        case "budget":
            return "Set budget"
        case "budgetReview":
            return step.amount.map { "Raise to \(ReportFormat.money($0, currency: report.currency))" } ?? "Review budget"
        default:
            return nil
        }
    }
}
