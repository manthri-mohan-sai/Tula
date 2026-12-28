import SwiftUI
import SwiftData

/// One person: what each side owes, the history, and the actions.
struct PersonLedgerView: View {
    let personKey: String
    /// Which ledger to open on when there are two; otherwise whichever is open.
    var side: DebtDirection? = nil

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode

    @Query private var ledgers: [Debt]

    @State private var pickedSide: DebtDirection?
    @State private var form: DebtFormView.Mode?
    @State private var repaying: Debt?
    @State private var choosingMerge = false
    @State private var pickedForMerge: String?
    @State private var mergeTarget: String?
    @State private var writingOff: Debt?
    @State private var deletingLedger: Debt?
    @State private var deletingEntry: DebtEntry?
    @State private var remindingFor: ReminderTarget?
    @State private var renaming = false
    @State private var pickedName: String?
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

    init(personKey: String, side: DebtDirection? = nil) {
        self.personKey = personKey
        self.side = side
        _ledgers = Query(filter: #Predicate<Debt> { $0.personKey == personKey },
                         sort: \Debt.createdAt)
    }

    private var name: String {
        ledgers.max(by: { $0.lastActivity < $1.lastActivity })?.person ?? ""
    }

    private var person: PersonName { PersonName(name) }

    private func ledger(_ direction: DebtDirection) -> Debt? {
        ledgers.first { $0.direction == direction }
    }

    /// The ledger on screen.
    private var current: Debt? {
        if let picked = pickedSide ?? side, let debt = ledger(picked) { return debt }
        return ledgers.first { !$0.isSettled } ?? ledgers.first
    }

    var body: some View {
        withDialogs
            .alert("Couldn't save", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
    }

    // `body` is in steps: as one chain it's too much for the type checker.

    private var page: some View {
        ScrollView {
            if let debt = current {
                VStack(spacing: 0) {
                    header(debt)
                    actions(debt)
                        .padding(.top, Spacing.xl)
                    history(debt)
                        .padding(.top, Spacing.xxl)
                }
                .padding(.bottom, Spacing.xxxl)
                .adaptiveContentWidth()
            }
        }
        .background { TopTint(color: PersonAvatar.tint(for: name)) }
        .navigationTitle(person.shown)
        .tulaNavigationSubtitle(person.realName ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .overlay {
            if ledgers.isEmpty {
                ContentUnavailableView("Nothing here", systemImage: "person.crop.circle.badge.questionmark")
            }
        }
    }

    private var withSheets: some View {
        page
        .sheet(item: $repaying) { debt in
            DebtRepaymentSheet(debt: debt)
        }
        .sheet(isPresented: $choosingMerge, onDismiss: {
            // The alert can't open until the sheet has gone.
            mergeTarget = pickedForMerge
            pickedForMerge = nil
        }) {
            NavigationStack {
                ChoosePersonView(title: "Same Person As", excludedKey: personKey, allowsNew: false) { picked in
                    pickedForMerge = picked
                    choosingMerge = false
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { choosingMerge = false }
                    }
                }
            }
        }
        .sheet(isPresented: $renaming, onDismiss: {
            // A new name is a new key, which closes this page; let the sheet go first.
            if let picked = pickedName { rename(to: picked) }
            pickedName = nil
        }) {
            NavigationStack {
                PersonNameForm(title: "Edit Name", action: "Save", editing: name) { picked in
                    pickedName = picked
                    renaming = false
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { renaming = false }
                    }
                }
            }
        }
        .sheet(item: $form) { mode in
            DebtFormView(mode: mode)
        }
        .sheet(item: $remindingFor) { target in
            DebtReminderSheet(debt: target.debt)
        }
        .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
    }

    private var withDialogs: some View {
        withSheets
        .alert("Combine into one person?", isPresented: Binding(
            get: { mergeTarget != nil }, set: { if !$0 { mergeTarget = nil } }
        ), presenting: mergeTarget) { target in
            Button("Combine") { rename(to: target) }
            Button("Cancel", role: .cancel) {}
        } message: { target in
            Text("Everything with \(person.shown) moves to \(PersonName(target).shown). This can't be undone.")
        }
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
                 ? "\(person.shown) won't owe you anything. No account balance changes."
                 : "You won't owe \(person.shown) anything. No account balance changes.")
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
            Text("Every \(debt.direction == .lent ? "lending" : "borrowing") entry with \(person.shown) is removed, and account balances are recalculated without them.")
        }
    }

    // MARK: - Header

    private func header(_ debt: Debt) -> some View {
        let isLent = debt.direction == .lent
        let open = debt.openEntries
        let given = open.filter { $0.kind == .principal }.reduce(0) { $0 + $1.amount }
        let returned = open.filter { $0.kind != .principal }.reduce(0) { $0 + $1.amount }
        return VStack(spacing: 0) {
            PersonAvatar(name: name, size: 56)
                .padding(.top, Spacing.md)
            if ledgers.count > 1, let lent = ledger(.lent), let borrowed = ledger(.borrowed) {
                FigureTabs(
                    items: [
                        .init(id: DebtDirection.lent, title: "They Owe You",
                              value: Currency.format(lent.outstanding, code: currencyCode)),
                        .init(id: DebtDirection.borrowed, title: "You Owe",
                              value: Currency.format(borrowed.outstanding, code: currencyCode)),
                    ],
                    selection: Binding(get: { debt.direction }, set: { pickedSide = $0 })
                )
                .padding(.top, Spacing.lg)
            } else {
                Text(Currency.format(debt.outstanding, code: currencyCode))
                    .font(.tulaHeroAmount)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.top, Spacing.md)
                Text(debt.isSettled ? "All settled" : (isLent ? "\(person.short) owes you" : "You owe \(person.short)"))
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
            }
            if !debt.isSettled {
                HStack(spacing: Spacing.md) {
                    figure(isLent ? "You lent" : "You borrowed", given)
                    figure(isLent ? "Got back" : "You paid", returned)
                }
                .padding(Spacing.lg)
                .background(Color.tulaCardSurface,
                            in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                .padding(.top, Spacing.lg)
            }
            if let remindAt = debt.remindAt, !debt.isSettled {
                Label("Reminder on \(remindAt.formatted(.dateTime.day().month(.abbreviated).hour().minute()))",
                      systemImage: "bell.fill")
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .padding(.top, Spacing.md)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func figure(_ title: String, _ amount: Double) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
            Text(Currency.format(amount, code: currencyCode))
                .font(.tula(.body, weight: .semibold))
                .monospacedDigit()
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    private func actions(_ debt: Debt) -> some View {
        let isLent = debt.direction == .lent
        let color = PersonAvatar.tint(for: name)
        return HStack(alignment: .top, spacing: Spacing.sm) {
            if !debt.isSettled {
                action(isLent ? "Got Back" : "I Paid", "checkmark", color) { repaying = debt }
            }
            action(isLent ? "Lend More" : "Borrow More", DebtLedger.canAddPrincipal ? "plus" : "lock.fill", color) {
                openPrincipal(.more(debt))
            }
            if !debt.isSettled {
                action(debt.remindAt == nil ? "Remind Me" : "Reminder", "bell", color) {
                    remindingFor = ReminderTarget(debt: debt)
                }
                if isLent {
                    // Opens the share sheet; the user picks the app and sends it.
                    ShareLink(item: reminderText(debt)) {
                        CircleActionLabel(title: "Message", icon: "message", color: color)
                    }
                    .buttonStyle(PressableScaleStyle(scale: 0.92))
                }
            }
        }
    }

    private func action(_ title: String, _ icon: String, _ color: Color, perform: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            perform()
        } label: {
            CircleActionLabel(title: title, icon: icon, color: color)
        }
        .buttonStyle(PressableScaleStyle(scale: 0.92))
    }

    private func reminderText(_ debt: Debt) -> String {
        let amount = Currency.plainFormat(debt.outstanding, code: currencyCode)
        let day = debt.openSince.formatted(.dateTime.day().month(.abbreviated))
        return "Hi \(person.firstName), a small reminder about the \(amount) from \(day). Please send it when you can."
    }

    // MARK: - History

    private func history(_ debt: Debt) -> some View {
        let rows = runningHistory(debt)
        return VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("History")
                .font(.tula(.footnote, weight: .semibold))
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(rows, id: \.entry.id) { row in
                    Button {
                        Haptics.tap()
                        deletingEntry = row.entry
                    } label: {
                        DebtEntryRow(entry: row.entry, leftAfter: row.left)
                            .padding(.horizontal, Spacing.md)
                    }
                    .buttonStyle(PlainRowButtonStyle())
                    .accessibilityHint("Offers to delete it")
                    if row.entry.id != rows.last?.entry.id {
                        Divider().padding(.leading, 64)
                    }
                }
            }
            .background(Color.tulaCardSurface,
                        in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Newest first, each with what was still owed after it.
    private func runningHistory(_ debt: Debt) -> [(entry: DebtEntry, left: Double)] {
        var left = 0.0
        var rows: [(entry: DebtEntry, left: Double)] = []
        for entry in debt.chronological {
            left += entry.kind == .principal ? entry.amount : -entry.amount
            rows.append((entry, max(0, left)))
        }
        return rows.reversed()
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
                        Label("I lent \(person.shown) money", systemImage: "arrow.up.right")
                    }
                }
                if !ledgers.contains(where: { $0.direction == .borrowed }) {
                    Button {
                        openPrincipal(.new(direction: .borrowed, person: name))
                    } label: {
                        Label("I borrowed from \(person.shown)", systemImage: "arrow.down.left")
                    }
                }
                Button {
                    renaming = true
                } label: {
                    Label("Name & Nickname", systemImage: "pencil")
                }
                Button {
                    choosingMerge = true
                } label: {
                    Label("Same Person Twice…", systemImage: "person.2")
                }
                if let debt = current {
                    Divider()
                    if !debt.isSettled {
                        Button {
                            writingOff = debt
                        } label: {
                            Label(debt.direction == .lent ? "Forgive the Rest…" : "Mark Rest as Waived…",
                                  systemImage: "hand.raised")
                        }
                    }
                    Button(role: .destructive) {
                        deletingLedger = debt
                    } label: {
                        Label("Delete History…", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.tula(.body, weight: .medium))
            }
            .tint(.primary)
            .accessibilityLabel("More")
            .disabled(ledgers.isEmpty)
        }
    }

    /// Renaming onto a known person joins the two histories.
    private func rename(to newName: String) {
        guard newName != name else { return }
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
