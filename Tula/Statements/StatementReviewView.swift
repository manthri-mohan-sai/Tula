import SwiftData
import SwiftUI

/// What was found in a statement: tick what to add. Everything new and certain is ticked already.
struct StatementReviewView: View {
    @Binding var statement: StatementImport
    let accounts: [Account]
    /// A file can hold several accounts, which are added one at a time.
    let all: [Statement]
    let chosen: Int
    let choose: (Int) -> Void
    @PrimaryCurrency private var primaryCurrency
    @State private var openGroups: Set<StatementImport.Group> = []

    private var currencyCode: String { statement.account?.currencyCode ?? primaryCurrency }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(Currency.format(statement.addedTotal, code: currencyCode))
                        .font(.tulaHeroAmount)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .contentTransition(.numericText())
                    Text("^[\(statement.added) expense](inflect: true) to add")
                        .font(.tula(.subheadline))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, SettingsMetrics.rowHorizontal)
                .clearSettingsRow()
                .accessibilityElement(children: .combine)
            } footer: {
                Text(summary).font(.tula(.footnote))
            }

            if all.count > 1 {
                Section {
                    Picker(selection: Binding(get: { chosen }, set: choose)) {
                        ForEach(all.indices, id: \.self) { index in Text(all[index].accountEnding.map { "Ending \($0)" } ?? "Statement \(index + 1)").tag(index) }
                    } label: {
                        Label("Statement", systemImage: "doc.on.doc").font(.tula(.subheadline, weight: .medium))
                    }
                } footer: {
                    Text("This file has \(all.count) accounts. Import it again for the others.").font(.tula(.footnote))
                }
            }

            Section {
                Picker(selection: Binding(get: { statement.account }, set: { statement.choose($0) })) {
                    Text("None").tag(nil as Account?)
                    ForEach(accounts) { Text($0.name).tag($0 as Account?) }
                } label: {
                    Label("Account", systemImage: "creditcard").font(.tula(.subheadline, weight: .medium))
                }
            } footer: {
                if statement.account == nil { Text("Choose the account this statement is for.").font(.tula(.footnote)) }
            }

            ForEach(StatementImport.Group.allCases) { group in
                let items = statement.items(in: group)
                if !items.isEmpty { section(group, items) }
            }
        }
        .animation(AppAnimation.snappy, value: statement.added)
    }

    /// How sure the reading is, in words.
    private var summary: String {
        let read = statement.statement
        var lines: [String] = []
        if read.isProven {
            lines.append("Every amount adds up with the statement's balance.")
        } else if read.balances == 0 {
            lines.append("This statement has no running balance to check against, so compare the total with yours.")
        }
        if statement.incoming > 0 { lines.append("Money that came in (\(statement.incoming)) is left out.") }
        if read.unreadable > 0 { lines.append("Couldn't read \(read.unreadable) \(read.unreadable == 1 ? "row" : "rows"). Check the statement for \(read.unreadable == 1 ? "it" : "them").") }
        return lines.joined(separator: " ")
    }

    @ViewBuilder
    private func section(_ group: StatementImport.Group, _ items: [StatementImport.Item]) -> some View {
        let canFold = group == .known || group == .leftOut, isFolded = canFold && !openGroups.contains(group)
        Section {
            if !isFolded { ForEach(items) { row($0) } }
        } header: {
            HStack {
                SettingsHeader("\(group.title) (\(items.count))")
                Spacer()
                if canFold {
                    Button(isFolded ? "Show" : "Hide") { withAnimation(AppAnimation.snappy) { openGroups.formSymmetricDifference([group]) } }
                } else if items.count > 1 {
                    let isAll = items.allSatisfy(\.isAdded)
                    Button(isAll ? "Untick All" : "Tick All") { statement.set(group, added: !isAll) }
                }
            }
            .font(.tula(.subheadline, weight: .medium))
            .textCase(nil)
        } footer: {
            if let note = group.note { Text(note).font(.tula(.footnote)) }
        }
    }

    private func row(_ item: StatementImport.Item) -> some View {
        Button {
            Haptics.tap()
            statement.toggle(item.id)
        } label: {
            HStack(spacing: Spacing.md) {
                Image(systemName: item.isAdded ? "checkmark.circle.fill" : "circle")
                    .font(.tula(.title3))
                    .foregroundStyle(item.isAdded ? Color.tulaBrandFallback : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.narration.merchant ?? item.row.text)
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(item.isAdded ? .primary : .secondary)
                        .lineLimit(2)
                    Text(details(item))
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let maybe = item.maybe {
                        Text(mention(maybe))
                            .font(.tula(.caption))
                            .foregroundStyle(.orange)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: Spacing.sm)
                Text(Currency.format(item.row.amount, code: currencyCode, showDecimals: true))
                    .font(.tula(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(item.isAdded ? .primary : .secondary)
            }
            .frame(minHeight: SettingsMetrics.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(item.isAdded ? .isSelected : [])
    }

    private func mention(_ maybe: StatementImport.Maybe) -> String {
        let name = maybe.name.map { "\($0) " } ?? "", day = maybe.date.formatted(.dateTime.day().month(.abbreviated))
        return "Maybe already added: \(name)\(Currency.format(maybe.amount, code: currencyCode, showDecimals: true))\(maybe.parts > 1 ? " in \(maybe.parts) parts" : ""), \(day)"
    }

    private func details(_ item: StatementImport.Item) -> String {
        let day = item.row.date.formatted(.dateTime.day().month(.abbreviated).year())
        if item.group == .known {
            // It is in Tula, but the money came back, so it counts too much there.
            return ([day] + [item.knownAs.map { "Saved as \($0)" }, item.isReturned ? "Came back" : nil].compactMap { $0 }).joined(separator: " · ")
        }
        return ([day] + [item.category?.name].compactMap { $0 }).joined(separator: " · ")
    }
}

/// Asks for a statement's password, which most banks set.
struct StatementPasswordView: View {
    let isWrong: Bool
    let open: (String) -> Void
    @State private var password = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: Spacing.lg) {
                Image(systemName: "lock.doc.fill")
                    .font(.tula(.largeTitle))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .padding(.top, Spacing.xxxl)
                    .accessibilityHidden(true)
                VStack(spacing: Spacing.xs) {
                    Text("This Statement Is Locked")
                        .font(.tula(.headline))
                        .accessibilityAddTraits(.isHeader)
                    Text(isWrong ? "That password didn't work. Try again." : "Enter its password. Your bank's email usually says what it is. Tula doesn't keep it.")
                        .font(.tula(.subheadline))
                        .foregroundStyle(isWrong ? Color.red : Color.secondary)
                        .multilineTextAlignment(.center)
                }
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($isFocused)
                    .onSubmit(submit)
                    .padding(Spacing.md)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                SettingsPrimaryButton(title: "Open", enabled: !password.isEmpty, action: submit)
            }
            .padding(.horizontal, Spacing.xxl)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onAppear { isFocused = true }
    }

    private func submit() {
        guard !password.isEmpty else { return }
        open(password)
        password = ""
    }
}
