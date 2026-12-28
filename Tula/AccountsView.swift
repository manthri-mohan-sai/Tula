import SwiftUI
import SwiftData

/// Account management — list all accounts grouped by kind, add new ones,
/// edit existing ones, archive (soft-delete) ones no longer used.
struct AccountsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var queriedAccounts: [Account]
    @PrimaryCurrency private var currencyCode
    /// Vault accounts are managed inside the vault.
    private var allAccounts: [Account] { PrivacySession.shared.visibleAccounts(queriedAccounts) }

    @State private var showingAddAccount = false
    @State private var editingAccount: Account?

    private var grouped: [(kind: AccountKind, accounts: [Account])] {
        let active = allAccounts.filter { !$0.isArchived }
        return AccountKind.allCases.compactMap { kind in
            let inKind = active.filter { $0.kind == kind }
            return inKind.isEmpty ? nil : (kind, inKind)
        }
    }

    private var archived: [Account] {
        allAccounts.filter { $0.isArchived }
    }

    /// Accounts beyond the Free cap after a downgrade ("Paused · Plus").
    private var pausedAccountIDs: Set<UUID> {
        EntitlementsStore.shared.pausedIDs(
            .accounts,
            items: allAccounts.filter { !$0.isArchived }.map { (id: $0.id, createdAt: $0.createdAt) }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Spacing.md) {
                    if grouped.isEmpty && archived.isEmpty {
                        emptyState
                    }

                    ForEach(grouped, id: \.kind) { group in
                        accountGroup(kind: group.kind, accounts: group.accounts)
                    }

                    if !archived.isEmpty {
                        archivedSection
                    }
                }
                .padding(.horizontal, Spacing.md)
                .padding(.vertical, Spacing.sm)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Accounts")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingAddAccount = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add account")
                }
            }
            .sheet(isPresented: $showingAddAccount) {
                AccountFormView()
            }
            .sheet(item: $editingAccount) { account in
                AccountFormView(account: account)
            }
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: Spacing.md) {
            Image(systemName: "building.columns")
                .font(.tula(.largeTitle))
                .foregroundStyle(Color.tulaBrandFallback)
                .accessibilityHidden(true)
            Text("No accounts yet")
                .font(.tula(.headline))
            Text("Add a bank, card, wallet, or cash account to start tracking balances.")
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                showingAddAccount = true
            } label: {
                Text("Add Account")
                    .font(.tula(.subheadline, weight: .semibold))
                    .padding(.horizontal, Spacing.lg)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.tulaBrandFallback)
            .foregroundStyle(Color.onBrand)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.xxxl)
        .padding(.horizontal, Spacing.xl)
    }

    // MARK: - Group

    private func accountGroup(kind: AccountKind, accounts: [Account]) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: kind.displayName)

            Card(padding: 0, cornerRadius: CornerRadius.medium) {
                VStack(spacing: 0) {
                    ForEach(accounts) { account in
                        Button {
                            Haptics.tap()
                            editingAccount = account
                        } label: {
                            AccountListRow(account: account,
                                           isPausedByPlan: pausedAccountIDs.contains(account.id))
                                .padding(.horizontal, Spacing.md)
                        }
                        .buttonStyle(PlainRowButtonStyle())
                        .accessibilityHint("Edits this account")
                        if account.id != accounts.last?.id {
                            Divider().padding(.leading, 64)
                        }
                    }
                }
            }
        }
    }

    private var archivedSection: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            SectionHeader(title: "Archived")

            Card(padding: 0, cornerRadius: CornerRadius.medium) {
                VStack(spacing: 0) {
                    ForEach(archived) { account in
                        ArchivedAccountRow(account: account, onRestore: { restore(account) })
                            .padding(.horizontal, Spacing.md)
                        if account.id != archived.last?.id {
                            Divider().padding(.leading, 64)
                        }
                    }
                }
            }
        }
    }

    private func restore(_ account: Account) {
        withAnimation(AppAnimation.gentle) {
            account.isArchived = false
        }
        context.safeSave()
    }
}

// MARK: - List Rows

private struct AccountListRow: View {
    let account: Account
    var isPausedByPlan: Bool = false
    @PrimaryCurrency private var currencyCode

    private var color: Color { Color(hex: account.colorHex) }

    var body: some View {
        // A row redraws from its model's deletion before the list drops it; never read a deleted model.
        if account.isGone {
            EmptyView()
        } else {
            liveBody
        }
    }

    @ViewBuilder private var liveBody: some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.18))
                    .frame(width: 40, height: 40)
                Image(systemName: account.iconKey)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(color)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(account.name)
                    .font(.tula(.subheadline, weight: .semibold))
                Text(account.standing?.sentence(code: currencyCode) ?? account.type.title)
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                if isPausedByPlan {
                    PausedPlanBadge()
                }
            }

            // No chevron: the row opens an edit sheet, not a push.
            Spacer()
        }
        .padding(.vertical, Spacing.md)
        .accessibilityElement(children: .combine)
    }
}

private struct ArchivedAccountRow: View {
    let account: Account
    let onRestore: () -> Void

    var body: some View {
        // A row redraws from its model's deletion before the list drops it; never read a deleted model.
        if account.isGone {
            EmptyView()
        } else {
            liveBody
        }
    }

    @ViewBuilder private var liveBody: some View {
        HStack(spacing: Spacing.md) {
            ZStack {
                Circle()
                    .fill(Color.gray.opacity(0.15))
                    .frame(width: 40, height: 40)
                Image(systemName: account.iconKey)
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
            }

            Text(account.name)
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)

            Spacer()

            Button(action: onRestore) {
                Text("Restore")
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(.tint)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Restore \(account.name)")
        }
        .padding(.vertical, Spacing.xs)
    }
}

// MARK: - Palette naming

extension Color {
    /// Coarse, human-readable hue name for VoiceOver on palette swatches
    /// ("Blue", "Light green"). Hex strings are meaningless when spoken.
    var paletteAccessibilityName: String {
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        if s < 0.12 {
            return b > 0.8 ? "White" : (b < 0.25 ? "Black" : "Grey")
        }
        let hue: String
        switch h * 360 {
        case ..<15, 345...: hue = "Red"
        case 15..<40:  hue = "Orange"
        case 40..<70:  hue = "Yellow"
        case 70..<160: hue = "Green"
        case 160..<200: hue = "Teal"
        case 200..<250: hue = "Blue"
        case 250..<290: hue = "Purple"
        case 290..<345: hue = "Pink"
        default: hue = "Colour"
        }
        if b < 0.45 { return "Dark \(hue.lowercased())" }
        if b > 0.85 && s < 0.5 { return "Light \(hue.lowercased())" }
        return hue
    }
}

// MARK: - Form

/// Create or edit an account. The kind picker is hidden when editing
/// (kind is permanent — switching from CC to Bank would corrupt accounting).
struct AccountFormView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @PrimaryCurrency private var currencyCode

    let existingAccount: Account?

    @State private var name: String
    @State private var type: AccountType
    /// What's owed or held right now, asked when the type changes: the old figure meant something else.
    @State private var currentAmount: Double
    @State private var iconKey: String
    @State private var colorHex: String
    @State private var openingBalance: Double
    @State private var creditLimit: Double
    @State private var hasCreditLimit: Bool
    @State private var last4Digits: String

    @State private var showingDeleteConfirm = false
    @State private var showingCardScanner = false
    /// An account that already holds the scanned or typed card: Save is refused with an alert.
    @State private var cardAlreadyAdded: Account?
    /// Set by Delete; the delete runs once the sheet has gone. Deleting while it's still on screen
    /// lets SwiftUI re-render it (and the presenter's `item:` binding) from a deleted model, which
    /// crashes.
    @State private var deletePending = false

    /// When set, Delete hands the delete to the presenter (it has to leave a screen showing the
    /// account first); otherwise the form deletes it once dismissed.
    private let onDelete: (() -> Void)?

    init(account: Account? = nil, onDelete: (() -> Void)? = nil) {
        self.existingAccount = account
        self.onDelete = onDelete
        if let account {
            _name = State(initialValue: account.name)
            _type = State(initialValue: account.type)
            _currentAmount = State(initialValue: Self.carriedAmount(from: account))
            _iconKey = State(initialValue: account.iconKey)
            _colorHex = State(initialValue: account.colorHex)
            _openingBalance = State(initialValue: account.openingBalance)
            _creditLimit = State(initialValue: account.creditLimit ?? 0)
            _hasCreditLimit = State(initialValue: account.creditLimit != nil)
            _last4Digits = State(initialValue: account.last4Digits ?? "")
        } else {
            _name = State(initialValue: "")
            _type = State(initialValue: .bank)
            _currentAmount = State(initialValue: 0)
            _iconKey = State(initialValue: AccountKind.bank.defaultIcon)
            _colorHex = State(initialValue: "#4A90E2")
            _openingBalance = State(initialValue: 0)
            _creditLimit = State(initialValue: 0)
            _hasCreditLimit = State(initialValue: false)
            _last4Digits = State(initialValue: "")
        }
    }

    private var isEditing: Bool { existingAccount != nil }

    private var kind: AccountKind { type.kind }

    /// True when the amount changes meaning: money held becomes money owed, and so on. A credit
    /// card turning into Pay Later keeps its figure.
    private var kindChanged: Bool {
        existingAccount.map { $0.kind != kind } ?? false
    }

    private var asksForAmount: Bool { kindChanged || (!isEditing && type.owes) }

    /// A wallet that was really a tab already holds the right figure; a bank's is only an old balance.
    private static func carriedAmount(from account: Account) -> Double {
        account.kind == .wallet || account.kind == .cash ? account.standing?.amount ?? 0 : 0
    }

    /// The account that already holds the digits typed here, if any.
    private var typedCardHolder: Account? {
        Account.holdingCard(last4: last4Digits, kind: kind, in: planCountedAccounts, excluding: existingAccount?.id)
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Accounts counted against the Free cap (archived ones don't count).
    @Query private var planCountedAccounts: [Account]

    private var activePlanAccounts: [Account] {
        planCountedAccounts.filter { !$0.isArchived }
    }

    /// Beyond the Free cap after a downgrade: read-only, never deleted.
    private var isPausedByPlan: Bool {
        guard let existingAccount else { return false }
        return EntitlementsStore.shared
            .pausedIDs(.accounts, items: activePlanAccounts.map { (id: $0.id, createdAt: $0.createdAt) })
            .contains(existingAccount.id)
    }

    var body: some View {
        PlanLimitGate(resource: .accounts, currentCount: activePlanAccounts.count, isCreating: !isEditing) {
            editor
        }
        .onDisappear(perform: finishPendingDelete)
    }

    private var editor: some View {
        NavigationStack {
            Form {
                if isPausedByPlan {
                    Section {
                        PausedPlanBanner(resource: .accounts)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                if type == .bank || type == .creditCard {
                    Section {
                        Button {
                            Haptics.tap()
                            showingCardScanner = true
                        } label: {
                            Label("Scan card", systemImage: "creditcard.viewfinder")
                        }
                    } footer: {
                        Text("Fills in the bank, card type and last 4 digits. Read on your iPhone; only the last 4 are kept.")
                            .font(.tula(.footnote))
                    }
                }

                Section("Name") {
                    TextField("e.g. HDFC Bank, ICICI CC", text: $name)
                        .limitText($name, to: TextLimits.name)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                }

                if type == .bank || type == .creditCard {
                    Section {
                        TextField("e.g. 1234", text: $last4Digits)
                            .keyboardType(.numberPad)
                            .onChange(of: last4Digits) { _, newValue in
                                let digits = newValue.filter(\.isNumber)
                                if digits.count > 4 {
                                    last4Digits = String(digits.prefix(4))
                                } else if digits != newValue {
                                    last4Digits = digits
                                }
                            }
                    } header: {
                        Text("Last 4 Digits")
                            .font(.tula(.subheadline, weight: .medium))
                    } footer: {
                        if let holder = typedCardHolder {
                            Text("\(holder.cardLabel) is already in Tula\(holder.isArchived ? " (archived)" : "").")
                                .font(.tula(.footnote))
                                .foregroundStyle(.red)
                        } else {
                            Text("Optional. Helps auto-match this account when scanning receipts.")
                                .font(.tula(.footnote))
                        }
                    }
                }

                typeSection

                if asksForAmount {
                    Section {
                        LabeledContent(type.owes ? "Left to pay now" : "In it now") {
                            FormattedAmountField(value: $currentAmount, currencyCode: currencyCode, placeholder: "0")
                        }
                    } footer: {
                        Text(type.owes ? "What you still have to pay today." : "What this account holds today.")
                            .font(.tula(.footnote))
                    }
                }

                Section("Color") {
                    colorPicker
                }

                Section("Icon") {
                    iconPicker
                }

                if type == .creditCard {
                    Section {
                        Toggle("Set a credit limit", isOn: $hasCreditLimit)
                        if hasCreditLimit {
                            HStack {
                                Text("Limit")
                                Spacer()
                                FormattedAmountField(
                                    value: $creditLimit,
                                    currencyCode: currencyCode,
                                    placeholder: "0"
                                )
                            }
                        }
                    } header: {
                        Text("Credit Limit")
                            .font(.tula(.subheadline, weight: .medium))
                    } footer: {
                        Text("Home then shows how much of the limit is used.")
                            .font(.tula(.footnote))
                    }
                } else if type == .cash, !kindChanged {
                    Section {
                        HStack {
                            Text("Cash on hand")
                            Spacer()
                            FormattedAmountField(
                                value: $openingBalance,
                                currencyCode: currencyCode,
                                placeholder: "0"
                            )
                        }
                    } header: {
                        Text("Opening Balance")
                            .font(.tula(.subheadline, weight: .medium))
                    } footer: {
                        Text("Cash in your wallet now. Withdrawals and expenses adjust it.")
                            .font(.tula(.footnote))
                    }
                }

                if isEditing {
                    Section {
                        Button("Archive Account") {
                            archive()
                        }
                        .foregroundStyle(.orange)

                        if canDelete {
                            Button("Delete Account") {
                                showingDeleteConfirm = true
                            }
                            .foregroundStyle(.red)
                            .confirmationDialog(
                                "Delete \(name)?",
                                isPresented: $showingDeleteConfirm,
                                titleVisibility: .visible
                            ) {
                                Button("Delete", role: .destructive) { delete() }
                                Button("Cancel", role: .cancel) { }
                            }
                        }
                    } footer: {
                        Group {
                            if canDelete {
                                Text("Archive hides the account from pickers but keeps its history. Deleting permanently removes the account and all its transactions.")
                            } else {
                                Text("This account has transactions, so it can only be archived (hidden), not deleted.")
                            }
                        }
                        .font(.tula(.footnote))
                    }
                }
            }
            .fullScreenCover(isPresented: $showingCardScanner) {
                CardScannerView(onFinish: applyScan)
            }
            .alert("Already in Tula", isPresented: Binding(
                get: { cardAlreadyAdded != nil },
                set: { if !$0 { cardAlreadyAdded = nil } }
            ), presenting: cardAlreadyAdded) { holder in
                if holder.isArchived {
                    Button("Restore") { restore(holder) }
                }
                Button("OK", role: .cancel) { }
            } message: { holder in
                Text(holder.isArchived
                     ? "\(holder.cardLabel) is archived. Restore it instead of adding the card again."
                     : "\(holder.cardLabel) is already added. Each card can be added once.")
            }
            .navigationTitle(isEditing ? "Edit Account" : "New Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!canSave || isPausedByPlan)
                        .fontWeight(.semibold)
                }
            }
        }
    }

    @State private var customColor: Color = .blue

    private static let palette = [
        "#4A90E2", "#7BA68D", "#D97706", "#8B2C3A", "#9775FA",
        "#F783AC", "#51CF66", "#FFD43B", "#22B8CF", "#FF6B6B",
        "#E03E3E", "#2D9CDB", "#27AE60", "#F2994A", "#9B51E0",
        "#1ABC9C", "#E74C8B", "#8E44AD", "#3498DB", "#E67E22"
    ]

    // MARK: - Pickers

    private var typeSection: some View {
        Section("Type") {
            ForEach(AccountType.allCases) { option in
                Button {
                    Haptics.selection()
                    choose(option)
                } label: {
                    HStack(spacing: Spacing.md) {
                        Image(systemName: option.icon)
                            .font(.tula(.body))
                            .foregroundStyle(Color.tulaBrandFallback)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(option.title)
                                .font(.tula(.body, weight: .semibold))
                                .foregroundStyle(Color.primary)
                            Text(option.explanation)
                                .font(.tula(.footnote))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: Spacing.sm)
                        if option == type {
                            Image(systemName: "checkmark")
                                .font(.tula(.body, weight: .semibold))
                                .foregroundStyle(Color.tulaBrandFallback)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(option == type ? [.isButton, .isSelected] : [.isButton])
            }
        }
    }

    /// The icon follows the type unless the user picked their own.
    private func choose(_ option: AccountType) {
        if iconKey == type.icon { iconKey = option.icon }
        type = option
    }

    private var colorPicker: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.sm) {
                    ForEach(Self.palette, id: \.self) { hex in
                        let isSelected = colorHex == hex
                        Button {
                            Haptics.selection()
                            colorHex = hex
                        } label: {
                            Circle()
                                .fill(Color(hex: hex))
                                .frame(width: 32, height: 32)
                                .overlay(
                                    Circle().stroke(
                                        isSelected ? Color.primary : .clear,
                                        lineWidth: 2
                                    )
                                    .padding(-3)
                                )
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Color(hex: hex).paletteAccessibilityName)
                        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
            }
            .scrollClipDisabled(false)
            .mask(
                Capsule()
                    .padding(.vertical, -2)
            )
            ColorPicker("Custom color", selection: $customColor, supportsOpacity: false)
                .onChange(of: customColor) { _, newValue in
                    colorHex = newValue.toHex()
                }
        }
    }

    private static let accountIcons = [
        "building.columns", "creditcard", "banknote", "wallet.pass",
        "indianrupeesign.circle", "dollarsign.circle", "eurosign.circle",
        "house", "briefcase", "graduationcap",
        "airplane", "car", "cart", "gift",
        "bag", "bolt", "phone", "globe.americas",
        "heart", "star", "leaf", "flame",
        "cup.and.saucer", "fork.knife", "bed.double",
        "key", "lock", "shield",
        "paintbrush", "camera", "tv", "headphones",
        "bus", "bicycle", "fuelpump", "stethoscope",
        "cross.case", "pawprint", "sparkles", "tag"
    ]

    @State private var customIconSearch = ""

    private var iconPicker: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 6)
        let color = Color(hex: colorHex)
        return VStack(spacing: 12) {
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(Self.accountIcons, id: \.self) { icon in
                    iconCell(icon: icon, color: color)
                }
            }

            // Custom SF Symbol search
            VStack(alignment: .leading, spacing: 8) {
                Text("Custom Icon")
                    .font(.tula(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    TextField("SF Symbol name, e.g. globe", text: $customIconSearch)
                        .font(.tula(.subheadline))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !customIconSearch.trimmingCharacters(in: .whitespaces).isEmpty {
                        let symbolName = customIconSearch.trimmingCharacters(in: .whitespaces)
                        if UIImage(systemName: symbolName) != nil {
                            iconCell(icon: symbolName, color: color)
                                .frame(width: 56)
                        } else {
                            Image(systemName: "xmark.circle")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func iconCell(icon: String, color: Color) -> some View {
        let isSelected = iconKey == icon
        return Button {
            Haptics.selection()
            iconKey = icon
        } label: {
            Image(systemName: icon)
                .font(.tula(.body))
                .foregroundStyle(isSelected ? color.contrastingForeground : color.cardified())
                .frame(maxWidth: .infinity, minHeight: 44)
                .padding(.vertical, Spacing.xs)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(isSelected ? color : color.opacity(0.12))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon.replacingOccurrences(of: ".", with: " "))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - Actions

    private var canDelete: Bool {
        guard let existingAccount else { return false }
        return existingAccount.expenses.isEmpty
            && existingAccount.outgoingTransfers.isEmpty
            && existingAccount.incomingTransfers.isEmpty
    }

    /// Fills what the card showed. The name is only filled when empty, and
    /// type and colour only for a new account.
    private func applyScan(_ reading: CardReading) {
        let scannedKind: AccountKind = !isEditing && reading.isCredit != nil ? (reading.isCredit == true ? .creditCard : .bank) : kind
        if let holder = Account.holdingCard(last4: reading.last4, kind: scannedKind, in: planCountedAccounts, excluding: existingAccount?.id) {
            // Fill nothing: the form would only make a second account for this card.
            Haptics.warning()
            cardAlreadyAdded = holder
            return
        }
        if let last4 = reading.last4 { last4Digits = last4 }
        if !isEditing, let isCredit = reading.isCredit { choose(isCredit ? .creditCard : .bank) }
        if name.trimmingCharacters(in: .whitespaces).isEmpty,
           let suggested = reading.suggestedName(isCreditAccount: kind == .creditCard) {
            name = String(suggested.prefix(TextLimits.name))
        }
        if !isEditing, let hex = reading.issuer?.colorHex { colorHex = hex }
    }

    private func restore(_ account: Account) {
        account.isArchived = false
        context.safeSave()
        Haptics.success()
        dismiss()
    }

    private func save() {
        if let holder = typedCardHolder {
            Haptics.warning()
            cardAlreadyAdded = holder
            return
        }
        let trimmedDigits = last4Digits.trimmingCharacters(in: .whitespaces)
        let finalLast4: String? = trimmedDigits.isEmpty ? nil : trimmedDigits
        if let existingAccount {
            existingAccount.name = name
            existingAccount.iconKey = iconKey
            existingAccount.colorHex = colorHex
            existingAccount.openingBalance = openingBalance
            existingAccount.creditLimit = type == .creditCard && hasCreditLimit && creditLimit > 0 ? creditLimit : nil
            existingAccount.last4Digits = finalLast4
            let anchors = kindChanged
            existingAccount.type = type
            if anchors {
                BalanceReconciler.reconcile(account: existingAccount, to: currentAmount, source: .manual,
                                            confirming: true, in: context)
            }
        } else {
            let account = Account(
                name: name,
                kind: kind,
                iconKey: iconKey,
                colorHex: colorHex,
                openingBalance: openingBalance,
                creditLimit: type == .creditCard && hasCreditLimit && creditLimit > 0 ? creditLimit : nil,
                sortOrder: nextSortOrder()
            )
            account.last4Digits = finalLast4
            account.type = type
            context.insert(account)
            if type.owes, currentAmount > 0 {
                BalanceReconciler.reconcile(account: account, to: currentAmount, source: .manual,
                                            confirming: true, in: context)
            }
        }
        context.safeSave()
        WidgetRefresh.refresh(using: context)
        dismiss()
    }

    /// Append after the highest existing sortOrder so new accounts keep
    /// their creation order instead of all sharing one slot.
    private func nextSortOrder() -> Int {
        let descriptor = FetchDescriptor<Account>(
            sortBy: [SortDescriptor(\.sortOrder, order: .reverse)]
        )
        let last = (try? context.fetch(descriptor))?.first
        return (last?.sortOrder ?? 0) + 10
    }

    private func archive() {
        existingAccount?.isArchived = true
        context.safeSave()
        dismiss()
    }

    private func delete() {
        // Told now, not on disappear, so the presenter knows by the time its sheet's onDismiss runs.
        if let onDelete {
            onDelete()
        } else {
            deletePending = true
        }
        dismiss()
    }

    private func finishPendingDelete() {
        guard deletePending, let existingAccount else { return }
        deletePending = false
        ModelDeletion.delete(existingAccount, in: context)
        context.safeSave()
        WidgetRefresh.refresh(using: context)
    }
}
