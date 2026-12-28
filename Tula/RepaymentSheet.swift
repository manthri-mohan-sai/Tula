import SwiftUI
import SwiftData

/// Notes money already paid: how much, through which account, and when. Tula moves nothing itself.
struct RepaymentSheet: View {
    let title: String
    /// "You paid IndusInd Rupay", "Ravi gave you".
    let caption: String
    /// What's owed now; nil when it isn't known.
    let due: Double?
    /// A card can be overpaid. A person can't: that would be a debt nobody agreed to.
    let allowsMore: Bool
    let accountLabel: String
    let accounts: [Account]
    let onSave: (Double, Account?, Date) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode
    @State private var amount: Double
    @State private var accountID: UUID?
    @State private var date = Date.now
    @State private var errorMessage: String?
    @ScaledMetric(relativeTo: .largeTitle) private var amountFontSize: CGFloat = 46

    init(title: String, caption: String, due: Double?, allowsMore: Bool, accountLabel: String,
         accounts: [Account], defaultAccountID: UUID?,
         onSave: @escaping (Double, Account?, Date) throws -> Void) {
        self.title = title
        self.caption = caption
        self.due = due
        self.allowsMore = allowsMore
        self.accountLabel = accountLabel
        self.accounts = accounts
        self.onSave = onSave
        _amount = State(initialValue: ((due ?? 0) * 100).rounded() / 100)
        _accountID = State(initialValue: defaultAccountID)
    }

    private var isTooMuch: Bool {
        guard let due, !allowsMore else { return false }
        return amount > due + 0.01
    }

    private var canSave: Bool { AmountLimits.isAcceptable(amount) && !isTooMuch }

    private var remainder: String {
        guard amount > 0 else { return "Enter the amount" }
        guard let due else { return " " }
        let left = due - amount
        if abs(left) < 0.01 { return "All settled after this" }
        let money = Currency.format(abs(left), code: currencyCode)
        if left > 0 { return "\(money) left after this" }
        return allowsMore ? "\(money) more than what's due"
                          : "More than the \(Currency.format(due, code: currencyCode)) due"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    amountEntry
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                Section {
                    Picker(accountLabel, selection: $accountID) {
                        Text("Not in Tula").tag(UUID?.none)
                        ForEach(accounts) { account in
                            Text(account.name).tag(Optional(account.id))
                        }
                    }
                    DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: .date)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .alert("Couldn't save", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var amountEntry: some View {
        VStack(spacing: Spacing.xs) {
            Text(caption)
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            // The line under it says the figure can be typed over.
            FormattedAmountField(
                value: $amount,
                currencyCode: currencyCode,
                placeholder: "0",
                font: .system(size: AmountHeroSize.fontSize(for: amount, currencyCode: currencyCode, base: amountFontSize),
                              weight: .bold, design: .rounded),
                alignment: .center
            )
            Rectangle()
                .fill(Color.tulaBrandFallback)
                .frame(width: 220, height: 2)
                .accessibilityHidden(true)
            Text(remainder)
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(isTooMuch ? Color.red : Color.primary)
                .multilineTextAlignment(.center)
                .padding(.top, Spacing.xs)
        }
        .frame(maxWidth: .infinity)
    }

    private func save() {
        do {
            try onSave(amount, accounts.first { $0.id == accountID }, date)
            Haptics.success()
            dismiss()
        } catch {
            Haptics.error()
            errorMessage = error.localizedDescription
        }
    }
}

/// "I Paid" on a credit card or a pay-later account.
struct CardPaymentSheet: View {
    let account: Account

    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var allAccounts: [Account]

    private var sources: [Account] {
        allAccounts.filter { !$0.isArchived && $0.kind != .creditCard && (!$0.isVault || account.isVault) }
    }

    /// Whatever paid it last time, else a bank.
    private var usualSource: UUID? {
        let last = account.incomingTransfers.max { $0.date < $1.date }?.fromAccount
        if let last, sources.contains(where: { $0.id == last.id }) { return last.id }
        return (sources.first { $0.kind == .bank } ?? sources.first)?.id
    }

    var body: some View {
        RepaymentSheet(
            title: "I Paid",
            caption: "You paid \(account.name)",
            due: account.standing.map { $0.kind == .leftToPay ? account.derivedBalance : 0 },
            allowsMore: true,
            accountLabel: "Paid from",
            accounts: sources,
            defaultAccountID: usualSource
        ) { amount, source, date in
            context.insert(Transfer(amount: amount, fromAccount: source, toAccount: account,
                                    date: date, kind: .cardBillPayment))
            context.safeSave()
            WidgetRefresh.refresh(using: context)
        }
    }
}

/// "Got Back" from someone, or "I Paid" to them.
struct DebtRepaymentSheet: View {
    let debt: Debt

    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var allAccounts: [Account]

    private var accounts: [Account] {
        allAccounts.filter { !$0.isArchived && !$0.isVault }
    }

    var body: some View {
        let isLent = debt.direction == .lent
        let name = PersonName(debt.person).shown
        RepaymentSheet(
            title: isLent ? "Got Back" : "I Paid",
            caption: isLent ? "\(name) gave you" : "You paid \(name)",
            due: debt.outstanding,
            allowsMore: false,
            accountLabel: isLent ? "Received in" : "Paid from",
            accounts: accounts,
            defaultAccountID: debt.usualAccountID(among: accounts)
        ) { amount, account, date in
            try DebtLedger.addRepayment(on: debt, amount: amount, account: account, date: date, in: context)
        }
    }
}
