import SwiftUI
import SwiftData

// MARK: - Where your money lives

struct MoneyStep: View {
    @Binding var currencyCode: String
    let onContinue: () -> Void
    @Environment(\.modelContext) private var context
    @Query(sort: \Account.sortOrder) private var accounts: [Account]

    private struct Option: Identifiable {
        let kind: AccountKind
        let name: String
        let icon: String
        let color: String
        var id: AccountKind { kind }
    }

    private let options = [
        Option(kind: .bank, name: "Bank", icon: "building.columns", color: "#4A90E2"),
        Option(kind: .creditCard, name: "Credit card", icon: "creditcard", color: "#FF6B6B"),
        Option(kind: .cash, name: "Cash", icon: "banknote", color: "#34C759"),
        Option(kind: .wallet, name: "UPI wallet", icon: "wallet.pass", color: "#AF52DE"),
    ]

    var body: some View {
        StepScaffold(title: "Where does your\nmoney *live*?",
                     lead: "Tap what you use. Name them properly any time in Settings.",
                     primaryEnabled: !accounts.isEmpty,
                     onPrimary: onContinue) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Spacing.md), GridItem(.flexible(), spacing: Spacing.md)],
                      spacing: Spacing.md) {
                ForEach(options) { option in
                    let on = account(for: option.kind) != nil
                    Button { toggle(option) } label: {
                        VStack(alignment: .leading, spacing: Spacing.md) {
                            HStack {
                                ZStack {
                                    Circle().fill(Color(hex: option.color).opacity(on ? 1 : 0.15)).frame(width: 40, height: 40)
                                    Image(systemName: option.icon).foregroundStyle(on ? .white : Color(hex: option.color))
                                }
                                Spacer()
                                Image(systemName: on ? "checkmark.circle.fill" : "plus.circle")
                                    .font(.tula(.title3))
                                    .foregroundStyle(on ? Color.tulaBrandFallback : Color.secondary.opacity(0.5))
                                    .contentTransition(.symbolEffect(.replace))
                            }
                            Text(option.name).font(.tula(.headline)).foregroundStyle(.primary)
                        }
                        .padding(Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(on ? Color.tulaBrandFallback : .clear, lineWidth: 2))
                    }
                    .buttonStyle(PressableScaleStyle(scale: 0.97))
                    .accessibilityLabel(option.name)
                    .accessibilityValue(on ? "Added" : "Not added")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }

            Menu {
                Picker("Currency", selection: $currencyCode) {
                    ForEach(Currency.supported, id: \.self) { code in
                        Text("\(Currency.symbol(for: code))  \(Currency.longName(for: code))").tag(code)
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(Currency.symbol(for: currencyCode)).font(.tula(.headline))
                    Text(currencyCode).font(.tula(.subheadline).weight(.semibold))
                    Text("· Change").font(.tula(.subheadline)).foregroundStyle(Color.tulaBrandFallback)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, Spacing.md)
                .padding(.vertical, Spacing.sm)
                .background(Color.tulaCardSurface, in: Capsule())
            }
            .accessibilityLabel("Currency, \(Currency.longName(for: currencyCode)). Change")
        }
        .onChange(of: currencyCode) { _, code in
            for account in accounts { account.currencyCode = code }
            context.safeSave()
        }
    }

    private func account(for kind: AccountKind) -> Account? { accounts.first { $0.kind == kind } }

    private func toggle(_ option: Option) {
        if let existing = account(for: option.kind) {
            // Only accounts with nothing in them yet can go again here.
            guard existing.expenses.isEmpty else { return }
            context.delete(existing)
            Haptics.selection()
        } else {
            context.insert(Account(name: option.name, kind: option.kind, currencyCode: currencyCode,
                                   iconKey: option.icon, colorHex: option.color, sortOrder: accounts.count))
            Haptics.success()
        }
        context.safeSave()
    }
}

// MARK: - First spend

struct FirstSpendStep: View {
    let onSaved: (String) -> Void
    let onSkip: () -> Void
    @Environment(\.modelContext) private var context
    @Query(sort: \Account.sortOrder) private var accounts: [Account]
    @Query private var categories: [Category]
    @Query private var merchantRules: [MerchantRule]
    @State private var text = ""
    @State private var draft: ExpenseDraft?
    @State private var example = 0
    @FocusState private var focused: Bool

    private let examples = ["chai 40 at Sharma's", "450 swiggy lunch", "petrol 2000 card", "auto 120 cash"]

    var body: some View {
        StepScaffold(title: "Log your\n*first* spend.",
                     lead: "Type it the way you'd say it. Tula reads it on your phone.",
                     primary: draft == nil ? "Save it" : "Save as my first expense",
                     primaryEnabled: draft != nil,
                     secondary: "Not now",
                     onPrimary: save,
                     onSecondary: onSkip) {
            HStack(spacing: Spacing.sm) {
                Image(systemName: "sparkles").foregroundStyle(Color.tulaBrandFallback)
                TextField(examples[example], text: $text)
                    .font(.tula(.title3).weight(.medium))
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit { if draft != nil { save() } }
            }
            .padding(Spacing.md)
            .frame(minHeight: 60)
            .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(focused ? Color.tulaBrandFallback : .clear, lineWidth: 2))

            if let draft {
                DraftCard(draft: draft)
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            } else {
                WrapLayout(spacing: Spacing.sm, alignment: .leading) {
                    ForEach(examples.prefix(3), id: \.self) { sample in
                        Button(sample) { text = sample }
                            .font(.tula(.caption).weight(.semibold))
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                }
            }

            Label("You can also speak, scan a bill or share a screenshot from Home.", systemImage: "mic")
                .font(.tula(.footnote))
                .foregroundStyle(.secondary)
        }
        .onChange(of: text) { _, value in reparse(value) }
        .task {
            // The placeholder cycles through examples until the user types.
            while !Task.isCancelled && text.isEmpty {
                try? await Task.sleep(for: .seconds(2.5))
                withAnimation { example = (example + 1) % examples.count }
            }
        }
        .onAppear { focused = true }
    }

    private func reparse(_ value: String) {
        let interpreter = ExpenseInterpreter(accounts: accounts, categories: categories,
                                             merchantRules: merchantRules, defaultAccount: accounts.first)
        let next = interpreter.interpret(value).first { $0.isValid }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { draft = next }
    }

    private func save() {
        guard let draft, let account = draft.account else { return }
        let expense = Expense(amount: draft.amount, date: draft.date, merchant: draft.merchant, note: draft.note,
                              source: .manual, category: draft.category, account: account)
        expense.rawInput = draft.rawInput
        expense.items = draft.items.map { LineItem(name: $0.capitalized) }
        context.insert(expense)
        context.safeSave()
        WidgetRefresh.refresh(using: context)
        Haptics.success()
        onSaved([draft.merchant, Currency.format(draft.amount, code: account.currencyCode)].compactMap { $0 }.joined(separator: " · "))
    }
}

private struct DraftCard: View {
    let draft: ExpenseDraft

    var body: some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                Circle().fill(Color.tulaBrandFallback.opacity(0.15)).frame(width: 46, height: 46)
                Image(systemName: draft.category?.iconKey ?? "tag.fill").foregroundStyle(Color.tulaBrandFallback)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(draft.merchant ?? draft.category?.name ?? "Expense").font(.tula(.headline))
                HStack(spacing: 4) {
                    if let category = draft.category?.name { Text(category) }
                    if let account = draft.account?.name { Text("· \(account)") }
                    Text("· " + draft.date.formatted(.relative(presentation: .named)))
                }
                .font(.tula(.caption))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer()
            Text(Currency.format(draft.amount, code: draft.account?.currencyCode ?? "INR"))
                .font(.tula(.title3).weight(.bold))
                .monospacedDigit()
        }
        .padding(Spacing.md)
        .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.tulaBrandFallback.opacity(0.15), radius: 14, y: 6)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Budget

struct BudgetStep: View {
    @Binding var amount: Double
    let currencyCode: String
    let onContinue: () -> Void

    private var suggestions: [Double] {
        switch currencyCode {
        case "INR": return [15_000, 25_000, 40_000, 60_000]
        case "JPY": return [50_000, 1_00_000, 2_00_000, 3_00_000]
        case "AED": return [3_000, 6_000, 10_000, 15_000]
        default: return [800, 1_500, 2_500, 4_000]
        }
    }

    var body: some View {
        StepScaffold(title: "A budget that\n*fits*.",
                     lead: "One number for the month. Tula tells you, kindly, when you're near it.",
                     primary: amount > 0 ? "Set \(Currency.format(amount, code: currencyCode)) a month" : "Continue",
                     onPrimary: onContinue) {
            VStack(spacing: Spacing.md) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Currency.symbol(for: currencyCode))
                        .font(.tulaSystem(size: 34, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                    TextField("0", value: $amount, format: .number)
                        .font(.tulaSystem(size: 56, weight: .bold, design: .rounded))
                        .keyboardType(.numberPad)
                        .fixedSize()
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity)
                Text("per month").font(.tula(.subheadline)).foregroundStyle(.secondary)
                Slider(value: $amount, in: 0...(suggestions.last ?? 1) * 2, step: suggestions[0] / 3)
                    .tint(Color.tulaBrandFallback)
                HStack(spacing: Spacing.sm) {
                    ForEach(suggestions, id: \.self) { value in
                        Button(Currency.format(value, code: currencyCode)) {
                            Haptics.selection()
                            withAnimation(AppAnimation.snappy) { amount = value }
                        }
                        .font(.tula(.caption).weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .background(amount == value ? Color.tulaBrandFallback : Color.secondary.opacity(0.12), in: Capsule())
                        .foregroundStyle(amount == value ? Color.onBrand : .primary)
                    }
                }
            }
            .padding(Spacing.lg)
            .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }
}

// MARK: - Bank alerts

struct BankAlertsStep: View {
    let currencyCode: String
    let onContinue: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var logged = false

    var body: some View {
        StepScaffold(title: "Let your bank\n*tell* us.",
                     lead: "When a bank alert arrives, Tula turns it into an expense. No typing.",
                     onPrimary: onContinue) {
            VStack(spacing: Spacing.md) {
                NotificationPreview(app: "Messages", icon: "message.fill", tint: .green,
                                    title: "AX-HDFCBK",
                                    message: "Rs.236.00 debited from a/c **1234 to UBER INDIA via UPI.")
                Image(systemName: "arrow.down")
                    .font(.tula(.headline))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .opacity(logged ? 1 : 0.2)
                NotificationPreview(app: "Tula", icon: "indianrupeesign", tint: Color.tulaBrandFallback,
                                    title: "Logged Uber · Transport",
                                    message: "\(Currency.format(236, code: currencyCode)) from HDFC · Undo")
                    .opacity(logged ? 1 : 0)
                    .offset(y: logged ? 0 : 12)
            }
            Label("Turn it on in Settings › Automation. It uses the Shortcuts app and only reads messages you point it to.",
                  systemImage: "gearshape")
                .font(.tula(.footnote))
                .foregroundStyle(.secondary)
        }
        .task {
            if reduceMotion { logged = true; return }
            try? await Task.sleep(for: .seconds(0.9))
            withAnimation(.spring(response: 0.5, dampingFraction: 0.75)) { logged = true }
            Haptics.selection()
        }
    }
}

// MARK: - Nudges

struct NudgesStep: View {
    let currencyCode: String
    @Binding var granted: Bool
    let onContinue: () -> Void
    @State private var asked = false

    var body: some View {
        StepScaffold(title: "Gentle\n*nudges*.",
                     lead: "A bill that's due, a budget getting close, a quiet daily recap. Never noise.",
                     primary: granted ? "Continue" : "Turn on notifications",
                     secondary: granted || asked ? nil : "Not now",
                     onPrimary: primary,
                     onSecondary: onContinue) {
            VStack(spacing: Spacing.sm) {
                NotificationPreview(app: "Tula", icon: "indianrupeesign", tint: Color.tulaBrandFallback,
                                    title: "Electricity bill is due tomorrow",
                                    message: "\(Currency.format(1_840, code: currencyCode)) · Tap to mark as paid.")
                NotificationPreview(app: "Tula", icon: "indianrupeesign", tint: Color.tulaBrandFallback,
                                    title: "Today: \(Currency.format(640, code: currencyCode)) across 4 spends",
                                    message: "Food led the day. You're well within this month's budget.")
            }
            if granted {
                Label("Notifications are on.", systemImage: "checkmark.circle.fill")
                    .font(.tula(.subheadline).weight(.semibold))
                    .foregroundStyle(.green)
            }
        }
    }

    private func primary() {
        guard !granted else { return onContinue() }
        Task {
            granted = await NotificationManager.requestAuthorization()
            asked = true
            if granted { Haptics.success() }
            try? await Task.sleep(for: .seconds(0.6))
            onContinue()
        }
    }
}

/// A Lock Screen style notification card.
struct NotificationPreview: View {
    let app: String
    let icon: String
    let tint: Color
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.md) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint).frame(width: 38, height: 38)
                Image(systemName: icon).font(.tula(.headline)).foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(app.uppercased()).font(.tula(.caption2).weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Text("now").font(.tula(.caption2)).foregroundStyle(.secondary)
                }
                Text(title).font(.tula(.subheadline).weight(.semibold)).lineLimit(1)
                Text(message).font(.tula(.subheadline)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(Spacing.md)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Keep it yours

struct KeepItYoursStep: View {
    @Binding var lockOn: Bool
    let onContinue: () -> Void

    var body: some View {
        StepScaffold(title: "Keep it\n*yours*.",
                     lead: "Your spending is personal. Lock Tula, and back it up when you're ready.",
                     onPrimary: onContinue) {
            VStack(spacing: 0) {
                Toggle(isOn: $lockOn) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Lock Tula with Face ID").font(.tula(.body).weight(.medium))
                            Text("Falls back to your iPhone passcode. A Tula-only PIN is in Settings › Privacy.")
                                .font(.tula(.caption)).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "faceid").foregroundStyle(Color.tulaBrandFallback)
                    }
                }
                .tint(Color.tulaBrandFallback)
                .padding(Spacing.md)
                Divider().padding(.leading, 52)
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Encrypted backup").font(.tula(.body).weight(.medium))
                        Text("Sign in with Apple or Google and pick a passphrase in Settings › Backup. Not even Tula can read it.")
                            .font(.tula(.caption)).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "lock.icloud.fill").foregroundStyle(Color.tulaBrandFallback)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Spacing.md)
            }
            .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .onChange(of: lockOn) { _, on in if on { Haptics.selection() } }
    }
}

// MARK: - Finish

struct OnboardingFinish: View {
    let accounts: Int
    let budget: Double
    let currencyCode: String
    let firstExpense: String?
    let onOpen: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tilt = 14.0
    @State private var shown = false

    var body: some View {
        VStack(spacing: Spacing.xl) {
            Spacer()
            BalanceScale(tilt: tilt, leftLoad: 2, rightLoad: 2)
                .frame(height: 220)
                .accessibilityHidden(true)
            AccentHeadline(text: "You're in\n*balance*.", alignment: .center)
                .opacity(shown ? 1 : 0)
            VStack(alignment: .leading, spacing: Spacing.sm) {
                summary("checkmark.circle.fill", "\(accounts) account\(accounts == 1 ? "" : "s") ready")
                if let firstExpense { summary("checkmark.circle.fill", "First spend: \(firstExpense)") }
                if budget > 0 { summary("checkmark.circle.fill", "Budget: \(Currency.format(budget, code: currencyCode)) a month") }
            }
            .opacity(shown ? 1 : 0)
            Spacer()
            OnboardingPrimaryButton(title: "Open Tula", action: onOpen)
                .padding(.horizontal, Spacing.xl)
                .padding(.bottom, Spacing.md)
        }
        .padding(.horizontal, Spacing.xl)
        .task {
            if reduceMotion { tilt = 0; shown = true; return }
            withAnimation(.spring(response: 1.1, dampingFraction: 0.45)) { tilt = 0 }
            try? await Task.sleep(for: .seconds(0.5))
            withAnimation(AppAnimation.gentle) { shown = true }
            Haptics.success()
        }
    }

    private func summary(_ icon: String, _ text: String) -> some View {
        Label {
            Text(text).font(.tula(.subheadline).weight(.medium))
        } icon: {
            Image(systemName: icon).foregroundStyle(Color.tulaBrandFallback)
        }
    }
}
