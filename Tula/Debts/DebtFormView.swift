import SwiftUI
import SwiftData

/// Records money lent or borrowed, more of it, or a repayment.
struct DebtFormView: View {
    enum Mode: Identifiable {
        /// A new entry for anyone. `person` pre-fills the name.
        case new(direction: DebtDirection, person: String?)
        /// More money on an existing ledger.
        case more(Debt)
        /// Money back against an existing ledger.
        case repayment(Debt)

        var id: String {
            switch self {
            case .new(let direction, let person): return "new-\(direction.rawValue)-\(person ?? "")"
            case .more(let debt): return "more-\(debt.id.uuidString)"
            case .repayment(let debt): return "repay-\(debt.id.uuidString)"
            }
        }
    }

    let mode: Mode

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @PrimaryCurrency private var currencyCode

    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var allAccounts: [Account]
    @Query(sort: \Debt.createdAt) private var allDebts: [Debt]

    @State private var direction: DebtDirection = .lent
    @State private var person = ""
    @State private var amount: Double = 0
    @State private var accountID: UUID?
    @State private var date = Date.now
    @State private var note = ""
    @State private var remindEnabled = false
    @State private var remindAt = Calendar.current.date(byAdding: .day, value: 14, to: .now) ?? .now
    @State private var errorMessage: String?
    @State private var didLoad = false

    @FocusState private var nameFocused: Bool

    private var accounts: [Account] {
        allAccounts.filter { !$0.isArchived && !$0.isVault }
    }

    private var ledger: Debt? {
        switch mode {
        case .new: return nil
        case .more(let debt), .repayment(let debt): return debt
        }
    }

    private var isRepayment: Bool {
        if case .repayment = mode { return true }
        return false
    }

    private var entryKind: DebtEntryKind { isRepayment ? .repayment : .principal }

    /// Whether the money leaves the chosen account.
    private var moneyLeaves: Bool {
        DebtMath.accountFlow(direction: direction, kind: entryKind, amount: 1) < 0
    }

    private var outstanding: Double { ledger?.outstanding ?? 0 }

    private var title: String {
        switch mode {
        case .new: return direction == .lent ? "Lend" : "Borrow"
        case .more(let debt): return debt.direction == .lent ? "Lend more" : "Borrow more"
        case .repayment(let debt):
            return debt.direction == .lent ? "\(debt.person) paid back" : "Pay back \(debt.person)"
        }
    }

    private var nameSuggestions: [String] {
        let query = DebtMath.personKey(person)
        var seen = Set<String>()
        return allDebts
            .sorted { $0.lastActivity > $1.lastActivity }
            .compactMap { debt -> String? in
                guard !debt.touchesVault, seen.insert(debt.personKey).inserted else { return nil }
                guard query.isEmpty || debt.personKey.contains(query), debt.personKey != query else { return nil }
                return debt.person
            }
            .prefix(4)
            .map { $0 }
    }

    private var canSave: Bool {
        guard AmountLimits.isAcceptable(amount) else { return false }
        if case .new = mode { return !DebtMath.personKey(person).isEmpty }
        if isRepayment { return amount <= outstanding + DebtMath.epsilon }
        return true
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Form {
                if case .new = mode {
                    Section {
                        Picker("Direction", selection: $direction) {
                            Text("I lent").tag(DebtDirection.lent)
                            Text("I borrowed").tag(DebtDirection.borrowed)
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    }
                    nameSection
                }

                Section {
                    FormattedAmountField(value: $amount, currencyCode: currencyCode,
                                         placeholder: "0", font: .title2.weight(.semibold),
                                         alignment: .leading)
                    if isRepayment {
                        HStack {
                            Text("Left: \(Currency.format(outstanding, code: currencyCode))")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Full amount") { amount = (outstanding * 100).rounded() / 100 }
                                .buttonStyle(.borderless)
                        }
                        .font(.tula(.subheadline))
                    }
                } header: {
                    Text("Amount")
                        .font(.tula(.subheadline, weight: .medium))
                } footer: {
                    Group {
                        if isRepayment, amount > outstanding + DebtMath.epsilon {
                            Text("That's more than the \(Currency.format(outstanding, code: currencyCode)) left.")
                                .foregroundStyle(.red)
                        }
                    }
                    .font(.tula(.footnote))
                }

                Section {
                    Picker(moneyLeaves ? "Paid from" : "Received in", selection: $accountID) {
                        Text("No account").tag(UUID?.none)
                        ForEach(accounts) { account in
                            Text(account.name).tag(Optional(account.id))
                        }
                    }
                    DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: .date)
                    TextField("Note (optional)", text: $note, axis: .vertical)
                        .lineLimit(1...3)
                } footer: {
                    Group {
                        Text(accountID == nil
                             ? "No account balance changes. Use this for cash you don't track in Tula."
                             : "Moves the account balance. Never counted as spending.")
                    }
                    .font(.tula(.footnote))
                }

                if !isRepayment {
                    Section {
                        Toggle(direction == .lent ? "Remind me to follow up" : "Remind me to pay back",
                               isOn: $remindEnabled.animation())
                        if remindEnabled {
                            DatePicker("On", selection: $remindAt, in: Date.now...,
                                       displayedComponents: [.date, .hourAndMinute])
                        }
                    }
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
                        .disabled(!canSave)
                }
            }
            .alert("Couldn't save", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .onAppear(perform: load)
        }
    }

    private var nameSection: some View {
        Section {
            TextField("Name", text: $person)
                .textContentType(.name)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .focused($nameFocused)
            if nameFocused || person.isEmpty {
                ForEach(nameSuggestions, id: \.self) { name in
                    Button {
                        person = name
                        nameFocused = false
                    } label: {
                        HStack(spacing: Spacing.sm) {
                            PersonAvatar(name: name, size: 26)
                            Text(name).foregroundStyle(.primary)
                        }
                    }
                }
            }
        } header: {
            Text(direction == .lent ? "Lent to" : "Borrowed from")
                .font(.tula(.subheadline, weight: .medium))
        }
    }

    // MARK: - Actions

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        switch mode {
        case .new(let presetDirection, let presetPerson):
            direction = presetDirection
            person = presetPerson ?? ""
            nameFocused = presetPerson == nil
        case .more(let debt):
            direction = debt.direction
            person = debt.person
            remindEnabled = debt.remindAt != nil
            if let existing = debt.remindAt { remindAt = existing }
        case .repayment(let debt):
            direction = debt.direction
            person = debt.person
            amount = (debt.outstanding * 100).rounded() / 100
        }
        accountID = defaultAccountID()
    }

    /// The account last used for this person, else the app's last-used one.
    private func defaultAccountID() -> UUID? {
        if let recent = ledger?.entries
            .sorted(by: { $0.date > $1.date })
            .compactMap(\.account)
            .first(where: { !$0.isArchived && !$0.isVault }) {
            return recent.id
        }
        let stored = UserDefaults.standard.string(forKey: "lastUsedAccountID").flatMap { UUID(uuidString: $0) }
        if let stored, accounts.contains(where: { $0.id == stored }) { return stored }
        return accounts.first?.id
    }

    private func save() {
        let account = accounts.first { $0.id == accountID }
        do {
            switch mode {
            case .new, .more:
                let entry = try DebtLedger.addPrincipal(person: person, direction: direction,
                                                        amount: amount, account: account,
                                                        date: date, note: note, in: context)
                if let debt = entry.debt {
                    DebtLedger.setReminder(remindEnabled ? remindAt : nil, on: debt, in: context)
                }
            case .repayment(let debt):
                try DebtLedger.addRepayment(on: debt, amount: amount, account: account,
                                            date: date, note: note, in: context)
            }
            Haptics.success()
            dismiss()
        } catch {
            Haptics.error()
            errorMessage = error.localizedDescription
        }
    }
}
