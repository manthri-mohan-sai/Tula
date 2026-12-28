import SwiftUI
import SwiftData

/// Records money lent or borrowed. Money coming back is `DebtRepaymentSheet`.
struct DebtFormView: View {
    enum Mode: Identifiable {
        /// A new entry for anyone. `person` pre-fills the name.
        case new(direction: DebtDirection, person: String?)
        /// More money on an existing ledger.
        case more(Debt)

        var id: String {
            switch self {
            case .new(let direction, let person): return "new-\(direction.rawValue)-\(person ?? "")"
            case .more(let debt): return "more-\(debt.id.uuidString)"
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

    @State private var choosingPerson = false
    @FocusState private var amountFocused: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var amountFontSize: CGFloat = 46

    private var accounts: [Account] {
        allAccounts.filter { !$0.isArchived && !$0.isVault }
    }

    private var isNew: Bool {
        if case .new = mode { return true }
        return false
    }

    private var title: String {
        switch mode {
        case .new: return "Lend & Borrow"
        case .more(let debt): return debt.direction == .lent ? "Lend More" : "Borrow More"
        }
    }

    /// The chosen person first if they'd otherwise be out of sight, then whoever was dealt with lately.
    private var faces: [String] {
        let known = PersonBalance.group(allDebts.filter { !$0.touchesVault }).map(\.name)
        let recent = Array(known.prefix(4))
        guard !person.isEmpty, !recent.contains(person) else { return recent }
        return [person] + recent.prefix(3)
    }

    private var canSave: Bool {
        AmountLimits.isAcceptable(amount) && !DebtMath.personKey(person).isEmpty
    }

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Form {
                if isNew {
                    Section {
                        Picker("Direction", selection: $direction) {
                            Text("I Lent").tag(DebtDirection.lent)
                            Text("I Borrowed").tag(DebtDirection.borrowed)
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                    }
                }
                Section {
                    amountEntry
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                if isNew {
                    peopleSection
                }
                detailsSection
                reminderSection
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationDestination(isPresented: $choosingPerson) {
                ChoosePersonView(title: "Choose Person", selected: person) { picked in
                    person = picked
                    choosingPerson = false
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
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .onAppear(perform: load)
            .task {
                try? await Task.sleep(for: .milliseconds(300))
                if amount == 0 { amountFocused = true }
            }
        }
    }

    private var amountEntry: some View {
        VStack(spacing: Spacing.xs) {
            Text(isNew ? "Amount" : PersonName(person).shown)
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
            FormattedAmountField(
                value: $amount,
                currencyCode: currencyCode,
                placeholder: "0",
                font: .system(size: AmountHeroSize.fontSize(for: amount, currencyCode: currencyCode, base: amountFontSize),
                              weight: .bold, design: .rounded),
                alignment: .center
            )
            .focused($amountFocused)
        }
        .frame(maxWidth: .infinity)
    }

    private var peopleSection: some View {
        Section {
            HStack(alignment: .top, spacing: 0) {
                ForEach(faces, id: \.self) { name in
                    face(name)
                }
                Button {
                    amountFocused = false
                    choosingPerson = true
                } label: {
                    faceLabel(faces.isEmpty ? "Add person" : "All") {
                        Image(systemName: faces.isEmpty ? "plus" : "ellipsis")
                            .font(.tula(.body, weight: .bold))
                            .foregroundStyle(Color.primary)
                            .frame(width: 46, height: 46)
                            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                            .padding(4)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(faces.isEmpty ? "Add person" : "All people")
            }
            .padding(.vertical, Spacing.xs)
            .listRowInsets(EdgeInsets(top: Spacing.sm, leading: Spacing.sm, bottom: Spacing.sm, trailing: Spacing.sm))
        } header: {
            Text(direction == .lent ? "Lent to" : "Borrowed from")
                .font(.tula(.subheadline, weight: .medium))
        }
    }

    private func face(_ name: String) -> some View {
        let isPicked = name == person
        return Button {
            Haptics.selection()
            person = name
        } label: {
            faceLabel(PersonName(name).short) {
                PersonAvatar(name: name, size: 46)
                    .padding(4)
                    .overlay {
                        Circle().strokeBorder(isPicked ? Color.tulaBrandFallback : .clear, lineWidth: 2.5)
                    }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isPicked ? [.isSelected] : [])
    }

    private func faceLabel(_ title: String, @ViewBuilder image: () -> some View) -> some View {
        VStack(spacing: 2) {
            image()
            Text(title)
                .font(.tula(.caption, weight: .semibold))
                .foregroundStyle(Color.primary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private var detailsSection: some View {
        Section {
            Picker(direction == .lent ? "Paid from" : "Received in", selection: $accountID) {
                Text("Not in Tula").tag(UUID?.none)
                ForEach(accounts) { account in
                    Text(account.name).tag(Optional(account.id))
                }
            }
            DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: .date)
            LabeledContent("Note") {
                TextField("Optional", text: $note)
                    .limitText($note, to: TextLimits.note)
                    .multilineTextAlignment(.trailing)
            }
        } footer: {
            Text("Never counted as spending.")
                .font(.tula(.footnote))
        }
    }

    private var reminderSection: some View {
        Section {
            Toggle("Remind Me", isOn: $remindEnabled.animation())
            if remindEnabled {
                DatePicker("On", selection: $remindAt, in: Date.now...,
                           displayedComponents: [.date, .hourAndMinute])
            }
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
        case .more(let debt):
            direction = debt.direction
            person = debt.person
            remindEnabled = debt.remindAt != nil
            if let existing = debt.remindAt { remindAt = existing }
        }
        accountID = defaultAccountID()
    }

    private func defaultAccountID() -> UUID? {
        if case .more(let debt) = mode { return debt.usualAccountID(among: accounts) }
        return Debt.lastUsedAccountID(among: accounts)
    }

    private func save() {
        let account = accounts.first { $0.id == accountID }
        do {
            let entry = try DebtLedger.addPrincipal(person: person, direction: direction,
                                                    amount: amount, account: account,
                                                    date: date, note: note, in: context)
            // Someone picked here may already have a reminder; leave it unless a new one is set.
            if let debt = entry.debt, remindEnabled || !isNew {
                DebtLedger.setReminder(remindEnabled ? remindAt : nil, on: debt, in: context)
            }
            Haptics.success()
            dismiss()
        } catch {
            Haptics.error()
            errorMessage = error.localizedDescription
        }
    }
}
