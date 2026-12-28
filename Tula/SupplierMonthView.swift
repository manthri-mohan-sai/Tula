//
//  SupplierMonthView.swift
//  Tula
//
//  A monthly supplier's month: days present against days due, leaves
//  against the allowance, a calendar to fix any day, and the month's pay
//  less the cut for extra leaves, paid and logged in one step.
//

import SwiftUI
import SwiftData

struct SupplierMonthSection: View {
    @Environment(\.modelContext) private var context
    @Bindable var supplier: Supplier
    let tint: Color
    @PrimaryCurrency private var currencyCode
    @State private var monthOffset = 0
    @State private var paying = false
    @ScaledMetric(relativeTo: .largeTitle) private var avatar: CGFloat = 56

    private var month: Date {
        let cal = Calendar.current
        let thisMonth = cal.date(from: cal.dateComponents([.year, .month], from: .now)) ?? .now
        return cal.date(byAdding: .month, value: monthOffset, to: thisMonth) ?? thisMonth
    }

    var body: some View {
        let attendance = supplier.attendance(inMonthOf: month)
        VStack(alignment: .leading, spacing: Spacing.lg) {
            header
            statsCard(attendance)
            Card(padding: Spacing.md, cornerRadius: CornerRadius.large) {
                MonthAttendanceCalendar(supplier: supplier, month: month, tint: tint, monthOffset: $monthOffset) { day in
                    Haptics.selection()
                    supplier.setQuantity(supplier.quantity(on: day) > 0 ? 0 : 1, on: day)
                    context.safeSave()
                    Task { await DeliveryCheckIns.rescheduleAll(context: context) }
                }
            }
            payCard(attendance)
        }
        .sheet(isPresented: $paying) {
            SettleSupplierSheet(supplier: supplier, suggested: supplier.tally().due)
                .presentationDetents([.medium])
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Spacing.md) {
            Text(String(supplier.name.prefix(1)).uppercased())
                .font(.tulaDisplay(size: 30, relativeTo: .title))
                .foregroundStyle(tint)
                .frame(width: avatar, height: avatar)
                .background(Circle().fill(tint.opacity(0.18)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(supplier.name)
                    .font(.tulaDisplay(size: 30, relativeTo: .title))
                    .lineLimit(1)
                Text([supplier.item.isEmpty ? nil : supplier.item,
                      "\(Currency.format(supplier.price, code: currencyCode)) a month",
                      SupplierFormView.daysLabel(supplier.weekdaysMask)].compactMap { $0 }.joined(separator: " · "))
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Days present and leaves

    private func statsCard(_ a: Supplier.MonthAttendance) -> some View {
        Card(padding: Spacing.lg, cornerRadius: CornerRadius.large) {
            VStack(alignment: .leading, spacing: Spacing.md) {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                    Text("\(a.present)")
                        .font(.tulaDisplay(size: 40, relativeTo: .largeTitle))
                        .monospacedDigit()
                    Text("of \(a.scheduled) days \(supplier.isService ? "present" : "delivered")")
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                }
                attendanceBar(a)
                leaveRow(a)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func attendanceBar(_ a: Supplier.MonthAttendance) -> some View {
        GeometryReader { proxy in
            let total = CGFloat(max(a.scheduled, 1))
            HStack(spacing: 2) {
                Capsule().fill(tint).frame(width: proxy.size.width * CGFloat(a.present) / total)
                Capsule().fill(Color.deliveryMissed).frame(width: proxy.size.width * CGFloat(a.leaves) / total)
                Spacer(minLength: 0)
            }
            .background(Capsule().fill(Color(.tertiarySystemFill)))
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }

    private func leaveRow(_ a: Supplier.MonthAttendance) -> some View {
        let allowed = a.allowed ?? 0
        return HStack(spacing: Spacing.sm) {
            HStack(spacing: 4) {
                // The allowance in its colour, filled once used; extra leaves in coral.
                ForEach(0..<allowed, id: \.self) { i in
                    Circle()
                        .fill(i < a.leaves ? tint : Color.clear)
                        .overlay(Circle().strokeBorder(tint, lineWidth: 1.5))
                        .frame(width: 10, height: 10)
                }
                ForEach(0..<a.over, id: \.self) { _ in
                    Circle().fill(Color.deliveryMissed).frame(width: 10, height: 10)
                }
            }
            .accessibilityHidden(true)
            Text(leaveText(a))
                .font(.tula(.footnote, weight: a.over > 0 ? .semibold : .regular))
                .foregroundStyle(a.over > 0 ? Color.deliveryMissed : Color.secondary)
            Spacer(minLength: 0)
        }
    }

    private func leaveText(_ a: Supplier.MonthAttendance) -> String {
        let word = supplier.isService ? "leave" : "missed day"
        let leaves = "\(a.leaves) \(a.leaves == 1 ? word : word + "s")"
        guard a.over > 0 else {
            return a.allowed.map { "\(leaves) of \($0) allowed" } ?? leaves
        }
        let cut = a.cut > 0 ? " · −\(Currency.format(a.cut, code: currencyCode))" : ""
        return "\(a.over) over\(cut)"
    }

    // MARK: Pay

    private func payCard(_ a: Supplier.MonthAttendance) -> some View {
        let owed = supplier.tally().due
        return Card(padding: Spacing.lg, cornerRadius: CornerRadius.large) {
            VStack(alignment: .leading, spacing: Spacing.md) {
                Text("\(month.formatted(.dateTime.month(.wide))) pay")
                    .font(.tula(.caption, weight: .bold))
                    .textCase(.uppercase)
                    .foregroundStyle(.secondary)
                Text(payLine(a))
                    .font(.tula(.title3, weight: .bold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                if abs(owed - a.due) > 0.004 {
                    Text("Due now \(Currency.format(owed, code: currencyCode)), since \(supplier.periodStart.formatted(.dateTime.day().month(.abbreviated)))")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                }
                Button { paying = true } label: {
                    Text("Pay & log")
                        .font(.tula(.subheadline, weight: .bold))
                        .foregroundStyle(Color.onBrand)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Capsule().fill(Color.tulaBrandFallback))
                }
                .buttonStyle(PressableScaleStyle(scale: 0.98))
                .disabled(owed <= 0)
                .opacity(owed <= 0 ? 0.5 : 1)
            }
        }
    }

    /// "₹6,000 − ₹400 = ₹5,600", or just the pay with nothing to cut.
    private func payLine(_ a: Supplier.MonthAttendance) -> String {
        let pay = Currency.format(a.pay, code: currencyCode)
        guard a.cut > 0 else { return pay }
        return "\(pay) − \(Currency.format(a.cut, code: currencyCode)) = \(Currency.format(a.due, code: currencyCode))"
    }
}

// MARK: - Calendar

/// Present days filled in the supplier colour, leaves quiet with a coral ×, today outlined, days
/// still to come dashed. Tap a day up to today to switch present and leave.
struct MonthAttendanceCalendar: View {
    let supplier: Supplier
    let month: Date
    let tint: Color
    @Binding var monthOffset: Int
    let onTap: (Date) -> Void

    private enum CellState { case off, present, leave, today, upcoming }

    var body: some View {
        let cal = Calendar.current
        let days = cal.range(of: .day, in: .month, for: month)?.count ?? 30
        let lead = (cal.component(.weekday, from: month) - cal.firstWeekday + 7) % 7
        let today = cal.startOfDay(for: .now)
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let ordered = Array(symbols[(cal.firstWeekday - 1)...] + symbols[..<(cal.firstWeekday - 1)])
        VStack(spacing: 10) {
            HStack {
                Button { monthOffset -= 1 } label: { Image(systemName: "chevron.left").frame(minWidth: 44, minHeight: 44) }
                    .accessibilityLabel("Previous month")
                Spacer()
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .font(.tula(.subheadline, weight: .semibold))
                Spacer()
                Button { monthOffset += 1 } label: { Image(systemName: "chevron.right").frame(minWidth: 44, minHeight: 44) }
                    .disabled(monthOffset >= 0)
                    .accessibilityLabel("Next month")
            }
            .buttonStyle(.borderless)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                // One id space for the whole grid: headers -7…-1, blanks -100…, days 1…31.
                ForEach(-7 ... -1, id: \.self) { i in
                    Text(ordered[i + 7]).font(.tula(.caption2, weight: .bold)).foregroundStyle(.secondary)
                }
                ForEach((0..<lead).map { -100 - $0 }, id: \.self) { _ in Color.clear.frame(height: 40) }
                ForEach(1...days, id: \.self) { number in
                    let day = cal.date(byAdding: .day, value: number - 1, to: month) ?? month
                    cell(day, number: number, state: state(day, today: today))
                }
            }
            HStack(spacing: Spacing.md) {
                DeliveryLegendItem(text: supplier.cameWord, fill: tint)
                DeliveryLegendItem(text: supplier.isService ? "Leave" : "Skipped", showsCross: true)
            }
            .font(.tula(.caption2))
            .foregroundStyle(.secondary)
        }
    }

    private func state(_ day: Date, today: Date) -> CellState {
        guard supplier.isScheduled(day) || supplier.quantity(on: day) > 0 else { return .off }
        if day > today { return .upcoming }
        if supplier.quantity(on: day) == 0 { return .leave }
        return day == today ? .today : .present
    }

    private func cell(_ day: Date, number: Int, state: CellState) -> some View {
        let tappable = state != .off && state != .upcoming
        let present = state == .present || state == .today
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button { if tappable { onTap(day) } } label: {
            VStack(spacing: 1) {
                Text("\(number)")
                    .font(.tula(.footnote, weight: present ? .bold : .semibold))
                    .foregroundStyle(foreground(state))
                if state == .leave {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.deliveryMissed)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 40)
            .background {
                switch state {
                case .present, .today: shape.fill(tint)
                case .leave: shape.fill(Color(.quaternarySystemFill))
                case .upcoming: shape.strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                case .off: Color.clear
                }
            }
            .overlay {
                if Calendar.current.isDateInToday(day) { shape.strokeBorder(Color.primary, lineWidth: 1.5) }
            }
        }
        .buttonStyle(.plain)
        .disabled(!tappable)
        .accessibilityLabel("\(day.formatted(.dateTime.day().month())), \(label(state))")
    }

    private func foreground(_ state: CellState) -> Color {
        switch state {
        case .today, .present: Color.onBrand
        case .leave: Color.secondary
        case .off, .upcoming: Color(.tertiaryLabel)
        }
    }

    private func label(_ state: CellState) -> String {
        switch state {
        case .off: "not due"
        case .upcoming: "still to come"
        case .leave: supplier.missedWord.lowercased()
        case .present, .today: supplier.cameWord.lowercased()
        }
    }
}
