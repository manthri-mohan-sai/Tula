import Combine
import SwiftUI
import SwiftData

/// One person across both of their ledgers.
struct PersonBalance: Identifiable {
    let key: String
    /// As stored, nickname included: "Ravi Kumar (Chintu)".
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

    /// "Owes you ₹500", "You owe ₹200", "Settled".
    func status(code: String) -> String {
        var parts: [String] = []
        if owedToYou >= DebtMath.epsilon { parts.append("Owes you \(Currency.format(owedToYou, code: code))") }
        if youOwe >= DebtMath.epsilon { parts.append("You owe \(Currency.format(youOwe, code: code))") }
        return parts.isEmpty ? "Settled" : parts.joined(separator: " · ")
    }

    func matches(_ query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || name.localizedStandardContains(query)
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

    /// Everything on screen for both sides, worked out when the data changes so that switching
    /// sides only picks one.
    private struct Book {
        struct Row: Identifiable {
            let debt: Debt
            let id: UUID
            let key: String
            let person: String
            let name: PersonName
            let outstanding: Double
            let since: Date
        }

        struct Side {
            var rows: [Row] = []
            var total: Double = 0
            var people = 0
        }

        var lent = Side()
        var borrowed = Side()
        var settledCount = 0
        var isEmpty = true

        init() {}

        init(_ ledgers: [Debt]) {
            isEmpty = ledgers.isEmpty
            lent = Self.side(.lent, in: ledgers)
            borrowed = Self.side(.borrowed, in: ledgers)
            settledCount = PersonBalance.group(ledgers).filter(\.isSettled).count
        }

        subscript(_ direction: DebtDirection) -> Side { direction == .lent ? lent : borrowed }

        private static func side(_ direction: DebtDirection, in ledgers: [Debt]) -> Side {
            let rows = ledgers
                .filter { $0.direction == direction && !$0.isSettled }
                .map { debt in
                    Row(debt: debt, id: debt.id, key: debt.personKey, person: debt.person,
                        name: PersonName(debt.person), outstanding: debt.outstanding, since: debt.openSince)
                }
                // Longest-standing first: those are the ones to chase.
                .sorted { $0.since < $1.since }
            return Side(rows: rows, total: rows.reduce(0) { $0 + $1.outstanding }, people: Set(rows.map(\.key)).count)
        }
    }

    /// Nil until first read.
    @State private var book: Book?
    @State private var side: DebtDirection = .lent
    @State private var didOpen = false
    @State private var search = ""
    @State private var isSearching = false
    @State private var newDebt: DebtFormView.Mode?
    @State private var repaying: Debt?
    @State private var showingPaywall = false

    private var unlocked: Bool { DebtLedger.canAddPrincipal }

    /// New lending or borrowing, or the Plus paywall when it's locked.
    private func startNew(_ direction: DebtDirection) {
        Haptics.tap()
        if unlocked {
            newDebt = .new(direction: direction, person: nil)
        } else {
            showingPaywall = true
        }
    }

    private func loadBook() {
        // Ledgers with money through the vault stay with the vault.
        book = Book(allDebts.filter { !$0.isGone && !$0.touchesVault })
    }

    var body: some View {
        Group {
            if let book, book.isEmpty {
                emptyState
            } else if let book {
                ScrollView {
                    LegacyNavigationSubtitle(text: summary(book))
                        .padding(.horizontal, Spacing.lg)
                    content(book)
                }
                    .safeAreaInset(edge: .bottom) { addButton }
                    .searchable(text: $search, isPresented: $isSearching,
                                placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search people")
            } else {
                Color.clear
            }
        }
        .background { TopTint(color: Color.tulaBrandFallback) }
        .navigationTitle("Lend & borrow")
        .tulaNavigationSubtitle(book.map(summary) ?? "")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if book?.isEmpty == false {
                ToolbarItem(placement: .topBarTrailing) { FeatureHelpButton(url: TulaLegal.lendBorrowHelpURL) }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isSearching = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.tula(.body, weight: .medium))
                    }
                    .tint(.primary)
                    .accessibilityLabel("Search people")
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave).receive(on: DispatchQueue.main)) { _ in
            loadBook()
        }
        .onChange(of: allDebts.count) { loadBook() }
        .onAppear {
            loadBook()
            guard !didOpen, let book else { return }
            didOpen = true
            // Open on the side that has something in it.
            if book.lent.rows.isEmpty, !book.borrowed.rows.isEmpty {
                side = .borrowed
            }
        }
        .sheet(item: $newDebt) { mode in
            DebtFormView(mode: mode)
        }
        .sheet(item: $repaying) { debt in
            DebtRepaymentSheet(debt: debt)
        }
        .paywallSheet(isPresented: $showingPaywall, highlight: .plus)
    }

    // MARK: - Pieces

    private func content(_ book: Book) -> some View {
        let current = book[side]
        let shown = current.rows.filter { search.isEmpty || $0.person.localizedStandardContains(search) }

        return VStack(alignment: .leading, spacing: 0) {
            FigureTabs(
                items: [
                    .init(id: DebtDirection.lent, title: "They Owe You",
                          value: Currency.format(book.lent.total, code: currencyCode)),
                    .init(id: DebtDirection.borrowed, title: "You Owe",
                          value: Currency.format(book.borrowed.total, code: currencyCode)),
                ],
                selection: $side
            )
            .padding(.top, Spacing.sm)

            heading(people: current.people)
                .padding(.top, Spacing.xl)
                .padding(.bottom, Spacing.md)

            if !shown.isEmpty {
                VStack(spacing: 0) {
                    ForEach(shown) { entry in
                        row(entry)
                        if entry.id != shown.last?.id {
                            Divider().padding(.leading, 66)
                        }
                    }
                }
                .background(Color.tulaCardSurface,
                            in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                .padding(.bottom, Spacing.md)
            } else if !search.isEmpty {
                Text("No one called \u{201C}\(search)\u{201D} here")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, Spacing.lg)
            }

            if book.settledCount > 0 {
                settledLink(count: book.settledCount)
            }

            if !unlocked {
                Text("Recording new lending or borrowing is part of Plus. Repayments still work on every plan.")
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .padding(.top, Spacing.lg)
            }
        }
        .padding(.bottom, Spacing.xxxl)
        .adaptiveContentWidth()
    }

    private func heading(people count: Int) -> some View {
        let people = count == 1 ? "1 person" : "\(count) people"
        let text = switch (side, count) {
        case (.lent, 0): "Nobody owes you"
        case (.lent, 1): "1 person owes you"
        case (.lent, _): "\(people) owe you"
        case (.borrowed, 0): "You owe nobody"
        case (.borrowed, _): "You owe \(people)"
        }
        return Text(text)
            .font(.tula(.title3, weight: .bold))
            .lineLimit(2)
    }

    /// Floats above the tab bar, in reach of a thumb, and always adds to the side on screen.
    private var addButton: some View {
        Button {
            startNew(side)
        } label: {
            // Both labels take up room, so the capsule keeps one size as the side changes.
            ZStack {
                addLabel(.lent)
                addLabel(.borrowed)
            }
            .foregroundStyle(.white)
            .fixedSize()
            .padding(.horizontal, Spacing.xxl)
            .frame(minHeight: 50)
            .modifier(FloatingCapsule())
        }
        .buttonStyle(PressableScaleStyle(scale: 0.95))
        .padding(.bottom, Spacing.md)
    }

    private func addLabel(_ direction: DebtDirection) -> some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: unlocked ? (direction == .lent ? "arrow.up.right" : "arrow.down.left") : "lock.fill")
                .font(.tula(.subheadline, weight: .bold))
            Text(direction == .lent ? "I Lent" : "I Borrowed")
                .font(.tula(.body, weight: .bold))
        }
        .opacity(direction == side ? 1 : 0)
        .accessibilityHidden(direction != side)
    }

    private func row(_ entry: Book.Row) -> some View {
        let name = entry.name
        let isLent = side == .lent
        return HStack(spacing: Spacing.sm) {
            NavigationLink {
                PersonLedgerView(personKey: entry.key, side: side)
            } label: {
                HStack(spacing: Spacing.md) {
                    PersonAvatar(name: entry.person, size: 40)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(name.shown)
                                .font(.tula(.subheadline, weight: .semibold))
                                .layoutPriority(1)
                            if let realName = name.realName {
                                Text(realName)
                                    .font(.tula(.footnote))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(Currency.format(entry.outstanding, code: currencyCode))
                                .font(.tula(.subheadline, weight: .bold))
                                .monospacedDigit()
                                .layoutPriority(1)
                            Text("since \(entry.since.formatted(.dateTime.day().month(.abbreviated)))")
                                .font(.tula(.footnote))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)

            Button {
                Haptics.tap()
                if !entry.debt.isGone { repaying = entry.debt }
            } label: {
                Text(isLent ? "Got Back" : "I Paid")
                    .font(.tula(.footnote, weight: .bold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .fixedSize()
                    .padding(.horizontal, 14)
                    .frame(minHeight: 34)
                    .background(Color.tulaBrandFallback.opacity(0.13), in: Capsule())
                    .contentShape(Capsule().inset(by: -6))
            }
            .buttonStyle(PressableScaleStyle(scale: 0.95))
            .accessibilityLabel(isLent ? "Got money back from \(name.shown)" : "I paid \(name.shown)")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 68)
    }

    private func settledLink(count: Int) -> some View {
        NavigationLink {
            SettledPeopleView()
        } label: {
            HStack(spacing: Spacing.sm) {
                Text("Settled")
                    .font(.tula(.subheadline, weight: .semibold))
                Spacer()
                Text("\(count)")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, Spacing.lg)
            .frame(minHeight: 50)
            .background(Color.tulaCardSurface,
                        in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "₹3,200 to get back · ₹500 to pay".
    private func summary(_ book: Book) -> String {
        [
            book.lent.total >= DebtMath.epsilon ? "\(Currency.format(book.lent.total, code: currencyCode)) to get back" : nil,
            book.borrowed.total >= DebtMath.epsilon ? "\(Currency.format(book.borrowed.total, code: currencyCode)) to pay" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }

    private var emptyState: some View {
        ScrollView {
            FeatureHero(
                icon: "person.2.fill", tint: Color.tulaBrandFallback,
                title: "Lend & borrow",
                line: "Money you lent or borrowed, kept apart from your spending.",
                helpURL: TulaLegal.lendBorrowHelpURL,
                actionTitle: unlocked ? "Add an entry" : "See Plus",
                hint: unlocked ? nil : "Lend & borrow comes with Plus.",
                action: { if unlocked { startNew(.lent) } else { showingPaywall = true } }
            )
        }
    }
}

/// People with nothing open either way.
private struct SettledPeopleView: View {
    @Query(sort: \Debt.createdAt) private var allDebts: [Debt]

    var body: some View {
        let people = PersonBalance.group(allDebts.filter { !$0.touchesVault }).filter(\.isSettled)
        List(people) { person in
            NavigationLink {
                PersonLedgerView(personKey: person.key)
            } label: {
                PersonRow(name: person.name,
                          detail: "Last entry \(person.lastActivity.formatted(.dateTime.day().month(.abbreviated).year()))")
            }
        }
        .navigationTitle("Settled")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Tinted Liquid Glass where there is any, else a plain capsule with a shadow.
private struct FloatingCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(Color.tulaBrandFallback).interactive(), in: Capsule())
        } else {
            content
                .background(Color.tulaBrandFallback, in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
        }
    }
}

/// Face, nickname or name, and a line about them.
struct PersonRow: View {
    let name: String
    let detail: String

    var body: some View {
        let person = PersonName(name)
        HStack(spacing: Spacing.md) {
            PersonAvatar(name: name, size: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(person.shown)
                    .font(.tula(.body, weight: .medium))
                    .foregroundStyle(Color.primary)
                Text([person.realName, detail].compactMap { $0 }.joined(separator: " · "))
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Initials in a tinted circle; the tint is stable per name.
struct PersonAvatar: View {
    let name: String
    var size: CGFloat = 36

    private static let palette: [Color] = [.blue, .green, .orange, .pink, .purple, .teal, .indigo, .brown]

    private var initials: String {
        let parts = PersonName(name).shown.split(separator: " ").prefix(2)
        return parts.compactMap { $0.first.map(String.init) }.joined().uppercased()
    }

    static func tint(for name: String) -> Color {
        let sum = DebtMath.personKey(name).unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[sum % palette.count]
    }

    private var tint: Color { Self.tint(for: name) }

    var body: some View {
        Text(initials.isEmpty ? "?" : initials)
            .font(.tulaSystem(size: size * 0.38, weight: .semibold, design: .rounded))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.16), in: Circle())
            .accessibilityHidden(true)
    }
}

/// The Accounts toolbar's way into lend and borrow, with a dot while anything is outstanding.
struct LendBorrowButton: View {
    let action: () -> Void

    @Query private var debts: [Debt]
    @PrimaryCurrency private var currencyCode

    var body: some View {
        let visible = debts.filter { !$0.touchesVault }
        let owedToYou = visible.filter { $0.direction == .lent }.reduce(0) { $0 + $1.outstanding }
        let youOwe = visible.filter { $0.direction == .borrowed }.reduce(0) { $0 + $1.outstanding }
        let summary = [
            owedToYou >= DebtMath.epsilon ? "Owed to you \(Currency.format(owedToYou, code: currencyCode))" : nil,
            youOwe >= DebtMath.epsilon ? "You owe \(Currency.format(youOwe, code: currencyCode))" : nil,
        ].compactMap { $0 }
        Button {
            Haptics.tap()
            action()
        } label: {
            Image(systemName: "person.2")
                .font(.tula(.body, weight: .medium))
                .overlay(alignment: .topTrailing) {
                    if !summary.isEmpty {
                        Circle()
                            .fill(Color.tulaBrandFallback)
                            .frame(width: 7, height: 7)
                            .offset(x: 3, y: -3)
                    }
                }
        }
        .tint(.primary)
        .accessibilityLabel("Lend and borrow")
        .accessibilityValue(summary.joined(separator: ", "))
    }
}
