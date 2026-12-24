//
//  Reimbursements.swift
//  Tula
//
//  Bills that money comes back for: a work claim or a refund. While waiting
//  the bill is still spending (claims get paid late, in part or not at all);
//  once money is back, that part isn't, and it raises the balance of the
//  account it came into. One payment can cover several bills (a yearly car
//  allowance): it's split across them in proportion. A friend paying you
//  back is Lend & borrow, not this. Android's reimbursements follow the same
//  rules (`Reimbursement` in Models.swift).
//

import SwiftUI
import SwiftData
import UserNotifications

// MARK: - Form state

/// The form's copy of an expense's reimbursement, applied on Save.
struct ReimburseDraft: Equatable {
    var kind: ReimburseKind?
    var payer: String = ""
    /// nil = the whole amount.
    var expected: Double?
    var received: Double?
    var receivedAt: Date?
    var accountID: UUID?

    init() {}

    @MainActor
    init(_ expense: Expense) {
        kind = expense.reimbursement
        payer = expense.reimbursePayer ?? ""
        expected = expense.reimburseExpected
        received = expense.reimbursedAmount
        receivedAt = expense.reimbursedAt
        accountID = expense.reimbursedToAccountID
    }

    var isSet: Bool { kind != nil }
    var isReceived: Bool { kind != nil && receivedAt != nil }

    func expectedAmount(of amount: Double) -> Double { expected ?? amount }

    @MainActor
    func apply(to expense: Expense) {
        let wasAwaiting = expense.isAwaitingReimbursement
        guard let kind else {
            expense.clearReimbursement()
            ReimbursementNotifications.cancelReminder(for: expense.id)
            return
        }
        if let receivedAt {
            expense.reimburseKind = kind.rawValue
            expense.reimbursePayer = payer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : String(payer.prefix(TextLimits.name))
            expense.reimburseExpected = expected
            expense.markReceived(received ?? expectedAmount(of: expense.amount), on: receivedAt, into: accountID)
            ReimbursementNotifications.cancelReminder(for: expense.id)
        } else {
            expense.markAwaiting(kind, payer: payer, expected: expected)
            if !wasAwaiting { ReimbursementNotifications.scheduleReminder(for: expense) }
        }
    }
}

// MARK: - Editor sheet

/// Set who pays a bill back and how much, or record that it came back.
struct ReimbursementSheet: View {
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode
    @Query(filter: #Predicate<Account> { !$0.isArchived && !$0.isVault }, sort: \Account.sortOrder)
    private var accounts: [Account]

    let amount: Double
    let paidFrom: UUID?
    /// Opens straight on "Got money back" (from a row's menu).
    var startReceived = false
    let onDone: (ReimburseDraft) -> Void

    @State private var draft: ReimburseDraft
    @State private var receivedMode: Bool
    @State private var expectedText: String
    @State private var receivedText: String

    init(draft: ReimburseDraft, amount: Double, paidFrom: UUID?, startReceived: Bool = false,
         onDone: @escaping (ReimburseDraft) -> Void) {
        self.amount = amount
        self.paidFrom = paidFrom
        self.startReceived = startReceived
        self.onDone = onDone
        var start = draft
        if start.kind == nil { start.kind = .work }
        _draft = State(initialValue: start)
        _receivedMode = State(initialValue: startReceived || draft.isReceived)
        _expectedText = State(initialValue: Self.text(draft.expected ?? amount))
        _receivedText = State(initialValue: Self.text(draft.received ?? draft.expected ?? amount))
    }

    private static func text(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
    }

    private var expectedValue: Double? { Double(expectedText.replacingOccurrences(of: ",", with: "")) }
    private var receivedValue: Double? { Double(receivedText.replacingOccurrences(of: ",", with: "")) }

    private var canSave: Bool {
        if receivedMode { return (receivedValue ?? 0) > 0 }
        return (expectedValue ?? 0) > 0
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Who pays it back", selection: Binding(get: { draft.kind ?? .work }, set: { draft.kind = $0 })) {
                        Text("Work").tag(ReimburseKind.work)
                        Text("Refund").tag(ReimburseKind.refund)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())

                    TextField(draft.kind == .refund ? "Shop or app, e.g. Amazon" : "Company or client", text: $draft.payer)
                        .textInputAutocapitalization(.words)
                        .limitText($draft.payer, to: TextLimits.name)
                } footer: {
                    Text(draft.kind == .refund
                         ? "A return, a cancelled order or ticket."
                         : "Office travel, client lunches, anything you'll claim.")
                        .font(.tula(.footnote))
                }

                Section {
                    Toggle("Already got it back", isOn: $receivedMode.animation(.snappy(duration: 0.25)))
                    if receivedMode {
                        amountField("Amount back", text: $receivedText)
                        DatePicker("On", selection: Binding(get: { draft.receivedAt ?? .now }, set: { draft.receivedAt = $0 }),
                                   displayedComponents: .date)
                        Picker("Into", selection: Binding(get: { draft.accountID ?? paidFrom }, set: { draft.accountID = $0 })) {
                            Text("No account").tag(UUID?.none)
                            ForEach(accounts) { account in
                                Text(account.name).tag(Optional(account.id))
                            }
                        }
                    } else {
                        amountField("Expected back", text: $expectedText)
                    }
                } footer: {
                    Text(receivedMode
                         ? "What came back isn't counted as spending, and it's added to that account."
                         : "Still counts as spending until it comes back. Tula reminds you in 2 weeks.")
                        .font(.tula(.footnote))
                }

                Section {
                    Label("A friend paying you back? Use Lend & borrow.", systemImage: "person.2")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                }
            }
            .tulaKeyboardDismissal()
            .navigationTitle(receivedMode ? "Got money back" : "Paid back")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done)
                        .disabled(!canSave)
                        .font(.tula(.subheadline, weight: .semibold))
                }
            }
        }
    }

    private func amountField(_ label: String, text: Binding<String>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(Currency.symbol(for: currencyCode)).foregroundStyle(.secondary)
            TextField("0", text: text)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(maxWidth: 120)
        }
    }

    private func done() {
        var result = draft
        let expected = expectedValue.map { min($0, amount) }
        result.expected = expected.flatMap { abs($0 - amount) < 0.005 ? nil : $0 }
        if receivedMode {
            result.received = receivedValue
            result.receivedAt = draft.receivedAt ?? .now
            result.accountID = draft.accountID ?? paidFrom
        } else {
            result.received = nil
            result.receivedAt = nil
            result.accountID = nil
        }
        onDone(result)
        dismiss()
    }
}

// MARK: - In the expense form

/// The expense form's row: "Getting money back?" until set, then its state.
struct ReimbursementCard: View {
    @Binding var draft: ReimburseDraft
    let amount: Double
    let paidFrom: UUID?
    @PrimaryCurrency private var currencyCode
    @State private var editing = false

    var body: some View {
        Card(padding: 0, cornerRadius: CornerRadius.medium) {
            if draft.isSet {
                VStack(spacing: 0) {
                    Button { editing = true } label: {
                        HStack(spacing: Spacing.md) {
                            ReimbursementIcon(received: draft.isReceived)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(title)
                                    .font(.tula(.subheadline, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(subtitle)
                                    .font(.tula(.caption))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(Spacing.lg)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if !draft.isReceived {
                        Divider().padding(.leading, 56)
                        HStack(spacing: Spacing.sm) {
                            Button("Got it back") {
                                draft.received = draft.expectedAmount(of: amount)
                                draft.receivedAt = .now
                                draft.accountID = draft.accountID ?? paidFrom
                            }
                            .font(.tula(.subheadline, weight: .semibold))
                            Spacer()
                            Button("Not coming back", role: .destructive) { draft = ReimburseDraft() }
                                .font(.tula(.subheadline))
                        }
                        .buttonStyle(.borderless)
                        .padding(.horizontal, Spacing.lg)
                        .padding(.vertical, Spacing.md)
                    }
                }
            } else {
                Button { editing = true } label: {
                    HStack(spacing: Spacing.md) {
                        Image(systemName: "arrow.uturn.backward.circle")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(Color.tulaBrandFallback)
                            .frame(width: 28)
                        Text("Getting money back?")
                            .font(.tula(.subheadline, weight: .medium))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text("Work claim or refund")
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                    }
                    .padding(Spacing.lg)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .sheet(isPresented: $editing) {
            ReimbursementSheet(draft: draft, amount: amount, paidFrom: paidFrom) { draft = $0 }
                .presentationDetents([.medium, .large])
        }
    }

    private var payerSuffix: String {
        let payer = draft.payer.trimmingCharacters(in: .whitespaces)
        return payer.isEmpty ? "" : " from \(payer)"
    }

    private var title: String {
        if draft.isReceived {
            return "Got \(Currency.format(draft.received ?? 0, code: currencyCode)) back\(payerSuffix)"
        }
        return "Waiting for \(Currency.format(draft.expectedAmount(of: amount), code: currencyCode))\(payerSuffix)"
    }

    private var subtitle: String {
        if draft.isReceived, let date = draft.receivedAt {
            return "\(draft.kind?.label ?? "") · \(date.formatted(.dateTime.day().month(.abbreviated)))"
        }
        return "\(draft.kind?.label ?? "") · counts as spending until it's back"
    }
}

struct ReimbursementIcon: View {
    let received: Bool
    var body: some View {
        Image(systemName: received ? "checkmark.circle.fill" : "clock.arrow.circlepath")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(received ? Color.green : Color.orange)
            .frame(width: 28)
    }
}

// MARK: - Rows

/// "Waiting · ₹2,400" or "Got back ₹2,400", under an expense in lists.
struct ReimbursementTag: View {
    let expense: Expense
    @PrimaryCurrency private var currencyCode

    var body: some View {
        if expense.reimburseKind != nil {
            let received = expense.reimbursedAt != nil
            let value = received ? (expense.reimbursedAmount ?? 0) : expense.reimburseExpectedAmount
            Text(received ? "Got back \(Currency.format(value, code: currencyCode))"
                          : "Waiting · \(Currency.format(value, code: currencyCode))")
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(received ? Color.green : Color.orange)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill((received ? Color.green : Color.orange).opacity(0.14)))
                .accessibilityLabel(received ? "Paid back" : "Waiting to be paid back")
        }
    }
}

// MARK: - Home and the waiting list

/// On Home while anything is waiting: the total and how many bills.
struct AwaitingReimbursementCard: View {
    @Query(filter: #Predicate<Expense> { $0.reimburseKind != nil && $0.reimbursedAt == nil })
    private var waiting: [Expense]
    @PrimaryCurrency private var currencyCode
    @State private var showingList = false

    var body: some View {
        if !waiting.isEmpty {
            let total = waiting.reduce(0) { $0 + $1.reimburseExpectedAmount }
            Button { showingList = true } label: {
                HStack(spacing: Spacing.md) {
                    ReimbursementIcon(received: false)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(Currency.format(total, code: currencyCode)) waiting to be paid back")
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("\(waiting.count) \(waiting.count == 1 ? "bill" : "bills") · tap when money comes in")
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(Spacing.lg)
                .background(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous).fill(Color.tulaCardSurface))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showingList) {
                NavigationStack { AwaitingReimbursementsView() }
            }
        }
    }
}

/// Everything waiting to be paid back, by who owes it, with Got it back on each.
struct AwaitingReimbursementsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<Expense> { $0.reimburseKind != nil && $0.reimbursedAt == nil },
           sort: \Expense.date, order: .reverse)
    private var waiting: [Expense]
    @PrimaryCurrency private var currencyCode
    @State private var receiving: Expense?
    @State private var showingMoneyBack = false

    private var groups: [(payer: String, items: [Expense])] {
        let grouped = Dictionary(grouping: waiting) { $0.reimbursePayer ?? ($0.reimbursement == .refund ? "Refunds" : "Work") }
        return grouped.map { ($0.key, $0.value) }
            .sorted { $0.items.reduce(0) { $0 + $1.reimburseExpectedAmount } > $1.items.reduce(0) { $0 + $1.reimburseExpectedAmount } }
    }

    var body: some View {
        List {
            if waiting.isEmpty {
                ContentUnavailableView("Nothing waiting", systemImage: "checkmark.circle",
                                       description: Text("Bills you're getting money back for show up here."))
            }
            ForEach(groups, id: \.payer) { group in
                Section {
                    ForEach(group.items) { expense in
                        row(expense)
                    }
                } header: {
                    HStack {
                        Text(group.payer)
                        Spacer()
                        Text(Currency.format(group.items.reduce(0) { $0 + $1.reimburseExpectedAmount }, code: currencyCode))
                            .monospacedDigit()
                    }
                    .font(.tula(.footnote, weight: .semibold))
                    .textCase(nil)
                }
            }
        }
        .navigationTitle("Waiting to be paid back")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            ToolbarItem(placement: .bottomBar) {
                Button { showingMoneyBack = true } label: {
                    Label("One payment for several bills", systemImage: "square.stack.3d.up")
                        .font(.tula(.subheadline, weight: .semibold))
                }
            }
        }
        .sheet(isPresented: $showingMoneyBack) { MoneyBackSheet() }
        .sheet(item: $receiving) { expense in
            ReimbursementSheet(draft: ReimburseDraft(expense), amount: expense.amount,
                               paidFrom: expense.account?.id, startReceived: true) { draft in
                draft.apply(to: expense)
                context.safeSave()
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func row(_ expense: Expense) -> some View {
        let days = Calendar.current.dateComponents([.day], from: expense.date, to: .now).day ?? 0
        return HStack(spacing: Spacing.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(expense.merchant ?? expense.note ?? expense.category?.name ?? "Expense")
                    .font(.tula(.subheadline, weight: .semibold))
                    .lineLimit(1)
                Text("\(expense.date.formatted(.dateTime.day().month(.abbreviated))) · \(days) \(days == 1 ? "day" : "days") ago")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(Currency.format(expense.reimburseExpectedAmount, code: currencyCode))
                .font(.tula(.subheadline, weight: .semibold))
                .monospacedDigit()
        }
        .swipeActions(edge: .trailing) {
            Button("Got it back") { receiving = expense }.tint(.green)
            Button("Not coming back", role: .destructive) {
                expense.clearReimbursement()
                ReimbursementNotifications.cancelReminder(for: expense.id)
                context.safeSave()
            }
        }
        .contextMenu {
            Button { receiving = expense } label: { Label("Got it back", systemImage: "checkmark.circle") }
            Button(role: .destructive) {
                expense.clearReimbursement()
                ReimbursementNotifications.cancelReminder(for: expense.id)
                context.safeSave()
            } label: { Label("Not coming back", systemImage: "xmark.circle") }
        }
    }
}

// MARK: - Matching bank credits

/// A pending reimbursement a bank credit probably pays: the payer's name in
/// the alert, else the only one waiting for that amount (within ₹1).
@MainActor
enum ReimbursementMatcher {
    static func bestMatch(amount: Double, counterparty: String?, message: String, in context: ModelContext) -> Expense? {
        let waiting = (try? context.fetch(FetchDescriptor<Expense>(
            predicate: #Predicate { $0.reimburseKind != nil && $0.reimbursedAt == nil }
        ))) ?? []
        let close = waiting.filter { abs($0.reimburseExpectedAmount - amount) <= 1 }
        let text = ((counterparty ?? "") + " " + message).lowercased()
        let byName = waiting.filter { expense in
            guard let payer = expense.reimbursePayer?.lowercased(), payer.count >= 3 else { return false }
            return text.contains(payer)
        }
        if let named = byName.first(where: { abs($0.reimburseExpectedAmount - amount) <= 1 }) ?? (byName.count == 1 ? byName.first : nil) {
            return named
        }
        return close.count == 1 ? close.first : nil
    }
}

// MARK: - Notifications

/// The 2-week reminder, and "₹2,400 came in: from Agridence?" on a matching
/// bank credit. Nothing is marked without a tap.
@MainActor
enum ReimbursementNotifications {
    static let creditCategoryID = "tula.reimburse.credit"
    static let reminderDays = 14
    private static let confirmActionID = "tula.reimburse.confirm"
    private static let declineActionID = "tula.reimburse.decline"

    static func notificationCategories() -> [UNNotificationCategory] {
        [UNNotificationCategory(
            identifier: creditCategoryID,
            actions: [
                UNNotificationAction(identifier: confirmActionID, title: "Mark as paid back", options: []),
                UNNotificationAction(identifier: declineActionID, title: "Not this", options: []),
            ],
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: NotificationPrivacy.hiddenPreviewPlaceholder,
            options: []
        )]
    }

    static func handles(categoryID: String) -> Bool { categoryID == creditCategoryID }

    private static func reminderID(_ id: UUID) -> String { "tula.reimburse.remind.\(id.uuidString)" }

    static func scheduleReminder(for expense: Expense) {
        let code = expense.account?.currencyCode ?? UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let content = UNMutableNotificationContent()
        let from = expense.reimbursePayer.map { " from \($0)" } ?? ""
        content.title = "Still waiting for \(Currency.format(expense.reimburseExpectedAmount, code: code))\(from)?"
        content.body = "\(expense.merchant ?? "A bill") on \(expense.date.formatted(.dateTime.day().month(.abbreviated))). Mark it once it's back."
        content.threadIdentifier = "tula.reimburse"
        NotificationPrivacy.apply(to: content, kind: .expense, containsPrivate: expense.isPrivate || expense.account?.isVault == true)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(reminderDays * 24 * 3600), repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: reminderID(expense.id), content: content, trigger: trigger))
    }

    static func cancelReminder(for id: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [reminderID(id)])
    }

    /// A bank credit that looks like money coming back for `expense`.
    static func proposeReceived(_ expense: Expense, amount: Double, date: Date, accountID: UUID?, message: String) {
        let code = UserDefaults.standard.string(forKey: "primaryCurrencyCode") ?? "INR"
        let content = UNMutableNotificationContent()
        content.title = "\(Currency.format(amount, code: code)) came in"
        let from = expense.reimbursePayer.map { "from \($0)" } ?? "back"
        content.body = "Is this \(from) for \(expense.merchant ?? "your bill") on \(expense.date.formatted(.dateTime.day().month(.abbreviated)))?"
        content.categoryIdentifier = creditCategoryID
        content.threadIdentifier = "tula.reimburse"
        content.userInfo = [
            "expenseID": expense.id.uuidString,
            "amount": amount,
            "date": date.timeIntervalSince1970,
            "accountID": accountID?.uuidString ?? "",
        ]
        NotificationPrivacy.apply(to: content, kind: .expense, containsPrivate: expense.isPrivate || expense.account?.isVault == true)
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: "tula.reimburse.credit.\(expense.id.uuidString)", content: content, trigger: nil))
    }

    static func handle(_ response: UNNotificationResponse) {
        guard response.actionIdentifier == confirmActionID,
              let container = RecurringConfirmationHandler.sharedContainer() else { return }
        let info = response.notification.request.content.userInfo
        let context = ModelContext(container)
        guard let id = (info["expenseID"] as? String).flatMap({ UUID(uuidString: $0) }),
              let expense = try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.id == id })).first,
              expense.isAwaitingReimbursement,
              let amount = info["amount"] as? Double, amount > 0 else { return }
        let date = (info["date"] as? TimeInterval).map(Date.init(timeIntervalSince1970:)) ?? .now
        let account = (info["accountID"] as? String).flatMap { UUID(uuidString: $0) } ?? expense.account?.id
        expense.markReceived(amount, on: date, into: account)
        cancelReminder(for: expense.id)
        try? context.save()
    }
}

// MARK: - One payment for several bills

/// Splits one payment across bills in proportion to what each still counts as
/// spending, in paise. Anything beyond the bills goes on the last one (its
/// spending floors at 0, but the account still gets the whole payment).
nonisolated enum ReimbursementSplit {
    static func shares(payment: Double, remaining: [Double]) -> [Double] {
        let pay = Int64((payment * 100).rounded())
        let parts = remaining.map { max(0, Int64(($0 * 100).rounded())) }
        let total = parts.reduce(0, +)
        guard !parts.isEmpty, pay > 0 else { return parts.map { _ in 0 } }
        var out: [Int64]
        if total <= pay {
            out = parts
            out[out.count - 1] += pay - total
        } else {
            out = parts.map { Int64((Double($0) * Double(pay) / Double(total)).rounded(.down)) }
            var left = pay - out.reduce(0, +)
            var i = 0
            while left > 0 { // rounding pennies, biggest bills first
                let order = parts.indices.sorted { parts[$0] > parts[$1] }
                let j = order[i % order.count]
                if out[j] < parts[j] { out[j] += 1; left -= 1 }
                i += 1
            }
        }
        return out.map { Double($0) / 100 }
    }
}

/// "Money came back" for several bills at once: a yearly car allowance for
/// all fuel and service bills, or one office payment for a trip's claims.
struct MoneyBackSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode
    @Query(filter: #Predicate<Account> { !$0.isArchived && !$0.isVault }, sort: \Account.sortOrder)
    private var accounts: [Account]
    @Query(filter: #Predicate<Category> { !$0.isArchived }, sort: \Category.sortOrder)
    private var categories: [Category]
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]

    enum Scope: String, CaseIterable { case waiting = "Waiting bills", byCategory = "By category" }

    @State private var payer = ""
    @State private var amountText = ""
    @State private var receivedOn = Date.now
    @State private var accountID: UUID?
    @State private var scope: Scope = .waiting
    @State private var categoryIDs: Set<UUID> = []
    @State private var from = MoneyBackSheet.financialYearStart()
    @State private var to = Date.now

    private static func financialYearStart(_ now: Date = .now) -> Date {
        let cal = Calendar.current
        let y = cal.component(.year, from: now)
        let april = cal.date(from: DateComponents(year: y, month: 4, day: 1)) ?? now
        return april > now ? (cal.date(byAdding: .year, value: -1, to: april) ?? april) : april
    }

    private var payment: Double { Double(amountText.replacingOccurrences(of: ",", with: "")) ?? 0 }

    /// What each bill still counts as spending (the bill less any money already back).
    private func remaining(_ e: Expense) -> Double { e.spendAmount }

    private var bills: [Expense] {
        switch scope {
        case .waiting:
            let name = payer.trimmingCharacters(in: .whitespaces).lowercased()
            return expenses.filter { e in
                e.isAwaitingReimbursement && (name.isEmpty || (e.reimbursePayer?.lowercased() ?? "") == name)
            }
        case .byCategory:
            guard !categoryIDs.isEmpty else { return [] }
            let start = Calendar.current.startOfDay(for: from)
            let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: to)) ?? to
            return expenses.filter { e in
                guard let id = e.category?.id, categoryIDs.contains(id) else { return false }
                return e.date >= start && e.date < end && remaining(e) > 0
            }
        }
    }

    var body: some View {
        let bills = bills
        let total = bills.reduce(0) { $0 + remaining($1) }
        NavigationStack {
            Form {
                Section {
                    TextField("From, e.g. Agridence", text: $payer)
                        .textInputAutocapitalization(.words)
                        .limitText($payer, to: TextLimits.name)
                    HStack {
                        Text("Amount")
                        Spacer()
                        Text(Currency.symbol(for: currencyCode)).foregroundStyle(.secondary)
                        TextField("0", text: $amountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 140)
                    }
                    DatePicker("Received on", selection: $receivedOn, displayedComponents: .date)
                    Picker("Into", selection: $accountID) {
                        Text("No account").tag(UUID?.none)
                        ForEach(accounts) { Text($0.name).tag(Optional($0.id)) }
                    }
                }

                Section {
                    Picker("Bills", selection: $scope) {
                        ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    if scope == .byCategory {
                        WrapLayout(spacing: Spacing.sm, alignment: .leading) {
                            ForEach(categories) { category in
                                CategoryToggleChip(category: category, isOn: categoryIDs.contains(category.id)) {
                                    categoryIDs.formSymmetricDifference([category.id])
                                }
                            }
                        }
                        .padding(.vertical, Spacing.xs)
                        DatePicker("From", selection: $from, displayedComponents: .date)
                        DatePicker("To", selection: $to, in: from..., displayedComponents: .date)
                    }
                } header: {
                    Text("For which bills")
                } footer: {
                    Text(scope == .waiting
                         ? "Bills marked as waiting\(payer.isEmpty ? "" : " from \(payer)")."
                         : "Every bill in these categories between the dates, like all fuel and car service for a yearly car allowance.")
                        .font(.tula(.footnote))
                }

                Section {
                    if bills.isEmpty {
                        Text("No bills match yet.")
                            .foregroundStyle(.secondary)
                    } else {
                        LabeledContent("\(bills.count) \(bills.count == 1 ? "bill" : "bills")",
                                       value: Currency.format(total, code: currencyCode))
                        if payment > 0 {
                            LabeledContent("Comes back", value: Currency.format(min(payment, total), code: currencyCode))
                            if payment < total - 0.005 {
                                LabeledContent("Still your spending", value: Currency.format(total - payment, code: currencyCode))
                            } else if payment > total + 0.005 {
                                Text("\(Currency.format(payment - total, code: currencyCode)) more than these bills: it's added to the account but doesn't lower spending below zero.")
                                    .font(.tula(.footnote))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("Split across the bills in proportion to their amounts.")
                        .font(.tula(.footnote))
                }
            }
            .tulaKeyboardDismissal()
            .navigationTitle("Money came back")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(bills) }
                        .disabled(bills.isEmpty || payment <= 0)
                        .font(.tula(.subheadline, weight: .semibold))
                }
            }
            .onAppear { if accountID == nil { accountID = accounts.first(where: { $0.kind != .creditCard })?.id } }
        }
    }

    private func save(_ bills: [Expense]) {
        let shares = ReimbursementSplit.shares(payment: payment, remaining: bills.map(remaining))
        let name = payer.trimmingCharacters(in: .whitespacesAndNewlines)
        for (bill, share) in zip(bills, shares) where share > 0 {
            let already = bill.reimbursedAt != nil ? (bill.reimbursedAmount ?? 0) : 0
            bill.markReceived(already + share, on: receivedOn, into: accountID,
                              kind: bill.reimbursement ?? .work, payer: name.isEmpty ? bill.reimbursePayer : name)
            ReimbursementNotifications.cancelReminder(for: bill.id)
        }
        context.safeSave()
        Haptics.success()
        dismiss()
    }
}

private struct CategoryToggleChip: View {
    let category: Category
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: { Haptics.selection(); action() }) {
            HStack(spacing: 6) {
                Image(systemName: category.iconKey)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isOn ? Color.onBrand : Color(hex: category.colorHex))
                Text(category.name)
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(isOn ? Color.onBrand : .primary)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(Capsule().fill(isOn ? Color.tulaBrandFallback : Color(.tertiarySystemFill)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
