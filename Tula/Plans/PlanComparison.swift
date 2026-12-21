//
//  PlanComparison.swift
//  Tula
//
//  "Compare all plans" sheet from the plans screen. What every plan shares
//  is one short list; the table holds only rows where the plans differ, one
//  line each, under column headers that stay pinned while it scrolls.
//  Tapping a paid column selects that plan for the plans screen. AI rows
//  read their numbers from PlanLimits, so the table cannot drift from what
//  the server enforces.
//

import SwiftUI

struct PlanComparisonView: View {
    /// The plan selected on the plans screen (Plus or Pro).
    @Binding var selection: PlanTier
    /// The user's current plan (column marked "Yours").
    let current: PlanTier

    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .subheadline) private var columnWidth: CGFloat = 60
    private let columnSpacing = Spacing.xs

    private enum Cell: Equatable {
        case yes, no, unlimited
        case value(String, detail: String? = nil)
    }

    private struct Row: Identifiable {
        let title: String
        let free: Cell
        let plus: Cell
        let pro: Cell
        var id: String { title }

        func cell(_ plan: PlanTier) -> Cell {
            switch plan {
            case .free: return free
            case .plus: return plus
            case .pro: return pro
            }
        }
    }

    private struct RowGroup: Identifiable {
        let title: String
        let rows: [Row]
        var id: String { title }
    }

    private let includedInEveryPlan = [
        "Type, voice, widgets, Watch and share",
        "Bank alerts and Catch Up",
        "Monthly spending story",
        "App lock and hidden amounts",
        "CSV export",
    ]

    private var groups: [RowGroup] {
        let free = PlanLimits.free, plus = PlanLimits.plus, pro = PlanLimits.pro
        let freeAccountsAndBudgets = free.accounts == free.budgets
            ? "\(free.accounts)"
            : "\(free.accounts)/\(free.budgets)"
        return [
            RowGroup(title: "What changes", rows: [
                Row(title: "Accounts & budgets", free: .value(freeAccountsAndBudgets), plus: .unlimited, pro: .unlimited),
                Row(title: "Recurring rules", free: .value("\(free.recurring)"), plus: .unlimited, pro: .unlimited),
                Row(title: "Stats history", free: .value("\(free.statsMonths) mo"), plus: .value("All"), pro: .value("All")),
                Row(title: "PDF reports", free: .no, plus: .yes, pro: .yes),
                Row(title: "Lend & borrow", free: .no, plus: .yes, pro: .yes),
            ]),
            RowGroup(title: "Tula AI, each month", rows: [
                Row(title: "Receipt scans", free: .no,
                    plus: .value("\(plus.scanPerMonth)", detail: "\(plus.scanPerDay)/day"),
                    pro: .value("\(pro.scanPerMonth)", detail: "\(pro.scanPerDay)/day")),
                Row(title: "Typed & spoken", free: .no,
                    plus: .value("\(plus.aiCreditsPerMonth)", detail: "\(plus.aiPerDay)/day"),
                    pro: .value("\(pro.aiCreditsPerMonth)", detail: "\(pro.aiPerDay)/day")),
                Row(title: "Own AI key", free: .no, plus: .unlimited, pro: .unlimited),
            ]),
            RowGroup(title: "Backup & sync", rows: [
                Row(title: "Encrypted cloud backup", free: .no, plus: .yes, pro: .yes),
                Row(title: "Sync iPhone & Android", free: .no, plus: .no, pro: .yes),
                Row(title: "Receipt photo sync", free: .no, plus: .no, pro: .value("1 GB")),
            ]),
            RowGroup(title: "Privacy", rows: [
                Row(title: "Private expenses", free: .no, plus: .no, pro: .yes),
                Row(title: "Private vault", free: .no, plus: .no, pro: .yes),
            ]),
        ]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    everyPlanList
                        .padding(.bottom, Spacing.lg)
                    Section {
                        ForEach(groups) { group in
                            groupTitle(group.title)
                                .padding(.top, Spacing.lg)
                                .padding(.bottom, Spacing.xs)
                            ForEach(group.rows) { rowView($0) }
                        }
                        Text(AILimitCopy.fairUseNote + " " + AILimitCopy.comingSoon)
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, Spacing.lg)
                    } header: {
                        headerRow
                            .font(.tula(.subheadline, weight: .medium))
                    }
                }
                .padding(.horizontal, Spacing.lg)
                .padding(.bottom, Spacing.xl)
                .adaptiveContentWidth()
                .animation(AppAnimation.adaptive(AppAnimation.snappy), value: selection)
            }
            .background(Color.tulaBackground)
            .safeAreaInset(edge: .bottom) { chooseButton }
            .navigationTitle("Compare plans")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                }
            }
        }
    }

    // MARK: Sections

    private var everyPlanList: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            groupTitle("In every plan, including Free")
            ForEach(includedInEveryPlan, id: \.self) { item in
                Label {
                    Text(item).font(.tula(.subheadline))
                } icon: {
                    Image(systemName: "checkmark")
                        .font(.tula(.caption, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.top, Spacing.md)
        .accessibilityElement(children: .combine)
    }

    private func groupTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.tula(.caption, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    /// Pinned while the rows scroll. Paid columns are buttons that select the plan.
    private var headerRow: some View {
        HStack(alignment: .bottom, spacing: columnSpacing) {
            Text("Tap a plan")
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, Spacing.sm)
            ForEach(PlanTier.allCases, id: \.self) { plan in
                columnHeader(plan)
                    .frame(width: columnWidth)
            }
        }
        .padding(.vertical, Spacing.sm)
        .background(Color.tulaBackground)
    }

    @ViewBuilder
    private func columnHeader(_ plan: PlanTier) -> some View {
        let selected = plan == selection
        let content = VStack(spacing: 1) {
            Text(plan == current ? "YOURS" : " ")
                .font(.tula(.caption2, weight: .bold))
                .foregroundStyle(selected ? Color.onBrand.opacity(0.85) : .secondary)
            Text(plan.displayName)
                .font(.tula(.subheadline, weight: .bold))
            Text(price(plan))
                .font(.tula(.caption2))
                .monospacedDigit()
                .foregroundStyle(selected ? Color.onBrand.opacity(0.85) : .secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .foregroundStyle(selected ? Color.onBrand : .primary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous)
                .fill(selected ? Color.tulaBrandFallback : Color.clear)
        )

        if plan == .free {
            content.accessibilityElement(children: .combine)
        } else {
            Button {
                Haptics.selection()
                selection = plan
            } label: { content }
            .buttonStyle(PressableScaleStyle(scale: 0.96))
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private func rowView(_ row: Row) -> some View {
        HStack(spacing: columnSpacing) {
            Text(row.title)
                .font(.tula(.subheadline))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, Spacing.md)
            ForEach(PlanTier.allCases, id: \.self) { plan in
                cellView(row.cell(plan), selected: plan == selection)
                    .frame(width: columnWidth)
                    .frame(maxHeight: .infinity)
                    // The selected column reads as one strip down the table.
                    .background(plan == selection ? Color.tulaBrandFallback.opacity(0.10) : .clear)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel(row))
    }

    @ViewBuilder
    private func cellView(_ cell: Cell, selected: Bool) -> some View {
        let tint = selected ? Color.tulaBrandFallback : Color.primary
        switch cell {
        case .yes:
            Image(systemName: "checkmark")
                .font(.tula(.subheadline, weight: .bold))
                .foregroundStyle(tint)
        case .no:
            Text("–")
                .font(.tula(.subheadline))
                .foregroundStyle(.tertiary)
        case .unlimited:
            Text("∞")
                .font(.tula(.title3, weight: .semibold))
                .foregroundStyle(tint)
        case .value(let value, let detail):
            VStack(spacing: 0) {
                Text(value)
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(tint)
                if let detail {
                    Text(detail)
                        .font(.tula(.caption2))
                        .foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
    }

    private var chooseButton: some View {
        Button {
            Haptics.tap()
            dismiss()
        } label: {
            Text("Choose \(selection.displayName)")
                .font(.tula(.body, weight: .semibold))
                .foregroundStyle(Color.onBrand)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Color.tulaBrandFallback, in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.sm)
        .background(.bar)
    }

    // MARK: Helpers

    /// Yearly price from the store ("₹699/yr"), the first-year offer when there
    /// is one. Free has none to show.
    private func price(_ plan: PlanTier) -> String {
        guard plan != .free else { return " " }
        guard let kind = PlanPackage.Kind.kind(plan: plan, term: .yearly),
              let package = PurchasesService.shared.package(kind) else { return "–" }
        return "\(package.intro?.localizedPrice ?? package.localizedPrice)/yr"
    }

    private func accessibilityLabel(_ row: Row) -> String {
        let parts = PlanTier.allCases.map { plan -> String in
            switch row.cell(plan) {
            case .yes: return "\(plan.displayName): included"
            case .no: return "\(plan.displayName): not included"
            case .unlimited: return "\(plan.displayName): unlimited"
            case .value(let value, let detail):
                return "\(plan.displayName): " + [value, detail].compactMap { $0 }.joined(separator: ", ")
            }
        }
        return ([row.title] + parts).joined(separator: ", ")
    }
}
