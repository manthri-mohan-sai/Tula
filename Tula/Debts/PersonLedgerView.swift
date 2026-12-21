import SwiftUI
import SwiftData

/// One person: what each side owes, the history, and the actions.
struct PersonLedgerView: View {
    let personKey: String

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode

    @Query private var ledgers: [Debt]

    @State private var form: DebtFormView.Mode?
    @State private var writingOff: Debt?
    @State private var deletingLedger: Debt?
    @State private var deletingEntry: DebtEntry?
    @State private var remindingFor: ReminderTarget?
    @State private var renaming = false
    @State private var newName = ""
    @State private var errorMessage: String?
    @State private var showingPaywall = false

    /// More principal, or the Plus paywall when it's locked.
    private func openPrincipal(_ mode: DebtFormView.Mode) {
        if DebtLedger.canAddPrincipal {
            form = mode
        } else {
            showingPaywall = true
        }
    }

    init(personKey: String) {
        self.personKey = personKey
        _ledgers = Query(filter: #Predicate<Debt> { $0.personKey == personKey },
                         sort: \Debt.createdAt)
    }

    /// Lent first: "they owe you" reads before "you owe them".
    private var ordered: [Debt] {
        ledgers.sorted { a, b in a.direction == .lent && b.direction == .borrowed }
    }

    private var name: String {
        ledgers.max(by: { $0.lastActivity < $1.lastActivity })?.person ?? ""
    }

    var body: some View {
        List {
            Section {
                header
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            ForEach(ordered, id: \.id) { debt in
                ledgerSection(debt)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.tulaBackground)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .overlay {
            if ledgers.isEmpty {
                ContentUnavailableView("Nothing here", systemImage: "person.crop.circle.badge.questionmark")
            }
        }
        .sheet(item: $form) { mode in
            DebtFormView(mode: mode)
        }
        .sheet(item: $remindingFor) { target in
            DebtReminderSheet(debt: target.debt)
        }
        .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
        .confirmationDialog(
            writingOff.map { $0.direction == .lent ? "Forgive the rest?" : "Mark the rest as waived?" } ?? "",
            isPresented: Binding(get: { writingOff != nil }, set: { if !$0 { writingOff = nil } }),
            titleVisibility: .visible,
            presenting: writingOff
        ) { debt in
            Button(debt.direction == .lent ? "Forgive \(Currency.format(debt.outstanding, code: currencyCode))"
                                           : "Mark as waived") {
                DebtLedger.writeOff(debt, in: context)
                Haptics.success()
            }
        } message: { debt in
            Text(debt.direction == .lent
                 ? "\(debt.person) won't owe you anything. No account balance changes."
                 : "You won't owe \(debt.person) anything. No account balance changes.")
        }
        .confirmationDialog(
            "Delete this entry?",
            isPresented: Binding(get: { deletingEntry != nil }, set: { if !$0 { deletingEntry = nil } }),
            titleVisibility: .visible,
            presenting: deletingEntry
        ) { entry in
            Button("Delete", role: .destructive) {
                DebtLedger.delete(entry, in: context)
                Haptics.warning()
            }
        } message: { entry in
            Text(entry.account == nil
                 ? "What's owed will be recalculated."
                 : "What's owed and the \(entry.account?.name ?? "") balance will be recalculated.")
        }
        .confirmationDialog(
            "Delete the whole history?",
            isPresented: Binding(get: { deletingLedger != nil }, set: { if !$0 { deletingLedger = nil } }),
            titleVisibility: .visible,
            presenting: deletingLedger
        ) { debt in
            Button("Delete", role: .destructive) {
                DebtLedger.delete(debt, in: context)
                Haptics.warning()
            }
        } message: { debt in
            Text("Every \(debt.direction == .lent ? "lending" : "borrowing") entry with \(debt.person) is removed, and account balances are recalculated without them.")
        }
        .alert("Rename", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { rename() }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Couldn't save", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Header

    private var header: some View {
        let owedToYou = ledgers.filter { $0.direction == .lent }.reduce(0) { $0 + $1.outstanding }
        let youOwe = ledgers.filter { $0.direction == .borrowed }.reduce(0) { $0 + $1.outstanding }
        let net = owedToYou - youOwe
        return VStack(spacing: Spacing.sm) {
            PersonAvatar(name: name, size: 64)
            Group {
                if abs(net) < DebtMath.epsilon {
                    Text("All settled")
                } else if net > 0 {
                    Text("Owes you \(Currency.format(net, code: currencyCode))")
                } else {
                    Text("You owe \(Currency.format(-net, code: currencyCode))")
                }
            }
            .font(.tula(.title3, weight: .semibold))
            .foregroundStyle(abs(net) < DebtMath.epsilon ? Color.secondary : (net > 0 ? .green : .orange))
            if owedToYou >= DebtMath.epsilon && youOwe >= DebtMath.epsilon {
                Text("They owe \(Currency.format(owedToYou, code: currencyCode)) · You owe \(Currency.format(youOwe, code: currencyCode))")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.md)
    }

    // MARK: - Ledger

    private func ledgerSection(_ debt: Debt) -> some View {
        let entries = debt.entries.sorted { $0.date != $1.date ? $0.date > $1.date : $0.createdAt > $1.createdAt }
        let lent = debt.direction == .lent
        return Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(debt.isSettled ? "Settled" : (lent ? "Still owes you" : "You still owe"))
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                    Text(Currency.format(debt.outstanding, code: currencyCode))
                        .font(.tula(.title2, weight: .bold))
                        .monospacedDigit()
                }
                Spacer()
                if let remindAt = debt.remindAt, !debt.isSettled {
                    Label(remindAt.formatted(.dateTime.day().month(.abbreviated)), systemImage: "bell.fill")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: Spacing.sm) {
                if !debt.isSettled {
                    Button {
                        form = .repayment(debt)
                    } label: {
                        Label(lent ? "Got paid back" : "Paid back", systemImage: "checkmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button {
                    openPrincipal(.more(debt))
                } label: {
                    Label(lent ? "Lend more" : "Borrow more",
                          systemImage: DebtLedger.canAddPrincipal ? "plus" : "lock.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .font(.tula(.subheadline, weight: .medium))

            ForEach(entries, id: \.id) { entry in
                DebtEntryRow(entry: entry)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            deletingEntry = entry
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
            }
        } header: {
            HStack {
                Text(lent ? "Lent to \(debt.person)" : "Borrowed from \(debt.person)")
                Spacer()
                Menu {
                    if !debt.isSettled {
                        Button {
                            remindingFor = ReminderTarget(debt: debt)
                        } label: {
                            Label(debt.remindAt == nil ? "Remind me…" : "Change reminder…", systemImage: "bell")
                        }
                        Button {
                            writingOff = debt
                        } label: {
                            Label(lent ? "Forgive the rest…" : "Mark rest as waived…",
                                  systemImage: "hand.raised")
                        }
                    }
                    Button(role: .destructive) {
                        deletingLedger = debt
                    } label: {
                        Label("Delete history…", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.tula(.body))
                }
                .accessibilityLabel("More for this ledger")
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if !ledgers.contains(where: { $0.direction == .lent }) {
                    Button {
                        openPrincipal(.new(direction: .lent, person: name))
                    } label: {
                        Label("I lent \(name) money", systemImage: "arrow.up.right")
                    }
                }
                if !ledgers.contains(where: { $0.direction == .borrowed }) {
                    Button {
                        openPrincipal(.new(direction: .borrowed, person: name))
                    } label: {
                        Label("I borrowed from \(name)", systemImage: "arrow.down.left")
                    }
                }
                Button {
                    newName = name
                    renaming = true
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .disabled(ledgers.isEmpty)
        }
    }

    private func rename() {
        do {
            try DebtLedger.rename(personKey: personKey, to: newName, in: context)
            // The ledgers now live under a new key; this screen's query no
            // longer finds them, so step back to the list.
            if DebtMath.personKey(newName) != personKey { dismiss() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private struct ReminderTarget: Identifiable {
    let debt: Debt
    var id: UUID { debt.id }
}

/// Sets or clears a ledger's follow-up reminder.
private struct DebtReminderSheet: View {
    let debt: Debt
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var date: Date = .now

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Remind me on", selection: $date, in: Date.now...,
                           displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.graphical)
                if debt.remindAt != nil {
                    Button("Remove reminder", role: .destructive) {
                        DebtLedger.setReminder(nil, on: debt, in: context)
                        dismiss()
                    }
                }
            }
            .navigationTitle("Reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        DebtLedger.setReminder(date, on: debt, in: context)
                        Haptics.success()
                        dismiss()
                    }
                }
            }
            .onAppear {
                date = debt.remindAt
                    ?? Calendar.current.date(byAdding: .day, value: 7, to: .now)
                    ?? .now
            }
        }
        .presentationDetents([.large])
    }
}
