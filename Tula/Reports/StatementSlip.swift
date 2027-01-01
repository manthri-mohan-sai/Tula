//
//  StatementSlip.swift
//  Tula
//
//  Last month on a strip of paper torn off at the bottom: the tile on Home, and
//  with its categories, what the reveal prints.
//

import SwiftUI

// MARK: - Words

/// How the month compares with the one before, as the slip's last line.
nonisolated struct StatementComparison: Equatable {
    var label: String
    /// Paise; nil when the two are about the same.
    var difference: Int?

    /// Nil when there's nothing to compare with.
    init?(total: Int, previousTotal: Int, changePct: Double?, previousName: String?) {
        guard previousTotal > 0, let changePct, let previousName else { return nil }
        if Int(abs(changePct).rounded()) == 0 {
            label = "About the same as \(previousName)"
        } else {
            label = "\(total > previousTotal ? "More" : "Less") than \(previousName)"
            difference = abs(total - previousTotal)
        }
    }
}

extension MonthlyReport {
    var comparison: StatementComparison? {
        StatementComparison(total: total, previousTotal: previousTotal, changePct: changePct,
                            previousName: ReportFormat.previousMonthName(month))
    }

    /// "1 to 31 Dec"
    var daysLabel: String {
        guard let first = DayKey.date(from: month + "-01"),
              let days = Calendar.current.range(of: .day, in: .month, for: first)?.count else { return "" }
        return "1 to \(days) \(first.formatted(.dateTime.month(.abbreviated)))"
    }
}

// MARK: - Paper

/// A rectangle with rounded top corners and a torn bottom edge.
struct TornPaper: Shape {
    static let tooth: CGFloat = 7
    /// 0 is a straight cut, 1 fully torn.
    var torn: CGFloat = 1

    var animatableData: CGFloat {
        get { torn }
        set { torn = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let radius = min(CornerRadius.medium, rect.height / 2)
        let valley = rect.maxY - Self.tooth * torn
        let teeth = max(8, Int(rect.width / 15))
        let half = rect.width / CGFloat(teeth * 2)
        return Path { path in
            path.move(to: CGPoint(x: rect.minX, y: valley))
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: radius)
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: radius)
            path.addLine(to: CGPoint(x: rect.maxX, y: valley))
            for step in 1...(teeth * 2) {
                path.addLine(to: CGPoint(x: rect.maxX - half * CGFloat(step), y: step.isMultiple(of: 2) ? valley : rect.maxY))
            }
            path.closeSubpath()
        }
    }
}

private struct DashedRule: View {
    var body: some View {
        Line()
            .stroke(Color.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            }
        }
    }
}

// MARK: - Slip

struct StatementSlip: View {
    let report: MonthlyReport
    /// Where the money went, between the total and the comparison.
    var showsCategories = false
    var categoryColors: [String: Color] = [:]
    /// Paise shown as the total, while it counts up.
    var countedTotal: Int?
    /// 0…1, while the bar fills.
    var barFilled: Double = 1
    var torn: CGFloat = 1
    /// The tile's ✕, on the first line. Only the mark: the tile lays the button over it.
    var showsClose = false

    private var categories: [MonthlyReport.CategoryLine] { Array(report.topCategories.prefix(4)) }

    private func color(_ name: String) -> Color { categoryColors[name] ?? .secondary }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { title; Spacer(minLength: Spacing.sm); days; closeMark }
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) { title; days }
                    Spacer(minLength: Spacing.sm)
                    closeMark
                }
            }
            DashedRule()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { totalLabel; Spacer(minLength: Spacing.sm); total }
                VStack(alignment: .leading, spacing: 2) { totalLabel; total }
            }
            if showsCategories, !categories.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    bar
                    ForEach(categories, id: \.name) { line in categoryRow(line) }
                }
                .transition(.opacity)
                if report.comparison != nil { DashedRule().transition(.opacity) }
            }
            if let comparison = report.comparison { comparisonRow(comparison) }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.top, Spacing.lg)
        .padding(.bottom, Spacing.lg + TornPaper.tooth)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TornPaper(torn: torn).fill(Color.tulaCardSurface))
        .clipShape(TornPaper(torn: torn))
    }

    private var title: some View {
        Text("\(ReportFormat.shortMonthName(report.month)) statement")
            .font(.tula(.subheadline, weight: .bold))
            .lineLimit(1)
    }

    private var days: some View {
        Text(report.daysLabel)
            .font(.tula(.footnote))
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    @ViewBuilder private var closeMark: some View {
        if showsClose {
            Image(systemName: "xmark")
                .font(.tula(.footnote, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, Spacing.xs)
                .accessibilityHidden(true)
                .transition(.opacity)
        }
    }

    private var totalLabel: some View {
        Text("Total spent").font(.tula(.subheadline, weight: .medium)).lineLimit(1)
    }

    private var total: some View {
        Text(ReportFormat.money(countedTotal ?? report.total, currency: report.currency))
            .font(.tula(.title3, weight: .heavy))
            .monospacedDigit()
            .lineLimit(1)
    }

    private var bar: some View {
        GeometryReader { proxy in
            HStack(spacing: 2) {
                ForEach(report.topCategories, id: \.name) { line in
                    color(line.name)
                        .frame(width: max(0, proxy.size.width * line.share / 100 * barFilled - 2))
                }
            }
        }
        .frame(height: 10)
        .background(Color.secondary.opacity(0.14))
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }

    private func categoryRow(_ line: MonthlyReport.CategoryLine) -> some View {
        HStack(spacing: Spacing.sm) {
            Circle().fill(color(line.name)).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(line.name).lineLimit(1)
            Spacer(minLength: Spacing.sm)
            Text(ReportFormat.money(line.amount, currency: report.currency))
                .fontWeight(.semibold)
                .monospacedDigit()
                .lineLimit(1)
                .layoutPriority(1)
        }
        .font(.tula(.footnote))
        .accessibilityElement(children: .combine)
    }

    private func comparisonRow(_ comparison: StatementComparison) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(comparison.label)
            Spacer(minLength: Spacing.sm)
            if let difference = comparison.difference {
                Text(ReportFormat.money(difference, currency: report.currency)).monospacedDigit().lineLimit(1)
            }
        }
        .font(.tula(.footnote))
        .foregroundStyle(.secondary)
    }
}

// MARK: - Home tile

struct MonthlyReportHomeCard: View {
    let open: (MonthlyReport) -> Void

    private var center: MonthlyReportCenter { MonthlyReportCenter.shared }
    private var reveal: StatementReveal { StatementReveal.shared }

    var body: some View {
        if let report = center.homeCardReport() {
            Button {
                Haptics.tap()
                open(report)
            } label: {
                StatementSlip(report: report, showsClose: true)
                    .shadow(color: .black.opacity(0.05), radius: 10, y: 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the report")
            .overlay(alignment: .topTrailing) { closeButton(report) }
            // The reveal lays its own slip here, then hands over.
            .opacity(reveal.hidesTile ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { reveal.tileFrame = $0 }
            .task(id: SpendingIndex.shared.version) { await center.refreshChanged() }
        }
    }

    private func closeButton(_ report: MonthlyReport) -> some View {
        Button {
            Haptics.tap()
            withAnimation(AppAnimation.snappy) { center.dismissHomeCard(report) }
        } label: {
            Color.clear
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close statement")
    }
}
