//
//  VaultView.swift
//  Tula
//
//  The private vault (Pro): its own accounts, budgets and expenses. Opened
//  only after unlock; everything in it is private, so outside the vault it
//  shows up only inside the "Private" total. After a downgrade the vault
//  stays viewable and accounts can be moved out, but nothing new is added.
//

import SwiftUI
import SwiftData

struct VaultView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode

    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var accounts: [Account]
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @Query(filter: #Predicate<Budget> { $0.isActive == true }) private var budgets: [Budget]

    private let session = PrivacySession.shared

    @State private var addingExpenseTo: Account?
    @State private var editingExpense: Expense?
    @State private var showingNewAccount = false
    @State private var showingNewBudget = false
    @State private var showingPaywall = false
    @State private var accountToMoveIn: Account?

    private var vaultAccounts: [Account] { accounts.filter { $0.isVault && !$0.isArchived } }
    private var otherAccounts: [Account] { accounts.filter { !$0.isVault && !$0.isArchived } }
    private var vaultExpenses: [Expense] { expenses.filter { $0.account?.isVault == true } }
    private var vaultBudgets: [Budget] { budgets.filter(\.isVault) }
    private var canEdit: Bool { PrivacyActions.canEditVault }

    private var monthTotal: Double {
        let calendar = Calendar.current
        return vaultExpenses.lazy.filter { calendar.isDate($0.date, equalTo: .now, toGranularity: .month) }.reduce(0) { $0 + $1.amount }
    }

    var body: some View {
        NavigationStack {
            List {
                if vaultAccounts.isEmpty && vaultExpenses.isEmpty {
                    FeatureHero(
                        icon: "lock.rectangle.stack.fill", tint: Color.tulaBrandFallback,
                        title: "Private vault",
                        line: "Accounts you keep to yourself. Elsewhere, their spending shows only as one Private total.",
                        helpURL: TulaLegal.vaultHelpURL,
                        actionTitle: canEdit ? "Add a vault account" : "See Pro",
                        hint: "It opens only after you unlock Tula. Entries here are read on this iPhone and never sent to Tula AI.",
                        action: { if canEdit { showingNewAccount = true } else { showingPaywall = true } }
                    )
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } else {
                    summarySection
                    accountsSection
                    budgetsSection
                    expensesSection
                }
                if !canEdit && !(vaultAccounts.isEmpty && vaultExpenses.isEmpty) {
                    Section {
                        Button("See Pro") { showingPaywall = true }
                    } footer: {
                        Text("The vault is read-only without Pro. Everything in it stays private, and you can move accounts out at any time.")
                            .font(.tula(.footnote))
                    }
                }
            }
            .navigationTitle("Private vault")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !(vaultAccounts.isEmpty && vaultExpenses.isEmpty) {
                    ToolbarItem(placement: .topBarLeading) { FeatureHelpButton(url: TulaLegal.vaultHelpURL) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
                if canEdit {
                    ToolbarItem(placement: .primaryAction) {
                        addMenu
                    }
                }
            }
            .sheet(item: $addingExpenseTo) { account in
                AddExpenseView(vaultAccount: account)
                    .presentationSizing(.page)
            }
            .sheet(item: $editingExpense) { expense in
                AddExpenseView(existingExpense: expense)
            }
            .sheet(isPresented: $showingNewAccount) {
                VaultAccountForm()
            }
            .sheet(isPresented: $showingNewBudget) {
                VaultBudgetForm()
            }
            .confirmationDialog(
                "Move to vault?",
                isPresented: Binding(get: { accountToMoveIn != nil }, set: { if !$0 { accountToMoveIn = nil } }),
                titleVisibility: .visible,
                presenting: accountToMoveIn
            ) { account in
                Button("Move \(account.name)") { setVault(account, true) }
            } message: { account in
                Text("\(account.name) and all its expenses become private. They'll appear elsewhere only inside the \u{201C}Private\u{201D} total.")
            }
            .paywallSheet(isPresented: $showingPaywall, highlight: .pro)
        }
        .onAppear { session.vaultVisible = true }
        .onDisappear { session.vaultVisible = false }
        .onChange(of: session.sessionUnlocked) { _, unlocked in
            if !unlocked { dismiss() }
        }
    }

    // MARK: Sections

    private var summarySection: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("This month")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                    Text(Currency.format(monthTotal, code: currencyCode))
                        .font(.tula(.title2, weight: .bold))
                }
                Spacer()
                Image(systemName: "lock.rectangle.stack.fill")
                    .font(.tula(.title))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .accessibilityHidden(true)
            }
        } footer: {
            Text("Vault spend counts in your monthly total as part of \u{201C}Private\u{201D}. Parsing in the vault stays on this iPhone.")
                .font(.tula(.footnote))
        }
    }

    private var accountsSection: some View {
        Section("Accounts") {
            if vaultAccounts.isEmpty {
                Text("No vault accounts yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(vaultAccounts) { account in
                NavigationLink {
                    AccountDetailView(account: account)
                } label: {
                    HStack {
                        Label(account.name, systemImage: account.iconKey)
                        Spacer()
                        if let standing = account.standing {
                            Text(standing.sentence(code: currencyCode))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
                .contextMenu {
                    if canEdit {
                        Button {
                            addingExpenseTo = account
                        } label: {
                            Label("Add expense", systemImage: "plus")
                        }
                    }
                    Button {
                        setVault(account, false)
                    } label: {
                        Label("Move out of vault", systemImage: "arrow.up.right.square")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var budgetsSection: some View {
        if !vaultBudgets.isEmpty {
            Section("Budgets") {
                ForEach(vaultBudgets) { budget in
                    let spent = budget.spent(in: vaultExpenses)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(budget.displayName)
                            Text(budget.period.displayName)
                                .font(.tula(.caption))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(Currency.format(spent, code: currencyCode)) of \(Currency.format(budget.amount, code: currencyCode))")
                            .font(.tula(.subheadline))
                            .foregroundStyle(spent > budget.amount ? .red : .secondary)
                            .monospacedDigit()
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) {
                            context.delete(budget)
                            PrivacyActions.didChange(context)
                        }
                    }
                }
            }
        }
    }

    private var expensesSection: some View {
        Section("Expenses") {
            if vaultExpenses.isEmpty {
                Text("Expenses on vault accounts show up here.")
                    .foregroundStyle(.secondary)
            }
            ForEach(vaultExpenses.prefix(200)) { expense in
                Button {
                    editingExpense = expense
                } label: {
                    ExpenseRow(expense: expense)
                }
                .buttonStyle(.plain)
                .disabled(!canEdit)
            }
        }
    }

    private var addMenu: some View {
        Menu {
            if let first = vaultAccounts.first {
                Button {
                    addingExpenseTo = first
                } label: {
                    Label("Add expense", systemImage: "plus")
                }
            }
            Button {
                showingNewAccount = true
            } label: {
                Label("New vault account", systemImage: "creditcard")
            }
            if !otherAccounts.isEmpty {
                Menu {
                    ForEach(otherAccounts) { account in
                        Button(account.name) { accountToMoveIn = account }
                    }
                } label: {
                    Label("Move an account in", systemImage: "arrow.down.left.square")
                }
            }
            if !vaultAccounts.isEmpty {
                Button {
                    showingNewBudget = true
                } label: {
                    Label("New vault budget", systemImage: "chart.pie")
                }
            }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Add to vault")
    }

    private func setVault(_ account: Account, _ inVault: Bool) {
        guard !inVault || canEdit else {
            showingPaywall = true
            return
        }
        account.isVault = inVault
        PrivacyActions.didChange(context)
    }
}

// MARK: - Forms

private struct VaultAccountForm: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode

    @State private var name = ""
    @State private var kind: AccountKind = .bank

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                    .limitText($name, to: TextLimits.name)
                Picker("Type", selection: $kind) {
                    ForEach(AccountKind.allCases, id: \.self) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
            }
            .navigationTitle("New vault account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        let account = Account(name: name.trimmingCharacters(in: .whitespaces), kind: kind,
                              currencyCode: currencyCode, iconKey: kind.defaultIcon)
        account.isVault = true
        context.insert(account)
        PrivacyActions.didChange(context)
        dismiss()
    }
}

private struct VaultBudgetForm: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var amount: Double = 0
    @State private var period: BudgetPeriod = .monthly

    var body: some View {
        NavigationStack {
            Form {
                TextField("Amount", value: $amount, format: .number)
                    .keyboardType(.decimalPad)
                Picker("Period", selection: $period) {
                    ForEach(BudgetPeriod.allCases) { period in
                        Text(period.displayName).tag(period)
                    }
                }
            }
            .navigationTitle("New vault budget")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { save() }
                        .disabled(amount <= 0)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        let budget = Budget(amount: amount, period: period)
        budget.isVault = true
        context.insert(budget)
        PrivacyActions.didChange(context)
        dismiss()
    }
}
