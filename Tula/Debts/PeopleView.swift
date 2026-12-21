import SwiftUI
import SwiftData

/// One person across both of their ledgers.
struct PersonBalance: Identifiable {
    let key: String
    let name: String
    let owedToYou: Double
    let youOwe: Double
    let lastActivity: Date

    var id: String { key }
    var isSettled: Bool { owedToYou < DebtMath.epsilon && youOwe < DebtMath.epsilon }

    /// Ledgers grouped by person, most recent activity first.
    static func group(_ debts: [Debt]) -> [PersonBalance] {
        Dictionary(grouping: debts, by: \.personKey).compactMap { key, ledgers in
            guard let newest = ledgers.max(by: { $0.lastActivity < $1.lastActivity }) else { return nil }
            return PersonBalance(
                key: key,
                name: newest.person,
                owedToYou: ledgers.filter { $0.direction == .lent }.reduce(0) { $0 + $1.outstanding },
                youOwe: ledgers.filter { $0.direction == .borrowed }.reduce(0) { $0 + $1.outstanding },
                lastActivity: newest.lastActivity
            )
        }
        .sorted { $0.lastActivity > $1.lastActivity }
    }
}

/// Everyone the user has lent to or borrowed from.
///
/// Lending sits beside accounts rather than in spending: it moves account
/// balances but is still the user's money, so it never appears in spend
/// totals, budgets or reports.
struct PeopleView: View {
    @Query(sort: \Debt.createdAt) private var allDebts: [Debt]
    @PrimaryCurrency private var currencyCode

    @State private var newDebt: DebtFormView.Mode?
    @State private var showsSettled = false
    @State private var showingPaywall = false

    private var unlocked: Bool { DebtLedger.canAddPrincipal }

    /// New lending or borrowing, or the Plus paywall when it's locked.
    private func startNew(_ direction: DebtDirection) {
        if unlocked {
            newDebt = .new(direction: direction, person: nil)
        } else {
            showingPaywall = true
        }
    }

    /// Ledgers with money through the vault stay with the vault.
    private var people: [PersonBalance] {
        PersonBalance.group(allDebts.filter { !$0.touchesVault })
    }

    var body: some View {
        let everyone = people
        let open = everyone.filter { !$0.isSettled }
        let settled = everyone.filter(\.isSettled)
        Group {
            if everyone.isEmpty {
                emptyState
            } else {
                List {
                    Section {
                        totals(open)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    } footer: {
                        Group {
                            if !unlocked {
                                Text("Recording new lending or borrowing is part of Plus. Repayments still work on every plan.")
                            }
                        }
                        .font(.tula(.footnote))
                    }
                    if !open.isEmpty {
                        Section("Open") {
                            ForEach(open) { person in row(person) }
                        }
                    }
                    if !settled.isEmpty {
                        Section {
                            if showsSettled {
                                ForEach(settled) { person in row(person) }
                            }
                        } header: {
                            Group {
                                Button {
                                    withAnimation(.snappy) { showsSettled.toggle() }
                                } label: {
                                    HStack {
                                        Text("Settled · \(settled.count)")
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .rotationEffect(.degrees(showsSettled ? 90 : 0))
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            .font(.tula(.subheadline, weight: .medium))
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color.tulaBackground)
        .navigationTitle("Lend & Borrow")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        startNew(.lent)
                    } label: {
                        Label("I lent money", systemImage: unlocked ? "arrow.up.right" : "lock.fill")
                    }
                    Button {
                        startNew(.borrowed)
                    } label: {
                        Label("I borrowed money", systemImage: unlocked ? "arrow.down.left" : "lock.fill")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.tula(.body, weight: .semibold))
                }
                .accessibilityLabel("Add")
            }
        }
        .sheet(item: $newDebt) { mode in
            DebtFormView(mode: mode)
        }
        .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
    }

    // MARK: - Pieces

    private func totals(_ open: [PersonBalance]) -> some View {
        let owedToYou = open.reduce(0) { $0 + $1.owedToYou }
        let youOwe = open.reduce(0) { $0 + $1.youOwe }
        return HStack(spacing: Spacing.md) {
            totalTile("Owed to you", amount: owedToYou, color: .green)
            totalTile("You owe", amount: youOwe, color: .orange)
        }
        .padding(.vertical, Spacing.xs)
    }

    private func totalTile(_ title: String, amount: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(.secondary)
            Text(Currency.format(amount, code: currencyCode))
                .font(.tula(.title3, weight: .bold))
                .foregroundStyle(amount < DebtMath.epsilon ? Color.secondary : color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Spacing.lg)
        .background(Color.tulaCardSurface,
                    in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func row(_ person: PersonBalance) -> some View {
        NavigationLink {
            PersonLedgerView(personKey: person.key)
        } label: {
            HStack(spacing: Spacing.md) {
                PersonAvatar(name: person.name)
                VStack(alignment: .leading, spacing: 2) {
                    Text(person.name)
                        .font(.tula(.body, weight: .medium))
                        .lineLimit(1)
                    Text(summary(person))
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: Spacing.sm)
                net(person)
            }
        }
    }

    private func summary(_ person: PersonBalance) -> String {
        if person.isSettled {
            return "Settled · \(person.lastActivity.formatted(.dateTime.day().month(.abbreviated)))"
        }
        var parts: [String] = []
        if person.owedToYou >= DebtMath.epsilon {
            parts.append("Owes you \(Currency.format(person.owedToYou, code: currencyCode))")
        }
        if person.youOwe >= DebtMath.epsilon {
            parts.append("You owe \(Currency.format(person.youOwe, code: currencyCode))")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func net(_ person: PersonBalance) -> some View {
        let net = person.owedToYou - person.youOwe
        if !person.isSettled {
            Text((net >= 0 ? "+" : "−") + Currency.format(abs(net), code: currencyCode))
                .font(.tula(.body, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(net >= 0 ? Color.green : Color.orange)
        }
    }

    private var emptyState: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 48, weight: .light))
                .foregroundStyle(.secondary)
            Text("Nothing lent or borrowed")
                .font(.tula(.title3, weight: .semibold))
            Text("Money you lend still belongs to you, so Tula keeps it out of your spending. Balances stay right, and you'll see who owes what.")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if !unlocked {
                LockedPlanPill(plan: .plus)
            }
            Button {
                startNew(.lent)
            } label: {
                Text(unlocked ? "Record money lent" : "See Plus")
                    .font(.tula(.body, weight: .semibold))
                    .padding(.horizontal, Spacing.lg)
            }
            .buttonStyle(.borderedProminent)
            .padding(.top, Spacing.sm)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, Spacing.xxxl)
    }
}

/// Initials in a tinted circle; the tint is stable per name.
struct PersonAvatar: View {
    let name: String
    var size: CGFloat = 36

    private static let palette: [Color] = [.blue, .green, .orange, .pink, .purple, .teal, .indigo, .brown]

    private var initials: String {
        let parts = name.split(separator: " ").prefix(2)
        return parts.compactMap { $0.first.map(String.init) }.joined().uppercased()
    }

    private var tint: Color {
        let sum = DebtMath.personKey(name).unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return Self.palette[sum % Self.palette.count]
    }

    var body: some View {
        Text(initials.isEmpty ? "?" : initials)
            .font(.tulaSystem(size: size * 0.38, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.16), in: Circle())
            .accessibilityHidden(true)
    }
}

/// "Owed to you ₹2,500 · You owe ₹500" under the account cards. Shows only
/// while something is outstanding, so it costs nothing until it's used.
struct PeopleSummaryRow: View {
    let onTap: () -> Void

    @Query private var debts: [Debt]
    @PrimaryCurrency private var currencyCode

    var body: some View {
        let visible = debts.filter { !$0.touchesVault }
        let owedToYou = visible.filter { $0.direction == .lent }.reduce(0) { $0 + $1.outstanding }
        let youOwe = visible.filter { $0.direction == .borrowed }.reduce(0) { $0 + $1.outstanding }
        if owedToYou >= DebtMath.epsilon || youOwe >= DebtMath.epsilon {
            Button {
                Haptics.tap()
                onTap()
            } label: {
                HStack(spacing: Spacing.md) {
                    Image(systemName: "person.2.fill")
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .background(Color.secondary.opacity(0.12), in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lend & Borrow")
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(.primary)
                        HStack(spacing: Spacing.xs) {
                            if owedToYou >= DebtMath.epsilon {
                                Text("Owed to you \(Currency.format(owedToYou, code: currencyCode))")
                                    .foregroundStyle(.green)
                            }
                            if owedToYou >= DebtMath.epsilon && youOwe >= DebtMath.epsilon {
                                Text("·").foregroundStyle(.secondary)
                            }
                            if youOwe >= DebtMath.epsilon {
                                Text("You owe \(Currency.format(youOwe, code: currencyCode))")
                                    .foregroundStyle(.orange)
                            }
                        }
                        .font(.tula(.caption, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    }
                    Spacer(minLength: Spacing.sm)
                    Image(systemName: "chevron.right")
                        .font(.tula(.caption, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(Spacing.md)
                .background(Color.tulaCardSurface,
                            in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
        }
    }
}
