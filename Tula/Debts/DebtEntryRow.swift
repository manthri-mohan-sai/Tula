import SwiftUI

extension DebtEntry {
    /// "Lent to Gopi", "Gopi paid back", "Forgave the rest" — or, inside the
    /// person's own screen where the name is already the title, "Lent".
    func title(showsPerson: Bool) -> String {
        let name = debt.map { PersonName($0.person).shown } ?? "Someone"
        let direction = debt?.direction ?? .lent
        switch (direction, kind, showsPerson) {
        case (.lent, .principal, true): return "Lent to \(name)"
        case (.lent, .principal, false): return "Lent"
        case (.lent, .repayment, true): return "\(name) paid back"
        case (.lent, .repayment, false): return "Got back"
        case (.lent, .writeOff, true): return "Forgave \(name) the rest"
        case (.lent, .writeOff, false): return "Forgave the rest"
        case (.borrowed, .principal, true): return "Borrowed from \(name)"
        case (.borrowed, .principal, false): return "Borrowed"
        case (.borrowed, .repayment, true): return "Paid back \(name)"
        case (.borrowed, .repayment, false): return "Paid"
        case (.borrowed, .writeOff, true): return "\(name) waived the rest"
        case (.borrowed, .writeOff, false): return "Waived the rest"
        }
    }
}

/// One ledger movement, styled like the account timeline's transfer rows.
/// The sign and colour follow the money relative to the account: out is
/// "−", in is "+", a write-off has no account and no sign.
struct DebtEntryRow: View {
    let entry: DebtEntry
    var showsPerson: Bool = false
    /// On the person's own screen: what was still owed after this entry, in place of the date.
    var leftAfter: Double? = nil
    @PrimaryCurrency private var currencyCode

    private var flow: Double {
        guard let direction = entry.debt?.direction else { return 0 }
        return DebtMath.accountFlow(direction: direction, kind: entry.kind, amount: entry.amount)
    }

    private var color: Color {
        if entry.kind == .writeOff { return .secondary }
        return flow > 0 ? .green : .orange
    }

    private var icon: String {
        switch entry.kind {
        case .writeOff: return "checkmark.circle.fill"
        case .principal, .repayment:
            return flow > 0 ? "arrow.down.left.circle.fill" : "arrow.up.right.circle.fill"
        }
    }

    private var sign: String {
        if entry.kind == .writeOff { return "" }
        return flow > 0 ? "+" : "−"
    }

    private var dateText: String {
        let isThisYear = Calendar.current.isDate(entry.date, equalTo: .now, toGranularity: .year)
        let day = Date.FormatStyle.dateTime.day().month(.abbreviated)
        return entry.date.formatted(isThisYear ? day : day.year())
    }

    private var subtitle: String? {
        var parts: [String] = []
        if leftAfter != nil { parts.append(dateText) }
        if let note = entry.note, !note.isEmpty { parts.append(note) }
        if let account = entry.account { parts.append(account.name) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var body: some View {
        // A row redraws from its model's deletion before the list drops it; never read a deleted model.
        if entry.isGone {
            EmptyView()
        } else {
            liveBody
        }
    }

    @ViewBuilder private var liveBody: some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.15))
                    .frame(width: 40, height: 40)
                Image(systemName: icon)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(color)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title(showsPerson: showsPerson))
                    .font(.tula(.subheadline, weight: .semibold))
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Spacing.xs)
            VStack(alignment: .trailing, spacing: 2) {
                Text(sign + Currency.format(entry.amount, code: currencyCode))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(color)
                Text(leftAfter.map { "\(Currency.format($0, code: currencyCode)) left" } ?? dateText)
                    .font(.tula(.caption2))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, Spacing.sm)
        .accessibilityElement(children: .combine)
    }
}
