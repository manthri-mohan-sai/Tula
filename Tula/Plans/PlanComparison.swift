//
//  PlanComparison.swift
//  Tula
//
//  Free / Plus / Pro comparison on the plans screen. AI rows read their
//  numbers from PlanLimits, so the table cannot drift from what the server
//  enforces.
//

import SwiftUI

struct PlanComparisonCard: View {
    /// Plan selected above (column tinted).
    let highlight: PlanTier
    /// The user's current plan (column marked "Yours").
    let current: PlanTier

    private enum Cell: Equatable {
        case yes, no
        case text(String)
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

    private var groups: [RowGroup] {
        let free = PlanLimits.free, plus = PlanLimits.plus, pro = PlanLimits.pro
        return [
            RowGroup(title: "Everyday", rows: [
                Row(title: "Type, voice, widgets, Watch, share", free: .yes, plus: .yes, pro: .yes),
                Row(title: "Bank alerts and Catch Up", free: .yes, plus: .yes, pro: .yes),
                Row(title: "Accounts / budgets / recurring",
                    free: .text("\(free.accounts) / \(free.budgets) / \(free.recurring)"),
                    plus: .text("Unlimited"), pro: .text("Unlimited")),
                Row(title: "Stats history", free: .text("\(free.statsMonths) months"), plus: .text("All"), pro: .text("All")),
                Row(title: "Monthly spending story", free: .yes, plus: .yes, pro: .yes),
                Row(title: "Export", free: .text("CSV"), plus: .text("CSV, PDF"), pro: .text("CSV, PDF")),
            ]),
            RowGroup(title: "Tula AI", rows: [
                Row(title: "Receipt scans with line items", free: .no,
                    plus: .text("\(plus.scanPerMonth)/mo"), pro: .text("Fair use")),
                Row(title: "Scans per day", free: .no,
                    plus: .text("\(plus.scanPerDay)"), pro: .text("\(pro.scanPerDay)")),
                Row(title: "Typed and spoken entries", free: .no,
                    plus: .text("\(plus.aiCreditsPerMonth)/mo"), pro: .text("\(pro.aiCreditsPerMonth)/mo")),
                Row(title: "Ask Tula (in the entries)", free: .no, plus: .no, pro: .yes),
                Row(title: "Monthly AI review", free: .no, plus: .no, pro: .text("Soon")),
                Row(title: "Your own AI key, unlimited", free: .no, plus: .yes, pro: .yes),
            ]),
            RowGroup(title: "Privacy", rows: [
                Row(title: "App lock and hidden amounts", free: .yes, plus: .yes, pro: .yes),
                Row(title: "Private expenses and merchants", free: .no, plus: .no, pro: .yes),
                Row(title: "Private vault", free: .no, plus: .no, pro: .yes),
            ]),
        ]
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                Text("Compare plans")
                    .font(.headline)
                Grid(alignment: .leading, horizontalSpacing: Spacing.sm, verticalSpacing: Spacing.md) {
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        ForEach(PlanTier.allCases, id: \.self) { plan in
                            columnHeader(plan)
                        }
                    }
                    ForEach(groups) { group in
                        GridRow {
                            Text(group.title.uppercased())
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .gridCellColumns(4)
                                .padding(.top, Spacing.xs)
                        }
                        ForEach(group.rows) { row in
                            GridRow {
                                Text(row.title)
                                    .font(.caption)
                                    .fixedSize(horizontal: false, vertical: true)
                                ForEach(PlanTier.allCases, id: \.self) { plan in
                                    cellView(row.cell(plan), plan: plan)
                                }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(accessibilityLabel(row))
                        }
                    }
                }
                Text("Fair use: scans are limited per day, plus a monthly allowance that normal use doesn't reach. If you get close, Settings › AI shows how much is left.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func columnHeader(_ plan: PlanTier) -> some View {
        VStack(spacing: 2) {
            Text(plan.displayName)
                .font(.caption.weight(.bold))
                .foregroundStyle(plan == highlight ? Color.tulaBrandFallback : .primary)
            Text(plan == current ? "Yours" : " ")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 54)
        .gridColumnAlignment(.center)
    }

    @ViewBuilder
    private func cellView(_ cell: Cell, plan: PlanTier) -> some View {
        let tint = plan == highlight ? Color.tulaBrandFallback : Color.primary
        Group {
            switch cell {
            case .yes:
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
            case .no:
                Text("–").font(.caption).foregroundStyle(.tertiary)
            case .text(let value):
                Text(value)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(tint)
                    .multilineTextAlignment(.center)
                    .monospacedDigit()
            }
        }
        .frame(minWidth: 54)
    }

    private func accessibilityLabel(_ row: Row) -> String {
        let parts = PlanTier.allCases.map { plan -> String in
            switch row.cell(plan) {
            case .yes: return "\(plan.displayName): included"
            case .no: return "\(plan.displayName): not included"
            case .text(let value): return "\(plan.displayName): \(value)"
            }
        }
        return ([row.title] + parts).joined(separator: ", ")
    }
}
