import SwiftUI
import SwiftData

// MARK: - Where your money lives

struct MoneyStep: View {
    @Binding var currencyCode: String
    let onContinue: () -> Void
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var accounts: [Account]
    @State private var showingScanner = false
    /// Said under the scan row when a scanned card was already added.
    @State private var scanNotice: String?

    private struct Option: Identifiable {
        let kind: AccountKind
        let name: String
        let icon: String
        let color: String
        var id: AccountKind { kind }
    }

    private let options = [
        Option(kind: .bank, name: "Bank account", icon: "building.columns", color: "#4A90E2"),
        Option(kind: .wallet, name: "UPI wallet", icon: "iphone", color: "#AF52DE"),
        Option(kind: .creditCard, name: "Credit card", icon: "creditcard", color: "#FF6B6B"),
        Option(kind: .cash, name: "Cash", icon: "banknote", color: "#34C759"),
    ]

    var body: some View {
        StepScaffold(title: "Where does your money *live?*",
                     lead: "Tap what you use. You can rename them or add more any time.",
                     primary: accounts.isEmpty ? "Continue"
                         : "Continue with \(accounts.count) account\(accounts.count == 1 ? "" : "s")",
                     primaryEnabled: !accounts.isEmpty,
                     onPrimary: onContinue) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(options) { tile($0) }
            }
            scanRow
            if let scanNotice {
                Label(scanNotice, systemImage: "exclamationmark.circle")
                    .font(OB.sans(13, relativeTo: .footnote))
                    .foregroundStyle(OB.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }
            if !accounts.isEmpty {
                OnboardingCard {
                    ForEach(Array(accounts.enumerated()), id: \.element.persistentModelID) { index, account in
                        if index > 0 { CardDivider() }
                        addedRow(account)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .transition(.opacity)
            }
            HStack {
                Spacer()
                currencyPill
                Spacer()
            }
            .padding(.top, 10)
        }
        .animation(OBMotion.pop, value: accounts.count)
        .onChange(of: currencyCode) { _, code in
            for account in accounts { account.currencyCode = code }
            context.safeSave()
        }
        .fullScreenCover(isPresented: $showingScanner) {
            CardScannerView(onFinish: addScanned)
        }
    }

    private func tile(_ option: Option) -> some View {
        let on = account(for: option.kind) != nil
        return Button { toggle(option) } label: {
            VStack(alignment: .leading) {
                Image(systemName: option.icon)
                    .font(.system(size: 24, weight: .regular))
                    .foregroundStyle(OB.ink)
                Spacer()
                Text(option.name).font(OB.sans(16, .semibold)).foregroundStyle(OB.ink)
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 116, alignment: .leading)
            .background(OB.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(on ? OB.ink : OB.hairline, lineWidth: on ? 2 : 1))
            .overlay(alignment: .topTrailing) {
                ZStack {
                    Circle().strokeBorder(Color(hex: "#CFC4B3"), lineWidth: 1.5)
                    if on {
                        Circle().fill(OB.accent)
                            .overlay(Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white))
                            .transition(.scale(scale: 0.3).combined(with: .opacity))
                    }
                }
                .frame(width: 24, height: 24)
                .padding(14)
            }
            .scaleEffect(on ? 1 : 0.985)
            .animation(OBMotion.pop, value: on)
        }
        .buttonStyle(PressableScaleStyle(scale: 0.97))
        .accessibilityLabel(option.name)
        .accessibilityValue(on ? "Added" : "Not added")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func addedRow(_ account: Account) -> some View {
        HStack(spacing: 12) {
            Image(systemName: account.iconKey)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(Color(hex: account.colorHex), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            Text(account.name)
                .font(OB.sans(15, .semibold))
                .foregroundStyle(OB.ink)
                .lineLimit(1)
            if let last4 = account.last4Digits, !last4.isEmpty {
                Text("•• \(last4)")
                    .font(OB.sans(13, relativeTo: .footnote))
                    .foregroundStyle(OB.muted)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            if account.expenses.isEmpty {
                Button { remove(account) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(OB.muted)
                        .frame(width: 28, height: 28)
                        .background(OB.ground, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(account.name)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .accessibilityElement(children: .contain)
    }

    private var scanRow: some View {
        Button { Haptics.tap(); showingScanner = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "creditcard.viewfinder")
                    .font(.system(size: 20))
                    .foregroundStyle(OB.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scan a card").font(OB.sans(15, .semibold)).foregroundStyle(OB.ink)
                    Text("Fills the bank and last 4 digits").font(OB.sans(13, relativeTo: .footnote)).foregroundStyle(OB.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(OB.muted)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color(hex: "#CFC4B3"), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
    }

    private var currencyPill: some View {
        Menu {
            Picker("Currency", selection: $currencyCode) {
                ForEach(Currency.supported, id: \.self) { code in
                    Text("\(Currency.symbol(for: code))  \(Currency.longName(for: code))").tag(code)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("\(Currency.symbol(for: currencyCode)) \(Currency.longName(for: currencyCode)) ·").foregroundStyle(OB.ink)
                Text("Change").foregroundStyle(OB.accent)
            }
            .font(OB.sans(14, .medium))
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(OB.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(OB.hairline))
        }
        .accessibilityLabel("Currency, \(Currency.longName(for: currencyCode)). Change")
    }

    private func account(for kind: AccountKind) -> Account? { accounts.first { $0.kind == kind } }

    private func toggle(_ option: Option) {
        if let existing = account(for: option.kind) {
            // Only accounts with nothing in them yet can go again here.
            guard existing.expenses.isEmpty else { return }
            context.delete(existing)
            Haptics.selection()
        } else {
            insert(name: option.name, kind: option.kind, icon: option.icon, color: option.color)
            Haptics.success()
        }
        context.safeSave()
    }

    private func remove(_ account: Account) {
        // Only accounts with nothing in them yet can go again here.
        guard account.expenses.isEmpty else { return }
        context.delete(account)
        context.safeSave()
        Haptics.selection()
    }

    /// A scanned card becomes its own account, named after the bank.
    private func addScanned(_ reading: CardReading) {
        let kind: AccountKind = reading.isCredit == false ? .bank : .creditCard
        if let holder = Account.holdingCard(last4: reading.last4, kind: kind, in: accounts) {
            Haptics.warning()
            let notice = "\(holder.cardLabel) is already added."
            withAnimation { scanNotice = notice }
            AccessibilityNotification.Announcement(notice).post()
            return
        }
        withAnimation { scanNotice = nil }
        guard let name = reading.suggestedName(isCreditAccount: kind == .creditCard) ?? (reading.last4.map { "Card •• \($0)" }) else { return }
        let account = insert(name: String(name.prefix(TextLimits.name)), kind: kind,
                             icon: kind == .creditCard ? "creditcard" : "building.columns",
                             color: reading.issuer?.colorHex ?? "#FF6B6B")
        account.last4Digits = reading.last4
        context.safeSave()
        Haptics.success()
    }

    @discardableResult
    private func insert(name: String, kind: AccountKind, icon: String, color: String) -> Account {
        let account = Account(name: name, kind: kind, currencyCode: currencyCode,
                              iconKey: icon, colorHex: color, sortOrder: accounts.count)
        context.insert(account)
        return account
    }
}

// MARK: - First spend

struct FirstSpendStep: View {
    let onSaved: (String) -> Void
    let onSkip: () -> Void
    @Environment(\.modelContext) private var context
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var accounts: [Account]
    @Query private var categories: [Category]
    @Query private var merchantRules: [MerchantRule]
    @State private var text = ""
    @State private var draft: ExpenseDraft?
    @FocusState private var focused: Bool

    private let examples = ["chai 40 at Sharma's", "450 swiggy lunch", "auto 120 cash"]

    var body: some View {
        StepScaffold(title: "Log your *first* spend.",
                     lead: "Type it the way you'd say it. Tula reads it on your phone.",
                     primary: "Save as my first expense",
                     primaryEnabled: draft != nil,
                     secondary: "Just looking",
                     onPrimary: save,
                     onSecondary: onSkip) {
            VStack(alignment: .leading, spacing: 8) {
                Text("WHAT DID YOU SPEND ON?")
                    .font(OB.sans(13, .semibold, relativeTo: .footnote))
                    .tracking(0.5)
                    .foregroundStyle(OB.muted)
                HStack(spacing: 10) {
                    TextField(examples[0], text: $text)
                        .font(OB.sans(19, .medium))
                        .foregroundStyle(OB.ink)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit { if draft != nil { save() } }
                    Image(systemName: "mic").foregroundStyle(OB.muted).accessibilityHidden(true)
                }
                .padding(.horizontal, 18)
                .frame(height: 60)
                .background(OB.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(focused || !text.isEmpty ? OB.ink : OB.hairline, lineWidth: focused || !text.isEmpty ? 2 : 1))
            }
            .padding(.top, 2)

            WrapLayout(spacing: 6, alignment: .leading) {
                if let draft {
                    ForEach(tokens(for: draft), id: \.label) { token in
                        Text("\(Text(token.label).foregroundStyle(OB.muted)) \(token.value)")
                            .foregroundStyle(OB.ink)
                            .font(OB.sans(13, relativeTo: .footnote))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(OB.soft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .transition(.scale(scale: 0.7).combined(with: .opacity))
                    }
                } else {
                    ForEach(examples, id: \.self) { sample in
                        Button(sample) { text = sample }
                            .font(OB.sans(13, relativeTo: .footnote))
                            .foregroundStyle(OB.ink)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(OB.soft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            if let draft {
                preview(draft)
                    .transition(.scale(scale: 0.97).combined(with: .opacity))
            }
        }
        .onChange(of: text) { _, value in reparse(value) }
        .onAppear { focused = true }
    }

    private struct Token { let label: String; let value: String }

    private func tokens(for draft: ExpenseDraft) -> [Token] {
        var out: [Token] = []
        if let item = draft.items.first { out.append(Token(label: "item", value: item)) }
        out.append(Token(label: "amount", value: Currency.format(draft.amount, code: draft.account?.currencyCode ?? "INR")))
        if let merchant = draft.merchant { out.append(Token(label: "place", value: merchant)) }
        return out
    }

    private func preview(_ draft: ExpenseDraft) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: draft.category?.iconKey ?? "tag")
                    .font(.system(size: 20))
                    .foregroundStyle(OB.accent)
                    .frame(width: 48, height: 48)
                    .background(Color(light: Color(hex: "#FCE9D6"), dark: Color(hex: "#3A2A1A")),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(draft.merchant ?? draft.category?.name ?? "Expense").font(OB.sans(17, .semibold))
                    Text([draft.category?.name, draft.account?.name, dayLabel(draft.date)].compactMap { $0 }.joined(separator: " · "))
                        .font(OB.sans(13, relativeTo: .footnote))
                        .foregroundStyle(OB.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                AmountText(amount: draft.amount, code: draft.account?.currencyCode ?? "INR", size: 32)
            }
            .foregroundStyle(OB.ink)
            Rectangle().fill(OB.hairline.opacity(0.6)).frame(height: 1)
            Label("Looks right? Tap here to change it.", systemImage: "pencil")
                .font(OB.sans(13, relativeTo: .footnote))
                .foregroundStyle(OB.muted)
        }
        .padding(18)
        .background(OB.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color(hex: "#E6DED2")))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
        .keepsKeyboardOnTap()
        .accessibilityElement(children: .combine)
        .accessibilityHint("Edits the text above")
    }

    private func dayLabel(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? "Today" : date.formatted(.relative(presentation: .named))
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

/// An amount in the app's amount style: bold digits, the symbol smaller
/// and in the text face beside it.
struct AmountText: View {
    let amount: Double
    let code: String
    var size: CGFloat
    var symbolColor: Color?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(Currency.symbol(for: code))
                .font(OB.sans(size * 0.62, .regular))
                .foregroundStyle(symbolColor ?? .primary)
            Text(amount, format: .number.precision(.fractionLength(0...2)))
                .font(.tulaSystem(size: size, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Currency.format(amount, code: code))
    }
}

// MARK: - Budget

struct BudgetStep: View {
    @Binding var amount: Double
    let currencyCode: String
    let onContinue: () -> Void
    @State private var draft: Double = 0
    @FocusState private var editing: Bool

    private var suggestions: [Double] {
        switch currencyCode {
        case "INR": return [15_000, 25_000, 40_000, 60_000]
        case "JPY": return [50_000, 1_00_000, 2_00_000, 3_00_000]
        case "AED": return [3_000, 6_000, 10_000, 15_000]
        default: return [800, 1_500, 2_500, 4_000]
        }
    }

    private var perDay: Double {
        let days = Calendar.current.range(of: .day, in: .month, for: .now)?.count ?? 30
        return (draft / Double(days)).rounded()
    }

    var body: some View {
        StepScaffold(title: "A budget that *fits.*",
                     lead: "One number for the month. Tula tells you, gently, when you're getting close.",
                     primary: "Set \(Currency.format(draft, code: currencyCode)) a month",
                     primaryEnabled: draft > 0,
                     secondary: "I'll decide later",
                     onPrimary: { amount = draft; onContinue() },
                     onSecondary: { amount = 0; onContinue() }) {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(Currency.symbol(for: currencyCode))
                        .font(OB.sans(30))
                        .foregroundStyle(OB.muted)
                    TextField("0", value: $draft, format: .number)
                        .font(.tulaSystem(size: 68, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .keyboardType(.numberPad)
                        .focused($editing)
                        .fixedSize()
                        .foregroundStyle(OB.ink)
                }
                Text("per month").font(OB.sans(14)).foregroundStyle(OB.muted).padding(.top, 6)
                Slider(value: $draft, in: 0...(suggestions.last ?? 1) * 1.25, step: suggestions[0] / 15)
                    .tint(OB.ink)
                    .padding(.top, 22)
                    .accessibilityLabel("Monthly budget")
                    .accessibilityValue(Currency.format(draft, code: currencyCode))
                HStack(spacing: 8) {
                    ForEach(suggestions, id: \.self) { value in
                        let on = draft == value
                        Button(Currency.compact(value, code: currencyCode)) {
                            Haptics.selection()
                            editing = false
                            withAnimation(AppAnimation.snappy) { draft = value }
                        }
                        .font(OB.sans(14, on ? .semibold : .medium))
                        .foregroundStyle(on ? OB.onInk : OB.ink)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(on ? OB.ink : OB.surface, in: Capsule())
                        .overlay { if !on { Capsule().strokeBorder(OB.hairline) } }
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    }
                }
                .padding(.top, 18)
            }
            .padding(.horizontal, 20)
            .padding(.top, 26)
            .padding(.bottom, 22)
            .frame(maxWidth: .infinity)
            .background(OB.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color(hex: "#E6DED2")))
            .padding(.top, 6)

            if draft > 0 {
                HStack(spacing: 12) {
                    Image(systemName: "bell").foregroundStyle(OB.accent)
                    Text("About \(Text("\(Currency.format(perDay, code: currencyCode)) a day").bold()). You'll hear from Tula at \(BudgetAttention.percentText) and when it's used up.")
                        .font(OB.sans(14))
                        .foregroundStyle(OB.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(OB.soft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .onAppear { draft = amount > 0 ? amount : suggestions[1] }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { editing = false }
            }
        }
    }
}

// MARK: - Alerts

struct AlertsStep: View {
    let currencyCode: String
    @Binding var bankAlertsOn: Bool
    @Binding var nudgesOn: Bool
    let onTurnOn: () -> Void
    let onSkip: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var logged = false

    var body: some View {
        StepScaffold(title: "Let Tula keep *watch.*",
                     lead: "Bank alerts turn into expenses on their own, and a few gentle nudges keep you on track.",
                     primary: "Turn on",
                     primaryEnabled: bankAlertsOn || nudgesOn,
                     secondary: "Not now",
                     onPrimary: onTurnOn,
                     onSecondary: onSkip) {
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "message.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color(hex: "#2F9E55"))
                        .frame(width: 34, height: 34)
                        .background(Color(light: Color(hex: "#E7F3EA"), dark: Color(hex: "#1D3324")),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Messages · AX-HDFCBK").font(OB.sans(12, relativeTo: .caption)).foregroundStyle(OB.muted)
                        Text("Rs.236.00 debited from a/c **1234 to UBER INDIA via UPI")
                            .font(OB.sans(14, relativeTo: .subheadline))
                            .foregroundStyle(OB.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(OB.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(hex: "#E6DED2")))

                Image(systemName: "arrow.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(OB.muted)
                    .accessibilityHidden(true)

                HStack(spacing: 12) {
                    Text("₹")
                        .font(OB.sans(17, .medium))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(OB.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tula · now").font(OB.sans(12, relativeTo: .caption)).foregroundStyle(Color(hex: "#CFC6B8"))
                        Text("Logged Uber · Transport · \(Currency.format(236, code: currencyCode))")
                            .font(OB.sans(14, .semibold, relativeTo: .subheadline))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    Spacer(minLength: 4)
                    Text("Undo").font(OB.sans(13, .semibold, relativeTo: .footnote)).foregroundStyle(Color(hex: "#F5C28B"))
                }
                .foregroundStyle(Color(hex: "#F6F1E9"))
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Color(hex: "#1C1A17"), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .opacity(logged ? 1 : 0)
                .offset(y: logged ? 0 : 10)
            }
            .accessibilityElement(children: .combine)

            OnboardingCard {
                OnboardingToggleRow(title: "Read bank alerts",
                                    detail: "From the bank messages you point Tula to",
                                    isOn: $bankAlertsOn)
                CardDivider()
                OnboardingToggleRow(title: "Bills, budget and a daily recap",
                                    detail: "A few a week, never noise",
                                    isOn: $nudgesOn)
            }
            .padding(.top, 6)
        }
        .task {
            if reduceMotion { logged = true; return }
            try? await Task.sleep(for: .seconds(0.8))
            withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) { logged = true }
        }
    }
}

// MARK: - Keep it yours

struct KeepItYoursStep: View {
    @Binding var lockMode: AppLockMode
    let onContinue: () -> Void
    @State private var authenticating = false
    @State private var lockNotice: String?
    @State private var choosingPIN = false
    /// A PIN set on this screen goes again when the PIN lock is left.
    @State private var pinSetHere = false
    private let biometryName = AppLockManager.biometricTypeName
    private let hasBiometrics = AppLockManager.isBiometricsAvailable
    private let phoneLockAvailable = AppLockManager.deviceAuthenticationAvailability().available

    private var lockOn: Bool { lockMode != .off }

    var body: some View {
        StepScaffold(title: "Keep it *yours.*",
                     lead: "Your spending is personal. Lock Tula with \(biometryName) or a Tula PIN, and back it up when you're ready.",
                     primary: "Finish setup",
                     onPrimary: onContinue) {
            ZStack {
                Circle().fill(OB.soft).frame(width: 180, height: 180)
                Image(systemName: "faceid")
                    .font(.system(size: 76, weight: .thin))
                    .foregroundStyle(OB.ink)
                    .symbolEffect(.bounce, value: lockMode)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 210)
            .accessibilityHidden(true)

            OnboardingCard {
                OnboardingToggleRow(title: "Lock Tula",
                                    detail: lockNotice ?? lockDetail,
                                    isOn: lockToggle)
                    .disabled(authenticating)
                if lockOn {
                    CardDivider()
                    methodPicker
                    if lockMode.usesPIN && hasBiometrics {
                        CardDivider()
                        OnboardingToggleRow(title: "Also unlock with \(biometryName)",
                                            detail: "Your PIN still works, and is asked for now and then",
                                            isOn: biometricsToggle)
                            .disabled(authenticating)
                    }
                }
                CardDivider()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Encrypted backup").font(OB.sans(15, .semibold)).foregroundStyle(OB.ink)
                        Text("Locked with your passphrase. Set up in Settings.")
                            .font(OB.sans(13, relativeTo: .footnote)).foregroundStyle(OB.muted)
                    }
                    Spacer(minLength: 8)
                    Text("Later")
                        .font(OB.sans(13, .semibold, relativeTo: .footnote))
                        .foregroundStyle(OB.muted)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(OB.ground, in: Capsule())
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .accessibilityElement(children: .combine)
            }
            .animation(OBMotion.spring, value: lockMode)
        }
        .onChange(of: lockMode) { _, _ in Haptics.selection() }
        .sheet(isPresented: $choosingPIN) {
            PINSetupView(onDone: { pin in
                if PINStore.shared.setPIN(pin) {
                    pinSetHere = true
                    lockMode = .pinOnly
                }
                choosingPIN = false
            }, onCancel: { choosingPIN = false })
        }
    }

    private var lockDetail: String {
        switch lockMode {
        case .off: "Ask to unlock each time Tula opens"
        case .device: "With \(biometryName) or your iPhone passcode"
        case .pinOnly: "With your Tula PIN"
        case .pinAndBiometrics: "With your Tula PIN or \(biometryName)"
        }
    }

    /// The lock turns on only once the person has unlocked with it, or set
    /// the PIN, so it can't be switched on by a device that can't open it.
    private var lockToggle: Binding<Bool> {
        Binding(get: { lockOn }, set: { on in
            if !on { setMode(.off) }
            else if phoneLockAvailable { usePhoneLock() }
            else { choosingPIN = true }
        })
    }

    private var biometricsToggle: Binding<Bool> {
        Binding(get: { lockMode == .pinAndBiometrics }, set: { on in
            guard on else { lockMode = .pinOnly; return }
            guard !authenticating else { return }
            authenticating = true
            Task {
                let ok = await AppLockManager.authenticateBiometricsOnly(reason: "Unlock Tula with \(biometryName)")
                authenticating = false
                if ok { lockMode = .pinAndBiometrics }
            }
        })
    }

    private var methodPicker: some View {
        HStack(spacing: 8) {
            if phoneLockAvailable {
                methodChip(biometryName == "Passcode" ? "Passcode" : biometryName, selected: !lockMode.usesPIN) {
                    if lockMode != .device { usePhoneLock() }
                }
            }
            methodChip("Tula PIN", selected: lockMode.usesPIN) {
                if !lockMode.usesPIN { choosingPIN = true }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func methodChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(OB.sans(14, .semibold))
                .foregroundStyle(selected ? OB.surface : OB.ink)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(selected ? OB.ink : OB.ground, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(authenticating)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func usePhoneLock() {
        guard !authenticating else { return }
        authenticating = true
        Task {
            let outcome = await AppLockManager.authenticateDetailed(reason: "Turn on the lock for Tula")
            authenticating = false
            switch outcome {
            case .success: lockNotice = nil; setMode(.device)
            case .unavailable(let message): lockNotice = message
            case .cancelled, .failed: break
            }
        }
    }

    private func setMode(_ mode: AppLockMode) {
        if !mode.usesPIN, pinSetHere {
            PINStore.shared.removePIN()
            pinSetHere = false
        }
        lockMode = mode
    }
}

// MARK: - Finish

struct OnboardingFinish: View {
    let accounts: [Account]
    let budget: Double
    let currencyCode: String
    let firstExpense: String?
    let lockMode: AppLockMode
    let onOpen: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tilt = 0.0
    @State private var shown = false
    @State private var coins = 0

    private static let paper = Color(hex: "#F6F1E9")
    private static let glow = Color(hex: "#F5A54A")
    private static let dim = Color(hex: "#CFC6B8")

    var body: some View {
        VStack(spacing: 0) {
            BalanceScale(tilt: tilt, stroke: Self.paper, accent: Self.glow,
                         leftReceipt: false, leftCoins: (coins + 1) / 2, rightCoins: coins / 2)
                .frame(width: 260, height: 200)
                .frame(height: 210)
                .padding(.top, 36)
            Self.headline
                .padding(.top, 18)
                .onboardingEntrance(shown, delay: 0)
            Text("Here's what's ready. Change any of it in Settings.")
                .font(OB.sans(15))
                .foregroundStyle(Self.dim)
                .multilineTextAlignment(.center)
                .padding(.top, 12)
                .onboardingEntrance(shown, delay: 0.08)
            checklist
                .padding(.top, 26)
                .onboardingEntrance(shown, delay: 0.14, distance: 14)
            Spacer(minLength: 16)
            OnboardingPrimaryButton(title: "Open Tula", inverted: true, action: onOpen)
                .environment(\.colorScheme, .light)
                .padding(.bottom, 8)
        }
        .padding(.horizontal, 24)
        .foregroundStyle(Self.paper)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(hex: "#1C1A17").ignoresSafeArea())
        .task {
            if reduceMotion { tilt = 0; coins = 4; shown = true; Haptics.success(); return }
            // The text rises while coins land alternately; the beam keeps
            // swinging after the last and settles level by itself.
            try? await Task.sleep(for: .milliseconds(120))
            shown = true
            for n in 1...4 {
                coins = n
                Haptics.selection()
                withAnimation(OBMotion.wobble) { tilt = [-9, 6, -3, 0][n - 1] }
                try? await Task.sleep(for: .milliseconds(140))
            }
            Haptics.success()
        }
    }

    private static var headline: some View {
        let text = AccentHeadline.render("You're in *balance.*", size: 56, accent: glow)
        return text
            .multilineTextAlignment(.center)
            .accessibilityAddTraits(.isHeader)
    }

    private var lockLabel: String {
        switch lockMode {
        case .off: "Off"
        case .device: AppLockManager.biometricTypeName
        case .pinOnly: "Tula PIN"
        case .pinAndBiometrics: "Tula PIN + \(AppLockManager.biometricTypeName)"
        }
    }

    private var checklist: some View {
        let items: [(String, String)?] = [
            ("\(accounts.count) account\(accounts.count == 1 ? "" : "s")",
             accounts.prefix(3).map(\.name).joined(separator: ", ")),
            firstExpense.map { ("First spend", $0) },
            budget > 0 ? ("Budget", "\(Currency.format(budget, code: currencyCode)) a month") : nil,
            ("App lock", lockLabel),
        ]
        let rows = items.compactMap { $0 }
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Rectangle().fill(Color(hex: "#2E2B27")).frame(height: 1).padding(.leading, 52) }
                HStack(spacing: 14) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Self.glow)
                    Text(row.0).font(OB.sans(15))
                    Spacer(minLength: 8)
                    Text(row.1).font(OB.sans(14)).foregroundStyle(Self.dim).lineLimit(1)
                }
                .padding(.horizontal, 18).padding(.vertical, 13)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 4)
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color(hex: "#3A3631")))
    }
}

// MARK: - Shared rows

private struct OnboardingCard<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(OB.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color(hex: "#E6DED2")))
    }
}

private struct CardDivider: View {
    var body: some View { Rectangle().fill(OB.hairline.opacity(0.6)).frame(height: 1).padding(.leading, 16) }
}

private struct OnboardingToggleRow: View {
    let title: String
    let detail: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(OB.sans(15, .semibold)).foregroundStyle(OB.ink)
                Text(detail).font(OB.sans(13, relativeTo: .footnote)).foregroundStyle(OB.muted)
            }
        }
        .tint(OB.ink)
        .padding(.horizontal, 16).padding(.vertical, 14)
    }
}
