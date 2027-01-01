import SwiftUI
import SwiftData

/// Triage for expenses that arrived without a category — mostly bank
/// alerts whose payee is a UPI QR code nobody can read.
///
/// The queue is optional by design: uncategorised spends already count in
/// totals, "Accept" (or a week of silence, see `ExpenseReviewPolicy`)
/// clears them without a category, and the queue can never pile up.
/// Rows are grouped so one decision covers many: repeat payees (a learned
/// rule then handles future payments), people, and small payments.
struct ReviewQueueView: View {
    @Environment(\.modelContext) private var context
    @AppStorage("primaryCurrencyCode") private var currencyCode: String = "INR"

    @Query(
        filter: #Predicate<Expense> { $0.category == nil && $0.reviewedAt == nil },
        sort: \Expense.date, order: .reverse
    )
    private var queriedPending: [Expense]

    /// Hidden private/vault items and week-old ones are left out.
    private var pending: [Expense] {
        PrivacySession.shared.visible(queriedPending).filter { $0.needsReview }
    }

    @Query(sort: \Category.sortOrder) private var queriedCategories: [Category]
    private var categories: [Category] {
        PrivacySession.shared.visibleCategories(queriedCategories).filter { !$0.isArchived }
    }

    @State private var picking: ReviewTarget?
    @State private var confirmingAcceptAll = false
    @State private var expanded: Set<String> = []
    @State private var toast: ReviewToast?
    @State private var showingPaywall = false

    /// "Small" in the user's primary currency. Only a grouping aid.
    private static let smallLimit: Double = 100
    private static let smallSectionKey = "section.small"

    // MARK: - Body

    var body: some View {
        let items = pending
        Group {
            if items.isEmpty {
                allCaughtUp
            } else {
                list(ReviewSections(items, smallLimit: Self.smallLimit), quick: quickCategories)
            }
        }
        .background(Color.tulaBackground)
        .countsUse(.review)
        .navigationTitle("Review")
        .tulaNavigationSubtitle(subtitle(count: items.count))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if !items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Accept all") { confirmingAcceptAll = true }
                }
            }
        }
        .confirmationDialog(
            "Accept \(items.count) uncategorised \(items.count == 1 ? "expense" : "expenses")?",
            isPresented: $confirmingAcceptAll,
            titleVisibility: .visible
        ) {
            Button("Accept all") { accept(items) }
        } message: {
            Text("They stay in your totals, and you can still categorise them from All Expenses.")
        }
        .sheet(item: $picking) { target in
            CategoryPickerSheet(categories: categories) { category in
                picking = nil
                assign(category, to: target.expenses, payee: target.payee)
            }
        }
        .overlay(alignment: .bottom) { toastView }
        .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: toast?.id)
        .task(id: toast?.id) {
            guard toast != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { toast = nil }
        }
    }

    private func subtitle(count: Int) -> String {
        switch count {
        case 0: return "All caught up"
        case 1: return "1 expense to review"
        default: return "\(count) expenses to review"
        }
    }

    /// Most-used categories, offered straight from each row's menu.
    private var quickCategories: [Category] {
        Array(categories.sorted { $0.expenses.count > $1.expenses.count }.prefix(6))
    }

    // MARK: - List

    private func list(_ sections: ReviewSections, quick: [Category]) -> some View {
        List {
            Section {
                Text("These already count in your totals. Swipe right to accept one as it is; anything left here is accepted automatically after 7 days.")
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
            }

            if !sections.repeats.isEmpty {
                Section {
                    ForEach(sections.repeats) { group in
                        groupRows(group, quick: quick)
                    }
                } header: {
                    Text("Repeat payees")
                        .font(.tula(.subheadline, weight: .medium))
                } footer: {
                    Text("A category picked here also covers this payee's future payments.")
                        .font(.tula(.footnote))
                }
            }

            if !sections.people.isEmpty {
                Section {
                    ForEach(sections.people) { group in
                        groupRows(group, quick: quick)
                    }
                } header: {
                    Text("People")
                        .font(.tula(.subheadline, weight: .medium))
                } footer: {
                    Text("Lent or paid back a loan? Pick it from the tag menu to move it to Lend & Borrow.")
                        .font(.tula(.footnote))
                }
            }

            if !sections.small.isEmpty {
                Section {
                    smallRows(sections.small, quick: quick)
                } header: {
                    Text("Under \(Currency.format(Self.smallLimit, code: currencyCode))")
                        .font(.tula(.subheadline, weight: .medium))
                }
            }

            if !sections.other.isEmpty {
                Section {
                    ForEach(sections.other) { expense in
                        itemRow(expense, quick: quick)
                    }
                } header: {
                    Text(sections.isOnlyOther ? "To review" : "Everything else")
                        .font(.tula(.subheadline, weight: .medium))
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .animation(.default, value: pending.map(\.id))
    }

    // MARK: - Rows

    @ViewBuilder
    private func groupRows(_ group: ReviewGroup, quick: [Category]) -> some View {
        if group.expenses.count == 1, let only = group.expenses.first {
            itemRow(only, quick: quick)
        } else {
            let isOpen = expanded.contains(group.id)
            row(
                title: group.payee.title,
                subtitle: groupSubtitle(group),
                amount: group.total,
                icon: group.payee.kind.systemImage,
                expenses: group.expenses,
                payee: group.payee,
                quick: quick,
                expansion: isOpen
            ) {
                toggle(group.id)
            }
            if isOpen {
                ForEach(group.expenses) { expense in
                    childRow(expense, payee: group.payee, quick: quick)
                }
            }
        }
    }

    private func itemRow(_ expense: Expense, quick: [Category]) -> some View {
        let payee = ReviewCounterparty(merchant: expense.merchant)
        var parts: [String] = []
        if let detail = payee?.detail { parts.append(detail) }
        if let account = expense.account { parts.append(account.name) }
        parts.append(relativeDate(expense.date))
        return row(
            title: payee?.title ?? "Untagged spend",
            subtitle: parts.joined(separator: " · "),
            amount: expense.amount,
            icon: payee?.kind.systemImage ?? "questionmark",
            expenses: [expense],
            payee: payee,
            quick: quick
        ) {
            picking = ReviewTarget(expenses: [expense], payee: payee)
        }
    }

    /// One payment inside an expanded group: the payee is already in the
    /// group row, so this row leads with when.
    private func childRow(_ expense: Expense, payee: ReviewCounterparty?,
                          quick: [Category]) -> some View {
        row(
            title: expense.date.formatted(.dateTime.day().month(.abbreviated).hour().minute()),
            subtitle: expense.account?.name ?? "",
            amount: expense.amount,
            icon: "circle.fill",
            expenses: [expense],
            payee: payee,
            quick: quick,
            indent: true
        ) {
            picking = ReviewTarget(expenses: [expense], payee: payee)
        }
    }

    /// The row every section uses. Tap does `onTap`; the tag menu picks a
    /// category for all of `expenses`; swipe right accepts, left removes.
    private func row(title: String, subtitle: String, amount: Double, icon: String,
                     expenses: [Expense], payee: ReviewCounterparty?, quick: [Category],
                     indent: Bool = false, expansion: Bool? = nil,
                     onTap: @escaping () -> Void) -> some View {
        let iconFont: Font = indent ? .system(size: 6) : .subheadline.weight(.semibold)
        let titleFont: Font = indent ? .subheadline : .body.weight(.medium)
        let amountFont: Font = indent ? .subheadline : .body.weight(.semibold)
        let iconBackground = Color.secondary.opacity(indent ? 0 : 0.12)
        return HStack(spacing: 12) {
            Image(systemName: icon)
                .font(iconFont)
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                .background(iconBackground, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(titleFont)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(Currency.format(amount, code: currencyCode))
                .font(amountFont)
                .monospacedDigit()
            if let expansion {
                Image(systemName: "chevron.right")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .rotationEffect(.degrees(expansion ? 90 : 0))
            }
            categoryMenu(for: expenses, payee: payee, quick: quick)
        }
        .padding(.leading, indent ? 20 : 0)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                accept(expenses)
            } label: {
                Label("Accept", systemImage: "checkmark")
            }
            .tint(.green)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                discard(expenses)
            } label: {
                Label("Not spending", systemImage: "trash")
            }
        }
    }

    private func categoryMenu(for expenses: [Expense], payee: ReviewCounterparty?,
                              quick: [Category]) -> some View {
        Menu {
            if let payee, payee.kind == .person {
                Button {
                    if DebtLedger.canAddPrincipal {
                        moveToLedger(expenses, person: payee.title, direction: .lent, kind: .principal)
                    } else {
                        showingPaywall = true
                    }
                } label: {
                    Label(DebtLedger.canAddPrincipal ? "Lent to \(payee.title)" : "Lent to \(payee.title) · Plus",
                          systemImage: DebtLedger.canAddPrincipal ? "arrow.up.right" : "lock.fill")
                }
                if let owed = DebtLedger.bestOpenMatch(for: payee.title, direction: .borrowed, in: context) {
                    Button {
                        moveToLedger(expenses, person: owed.person, direction: .borrowed, kind: .repayment)
                    } label: {
                        Label("Paid back \(PersonName(owed.person).shown)", systemImage: "arrow.uturn.left")
                    }
                }
                Divider()
            }
            ForEach(quick) { category in
                Button {
                    assign(category, to: expenses, payee: payee)
                } label: {
                    Label(category.name, systemImage: category.iconKey)
                }
            }
            Divider()
            Button {
                picking = ReviewTarget(expenses: expenses, payee: payee)
            } label: {
                Label("All categories…", systemImage: "square.grid.2x2")
            }
        } label: {
            Image(systemName: "tag.circle.fill")
                .font(.tula(.title2))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(Color.accentColor)
        }
        .menuOrder(.fixed)
        .accessibilityLabel("Choose category")
    }

    /// Collapsed by default: a count, one bulk category, one bulk accept.
    @ViewBuilder
    private func smallRows(_ items: [Expense], quick: [Category]) -> some View {
        let isOpen = expanded.contains(Self.smallSectionKey)
        let total = items.reduce(0) { $0 + $1.amount }
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(items.count) small payments")
                    .font(.tula(.body, weight: .medium))
                Text(isOpen ? "Tap to hide" : "Tap to see them")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(Currency.format(total, code: currencyCode))
                .font(.tula(.body, weight: .semibold))
                .monospacedDigit()
            Image(systemName: "chevron.right")
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
        }
        .contentShape(Rectangle())
        .onTapGesture { toggle(Self.smallSectionKey) }

        // Explicit button styles keep each control's tap its own; plain
        // buttons in one List row all fire together.
        HStack(spacing: 10) {
            Menu {
                ForEach(quick) { category in
                    Button {
                        assign(category, to: items, payee: nil)
                    } label: {
                        Label(category.name, systemImage: category.iconKey)
                    }
                }
                Divider()
                Button {
                    picking = ReviewTarget(expenses: items, payee: nil)
                } label: {
                    Label("All categories…", systemImage: "square.grid.2x2")
                }
            } label: {
                Label("Set category", systemImage: "tag")
                    .frame(maxWidth: .infinity)
            }
            .menuOrder(.fixed)
            .buttonStyle(.bordered)

            Button {
                accept(items)
            } label: {
                Label("Accept all", systemImage: "checkmark")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.green)
        }
        .font(.tula(.subheadline, weight: .medium))

        if isOpen {
            ForEach(items) { expense in
                itemRow(expense, quick: quick)
            }
        }
    }

    private func groupSubtitle(_ group: ReviewGroup) -> String {
        var parts: [String] = []
        if let detail = group.payee.detail { parts.append(detail) }
        parts.append("\(group.expenses.count) payments")
        if let latest = group.expenses.map(\.date).max() {
            parts.append(relativeDate(latest))
        }
        return parts.joined(separator: " · ")
    }

    private func toggle(_ key: String) {
        Haptics.tap()
        withAnimation(.snappy) {
            if expanded.contains(key) {
                expanded.remove(key)
            } else {
                expanded.insert(key)
            }
        }
    }

    // MARK: - All Caught Up

    private var allCaughtUp: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 56, weight: .light))
                .foregroundStyle(.green.opacity(0.85))
            Text("All caught up")
                .font(.tula(.title3, weight: .semibold))
            Text("Nothing is waiting for a category.")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 32)
    }

    // MARK: - Writes

    private func assign(_ category: Category, to expenses: [Expense],
                        payee: ReviewCounterparty?) {
        let touched = expenses.filter { $0.category == nil }.count
        let undo = ReviewActions.assign(category, to: expenses, payee: payee, in: context)
        guard !undo.isEmpty else { return }
        Haptics.success()
        didWrite(undo.categorised.map(\.id))

        let message: String
        if undo.learnedRule != nil, let payee {
            let extra = undo.categorised.count - touched
            let name = payee.detail ?? payee.title
            message = "\(name) is \(category.name) from now on"
                + (extra > 0 ? " · \(extra) more updated" : "")
        } else if touched == 1 {
            message = "Marked \(category.name)"
        } else {
            message = "\(touched) marked \(category.name)"
        }
        toast = ReviewToast(message: message, undo: undo)
    }

    private func accept(_ expenses: [Expense]) {
        let undo = ReviewActions.accept(expenses, in: context)
        guard !undo.isEmpty else { return }
        Haptics.success()
        didWrite(undo.accepted.map(\.id))
        let count = undo.accepted.count
        toast = ReviewToast(message: count == 1 ? "Accepted as uncategorised" : "\(count) accepted as uncategorised",
                            undo: undo)
    }

    private func discard(_ expenses: [Expense]) {
        let ids = expenses.map(\.id)
        let undo = ReviewActions.discard(expenses, in: context)
        guard !undo.isEmpty else { return }
        Haptics.warning()
        didWrite(ids)
        NotificationManager.refreshDailyReminder(using: context)
        toast = ReviewToast(message: ids.count == 1 ? "Removed" : "\(ids.count) removed", undo: undo)
    }

    private func moveToLedger(_ expenses: [Expense], person: String,
                              direction: DebtDirection, kind: DebtEntryKind) {
        let ids = expenses.map(\.id)
        do {
            let undo = try ReviewActions.moveToLedger(expenses, person: person, direction: direction,
                                                      kind: kind, in: context)
            Haptics.success()
            didWrite(ids)
            let verb = kind == .repayment ? "Paid back" : "Lent to"
            toast = ReviewToast(message: "\(verb) \(person) · not counted as spending", undo: undo)
        } catch {
            Haptics.error()
        }
    }

    private func didWrite(_ expenseIDs: [UUID]) {
        ReviewNotifications.clearDelivered(for: expenseIDs)
        WidgetRefresh.refresh(using: context)
    }

    private func undo(_ toast: ReviewToast) {
        toast.undo.revert(in: context)
        WidgetRefresh.refresh(using: context)
        NotificationManager.refreshDailyReminder(using: context)
        Haptics.success()
        self.toast = nil
    }

    // MARK: - Toast

    @ViewBuilder
    private var toastView: some View {
        if let toast {
            HStack(spacing: 12) {
                Text(toast.message)
                    .font(.tula(.subheadline, weight: .medium))
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("Undo") { undo(toast) }
                    .font(.tula(.subheadline, weight: .semibold))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func relativeDate(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}

// MARK: - Grouping

private struct ReviewTarget: Identifiable {
    let id = UUID()
    let expenses: [Expense]
    let payee: ReviewCounterparty?
}

private struct ReviewToast: Identifiable {
    let id = UUID()
    let message: String
    let undo: ReviewUndo
}

private struct ReviewGroup: Identifiable {
    let payee: ReviewCounterparty
    var expenses: [Expense]
    var id: String { payee.key }
    var total: Double { expenses.reduce(0) { $0 + $1.amount } }
}

/// Pending expenses split into the sections the queue shows.
///
/// People get their own section whatever the count. Any other payee seen
/// more than once is a repeat. What's left splits by amount — but a
/// "small" section of one or two rows saves nothing, so those stay put.
private struct ReviewSections {
    var repeats: [ReviewGroup] = []
    var people: [ReviewGroup] = []
    var small: [Expense] = []
    var other: [Expense] = []

    var isOnlyOther: Bool { repeats.isEmpty && people.isEmpty && small.isEmpty }

    private static let minimumSmallSection = 3

    init(_ pending: [Expense], smallLimit: Double) {
        var groups: [String: ReviewGroup] = [:]
        var order: [String] = []
        var loose: [Expense] = []
        for expense in pending {
            guard let payee = ReviewCounterparty(merchant: expense.merchant) else {
                loose.append(expense)
                continue
            }
            if groups[payee.key] == nil {
                order.append(payee.key)
                groups[payee.key] = ReviewGroup(payee: payee, expenses: [])
            }
            groups[payee.key]?.expenses.append(expense)
        }
        for key in order {
            guard let group = groups[key] else { continue }
            if group.payee.kind == .person {
                people.append(group)
            } else if group.expenses.count > 1 {
                repeats.append(group)
            } else {
                loose.append(contentsOf: group.expenses)
            }
        }
        repeats.sort {
            $0.expenses.count != $1.expenses.count
                ? $0.expenses.count > $1.expenses.count
                : $0.total > $1.total
        }
        loose.sort { $0.date > $1.date }

        let smallOnes = loose.filter { $0.amount <= smallLimit }
        if smallOnes.count >= Self.minimumSmallSection {
            small = smallOnes
            other = loose.filter { $0.amount > smallLimit }
        } else {
            other = loose
        }
    }
}

private extension ReviewCounterparty.Kind {
    var systemImage: String {
        switch self {
        case .merchant: return "storefront"
        case .code: return "qrcode"
        case .person: return "person.fill"
        }
    }
}

// MARK: - Category Picker Sheet (overflow)

/// Grid-style picker used when "More" is tapped from a review chip row.
/// Surfaces every active category, not just the suggested four.
struct CategoryPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let categories: [Category]
    let onPick: (Category) -> Void

    private let columns = [
        GridItem(.adaptive(minimum: 100, maximum: 200), spacing: 12)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(categories) { cat in
                        Button {
                            Haptics.tap()
                            onPick(cat)
                        } label: {
                            categoryTile(cat)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color.tulaBackground)
            .navigationTitle("Choose Category")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func categoryTile(_ cat: Category) -> some View {
        let color = Color(hex: cat.colorHex)
        return VStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.15))
                    .frame(width: 48, height: 48)
                Image(systemName: cat.iconKey)
                    .font(.tula(.title3, weight: .medium))
                    .foregroundStyle(color)
            }
            Text(cat.name)
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
    }
}
