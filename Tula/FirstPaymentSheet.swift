import SwiftUI

/// Payments that are already due as a rule is created, and what the sheet needs to ask about them.
struct PassedDues: Identifiable {
    let id = UUID()
    /// Oldest first, never empty.
    let dues: [Date]
    /// The one after them.
    let next: Date
    let name: String
    /// Nil when the amount varies: nothing can be logged yet.
    let amount: String?
    let isBill: Bool
    let asksAlready: Bool
    let isMonthly: Bool
}

/// "Did you pay the 23 Dec bill?" Each answer says what it does; one tap answers.
struct FirstPaymentSheet: View {
    let passed: PassedDues
    let onPaid: () -> Void
    let onNotYet: () -> Void
    let onStartNext: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var contentHeight: CGFloat = 480

    private var isMany: Bool { passed.dues.count > 1 }
    private var first: Date { passed.dues.first ?? .now }
    private var isToday: Bool { !isMany && Calendar.current.isDateInToday(first) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xl) {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(title)
                        .font(.tulaDisplay(size: 32))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle)
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, Spacing.xs)

                VStack(spacing: 10) {
                    if passed.amount != nil {
                        choice(paidTitle, detail: paidDetail, icon: "checkmark.circle", color: .green, action: onPaid)
                    }
                    choice("Not yet", detail: notYetDetail, icon: "clock", color: .red, action: onNotYet)
                    choice("Start from \(day(passed.next))", detail: skipDetail, icon: "arrow.right",
                           color: .tulaBrandFallback, action: onStartNext)
                }

                Button("Back to the Form") { dismiss() }
                    .font(.tula(.callout, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.top, Spacing.xxxl)
            .padding(.bottom, Spacing.sm)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(contentHeight)])
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }

    private func choice(_ title: String, detail: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
            dismiss()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.tula(.title3, weight: .medium))
                    .foregroundStyle(color)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.tula(.headline))
                        .foregroundStyle(.primary)
                    Text(detail)
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(Spacing.lg)
            .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    // MARK: Copy

    private func day(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated))
    }

    private var title: String {
        if isMany { return "\(passed.dues.count) payments since \(day(first))" }
        if isToday { return "First payment is due today" }
        return "Did you pay the \(day(first)) \(passed.isBill ? "bill" : "payment")?"
    }

    private var subtitle: String {
        guard let amount = passed.amount else { return passed.name }
        return "\(passed.name), \(amount)\(isMany ? " each" : "")"
    }

    private var paidTitle: String {
        if isMany { return "All paid on time" }
        return isToday ? "Paid today" : "Paid on \(day(first))"
    }

    private var paidDetail: String {
        if isMany { return "Logs each one on its due date." }
        return "Logs \(passed.amount ?? "it") for \(isToday ? "today" : "that day")."
    }

    private var notYetDetail: String {
        let stays = isToday ? "Stays due today." : (isMany ? "They show as overdue." : "Shows as overdue.")
        if passed.asksAlready { return stays }
        return "\(stays) Tula will ask you \(passed.isMonthly ? "each month" : "each time") instead of logging it for you."
    }

    private var skipDetail: String {
        if isMany { return "Leaves these payments out." }
        return passed.isMonthly ? "Leaves \(first.formatted(.dateTime.month(.wide))) out." : "Leaves this one out."
    }
}

/// A payment left unpaid while creating its rule, which turned on "Ask before logging".
struct LeftDuePayment: Identifiable {
    let id = UUID()
    let name: String
    let due: Date
}

/// Says that the setting changed, and how to log the payment once it's made.
struct LeftDueBanner: View {
    let payment: LeftDuePayment

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Calendar.current.isDateInToday(payment.due)
                 ? "\(payment.name) is due today"
                 : "\(payment.name) is due since \(payment.due.formatted(.dateTime.day().month(.abbreviated)))")
                .font(.tula(.subheadline, weight: .semibold))
            Text("Ask before logging is now on for it. Swipe right when you've paid.")
                .font(.tula(.footnote))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.lg)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous))
        .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
        .accessibilityElement(children: .combine)
    }
}
