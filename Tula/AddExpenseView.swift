import SwiftUI
import SwiftData
import PDFKit
import UniformTypeIdentifiers

/// New / edit expense form. Designed for speed:
/// - Amount centered prominently at top
/// - Accounts as compact horizontal pills (icon + name, all visible at once)
/// - Categories as a 4-column grid (no scrolling needed to see all defaults)
/// - Merchant / Note / Date collapsed into one card
/// - Save anchored to bottom (always thumb-reachable)
struct AddExpenseView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @PrimaryCurrency private var currencyCode

    @Query(sort: \Category.sortOrder) private var queriedCategories: [Category]
    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)]) private var queriedAccounts: [Account]
    @Query private var allMerchantRules: [MerchantRule]
    @Query private var itemRules: [ItemRule]
    private let privacy = PrivacySession.shared

    /// Opened from the vault: pickers offer vault accounts only.
    let vaultAccount: Account?

    /// Vault expenses are added and edited only from the vault.
    private var isVaultForm: Bool {
        vaultAccount != nil || existingExpense?.account?.isVault == true
    }

    /// Editing a private expense, or working in the vault: private names
    /// may show, and parsing stays on device (`PrivateAIGuard`).
    private var isPrivateForm: Bool {
        isVaultForm || existingExpense.map { privacy.isPrivate($0) } == true
    }

    private var allCategories: [Category] {
        if isPrivateForm || privacy.privateRevealed { return queriedCategories }
        return queriedCategories.filter { !$0.isPrivate || $0.id == selectedCategory?.id }
    }

    private var allAccounts: [Account] {
        if isVaultForm { return queriedAccounts.filter(\.isVault) }
        return queriedAccounts.filter { !$0.isVault }
    }

    @AppStorage("lastUsedAccountID") private var lastUsedAccountID: String = ""
    @AppStorage("budgetAlertsEnabled") private var budgetAlertsEnabled: Bool = false

    let existingExpense: Expense?
    /// Set by Delete; the delete runs once the sheet has gone. Deleting while it's still on screen
    /// lets SwiftUI re-render it (and the presenter's `item:` binding) from a deleted model, which
    /// crashes.
    @State private var deletePending = false
    let openCameraOnAppear: Bool

    @State private var amount: Double
    @State private var selectedCategory: Category?
    @State private var selectedAccount: Account?
    @State private var merchant: String
    @State private var note: String
    @State private var date: Date
    @State private var tax: Double = 0
    @State private var discount: Double = 0
    /// Money coming back for this bill (work claim or refund), applied on Save.
    @State private var reimburse = ReimburseDraft()
    @State private var categoryManuallySet: Bool
    /// Set when the user (or a receipt's card match) picked the account,
    /// so a merchant suggestion never overrides a deliberate choice.
    @State private var accountManuallySet: Bool = false
    @State private var showingDeleteConfirm = false
    @State private var categoriesExpanded = false
    @State private var savingInProgress: Bool = false
    @State private var showingEMISheet = false
    @State private var showingTransfer = false
    /// Holds `PrivateAIGuard` while a private / vault form is on screen.
    @State private var aiGuardHeld = false

    /// The expense's items, apart from the note as on Android: edited in
    /// `ItemsEditorSheet`, written to `Expense.items` on Save.
    @State private var items: [EditableItem] = []
    /// Items as loaded, so an edit that leaves them alone doesn't rewrite
    /// them (new ids would resync every item).
    @State private var originalItems: [EditableItem] = []
    @State private var showingItemsEditor = false
    /// Last unit prices for the items editor's hint; filled when it opens, on Plus.
    @State private var lastItemPrices: [String: Int] = [:]

    /// Tracks which predictive chip (if any) is currently animating its
    /// "I notice this matches your history" pulse.
    @State private var pulsingChipID: String? = nil

    /// Merchant ranking for the suggestion chips. Built once per
    /// presentation from a history snapshot rather than a live `@Query`,
    /// so typing never re-walks (or re-faults) the whole expense table.
    @State private var suggestionEngine = MerchantSuggestionEngine(history: [], rules: [])
    @State private var suggestionHistoryLoaded = false
    /// Cached query result; recomputed only when merchant text, amount or
    /// merchant-field focus changes.
    @State private var merchantSuggestions: [MerchantSuggestionEngine.Suggestion] = []
    /// Key of the chip last tapped. Hidden while the merchant field still
    /// holds that merchant, so the strip doesn't offer what was just chosen.
    @State private var appliedSuggestionKey: String? = nil
    @FocusState private var merchantFocused: Bool
    /// Recent distinct items per merchant (canonical key), newest first,
    /// and across all merchants — suggestions for the Item field.
    @State private var notesByMerchant: [String: [String]] = [:]
    @State private var recentNotes: [String] = []
    @State private var categoryUseCounts: [UUID: Int] = AddExpenseView.recentCategoryUse()
    private static let notesPerMerchant = 6

    /// Most recent expenses snapshotted for suggestions and the
    /// time-of-day default category. Older history barely moves a
    /// 30-day-half-life frecency score.
    private static let suggestionHistoryLimit = 1500

    /// Receipt photo state. `receiptImage` is the working in-memory copy
    /// shown in the thumbnail; we only store the compressed Data on save.
    /// Kept separate so the user can replace/remove the photo before
    /// committing the expense — no premature compression cycles.
    @State private var receiptImage: UIImage? = nil
    /// The stored photo as loaded (or downloaded from sync). Saving leaves the
    /// stored bytes alone while this is still the photo shown, so an edit
    /// doesn't re-encode it and upload it to the cloud again.
    @State private var originalReceiptImage: UIImage? = nil
    /// True while Vision OCR is running. Drives a small inline spinner
    /// next to the thumbnail so the user sees "Tula is reading this."
    @State private var receiptOCRInFlight: Bool = false
    /// When the current read began: drives the stage text and seconds. Nil when not reading.
    @State private var receiptReadStartedAt: Date?
    /// Bumped by each new read and by Cancel, so a cancelled or replaced read's late result is dropped.
    @State private var receiptReadToken = 0
    @State private var receiptReadTask: Task<Void, Never>?
    /// The date when the read began: the reader only changes it if it's still this.
    @State private var receiptReadBaseDate: Date?
    @State private var readCardVisible = true
    @State private var readFailureDismissed = false
    @State private var readDonePill: ReceiptReadingPill.Mode?
    /// What the reader put in each field, for the "from receipt" note while it's unchanged.
    @State private var receiptFilled = ReceiptFilled()
    @State private var formScrollRequest: String?
    struct ReceiptFilled: Equatable {
        var amount: Double?
        var merchant: String?
        var date: Date?
    }
    /// Which OCR-extracted fields the user hasn't manually overridden.
    /// We use this to mark them with a tiny ✨ glyph in the form — so
    /// the user knows "Tula filled this from the receipt, verify it."
    /// Once the user types in a field, it leaves this set.
    @State private var ocrExtractedFields: Set<OCRField> = []
    @State private var scanErrorMessage: String?
    /// Pages of a multi-page receipt, sent separately to Tula AI. Empty for
    /// single photos (`receiptImage` then is the only page).
    @State private var receiptPages: [UIImage] = []
    @State private var receiptFingerprint: UInt64?
    /// A saved expense whose receipt looks like the one just picked.
    @State private var duplicateReceiptExpense: Expense?
    /// Why `duplicateReceiptExpense` was matched: the same photo, or the
    /// same purchase read from a different photo or paper.
    @State private var duplicateReceiptReason: DuplicateReceiptReason = .samePhoto
    @State private var possibleDuplicateText: String?
    @State private var receiptNotice: String?
    /// The photo seems to hold more than one receipt: nothing is sent until
    /// the user confirms it's one.
    @State private var severalReceiptsWarning = false
    @State private var canRetryAIGate: Bool = false
    /// Free plan: a receipt photo is attached without being read.
    @State private var scanLockedForPlan: Bool = false
    @FocusState private var noteFocused: Bool
    @State private var showingScanPaywall: Bool = false
    @State private var showingScanErrorAlert: Bool = false
    enum OCRField: Hashable { case amount, merchant }

    /// Image picker presentation state. `.camera` shows the camera UI;
    /// `.library` shows the photo picker.
    @State private var showingCamera = false
    @State private var showingLibraryPicker = false
    enum ReceiptSource { case camera, library }
    /// Action sheet for choosing camera vs photo library when adding a
    /// receipt. Both paths feed the same OCR pipeline.
    @State private var showingReceiptSourcePicker: Bool = false
    /// The attached receipt came from a PDF with a text layer: AI reads its
    /// Markdown instead of the page image (far fewer tokens), and the rules
    /// read its lines instead of OCR.
    @State private var receiptDocument: PDFReceiptText?
    @State private var showingPDFImporter = false
    @State private var showingPDFPaywall = false
    @State private var pdfNotice: PDFNotice?
    /// A locked PDF waiting for its password; kept apart from the alert's
    /// state, which flips before a button's action runs.
    @State private var lockedPDF: PDFDocument?
    @State private var showingPDFPassword = false
    @State private var pdfPassword = ""
    @State private var pdfPasswordWrong = false

    // MARK: - Split Payment State

    @State private var splitModeActive: Bool = false
    @State private var splitRows: [SplitRow] = []

    struct SplitRow: Identifiable {
        let id = UUID()
        var amount: Double
        var category: Category?
        var account: Account?
    }

    @FocusState private var amountFocused: Bool

    /// Set by the Add sheet: shows the Expense | Transfer switch in the
    /// title bar and hands the amount over when the user picks Transfer.
    let onSwitchToTransfer: ((Double) -> Void)?
    /// True when pushed onto another sheet's stack instead of presented as its own sheet.
    let pushed: Bool

    init(existingExpense: Expense? = nil, openCameraOnAppear: Bool = false, vaultAccount: Account? = nil,
         presetAmount: Double = 0, onSwitchToTransfer: ((Double) -> Void)? = nil, pushed: Bool = false) {
        self.pushed = pushed
        self.existingExpense = existingExpense
        self.openCameraOnAppear = openCameraOnAppear
        self.vaultAccount = vaultAccount
        self.onSwitchToTransfer = onSwitchToTransfer
        if let e = existingExpense {
            _amount = State(initialValue: e.amount)
            _selectedCategory = State(initialValue: e.category)
            _selectedAccount = State(initialValue: e.account)
            _merchant = State(initialValue: e.merchant ?? "")
            let loaded = e.orderedItems.map {
                EditableItem(name: $0.name, price: $0.price, quantity: $0.quantity,
                             placement: ItemPlacement(categoryID: $0.categoryID, subcategory: $0.subcategory))
            }
            if loaded.isEmpty, let legacy = ExpenseItemParser.legacyItems(e.note) {
                // A receipt from before items had their own field kept them in
                // the note as "Dosa ₹80 · Idli ₹40 (Total ₹120)": move them over.
                _items = State(initialValue: legacy.map { EditableItem(name: $0.name, price: $0.price, quantity: 1) })
                _note = State(initialValue: "")
            } else {
                _items = State(initialValue: loaded)
                _note = State(initialValue: e.note ?? "")
            }
            _originalItems = State(initialValue: loaded)
            _date = State(initialValue: e.date)
            _tax = State(initialValue: e.tax ?? 0)
            _discount = State(initialValue: e.discount ?? 0)
            _reimburse = State(initialValue: ReimburseDraft(e))
            _categoryManuallySet = State(initialValue: true)
            _accountManuallySet = State(initialValue: true)
            // Decode stored receipt blob into a UIImage so the thumbnail
            // renders immediately when the form opens in edit mode.
            // Decoding is cheap (~50ms for a 200KB JPEG) and synchronous
            // here is fine because it happens once on view init.
            if let data = e.receiptImageData, let image = UIImage(data: data) {
                _receiptImage = State(initialValue: image)
                _originalReceiptImage = State(initialValue: image)
            } else {
                _receiptImage = State(initialValue: nil)
            }
        } else {
            _amount = State(initialValue: presetAmount)
            _selectedCategory = State(initialValue: nil)
            _selectedAccount = State(initialValue: vaultAccount)
            _accountManuallySet = State(initialValue: vaultAccount != nil)
            _merchant = State(initialValue: "")
            _note = State(initialValue: "")
            _date = State(initialValue: .now)
            _categoryManuallySet = State(initialValue: false)
            _receiptImage = State(initialValue: nil)
        }
    }

    private var isEditing: Bool { existingExpense != nil }
    private var activeAccounts: [Account] { allAccounts.filter { !$0.isArchived } }
    private var activeCategories: [Category] { allCategories.filter { !$0.isArchived } }
    private var canSave: Bool {
        if splitModeActive { return amount > 0 && splitIsValid }
        return amount > 0 && selectedAccount != nil
    }

    private var canShowSplitOption: Bool {
        amount > 0 && activeCategories.count >= 2 && !isEditing
    }

    private var splitAssignedTotal: Double {
        splitRows.reduce(0) { $0 + $1.amount }
    }

    private var splitIsValid: Bool {
        splitRows.count >= 2
        && splitRows.allSatisfy { $0.amount > 0 && $0.category != nil && $0.account != nil }
        && abs(splitAssignedTotal - amount) < 0.01
    }

    var body: some View {
        SheetOrPushed(pushed: pushed) {
            ScrollView {
                ScrollViewReader { proxy in
                VStack(spacing: Spacing.xl) {
                    if showsReadingCard {
                        readingCard
                            .padding(.horizontal, Spacing.xl)
                            .padding(.top, Spacing.lg)
                            .id(Self.readingCardID)
                            .onScrollVisibilityChange(threshold: 0.3) { readCardVisible = $0 }
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    amountHero
                        .padding(.top, showsReadingCard ? 0 : Spacing.lg)

                    // Up top, where it's seen before saving, not under the receipt.
                    if let possibleDuplicateText {
                        duplicateBanner(possibleDuplicateText)
                            .padding(.horizontal, Spacing.xl)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    // Predictive chips: past merchants matching the amount
                    // or the typed merchant, one tap to fill merchant +
                    // category + account. The "Tula moment" — a glow-and-
                    // breathe entrance signals "I recognized this." While
                    // the merchant field is focused the chips move to the
                    // bar on top of the keyboard, so it can't cover them.
                    if !merchantFocused && !merchantSuggestions.isEmpty {
                        predictiveChipsStrip
                            .padding(.horizontal, Spacing.xl)
                    }

                    if splitModeActive {
                        splitPaymentCard
                            .padding(.horizontal, Spacing.xl)
                            .transition(.asymmetric(
                                insertion: .scale(scale: 0.97, anchor: .top).combined(with: .opacity),
                                removal: .opacity
                            ))
                    } else {
                        accountStrip

                        categoryGrid
                            .padding(.horizontal, Spacing.xl)

                        if canShowSplitOption {
                            splitPaymentButton
                                .padding(.horizontal, Spacing.xl)
                                .transition(.opacity)
                        }
                    }

                    // Merchant / Item / Date as inline rows.
                    detailsCard
                        .padding(.horizontal, Spacing.xl)

                    itemsSection
                        .padding(.horizontal, Spacing.xl)
                        .id(Self.itemsSectionID)

                    // Receipt and money back: the optional extras, after the main
                    // fields so they don't disrupt the primary text-entry flow.
                    receiptSection
                        .padding(.horizontal, Spacing.xl)
                        .id(Self.receiptSectionID)

                    // Progressive disclosure: only after an amount is entered,
                    // and only for new expenses. Keeps the common path clean.
                    if !isEditing, amount > 0 {
                        VStack(spacing: Spacing.md) {
                            emiButton
                            // With the title-bar switch, Transfer is one tap
                            // away already.
                            if onSwitchToTransfer == nil {
                                transferButton
                            }
                        }
                        .padding(.horizontal, Spacing.xl)
                    }

                    if isEditing {
                        deleteButton
                            .padding(.horizontal, Spacing.xl)
                    }
                }
                .padding(.bottom, Spacing.xxl)
                .animation(.snappy(duration: 0.3), value: showsReadingCard)
                .onChange(of: formScrollRequest) { _, id in
                    guard let id else { return }
                    withAnimation(.snappy(duration: 0.35)) { proxy.scrollTo(id, anchor: .top) }
                    formScrollRequest = nil
                }
                }
            }
            .scrollDismissesKeyboard(.immediately)
            // Once the reading card has scrolled away, the read stays visible here.
            .safeAreaInset(edge: .top, spacing: 0) { pinnedReadingPill }
            .animation(.snappy(duration: 0.25), value: pinnedPillShown)
            .onChange(of: receiptOCRInFlight) { _, inFlight in receiptReadingChanged(inFlight) }
            // One value-based destination: several boolean ones on a stack can hang the push.
            .navigationDestination(item: pushedStep) { step in
                pushedStepView(step)
            }
            .background(Color.tulaBackground)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        Haptics.tap()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Cancel")
                }
                ToolbarItem(placement: .principal) {
                    if let onSwitchToTransfer, !isEditing {
                        EntryModePicker(current: .expense) { _ in onSwitchToTransfer(amount) }
                    } else {
                        Text(isEditing ? "Edit Expense" : "Expense")
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                }
                if showsKeyboardSuggestions {
                    ToolbarItemGroup(placement: .keyboard) {
                        keyboardSuggestionBar
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        guard !savingInProgress else { return }
                        savingInProgress = true
                        Haptics.success()
                        save()
                    } label: {
                        Text("Save")
                            .font(.tula(.subheadline, weight: .semibold))
                            .foregroundStyle(canSave ? Color.tulaBrandFallback : Color.secondary.opacity(0.5))
                    }
                    .disabled(!canSave || savingInProgress)
                    .accessibilityHint("Saves this expense")
                }
            }
            .task {
                // A photo synced from another device downloads when the expense is opened.
                guard let existingExpense, ReceiptSyncCenter.shared.isEnabled,
                      ReceiptSyncCenter.shared.needsDownload(existingExpense) else { return }
                let shown = receiptImage
                guard await ReceiptSyncCenter.shared.ensureLocal(existingExpense, context: context),
                      receiptImage === shown, let data = existingExpense.receiptImageData, let image = UIImage(data: data) else { return }
                receiptImage = image
                originalReceiptImage = image
            }
            .onAppear {
                if isPrivateForm && !aiGuardHeld {
                    PrivateAIGuard.begin()
                    aiGuardHeld = true
                }
                setupDefaults()
                // After the sheet's first frame: suggestions and the
                // time-of-day category arrive a moment later instead of
                // delaying the presentation.
                Task { @MainActor in
                    await Task.yield()
                    loadSuggestionHistoryIfNeeded()
                }
                if openCameraOnAppear {
                    // Scan mode: open camera after the sheet finishes
                    // presenting. Don't focus the amount field — the
                    // keyboard would fight the camera for screen space.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        showingCamera = true
                    }
                } else if !isEditing {
                    // Only auto-open the keyboard for new expenses.
                    // In edit mode the user may just want to review, not type.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        amountFocused = true
                    }
                }
            }
            .onChange(of: merchant) { _, newValue in
                applyMerchantRule(for: newValue)
                refreshMerchantSuggestions()
            }
            .onChange(of: merchantFocused) {
                refreshMerchantSuggestions()
            }
            .onChange(of: amount) { old, new in
                refreshMerchantSuggestions()
                guard splitModeActive, !splitRows.isEmpty else { return }
                splitRows[0].amount = max(0, splitRows[0].amount + (new - old))
            }
            .onReceive(NotificationCenter.default.publisher(for: .tulaStartReceiptScan)) { _ in
                amountFocused = false
                showingCamera = true
            }
            .onChange(of: scanErrorMessage) { _, newValue in
                if newValue != nil {
                    showingScanErrorAlert = true
                }
            }
            .alert("Already saved?", isPresented: Binding(
                get: { duplicateReceiptExpense != nil },
                set: { if !$0 { duplicateReceiptExpense = nil } }
            )) {
                Button("Scan anyway") {
                    duplicateReceiptExpense = nil
                    if let image = receiptImage { runReceiptOCR(on: image) }
                }
                Button("Remove photo", role: .destructive) {
                    duplicateReceiptExpense = nil
                    clearReceipt()
                }
                Button("Keep photo only", role: .cancel) {
                    duplicateReceiptExpense = nil
                }
            } message: {
                Text(duplicateReceiptMessage)
            }
            .alert("More than one receipt?", isPresented: $severalReceiptsWarning) {
                Button("Remove photo", role: .destructive) { clearReceipt() }
                Button("It's one receipt") {
                    if let image = receiptImage { runReceiptOCR(on: image) }
                }
                Button("Keep photo only", role: .cancel) { }
            } message: {
                Text("This photo seems to hold more than one receipt. Tula reads one at a time, so scan each receipt separately and the amounts won't mix. Nothing has been sent.")
            }
            .alert("Check this receipt", isPresented: Binding(
                get: { receiptNotice != nil },
                set: { if !$0 { receiptNotice = nil } }
            )) {
                Button("OK", role: .cancel) { receiptNotice = nil }
            } message: {
                Text(receiptNotice ?? "")
            }
            .alert("Unable to Read Receipt",
                   isPresented: $showingScanErrorAlert) {
                if canRetryAIGate {
                    Button("Try Again") {
                        if let image = receiptImage {
                            runReceiptOCR(on: image, forceCloudAI: true)
                        }
                    }
                }
                Button(canRetryAIGate ? "Enter Manually" : "OK", role: .cancel) {
                    scanErrorMessage = nil
                }
            } message: {
                Text(scanErrorMessage ?? "The receipt could not be processed. You can enter the details manually.")
            }
            .onChange(of: showingItemsEditor) { _, open in
                guard open, EntitlementsStore.shared.access(.receiptItems).isGranted else { return }
                lastItemPrices = PriceMemoryStore.lastUnits(in: context, excluding: existingExpense?.id)
            }
        }
        // Receipt full-screen viewer — attached at NavigationStack level so
        // its dismiss animation is fully isolated from the toolbar buttons
        // beneath it (prevents the close-button tap bleeding into Save).
        .fullScreenCover(isPresented: $showingFullReceipt) {
            if let image = receiptImage {
                receiptFullScreenView(image: image)
            }
        }
        // Outside the stack: pushing Items or a transfer must not end the guard or the pending delete.
        .onDisappear {
            if aiGuardHeld {
                PrivateAIGuard.end()
                aiGuardHeld = false
            }
            finishPendingDelete()
        }
    }

    private enum PushedStep: Hashable { case items, transfer, emi }

    /// The second steps of Add expense, pushed inside its sheet rather than stacked on it.
    private var pushedStep: Binding<PushedStep?> {
        Binding(
            get: { showingItemsEditor ? .items : showingTransfer ? .transfer : showingEMISheet ? .emi : nil },
            set: { step in
                showingItemsEditor = step == .items
                showingTransfer = step == .transfer
                showingEMISheet = step == .emi
            }
        )
    }

    @ViewBuilder
    private func pushedStepView(_ step: PushedStep) -> some View {
        switch step {
        case .items:
            ItemsEditorSheet(initial: items, amount: amount, tax: tax, discount: discount, sortContext: sortContext,
                             onDone: { edited in
                                 let before = ItemsTally.of(items, tax: tax, discount: discount, expense: amount)
                                 items = edited
                                 applyItemsTotal(previous: before)
                             },
                             onNewSubcategory: { categoryID, name in
                                 queriedCategories.first { $0.id == categoryID }?.addSubcategory(name)
                                 context.safeSave()
                             },
                             lastUnitPrices: lastItemPrices, pushed: true)
        case .transfer:
            TransferFormView(presetAmount: amount, pushed: true)
        case .emi:
            EMISetupSheet(
                accounts: allAccounts.filter { !$0.isArchived },
                categories: activeCategories,
                initialAmount: amount,
                currencyCode: currencyCode,
                pushed: true
            ) {
                dismiss()
            }
        }
    }

    // MARK: - Predictive Suggestions
    //
    // Surfaces the user's most-probable merchant based on past behaviour,
    // ranked by `MerchantSuggestionEngine`:
    //
    // - **Typing a merchant**: merchants with a word starting with the
    //   typed text, best match first, then frecency.
    // - **Amount entered**: merchants paid that exact amount before come
    //   first — "you spent ₹350 at Swiggy last week, same thing?"
    // - **Merchant field focused, nothing typed**: most frecent merchants.
    //
    // Tapping a chip fills merchant + category + account (category and
    // account only when the user hasn't chosen them). The amount stays as
    // the user entered it — they've already committed to that number.

    /// Builds the suggestion engine and the time-of-day category default
    /// from the spending index: value records already in memory, so opening
    /// the form never fetches or faults the expense table. Runs once per
    /// presentation, a turn after the sheet starts presenting.
    private func loadSuggestionHistoryIfNeeded() {
        guard !suggestionHistoryLoaded else { return }
        suggestionHistoryLoaded = true

        let recent = SpendingIndex.shared.untrackedRecords.prefix(Self.suggestionHistoryLimit)
        let editingID = existingExpense?.id
        let revealed = privacy.privateRevealed
        // Suggestions never surface private merchants outside a private form.
        let history: [MerchantSuggestionEngine.HistoryEntry] = recent.compactMap { record in
            guard record.id != editingID,
                  isPrivateForm || !record.isHidden(revealed: revealed),
                  let name = record.merchant,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return MerchantSuggestionEngine.HistoryEntry(
                merchant: name,
                categoryID: record.categoryID,
                accountID: record.accountID,
                amount: record.amount,
                date: record.date,
                note: record.note
            )
        }
        let rules: [MerchantSuggestionEngine.RuleEntry] = allMerchantRules.map { rule in
            MerchantSuggestionEngine.RuleEntry(
                pattern: rule.pattern,
                categoryID: rule.category?.id,
                accountID: rule.account?.id,
                isUserDefined: rule.isUserDefined
            )
        }
        suggestionEngine = MerchantSuggestionEngine(history: history, rules: rules)
        refreshMerchantSuggestions()
        indexNotes(history)

        if !isEditing, selectedCategory == nil, !categoryManuallySet,
           let category = timeBasedDefaultCategory(recent: Array(recent.prefix(200))) {
            selectedCategory = category
        }
    }

    private func indexNotes(_ history: [MerchantSuggestionEngine.HistoryEntry]) {
        var byMerchant: [String: [String]] = [:]
        var recent: [String] = []
        for entry in history {  // newest first
            guard let note = entry.note?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !note.isEmpty else { continue }
            let key = MerchantSuggestionEngine.canonicalKey(entry.merchant)
            var notes = byMerchant[key, default: []]
            if notes.count < Self.notesPerMerchant,
               !notes.contains(where: { $0.caseInsensitiveCompare(note) == .orderedSame }) {
                notes.append(note)
                byMerchant[key] = notes
            }
            if recent.count < Self.notesPerMerchant,
               !recent.contains(where: { $0.caseInsensitiveCompare(note) == .orderedSame }) {
                recent.append(note)
            }
        }
        notesByMerchant = byMerchant
        recentNotes = recent
    }

    /// Items used before with this merchant (or lately, without one),
    /// narrowed by what's typed.
    private var noteSuggestions: [String] {
        let typedMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let pool = typedMerchant.isEmpty
            ? recentNotes
            : (notesByMerchant[MerchantSuggestionEngine.canonicalKey(typedMerchant)] ?? [])
        let typed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return pool.filter { candidate in
            guard !typed.isEmpty else { return true }
            return candidate.localizedCaseInsensitiveContains(typed)
                && candidate.caseInsensitiveCompare(typed) != .orderedSame
        }
    }

    // MARK: - Keyboard suggestion bar
    //
    // Suggestions for the focused field ride on top of the keyboard, the
    // one place the keyboard can never cover, whatever the device size.

    private var showsKeyboardSuggestions: Bool {
        (merchantFocused && !merchantSuggestions.isEmpty)
            || (noteFocused && !noteSuggestions.isEmpty)
    }

    private var keyboardSuggestionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.sm) {
                if merchantFocused {
                    ForEach(merchantSuggestions) { suggestion in
                        keyboardChip(
                            suggestion.displayName,
                            dot: activeCategory(withID: suggestion.categoryID).map { Color(hex: $0.colorHex) }
                        ) {
                            applyPredictiveSuggestion(suggestion)
                        }
                    }
                } else if noteFocused {
                    ForEach(noteSuggestions, id: \.self) { item in
                        keyboardChip(item, dot: nil) {
                            Haptics.tap()
                            note = item
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollDismissesKeyboard(.never)
    }

    private func keyboardChip(_ title: String, dot: Color?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let dot {
                    Circle().fill(dot).frame(width: 7, height: 7)
                }
                Text(title)
                    .font(.tula(.subheadline, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(Color.tulaBrandFallback.opacity(0.12), in: Capsule())
            .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
        .accessibilityHint(merchantFocused ? "Fills merchant, category and account" : "Fills the item")
    }

    /// Re-queries the engine for the current merchant text and amount.
    /// Hidden in the resting state (nothing typed, no amount) and when
    /// reviewing an existing expense, unless the merchant field is focused.
    private func refreshMerchantSuggestions() {
        let typed = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        if let applied = appliedSuggestionKey,
           MerchantSuggestionEngine.canonicalKey(typed) != applied {
            appliedSuggestionKey = nil
        }

        let wantsSuggestions = merchantFocused || (!isEditing && (!typed.isEmpty || amount > 0))
        var results: [MerchantSuggestionEngine.Suggestion] = []
        if wantsSuggestions {
            let hiddenKey = appliedSuggestionKey
            results = suggestionEngine
                .suggestions(matching: typed, amount: amount > 0 ? amount : nil)
                .filter { $0.id != hiddenKey }
        }
        if results != merchantSuggestions {
            merchantSuggestions = results
        }
    }

    private func activeCategory(withID id: UUID?) -> Category? {
        guard let id else { return nil }
        return allCategories.first { $0.id == id && !$0.isArchived }
    }

    private func activeAccount(withID id: UUID?) -> Account? {
        guard let id else { return nil }
        return allAccounts.first { $0.id == id && !$0.isArchived }
    }

    /// Predictive chips strip. Title bar with ✨ glyph + horizontal scroll
    /// of chips. Each chip shows merchant + (category icon when known).
    /// Exact-match chips get the breathing amber glow that earned the
    /// "Tula moment" treatment — restrained but unmistakable.
    private var predictiveChipsStrip: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                Text(predictiveHeaderText)
                    .font(.tula(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.sm) {
                    ForEach(merchantSuggestions) { suggestion in
                        predictiveChip(for: suggestion)
                    }
                }
                .padding(.vertical, Spacing.xs)
                .padding(.horizontal, 2)
            }
            .scrollClipDisabled()
            // The form dismisses the keyboard on scroll; swiping through
            // chips while typing a merchant must not.
            .scrollDismissesKeyboard(.never)
            .keepsKeyboardOnTap()
        }
        .transition(.asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.95, anchor: .top)),
            removal: .opacity
        ))
        .animation(.snappy(duration: 0.3), value: merchantSuggestionIDs)
    }

    private var merchantSuggestionIDs: [String] {
        merchantSuggestions.map { $0.id }
    }

    /// Contextual header text — "Recent at ₹350" when amount matches,
    /// "Matching merchants" while typing, "Frequent merchants" otherwise.
    /// The label teaches the user what the chips mean without being preachy.
    private var predictiveHeaderText: String {
        if merchantSuggestions.contains(where: { $0.isExactAmountMatch }) {
            return "Recent at \(Currency.format(amount, code: currencyCode))"
        }
        if !merchant.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Matching merchants"
        }
        return "Frequent merchants"
    }

    /// Whether the given chip is the one currently pulsing. Extracted as a
    /// helper because inlining `pulsingChipID == suggestion.id` repeatedly
    /// inside complex SwiftUI view builders sometimes confuses the type
    /// checker — making this a typed `Bool` function removes ambiguity.
    private func isChipPulsing(_ suggestion: MerchantSuggestionEngine.Suggestion) -> Bool {
        guard let active = pulsingChipID else { return false }
        return active == suggestion.id
    }

    /// Single predictive chip. The exact-match variant breathes with a
    /// soft amber glow; the frequent-merchant variant is calm and gray.
    /// Tap fills the form in sequence.
    private func predictiveChip(for suggestion: MerchantSuggestionEngine.Suggestion) -> some View {
        let pulsing = isChipPulsing(suggestion)
        let category = activeCategory(withID: suggestion.categoryID)
        return Button {
            applyPredictiveSuggestion(suggestion)
        } label: {
            HStack(spacing: 6) {
                if let category {
                    Image(systemName: category.iconKey)
                        .font(.tula(.caption, weight: .semibold))
                        .foregroundStyle(Color(hex: category.colorHex))
                }
                Text(suggestion.displayName)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, 8)
            .background(
                Capsule()
                    .fill(suggestion.isExactAmountMatch
                          ? Color.tulaBrandFallback.opacity(0.12)
                          : Color.secondary.opacity(0.10))
            )
            .overlay(
                Capsule()
                    .stroke(
                        suggestion.isExactAmountMatch
                            ? Color.tulaBrandFallback.opacity(pulsing ? 0.5 : 0.3)
                            : Color.clear,
                        lineWidth: 1
                    )
            )
            .scaleEffect(pulsing ? 1.04 : 1.0)
            .shadow(
                color: suggestion.isExactAmountMatch && pulsing
                    ? Color.tulaBrandFallback.opacity(0.35)
                    : .clear,
                radius: 10
            )
        }
        .buttonStyle(PressableScaleStyle(scale: 0.95))
        .onAppear {
            // Trigger the breathing pulse animation once per exact-match
            // chip when it first appears. Skipped under Reduce Motion.
            if suggestion.isExactAmountMatch && !AppAnimation.reduceMotion {
                let chipID = suggestion.id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    withAnimation(
                        .easeInOut(duration: 1.4)
                        .repeatCount(3, autoreverses: true)
                    ) {
                        pulsingChipID = chipID
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
                        withAnimation(.easeOut(duration: 0.5)) {
                            pulsingChipID = nil
                        }
                    }
                }
            }
        }
    }

    /// Apply a predictive suggestion to the form. Fills merchant first,
    /// then category + account, then item with a cascading delay —
    /// produces a satisfying "wave" effect that confirms the action
    /// visibly. Category and account are filled only when the user hasn't
    /// picked them; the item only when empty. The amount stays unchanged.
    private func applyPredictiveSuggestion(_ suggestion: MerchantSuggestionEngine.Suggestion) {
        Haptics.success()
        let category = activeCategory(withID: suggestion.categoryID)
        let account = activeAccount(withID: suggestion.accountID)
        appliedSuggestionKey = suggestion.id
        // Wave-fill: each field animates in 80ms after the previous.
        // The total delay (~250ms) is short enough to feel instant but
        // long enough that the user perceives the form completing itself.
        withAnimation(.snappy(duration: 0.2)) {
            merchant = suggestion.displayName
        }
        // `onChange(of: merchant)` doesn't fire when the text already
        // equals the display name; refresh so the chosen chip still hides.
        refreshMerchantSuggestions()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            withAnimation(.snappy(duration: 0.2)) {
                if !categoryManuallySet, let category {
                    selectedCategory = category
                }
                if !accountManuallySet, !splitModeActive, let account {
                    selectedAccount = account
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            withAnimation(.snappy(duration: 0.2)) {
                if note.isEmpty, let item = suggestion.note, !item.isEmpty {
                    note = item
                }
            }
        }
    }

    // MARK: - Amount Hero
    //
    // Calculator-style display: massive number, no input chrome, currency
    // symbol whispering above. The number IS the screen. Following Apple
    // Cash and Calculator conventions — the value being entered earns the
    // visual real estate proportional to its importance.

    /// Logarithmic weight scale — larger amounts feel visually "heavier."
    /// Max 5% scale at ₹50,000+. Intentionally subtle.
    private var amountWeightScale: CGFloat {
        guard amount > 0 else { return 1.0 }
        return 1.0 + min(log10(max(amount, 1)) / log10(50000) * 0.05, 0.05)
    }

    private var amountHero: some View {
        VStack(spacing: Spacing.xs) {
            Text(Currency.symbol(for: currencyCode))
                .font(.tula(.body, weight: .medium))
                .foregroundStyle(.tertiary)

            FormattedAmountField(
                value: $amount,
                currencyCode: currencyCode,
                placeholder: showsAmountPlaceholder ? "" : "0",
                // Larger and lighter than the previous 56pt bold. At
                // 64pt the number commands the screen the way Apple Cash
                // does ("$0" on Cash is ~80pt). `.rounded` keeps the
                // numeric feel friendly rather than typographically heavy.
                font: .system(
                    size: AmountHeroSize.fontSize(for: amount, currencyCode: currencyCode, base: 64),
                    weight: .semibold, design: .rounded
                ),
                alignment: .center
            )
            .focused($amountFocused)
            .frame(maxWidth: .infinity)
            .foregroundStyle(amount > 0 ? .primary : .tertiary)
            .contentTransition(.numericText())
            .animation(.snappy(duration: 0.2), value: amount)
            // The block stands where the number goes; taps still reach the field underneath.
            .overlay {
                if showsAmountPlaceholder {
                    ReadingBar(width: 150, height: 34, cornerRadius: 12).allowsHitTesting(false)
                }
            }
            .accessibilityHint(showsAmountPlaceholder ? "Reading receipt" : "")

            if showsAmountPlaceholder {
                Text("Reading amount…")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            } else if let caption = sourceCaption(reading: amount > 0, filled: receiptFilled.amount == amount && amount > 0) {
                FieldSourceCaption(text: caption)
            }
        }
        .scaleEffect(AppAnimation.reduceMotion ? 1.0 : amountWeightScale)
        .animation(AppAnimation.snappy, value: amount)
    }

    // MARK: - Account Strip
    //
    // Horizontal scrollable pills with NO header. The pills are visually
    // self-explanatory (account icon + name) — adding a "Paid with" label
    // above them is redundant noise. Selection auto-applies the user's
    // last-used default, so the form opens with a sensible choice already
    // made; the user typically just confirms with one glance, not a tap.

    // MARK: - Split Payment

    private var splitPaymentButton: some View {
        Button {
            Haptics.tap()
            activateSplitMode()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "scissors")
                    .font(.tula(.caption, weight: .semibold))
                Text("Split expense")
                    .font(.tula(.subheadline, weight: .medium))
            }
            .foregroundStyle(Color.tulaBrandFallback)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, Spacing.xs)
        }
        .buttonStyle(.plain)
    }

    /// Progressive-disclosure entry to the EMI flow. Prefills the sheet with the
    /// amount already entered here. Kept unobtrusive so the common one-tap
    /// expense path stays fast.
    private var emiButton: some View {
        disclosureRow("Paying in EMI / installments?", icon: "calendar.badge.clock") {
            showingEMISheet = true
        }
    }

    /// Same progressive disclosure as EMI: money moved between your own
    /// accounts (card bill, wallet top-up) is a transfer, not spending.
    private var transferButton: some View {
        disclosureRow("Moving money between your accounts?", icon: "arrow.left.arrow.right") {
            showingTransfer = true
        }
    }

    private func disclosureRow(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.tula(.caption, weight: .semibold))
                Text(title)
                    .font(.tula(.subheadline, weight: .medium))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.tula(.caption2, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(Color.tulaBrandFallback)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }

    @State private var splitRowsAppeared: Set<UUID> = []

    private var splitPaymentCard: some View {
        VStack(spacing: Spacing.md) {
            // Header — quiet, like SectionHeader
            HStack(alignment: .firstTextBaseline) {
                Text("Split expense")
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    Haptics.tap()
                    deactivateSplitMode()
                } label: {
                    Text("Cancel")
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            // Unified card — rows separated by dividers, like detailsCard
            Card(padding: 0, cornerRadius: CornerRadius.medium) {
                VStack(spacing: 0) {
                    ForEach(Array(splitRows.enumerated()), id: \.element.id) { index, _ in
                        splitRowView(row: $splitRows[index], index: index)
                            .opacity(splitRowsAppeared.contains(splitRows[index].id) ? 1 : 0)
                            .onAppear {
                                let rowID = splitRows[index].id
                                guard !splitRowsAppeared.contains(rowID) else { return }
                                _ = withAnimation(AppAnimation.gentle.delay(Double(index) * 0.1)) {
                                    splitRowsAppeared.insert(rowID)
                                }
                            }

                        if index < splitRows.count - 1 {
                            Divider().padding(.leading, 56)
                        }
                    }

                    // Add split row — inside the card, simple
                    if splitRows.count < 5 {
                        Divider().padding(.leading, 56)
                        Button {
                            Haptics.selection()
                            addSplitRow()
                        } label: {
                            HStack(spacing: Spacing.md) {
                                Image(systemName: "plus.circle.fill")
                                    .font(.tula(.title2))
                                    .symbolRenderingMode(.hierarchical)
                                    .foregroundStyle(Color.tulaBrandFallback)
                                    .frame(width: 36, height: 36)
                                Text("Add split")
                                    .font(.tula(.subheadline, weight: .medium))
                                    .foregroundStyle(Color.tulaBrandFallback)
                                Spacer()
                            }
                            .padding(.horizontal, Spacing.lg)
                            .padding(.vertical, Spacing.md)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Progress bar + balance label below the card
            splitProgressSection
        }
    }

    /// Binding that auto-balances: editing any non-last row adjusts the last row.
    private func splitAmountBinding(at index: Int) -> Binding<Double> {
        Binding(
            get: { splitRows[index].amount },
            set: { newValue in
                splitRows[index].amount = newValue
                guard index < splitRows.count - 1 else { return }
                let othersTotal = splitRows.enumerated()
                    .filter { $0.offset != splitRows.count - 1 }
                    .reduce(0.0) { $0 + $1.element.amount }
                splitRows[splitRows.count - 1].amount = max(0, amount - othersTotal)
            }
        )
    }

    private func splitRowView(row: Binding<SplitRow>, index: Int) -> some View {
        let catColor: Color = row.wrappedValue.category.map { Color(hex: $0.colorHex) } ?? .secondary
        let hasAmount = row.wrappedValue.amount > 0

        return HStack(spacing: Spacing.md) {
            // Category circle — sole color carrier
            Menu {
                ForEach(activeCategories) { category in
                    Button {
                        Haptics.selection()
                        withAnimation(AppAnimation.snappy) {
                            row.wrappedValue.category = category
                        }
                    } label: {
                        Label(category.name, systemImage: category.iconKey)
                    }
                }
            } label: {
                ZStack {
                    Circle()
                        .fill(catColor.opacity(0.15))
                        .frame(width: 36, height: 36)
                    Image(systemName: row.wrappedValue.category?.iconKey ?? "square.grid.2x2")
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(catColor)
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }

            // Labels — all neutral colors
            VStack(alignment: .leading, spacing: 2) {
                // Category name — primary, never colored
                Menu {
                    ForEach(activeCategories) { category in
                        Button {
                            Haptics.selection()
                            withAnimation(AppAnimation.snappy) {
                                row.wrappedValue.category = category
                            }
                        } label: {
                            Label(category.name, systemImage: category.iconKey)
                        }
                    }
                } label: {
                    Text(row.wrappedValue.category?.name ?? "Category")
                        .font(.tula(.body, weight: .medium))
                        .foregroundStyle(row.wrappedValue.category != nil ? Color.primary : Color.secondary)
                        .lineLimit(1)
                }

                // Account — fully neutral, no icon color
                Menu {
                    ForEach(activeAccounts) { account in
                        Button {
                            Haptics.selection()
                            withAnimation(AppAnimation.snappy) {
                                row.wrappedValue.account = account
                            }
                        } label: {
                            Label(account.name, systemImage: account.iconKey)
                        }
                    }
                } label: {
                    Text(row.wrappedValue.account?.name ?? "Account")
                        .font(.tula(.caption, weight: .medium))
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: Spacing.sm)

            // Amount — all rows editable; non-last rows auto-balance the last
            FormattedAmountField(
                value: splitAmountBinding(at: index),
                currencyCode: currencyCode,
                placeholder: "0",
                font: .title3.weight(.semibold),
                alignment: .trailing
            )
            .frame(minWidth: 60)
            .opacity(hasAmount ? 1 : 0.35)

            // Remove (only if >2 rows)
            if splitRows.count > 2 {
                Button {
                    Haptics.tap()
                    removeSplitRow(id: row.wrappedValue.id)
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.tula(.title3))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.red)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove split")
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .contentShape(Rectangle())
    }

    private var splitProgressSection: some View {
        let fraction = amount > 0 ? min(splitAssignedTotal / amount, 1.0) : 0
        let remaining = amount - splitAssignedTotal
        let balanced = abs(remaining) < 0.01
        let over = splitAssignedTotal > amount + 0.01
        let barColor: Color = balanced ? .green : (over ? .red : Color.tulaBrandFallback)

        return VStack(spacing: Spacing.xs) {
            // Thin progress bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.1))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(0, min(geo.size.width * fraction, geo.size.width)))
                }
            }
            .frame(height: 3)
            .clipShape(Capsule())
            .animation(.easeInOut(duration: 0.35), value: fraction)

            // Balance label
            HStack {
                Spacer()
                Group {
                    if balanced {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.tula(.caption2))
                            Text("Balanced")
                                .font(.tula(.caption, weight: .medium))
                        }
                        .foregroundStyle(.green)
                    } else if remaining > 0 {
                        Text("\(Currency.format(remaining, code: currencyCode)) remaining")
                            .font(.tula(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("\(Currency.format(-remaining, code: currencyCode)) over")
                            .font(.tula(.caption, weight: .medium))
                            .foregroundStyle(.red)
                    }
                }
                .contentTransition(.numericText())
                .animation(.easeInOut(duration: 0.2), value: balanced)
            }
        }
    }

    // MARK: - Split Lifecycle

    private func activateSplitMode() {
        let firstAccount = mostFrequentAccount ?? selectedAccount ?? activeAccounts.first
        let secondAccount = activeAccounts.first { $0.id != firstAccount?.id } ?? firstAccount
        let currentCategory = selectedCategory

        splitRows = [
            SplitRow(amount: amount, category: currentCategory, account: firstAccount),
            SplitRow(amount: 0, category: currentCategory, account: secondAccount)
        ]

        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            splitModeActive = true
        }
    }

    private func deactivateSplitMode() {
        if let firstCategory = splitRows.first?.category {
            selectedCategory = firstCategory
            categoryManuallySet = true
        }
        if let firstAccount = splitRows.first?.account {
            selectedAccount = firstAccount
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            splitModeActive = false
            splitRows = []
            splitRowsAppeared = []
        }
    }

    private func addSplitRow() {
        let inheritedCategory = splitRows.last?.category ?? selectedCategory
        let usedAccountIDs = Set(splitRows.compactMap { $0.account?.id })
        let nextAccount = activeAccounts.first { !usedAccountIDs.contains($0.id) } ?? activeAccounts.first
        let remaining = max(0, amount - splitAssignedTotal)

        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
            splitRows.append(SplitRow(amount: remaining, category: inheritedCategory, account: nextAccount))
        }
    }

    private func removeSplitRow(id: UUID) {
        guard let index = splitRows.firstIndex(where: { $0.id == id }) else { return }
        let removedAmount = splitRows[index].amount
        withAnimation(AppAnimation.gentle) {
            splitRows.remove(at: index)
            // Give removed amount to the last row so the total stays balanced
            if !splitRows.isEmpty {
                splitRows[splitRows.count - 1].amount += removedAmount
            }
        }
    }

    // MARK: - Account Strip

    private var accountStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.sm) {
                    ForEach(prioritizedAccounts) { account in
                        AccountPill(
                            account: account,
                            isSelected: selectedAccount?.id == account.id
                        )
                        .id(account.id)
                        .onTapGesture {
                            Haptics.selection()
                            accountManuallySet = true
                            withAnimation(AppAnimation.bouncy) {
                                selectedAccount = account
                            }
                        }
                    }
                }
                .padding(.horizontal, Spacing.xl)
                .padding(.vertical, Spacing.sm)
            }
            .scrollClipDisabled()
            .onChange(of: selectedAccount?.id) { _, newID in
                guard let id = newID else { return }
                withAnimation(.snappy(duration: 0.4)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
    }

    // MARK: - Category Grid
    //
    // Inline 4-column grid showing every active category at once. No
    // expansion, no "More" tile — categories are the substance of the
    // entry, not a fold-away detail. Scanning a full grid is fastest
    // for the user; hiding categories behind a sheet was the wrong call.

    private var visibleCategories: [Category] {
        let all = prioritizedCategories
        if categoriesExpanded { return all }
        // When selected category isn't in the first 3, swap it in
        let first3 = Array(all.prefix(3))
        if let sel = selectedCategory, !first3.contains(where: { $0.id == sel.id }) {
            return [sel] + Array(first3.prefix(2))
        }
        return first3
    }

    private var categoryGrid: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Spacing.sm), count: AdaptiveLayout.categoryGridColumns(isRegular: sizeClass == .regular)),
            spacing: Spacing.md
        ) {
            ForEach(visibleCategories) { category in
                CategoryGridItem(
                    category: category,
                    isSelected: selectedCategory?.id == category.id
                )
                .onTapGesture {
                    Haptics.selection()
                    withAnimation(AppAnimation.bouncy) {
                        if selectedCategory?.id == category.id {
                            selectedCategory = nil
                            categoryManuallySet = false
                        } else {
                            selectedCategory = category
                            categoryManuallySet = true
                        }
                    }
                }
            }

            if prioritizedCategories.count > 3 {
                VStack(spacing: Spacing.xs) {
                    ZStack {
                        Circle()
                            .fill(Color.secondary.opacity(0.15))
                            .frame(width: 50, height: 50)
                        Image(systemName: categoriesExpanded ? "chevron.up" : "chevron.down")
                            .font(.tula(.title3, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Text(categoriesExpanded ? "Less" : "More")
                        .font(.tula(.caption2, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.sm)
                .contentShape(Rectangle())
                .onTapGesture {
                    Haptics.selection()
                    withAnimation(AppAnimation.bouncy) {
                        categoriesExpanded.toggle()
                    }
                }
            }
        }
    }

    // MARK: - Details Card (merchant, item, date)
    //
    // Inline text fields stacked in a single rounded card. Each row is
    // the field's icon + label + the live text input. No sheet detour
    // for typing — tap and start typing. This was the right pattern
    // all along; my sheet-based redesign was over-engineering.

    private var detailsCard: some View {
        Card(padding: 0, cornerRadius: CornerRadius.medium) {
            VStack(spacing: 0) {
                detailRow(label: "Merchant", icon: "storefront.fill") {
                    VStack(alignment: .trailing, spacing: 2) {
                        TextField(isReadingReceipt && merchant.isEmpty ? "" : "Store, app or person", text: $merchant)
                            .limitText($merchant, to: TextLimits.merchant)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .focused($merchantFocused)
                            .overlay(alignment: .trailing) {
                                if isReadingReceipt && merchant.isEmpty && !merchantFocused {
                                    ReadingBar(width: 120, height: 12).allowsHitTesting(false)
                                }
                            }
                        if let caption = sourceCaption(reading: !merchant.isEmpty,
                                                       filled: !merchant.isEmpty && receiptFilled.merchant == merchant) {
                            FieldSourceCaption(text: caption)
                        }
                    }
                }
                Divider().padding(.leading, 48)
                detailRow(label: "Note", icon: "text.alignleft") {
                    TextField("What did you spend on?", text: $note)
                        .limitText($note, to: TextLimits.note)
                        .textInputAutocapitalization(.words)
                        .multilineTextAlignment(.trailing)
                        .focused($noteFocused)
                }
                if noteFocused {
                    Label(SensitiveDataCopy.short, systemImage: "lock.shield")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, Spacing.lg)
                        .padding(.bottom, Spacing.xs)
                }
                if tax > 0 || discount > 0 {
                    Divider().padding(.leading, 48)
                    taxDiscountRows
                }
                Divider().padding(.leading, 48)
                detailRow(label: "Date", icon: "calendar") {
                    VStack(alignment: .trailing, spacing: 2) {
                        datePickerField
                        if !showsDatePlaceholder, let caption = sourceCaption(reading: date != receiptReadBaseDate,
                                                              filled: receiptFilled.date == date) {
                            FieldSourceCaption(text: caption)
                        }
                    }
                }
            }
        }
    }

    /// While reading, the picker's two buttons show loading bars in place of their labels. The real
    /// picker stays on top, nearly transparent, so a tap still opens it (and picking counts as typed).
    @ViewBuilder
    private var datePickerField: some View {
        if showsDatePlaceholder {
            ZStack(alignment: .trailing) {
                HStack(spacing: 6) {
                    datePlaceholderPill(barWidth: 74)
                    datePlaceholderPill(barWidth: 44)
                }
                .allowsHitTesting(false)
                DatePicker("", selection: $date, displayedComponents: [.date, .hourAndMinute])
                    .labelsHidden()
                    .opacity(0.02)
                    .accessibilityHint("Reading receipt")
            }
        } else {
            DatePicker("", selection: $date, displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
        }
    }

    private func datePlaceholderPill(barWidth: CGFloat) -> some View {
        ReadingBar(width: barWidth, height: 12)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Capsule().fill(Color(.tertiarySystemFill)))
    }

    private var showsAmountPlaceholder: Bool { isReadingReceipt && amount == 0 && !amountFocused }
    private var showsDatePlaceholder: Bool { isReadingReceipt && date == receiptReadBaseDate }

    // MARK: - Items

    private static let itemsPreviewCount = 3

    /// The expense's items under the details: the first few with prices, how
    /// many more, and how they add up against the expense. Tapping anywhere
    /// opens the editor.
    @ViewBuilder
    private var itemsSection: some View {
        if items.isEmpty && isReadingReceipt {
            Card(padding: Spacing.lg, cornerRadius: CornerRadius.medium) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Items · reading…")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                    ForEach([170.0, 130.0, 150.0], id: \.self) { width in
                        ReadingBar(width: width, height: 12)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Reading items from receipt")
            }
        } else if items.isEmpty {
            Button { showingItemsEditor = true } label: {
                Label("Add items", systemImage: "plus")
                    .font(.tula(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(
                        RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                            .strokeBorder(Color.tulaBrandFallback.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableScaleStyle(scale: 0.98))
            .accessibilityHint("Opens the items editor")
        } else {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                HStack {
                    Text("Items · \(items.count)")
                        .font(.tula(.caption, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Edit")
                        .font(.tula(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.tulaBrandFallback)
                }
                .padding(.horizontal, Spacing.xs)
                Card(padding: 0, cornerRadius: CornerRadius.medium) {
                    VStack(spacing: 0) {
                        ForEach(Array(items.prefix(Self.itemsPreviewCount).enumerated()), id: \.element.id) { index, item in
                            if index > 0 { Divider().padding(.leading, Spacing.lg) }
                            itemPreviewRow(item)
                        }
                        if items.count > Self.itemsPreviewCount {
                            Divider().padding(.leading, Spacing.lg)
                            HStack {
                                Text("+ \(items.count - Self.itemsPreviewCount) more")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.tula(.caption, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .font(.tula(.subheadline))
                            .padding(.horizontal, Spacing.lg)
                            .padding(.vertical, Spacing.md - 2)
                        }
                        if let tally = ItemsTally.of(items, tax: tax, discount: discount, expense: amount) {
                            Divider()
                            if tally.expense > 0, !tally.matches {
                                itemsMismatchRow(tally)
                            } else {
                                itemsTallyRow(tally)
                            }
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { showingItemsEditor = true }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Items, \(items.count): \(items.map(\.trimmedName).joined(separator: ", "))")
            .accessibilityHint("Opens the items editor")
        }
    }

    private func itemPreviewRow(_ item: EditableItem) -> some View {
        HStack(spacing: Spacing.md) {
            Text(item.trimmedName)
                .lineLimit(1)
            if item.quantity > 1 {
                Text("×\(item.quantity)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: Spacing.md)
            if let price = item.price {
                Text(Currency.format(price, code: currencyCode, showDecimals: price.rounded() != price))
                    .monospacedDigit()
            }
        }
        .font(.tula(.subheadline))
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md - 2)
    }

    /// "Items ₹901 + tax ₹92" beside whether that matches the expense.
    private func itemsTallyRow(_ tally: ItemsTally) -> some View {
        let fmt = { (v: Double) in Currency.format(v, code: currencyCode, showDecimals: v.rounded() != v) }
        var parts = ["Items \(fmt(tally.items))"]
        if tally.tax > 0, tally.countsTax { parts.append("+ tax \(fmt(tally.tax))") }
        if tally.discount > 0, tally.countsDiscount { parts.append("− discount \(fmt(tally.discount))") }
        // Printed prices already after discount / with GST: say so instead of subtracting again.
        let included = [tally.discount > 0 && !tally.countsDiscount ? "discount" : nil,
                        tally.tax > 0 && !tally.countsTax ? "tax" : nil].compactMap { $0 }
        if !included.isEmpty { parts.append("· \(included.joined(separator: " & ")) in prices") }
        return HStack(spacing: Spacing.sm) {
            Text(parts.joined(separator: " "))
                .font(.tula(.footnote))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: Spacing.sm)
            if tally.expense > 0 { ItemsTallyBadge(tally: tally) }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md - 2)
    }

    /// Says how far the items are from the expense, with the one tap that closes the gap:
    /// an item for what's unlisted, or the total moved to what the items come to.
    private func itemsMismatchRow(_ tally: ItemsTally) -> some View {
        let fmt = { (v: Double) in Currency.format(v, code: currencyCode, showDecimals: v.rounded() != v) }
        let short = tally.gap > 0
        return HStack(spacing: Spacing.sm) {
            Text(short ? "\(fmt(tally.expected)) of \(fmt(tally.expense)) listed"
                       : "\(fmt(-tally.gap)) over \(fmt(tally.expense))")
                .font(.tula(.footnote, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: Spacing.sm)
            Button(short ? "Add \(fmt(tally.gap)) item" : "Set total to \(fmt(tally.expected))") {
                Haptics.tap()
                withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
                    if short {
                        items.append(EditableItem(name: "Other", price: tally.gap))
                    } else {
                        amount = tally.expected
                    }
                }
            }
            .font(.tula(.footnote, weight: .semibold))
            .buttonStyle(.borderless)
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md - 2)
        .background(
            UnevenRoundedRectangle(bottomLeadingRadius: CornerRadius.medium, bottomTrailingRadius: CornerRadius.medium,
                                   style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }

    private var taxDiscountRows: some View {
        VStack(spacing: 0) {
            if discount > 0 {
                detailRow(label: "Discount", icon: "minus.circle") {
                    HStack(spacing: 4) {
                        Text(Currency.symbol(for: currencyCode))
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                        TextField("0", value: $discount, format: .number)
                            .font(.tula(.subheadline, weight: .medium))
                            .foregroundStyle(.green)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.decimalPad)
                            .onChange(of: discount) { oldVal, newVal in
                                let delta = newVal - oldVal
                                amount = max(0, amount - delta)
                            }
                    }
                }
            }
            if discount > 0 && tax > 0 {
                Divider().padding(.leading, 48)
            }
            if tax > 0 {
                detailRow(label: "Tax", icon: "plus.circle") {
                    HStack(spacing: 4) {
                        Text(Currency.symbol(for: currencyCode))
                            .font(.tula(.subheadline))
                            .foregroundStyle(.secondary)
                        TextField("0", value: $tax, format: .number)
                            .font(.tula(.subheadline, weight: .medium))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.decimalPad)
                            .onChange(of: tax) { oldVal, newVal in
                                let delta = newVal - oldVal
                                amount = max(0, amount + delta)
                            }
                    }
                }
            }
        }
    }

    private func detailRow<Content: View>(
        label: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: icon)
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .frame(width: 22)
            Text(label)
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
            content()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md - 2)
    }

    // MARK: - Receipt
    //
    // Optional photo attachment for an expense. Two paths:
    //
    //   - **Empty state**: A single tappable card showing "Add receipt"
    //     with a camera glyph. Tapping opens a confirmation dialog
    //     offering camera vs photo library — both end up running the
    //     same Vision OCR pipeline.
    //
    //   - **Populated state**: Thumbnail of the photo + small ✨ glyph
    //     if any OCR pre-fill happened, plus a trash button to remove.
    //
    // **OCR triggers automatically** on photo addition. The amount and
    // merchant fields receive a small sparkle marker (in their detail row)
    // indicating "Tula filled this from the receipt — verify before save."

    private var showsMoneyBack: Bool { !splitModeActive && (amount > 0 || reimburse.isSet) }

    /// "Receipt" and "Money back" as rows of one card. An attached receipt keeps a card
    /// of its own above: it is a photo with actions, not a row.
    private var receiptSection: some View {
        VStack(spacing: Spacing.xl) {
            if let image = receiptImage {
                receiptThumbnailCard(image: image)
            }
            if receiptImage == nil || showsMoneyBack {
                Card(padding: 0, cornerRadius: CornerRadius.medium) {
                    VStack(spacing: 0) {
                        if receiptImage == nil { receiptEmptyRow }
                        if receiptImage == nil && showsMoneyBack { Divider().padding(.leading, 56) }
                        if showsMoneyBack {
                            ReimbursementRows(draft: $reimburse, amount: amount, paidFrom: selectedAccount?.id)
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            "Add receipt",
            isPresented: $showingReceiptSourcePicker,
            titleVisibility: .visible
        ) {
            Button("Take photo") { amountFocused = false; showingCamera = true }
            Button("Choose from library") { amountFocused = false; showingLibraryPicker = true }
            Button(canChoosePDF ? "Choose PDF" : "Choose PDF · Plus") {
                amountFocused = false
                if canChoosePDF { showingPDFImporter = true } else { showingPDFPaywall = true }
            }
            Button("Cancel", role: .cancel) { }
        }
        .fileImporter(isPresented: $showingPDFImporter, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result { openPDF(at: url) }
        }
        .paywallSheet(isPresented: $showingPDFPaywall, highlight: .plus)
        .alert(pdfNotice?.title ?? "", isPresented: Binding(
            get: { pdfNotice != nil },
            set: { if !$0 { pdfNotice = nil } }
        )) {
            Button("OK", role: .cancel) { pdfNotice = nil }
        } message: {
            Text(pdfNotice?.message ?? "")
        }
        .alert("This PDF is password protected", isPresented: $showingPDFPassword) {
            SecureField("Password", text: $pdfPassword)
            Button("Unlock") { unlockPDF() }
            Button("Cancel", role: .cancel) {
                lockedPDF = nil
                pdfPassword = ""
            }
        } message: {
            Text(pdfPasswordWrong
                 ? "That password didn't work. Try again."
                 : "Enter its password to read the bill. It's used once to open the file and isn't saved.")
        }
        .fullScreenCover(isPresented: $showingCamera) {
            ReceiptPicker(source: .camera) { pages in
                showingCamera = false
                acceptReceiptPages(pages)
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showingLibraryPicker) {
            ReceiptPicker(source: .library) { pages in
                showingLibraryPicker = false
                guard !pages.isEmpty else { return }
                Task {
                    // Scans arrive upright already; photos may be sideways.
                    let upright = await Task.detached(priority: .userInitiated) {
                        pages.map(ReceiptOrientation.upright)
                    }.value
                    acceptReceiptPages(upright)
                }
            }
        }
    }

    /// The receipt row while none is attached. Quiet by design: receipts are extra, not required.
    private var receiptEmptyRow: some View {
        Button {
            Haptics.tap()
            showingReceiptSourcePicker = true
        } label: {
            HStack(spacing: Spacing.md) {
                Image(systemName: "doc.text.viewfinder")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Receipt")
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(.primary)
                    Text(EntitlementsStore.shared.access(.scanCloud).isGranted
                         || EntitlementsStore.shared.access(.onDeviceScanFallback).isGranted
                         ? "Photo + auto-fill from text" : "Attach a photo of the receipt")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("Add")
                    .font(.tula(.subheadline))
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(Spacing.lg)
            .contentShape(Rectangle())
            .accessibilityHint("Opens camera or photo library to scan a receipt")
        }
        .buttonStyle(.plain)
    }

    @State private var showingFullReceipt = false

    private func receiptThumbnailCard(image: UIImage) -> some View {
        VStack(spacing: 0) {
            Button {
                showingFullReceipt = true
            } label: {
                // A fixed box the photo fills: a filled image reports its own
                // width, so a wide (sideways) receipt would widen the form.
                Color.black.opacity(0.04)
                    .frame(maxWidth: .infinity)
                    .frame(height: 240)
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("Receipt")
                            .font(.tula(.subheadline, weight: .medium))
                            .foregroundStyle(.primary)
                        if !ocrExtractedFields.isEmpty {
                            Image(systemName: "sparkles")
                                .font(.tula(.caption2, weight: .semibold))
                                .foregroundStyle(Color.tulaBrandFallback)
                        }
                    }
                    // While reading and on failure, the card at the top speaks; here only once it's dismissed.
                    if receiptOCRInFlight {
                        EmptyView()
                    } else if let errorMsg = scanErrorMessage, readFailureDismissed {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(errorMsg)
                                .font(.tula(.caption))
                                .foregroundStyle(.red)
                                .lineLimit(2)
                            if canRetryAIGate {
                                Button("Retry") {
                                        runReceiptOCR(on: image, forceCloudAI: true)
                                    }
                                    .font(.tula(.caption, weight: .semibold))
                                    .foregroundColor(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.tulaBrandFallback)
                                    .clipShape(RoundedRectangle(cornerRadius: 20))
                            }
                        }
                    } else if !ocrExtractedFields.isEmpty {
                        Text(ocrSummaryText)
                            .font(.tula(.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer()

                Button {
                    Haptics.tap()
                    runReceiptOCR(on: image)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(Color.tulaBrandFallback)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .disabled(receiptOCRInFlight)

                Button {
                    Haptics.tap()
                    showingReceiptSourcePicker = true
                } label: {
                    Image(systemName: "photo.badge.plus")
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(Color.tulaBrandFallback)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)

                Button {
                    Haptics.tap()
                    clearReceipt()
                    ocrExtractedFields.removeAll()
                } label: {
                    Image(systemName: "trash")
                        .font(.tula(.subheadline, weight: .medium))
                        .foregroundStyle(.red.opacity(0.8))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, Spacing.md)
            .padding(.vertical, Spacing.sm)

            if scanLockedForPlan {
                // Free: photo attached, not read. Offer Plus.
                Button {
                    Haptics.tap()
                    showingScanPaywall = true
                } label: {
                    HStack(spacing: Spacing.sm) {
                        Image(systemName: "doc.text.viewfinder")
                            .foregroundStyle(Color.tulaBrandFallback)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Scan with Plus")
                                .font(.tula(.subheadline, weight: .semibold))
                            Text("Photo attached. Plus reads the total, merchant and date for you.")
                                .font(.tula(.caption))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        LockedPlanPill(plan: .plus)
                    }
                    .padding(Spacing.md)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .paywallSheet(isPresented: $showingScanPaywall, highlight: .plus)
            }

            SensitiveDataNotice()
                .padding(.horizontal, Spacing.md)
                .padding(.bottom, Spacing.sm)

            // AI not configured hint — basic OCR still works, AI just enhances it
            if !scanLockedForPlan && !SmartExpenseParser.isReceiptAIAvailable && scanErrorMessage == nil && !receiptOCRInFlight && ocrExtractedFields.isEmpty {
                HStack(spacing: Spacing.sm) {
                    Image(systemName: "info.circle.fill")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                    Text("Basic on-device receipt reading. Tula AI reads receipts more accurately.")
                        .font(.tula(.caption))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, Spacing.md)
                .padding(.bottom, Spacing.sm)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(Color.tulaCardSurface)
        )
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
    }

    @State private var receiptSaved = false

    private func receiptFullScreenView(image: UIImage) -> some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            ZoomableReceiptView(image: image)
            // Top bar with gradient scrim for icon visibility on any background
            VStack {
                HStack {
                    Button {
                        Haptics.tap()
                        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                        receiptSaved = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            receiptSaved = false
                        }
                    } label: {
                        Image(systemName: receiptSaved ? "checkmark.circle.fill" : "square.and.arrow.down.fill")
                            .font(.tula(.title2))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                            .padding()
                            .contentTransition(.symbolEffect(.replace))
                    }
                    .contentShape(Rectangle())

                    Spacer()

                    Button {
                        showingFullReceipt = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.tula(.title))
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                            .padding()
                    }
                    .contentShape(Rectangle())
                }
                Spacer()
            }
            .background(
                LinearGradient(
                    colors: [.black.opacity(0.5), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 120)
                .ignoresSafeArea()
                .allowsHitTesting(false),
                alignment: .top
            )
        }
    }

    /// Short summary text describing what OCR pulled from the receipt.
    /// Shown under the "Receipt attached" label so the user sees what
    /// was filled.
    private var ocrSummaryText: String {
        var parts: [String] = []
        if ocrExtractedFields.contains(.amount) { parts.append("Amount") }
        if ocrExtractedFields.contains(.merchant) { parts.append("Merchant") }
        guard !parts.isEmpty else { return "Stored with this expense" }
        return "Filled: \(parts.joined(separator: " + "))"
    }

    // MARK: Receipt pages & duplicates

    private func acceptReceiptPages(_ pages: [UIImage], document: PDFReceiptText? = nil) {
        guard let combined = ReceiptPages.stitch(pages) else { return }
        Haptics.success()
        receiptImage = combined
        receiptDocument = document
        receiptPages = pages.count > 1 ? Array(pages.prefix(ReceiptPages.maxPages)) : []
        possibleDuplicateText = nil
        receiptFingerprint = pages.first.flatMap(ReceiptFingerprint.hash)
        if let fingerprint = receiptFingerprint, let match = savedExpense(matching: fingerprint) {
            // Ask before reading again: a re-scan costs a scan and usually
            // means a duplicate expense.
            duplicateReceiptReason = .samePhoto
            duplicateReceiptExpense = match
            return
        }
        guard EntitlementsStore.shared.access(.scanCloud).isGranted else {
            runReceiptOCR(on: combined)
            return
        }
        receiptOCRInFlight = true
        let checked = Array(pages.prefix(ReceiptPages.maxPages))
        let precheckToken = receiptReadToken
        Task {
            // A PDF is one document whose text is already known: no
            // several-receipts check on its rendered page, and no OCR.
            async let several = document == nil ? ReceiptCountCheck.looksLikeSeveral(checked) : false
            // Free on-device read, so a purchase already logged is caught
            // before a scan is spent on it — including a second paper for
            // the same payment (GST invoice plus its card slip), which the
            // photo fingerprint can't recognise.
            let local = if let document {
                await ReceiptStorage.parse(lines: document.lines)
            } else {
                await ReceiptStorage.parse(combined)
            }
            let isSeveral = await several
            // A newer photo replaced this one while the checks ran, or the read was cancelled.
            guard receiptImage === combined, precheckToken == receiptReadToken else { return }
            if isSeveral {
                receiptOCRInFlight = false
                severalReceiptsWarning = true
            } else if let amount = local.amount,
                      let match = likelyDuplicate(amount: amount, merchant: local.merchant,
                                                  around: local.date ?? date, requiresMerchant: true) {
                receiptOCRInFlight = false
                duplicateReceiptReason = .samePurchase
                duplicateReceiptExpense = match
            } else {
                runReceiptOCR(on: combined)
            }
        }
    }

    private func clearReceipt() {
        receiptImage = nil
        receiptDocument = nil
        receiptPages = []
        receiptFingerprint = nil
        possibleDuplicateText = nil
    }

    // MARK: PDF receipts

    /// Plus and Pro, like reading a receipt photo.
    private var canChoosePDF: Bool {
        EntitlementsStore.shared.access(.scanCloud).isGranted
    }

    private func openPDF(at url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let document = PDFDocument(data: data) else {
            pdfNotice = PDFNotice(title: "Couldn't open this PDF",
                                  message: "Try another file, or add a photo of the bill.")
            return
        }
        guard !document.isLocked else {
            lockedPDF = document
            pdfPassword = ""
            pdfPasswordWrong = false
            showingPDFPassword = true
            return
        }
        readPDF(document)
    }

    private func unlockPDF() {
        guard let document = lockedPDF else { return }
        let password = pdfPassword
        pdfPassword = ""
        if document.unlock(withPassword: password) {
            lockedPDF = nil
            readPDF(document)
            return
        }
        pdfPasswordWrong = true
        // The alert closes on any button; ask again once it has.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            if lockedPDF != nil { showingPDFPassword = true }
        }
    }

    /// Same rules as sharing a PDF: statements stop here and never reach
    /// AI; a text PDF is read as Markdown; an image-only one like a photo.
    private func readPDF(_ document: PDFDocument) {
        guard let first = document.page(at: 0) else { return }
        let page = PDFDocumentReader.render(first)
        switch PDFDocumentReader.read(document) {
        case .scanned:
            acceptReceiptPages([page])
        case .text(let markdown, let lines, _):
            if StatementDetector.looksLikeStatement(lines) {
                pdfNotice = PDFNotice(
                    title: "Statements aren't supported yet",
                    message: "This looks like a bank or card statement. Statement import is on its way in a future update. For now, choose a single bill or receipt."
                )
                return
            }
            acceptReceiptPages([page], document: PDFReceiptText(markdown: markdown, lines: lines))
        }
    }

    private func savedExpense(matching fingerprint: UInt64) -> Expense? {
        let editingID = existingExpense?.id
        for id in ReceiptFingerprintStore.matches(for: fingerprint) where id != editingID {
            var descriptor = FetchDescriptor<Expense>(predicate: #Predicate { $0.id == id })
            descriptor.fetchLimit = 1
            if let expense = try? context.fetch(descriptor).first { return expense }
        }
        return nil
    }

    enum DuplicateReceiptReason { case samePhoto, samePurchase }

    private var duplicateReceiptMessage: String {
        guard let expense = duplicateReceiptExpense else { return "" }
        let day = expense.date.formatted(date: .abbreviated, time: .omitted)
        let lead = duplicateReceiptReason == .samePhoto
            ? "This receipt looks like one you saved on \(day)"
            : "This looks like a purchase you already logged on \(day)"
        if PrivacyScope.make(in: context).isPrivate(expense) {
            return "\(lead). Scanning it may create a duplicate."
        }
        let place = expense.merchant.map { " at \($0)" } ?? ""
        return "\(lead): \(Currency.format(expense.amount, code: expense.account?.currencyCode ?? currencyCode))\(place). Scanning it may create a duplicate."
    }

    /// Hint shown after a receipt is read: same amount within a day of the
    /// form's date, merchant matching when both have one.
    private func duplicateBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                withAnimation(.snappy(duration: 0.2)) { possibleDuplicateText = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.tula(.caption, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss duplicate warning")
        }
        .padding(Spacing.md)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private func duplicateHint(amount: Double?, merchant: String?) -> String? {
        guard let amount, amount > 0,
              let match = likelyDuplicate(amount: amount, merchant: merchant, around: date, requiresMerchant: false)
        else { return nil }
        let place = match.merchant.map { " at \($0)" } ?? ""
        return "Possible duplicate: \(Currency.format(match.amount, code: match.account?.currencyCode ?? currencyCode))\(place) on \(match.date.formatted(date: .abbreviated, time: .omitted))"
    }

    /// A saved expense that looks like the same purchase: same amount,
    /// dated from a day before to a day after `anchor`.
    ///
    /// - Parameter requiresMerchant: Also require both to name a matching
    ///   merchant. Used where the match interrupts the user: amount alone
    ///   would stop a daily ₹40 tea every day.
    private func likelyDuplicate(amount: Double, merchant: String?, around anchor: Date, requiresMerchant: Bool) -> Expense? {
        guard amount > 0 else { return nil }
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: anchor)
        guard let from = calendar.date(byAdding: .day, value: -1, to: day),
              let to = calendar.date(byAdding: .day, value: 2, to: day) else { return nil }
        let descriptor = FetchDescriptor<Expense>(predicate: #Predicate { $0.date >= from && $0.date < to })
        guard let candidates = try? context.fetch(descriptor) else { return nil }
        let scope = PrivacyScope.make(in: context)
        let key = merchant.map(Self.merchantKey)
        let editingID = existingExpense?.id
        return candidates.first { candidate in
            guard candidate.id != editingID, !scope.isPrivate(candidate),
                  abs(candidate.amount - amount) < 0.5 else { return false }
            guard let key, !key.isEmpty, let other = candidate.merchant.map(Self.merchantKey), !other.isEmpty else {
                return !requiresMerchant
            }
            return key.contains(other) || other.contains(key)
        }
    }

    private static func merchantKey(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private func recordReceiptFingerprint(for expense: Expense) {
        guard let receiptFingerprint, expense.receiptImageData != nil else { return }
        ReceiptFingerprintStore.record(receiptFingerprint, expenseID: expense.id)
    }

    /// Trigger Vision OCR on the freshly attached image. Runs as a
    /// detached task so it doesn't block the UI. Results pre-fill the
    /// form's amount + merchant fields when present, and mark those
    /// fields as OCR-sourced for the ✨ indicator.
    ///
    /// **Doesn't overwrite user input**: if the user has already typed
    /// an amount or merchant before the OCR finishes, we don't clobber
    /// their data. Late OCR finishes that arrive after editing are
    /// silently ignored for those fields.
    private func runReceiptOCR(on image: UIImage, forceCloudAI: Bool = false) {
        // Free: the photo is attached and stored, but not read
        // (CONTRACT.md "Receipt photo attach (stored, not read)").
        let plans = EntitlementsStore.shared
        guard plans.access(.scanCloud).isGranted || plans.access(.onDeviceScanFallback).isGranted else {
            receiptOCRInFlight = false
            canRetryAIGate = false
            scanErrorMessage = nil
            scanLockedForPlan = true
            return
        }
        scanLockedForPlan = false
        // Cloud failures are reported, not papered over with an on-device
        // read: wrong amounts are worse than none.
        let allowOnDeviceFallback = false

        receiptOCRInFlight = true
        canRetryAIGate = false
        scanErrorMessage = nil
        receiptReadToken += 1
        let token = receiptReadToken
        receiptReadBaseDate = date
        readFailureDismissed = false
        readDonePill = nil
        receiptFilled = ReceiptFilled()
        let beforeAmount = amount
        let beforeMerchant = merchant
        let beforeDate = date

        let categoryEntries = activeCategories.map {
            CategoryEntry(name: $0.name, iconKey: $0.iconKey)
        }

        // Build the situational + DB context block BEFORE the detached
        // task so we can access the ModelContext on MainActor. Pass
        // the resulting string into the detached task — strings are
        // Sendable so the actor hop is safe.
        let contextBlock = FMContextBuilder.build(modelContext: context)

        let document = receiptDocument
        let isDirectImageMode = document == nil && SmartExpenseParser.hasCloudVision
        let extraPages = receiptPages
        #if DEBUG
        debugLog(SmartExpenseParser.routingDiagnostics(for: .receipt) + " directImage=\(isDirectImageMode)")
        #endif

        receiptReadTask = Task.detached(priority: .userInitiated) {
            let gateResult: ReceiptStorage.ReceiptLikelihoodResult?
            if isDirectImageMode && !forceCloudAI {
                gateResult = await ReceiptStorage.likelyExpenseDocument(from: image)
            } else {
                gateResult = nil
            }
            #if DEBUG
            if let gateResult {
                debugLog("[AIRouting] receipt gate shouldCallAI=\(gateResult.shouldCallAI) score=\(gateResult.score) reason=\(gateResult.reason) textLength=\(gateResult.rawTextLength) keywords=\(gateResult.keywordHits) money=\(gateResult.hasMoneyPattern)")
            }
            #endif

            // For cloud AI with direct image mode: send the photo straight
            // to the AI — no OCR needed. The AI reads the image itself.
            // For Apple FM: run OCR first, then send the text to FM.
            let initialRegex: ReceiptStorage.ParseResult?
            if let document {
                initialRegex = await ReceiptStorage.parse(lines: document.lines)
            } else if isDirectImageMode {
                initialRegex = nil
            } else {
                initialRegex = await ReceiptStorage.parse(image)
            }

            let smartIsAvailable = await MainActor.run { SmartExpenseParser.isReceiptAIAvailable }
            let smartResult: ReceiptSmartParseResult? = await withTaskGroup(of: ReceiptSmartParseResult?.self) { group in
                group.addTask {
                    guard smartIsAvailable else { return nil }

                    if let document {
                        return await SmartExpenseParser.parseReceiptDocument(
                            document.markdown,
                            categories: categoryEntries,
                            contextBlock: contextBlock
                        )
                    }

                    if isDirectImageMode {
                        if let gateResult, !gateResult.shouldCallAI {
                            return nil
                        }
                        // Several photos go as their pages; one long receipt is cut into pages.
                        let pageData = extraPages.count > 1
                            ? extraPages.compactMap { CloudAIParser.prepareImageForGemini($0) }
                            : ReceiptStrips.pages(for: image)
                        // The whole photo still goes too: a route that takes one image reads it.
                        guard let optimizedData = CloudAIParser.prepareImageForGemini(image) else { return nil }
                        return await SmartExpenseParser.parseReceiptImage(
                            optimizedData,
                            categories: categoryEntries,
                            contextBlock: contextBlock,
                            skipResize: true,
                            pages: pageData
                        )
                    }

                    guard let initialRegex else { return nil }
                    return await SmartExpenseParser.parseReceipt(
                        initialRegex.rawText,
                        categories: categoryEntries,
                        documentType: initialRegex.documentType,
                        contextBlock: contextBlock
                    )
                }
                group.addTask {
                    let timeout: Duration = isDirectImageMode || document != nil ? .seconds(30) : .seconds(6)
                    try? await Task.sleep(for: timeout)
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }

            // Paid plans: the cloud read failed (offline, quota, timeout),
            // so read the photo on device instead of giving up.
            let gateRejected = (gateResult.map { !$0.shouldCallAI } ?? false) && !forceCloudAI
            let fallBackOnDevice = isDirectImageMode && smartResult == nil
                && allowOnDeviceFallback && !gateRejected
            let regexResult: ReceiptStorage.ParseResult?
            if fallBackOnDevice {
                regexResult = await ReceiptStorage.parse(image)
            } else {
                regexResult = initialRegex
            }
            let directMode = isDirectImageMode && !fallBackOnDevice
            // On-device text recognition only ever supplements a cloud read;
            // on its own its amounts and merchants are too unreliable to fill.
            let fillRegex = smartResult == nil ? nil : regexResult

            await MainActor.run {
                // Cancelled, or a newer read started: this result is no longer wanted.
                guard token == receiptReadToken else { return }
                receiptOCRInFlight = false
                if let count = smartResult?.receiptCount, count > 1 {
                    receiptNotice = "Found \(count) receipts in this photo, but only one was read. Scan each receipt on its own so amounts don't get mixed up."
                }

                if directMode,
                   let gateResult,
                   !gateResult.shouldCallAI,
                   !forceCloudAI {
                    scanErrorMessage = "\(gateResult.reason) Tap Try Again if this is a receipt."
                    canRetryAIGate = true
                } else if smartResult == nil {
                    scanErrorMessage = CloudAIParser.lastParseError
                        ?? "Couldn't read this receipt. Enter details manually."
                    canRetryAIGate = false
                } else {
                    scanErrorMessage = nil
                    canRetryAIGate = false
                }

                // AMOUNT
                let mergedAmount: Double?
                if directMode {
                    mergedAmount = smartResult?.amount
                } else {
                    let isStructuredDoc = fillRegex?.documentType == .upi
                        || fillRegex?.documentType == .orderSummary
                    if isStructuredDoc, let rgx = fillRegex?.amount, rgx > 0 {
                        mergedAmount = rgx
                    } else {
                        mergedAmount = smartResult?.amount ?? fillRegex?.amount
                    }
                }
                if let parsedAmount = mergedAmount, parsedAmount > 0,
                   amount == beforeAmount, amount == 0 {
                    withAnimation(.snappy(duration: 0.25)) {
                        amount = parsedAmount
                        ocrExtractedFields.insert(.amount)
                        receiptFilled.amount = parsedAmount
                    }
                }

                let mergedMerchant: String?
                if directMode {
                    mergedMerchant = smartResult?.merchant
                } else {
                    let isStructuredDoc = fillRegex?.documentType == .upi
                        || fillRegex?.documentType == .orderSummary
                    if isStructuredDoc, let rgx = fillRegex?.merchant, !rgx.isEmpty {
                        mergedMerchant = rgx
                    } else {
                        mergedMerchant = smartResult?.merchant ?? fillRegex?.merchant
                    }
                }
                if let m = mergedMerchant, !m.isEmpty,
                   merchant == beforeMerchant, merchant.isEmpty {
                    withAnimation(.snappy(duration: 0.25)) {
                        merchant = m
                        ocrExtractedFields.insert(.merchant)
                        receiptFilled.merchant = m
                    }
                }

                // The AI's date and time, unless only the on-device read found the time for that day.
                // The on-device date counts even when the cloud read failed: dates are checked
                // (day first, not in the future, not years old), unlike its amounts and merchants.
                let foundDate = ReceiptDateParser.merge(
                    ai: ReceiptDateParser.fromFields(date: smartResult?.date, time: smartResult?.time),
                    ocr: directMode ? nil : regexResult?.dateTime
                )
                // Only while the form date is still the untouched default, so a date the user
                // picked during the read is kept.
                if let foundDate, date == beforeDate, Calendar.current.isDateInToday(date) {
                    // With a printed time, the receipt's time; without one, its day at the current
                    // time of day, so it sorts at the top of that day.
                    let finalDate = ReceiptDateParser.expenseDate(for: foundDate)
                    withAnimation(.snappy(duration: 0.25)) {
                        date = finalDate
                    }
                    receiptFilled.date = finalDate
                }

                // Receipt lines go to Items, not the note. Only while the user
                // hasn't entered items of their own.
                let receiptItems: [EditableItem]
                if let smart = smartResult, !smart.items.isEmpty {
                    receiptItems = smart.items.map {
                        EditableItem(name: $0.name, price: $0.price > 0 ? $0.price : nil, quantity: $0.quantity,
                                     placement: sortContext.place($0.name, suggestedCategory: $0.category, suggestedSubcategory: $0.subcategory))
                    }
                } else if !directMode, let lines = fillRegex?.items, !lines.isEmpty {
                    receiptItems = lines.map { EditableItem(name: $0.name, price: $0.price, quantity: 1) }
                } else {
                    receiptItems = []
                }
                if !receiptItems.isEmpty, items.isEmpty {
                    withAnimation(.snappy(duration: 0.25)) {
                        items = receiptItems
                    }
                }

                if let smart = smartResult {
                    if let t = smart.tax, t > 0 {
                        withAnimation(.snappy(duration: 0.25)) { tax = t }
                    }
                    if let d = smart.discount, d > 0 {
                        withAnimation(.snappy(duration: 0.25)) { discount = d }
                    }
                }

                // CATEGORY: resolution order matters.
                //   1. MerchantRule lookup against the merchant we just
                //      extracted — deterministic, uses user's learned
                //      mappings ("BPCL" → Transport from 50 prior saves).
                //   2. FM-suggested category from the smart parser.
                //   3. No change (user can pick manually).
                //
                // The MerchantRule check is the BIG win — if the user has
                // ever categorized this merchant before, we route deterministically
                // without involving FM. Faster, more consistent, and learns
                // from the user's actual behavior.
                //
                // **Two-pass name match for FM result**: first try exact
                // case-insensitive equality. If that fails, try substring
                // overlap in either direction ("Food" ↔ "Food & Drinks").
                // FM occasionally returns slight variants of the category
                // name despite the prompt asking for exact matches —
                // substring fallback recovers from that.
                if !categoryManuallySet {
                    // Phase 1: MerchantRule lookup. Use the merchant we
                    // just merged (FM-preferred, regex-fallback). We're
                    // already inside the outer `MainActor.run` block so
                    // direct call is fine — `context` is the @Environment
                    // ModelContext bound at line 11.
                    let merchantForLookup: String? = mergedMerchant
                    let ruleCategory: Category? = MerchantRuleResolver.category(
                        for: merchantForLookup,
                        in: context
                    )
                    if let ruleCategory {
                        withAnimation(.snappy(duration: 0.25)) {
                            selectedCategory = ruleCategory
                        }
                    } else if let categoryName = smartResult?.category,
                              let resolved = resolveCategory(named: categoryName) {
                        // Phase 2: FM suggestion fallback.
                        withAnimation(.snappy(duration: 0.25)) {
                            selectedCategory = resolved
                        }
                    }
                }

                // ACCOUNT: try to match a card/bank name from the receipt
                // to one of the user's accounts. Sources checked in order:
                //   1. FM-extracted paymentMode ("IndusInd Credit Card")
                //   2. Raw OCR text (catches "HDFC BANK" printed on receipt)
                // Only override if the user hasn't manually picked yet.
                if let matched = resolveAccountFromReceipt(
                    paymentMode: smartResult?.paymentMode,
                    cardLast4: smartResult?.cardLast4,
                    rawText: directMode ? nil : fillRegex?.rawText
                ) {
                    accountManuallySet = true
                    withAnimation(.snappy(duration: 0.25)) {
                        selectedAccount = matched
                    }
                }

                possibleDuplicateText = duplicateHint(
                    amount: amount > 0 ? amount : nil,
                    merchant: merchant.isEmpty ? nil : merchant
                )
                finishReceiptRead()
            }
        }
    }

    // MARK: Receipt reading status

    private static let readingCardID = "receiptReading"
    private static let itemsSectionID = "itemsSection"
    private static let receiptSectionID = "receiptSection"

    private var isReadingReceipt: Bool { receiptOCRInFlight && receiptImage != nil }

    private var showsReadingFailure: Bool {
        !receiptOCRInFlight && receiptImage != nil && scanErrorMessage != nil && !readFailureDismissed && !scanLockedForPlan
    }

    private var showsReadingCard: Bool {
        (isReadingReceipt && receiptReadStartedAt != nil) || showsReadingFailure
    }

    @ViewBuilder
    private var readingCard: some View {
        if let image = receiptImage {
            ReceiptReadingCard(
                image: image,
                startedAt: receiptReadStartedAt ?? .now,
                failure: receiptOCRInFlight ? nil : scanErrorMessage,
                onCancel: cancelReceiptRead,
                onRetry: { runReceiptOCR(on: image, forceCloudAI: canRetryAIGate) },
                onDismiss: { withAnimation(.snappy(duration: 0.25)) { readFailureDismissed = true } }
            )
        }
    }

    private var pinnedPillShown: Bool {
        (isReadingReceipt && !readCardVisible && receiptReadStartedAt != nil) || readDonePill != nil
    }

    @ViewBuilder
    private var pinnedReadingPill: some View {
        if isReadingReceipt, !readCardVisible, let startedAt = receiptReadStartedAt {
            ReceiptReadingPill(mode: .reading(startedAt: startedAt)) { formScrollRequest = Self.readingCardID }
                .transition(.move(edge: .top).combined(with: .opacity))
        } else if let mode = readDonePill {
            ReceiptReadingPill(mode: mode) {
                readDonePill = nil
                formScrollRequest = items.isEmpty ? Self.receiptSectionID : Self.itemsSectionID
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// "typed by you" while reading for a field the person filled; "from receipt" after, while the
    /// reader's value is still there.
    private func sourceCaption(reading typed: Bool, filled: Bool) -> String? {
        if isReadingReceipt { return typed ? "typed by you" : nil }
        return filled ? "from receipt" : nil
    }

    private func receiptReadingChanged(_ inFlight: Bool) {
        guard inFlight else {
            receiptReadStartedAt = nil
            return
        }
        guard receiptReadStartedAt == nil else { return }
        receiptReadStartedAt = .now
        receiptReadBaseDate = date
        // The photo is usually picked from the receipt section at the bottom: bring the card into view.
        readCardVisible = true
        formScrollRequest = Self.readingCardID
        AccessibilityNotification.Announcement("Reading receipt").post()
    }

    private func finishReceiptRead() {
        receiptReadTask = nil
        guard scanErrorMessage == nil else {
            AccessibilityNotification.Announcement("Couldn't read the receipt").post()
            return
        }
        Haptics.success()
        let count = items.count
        AccessibilityNotification.Announcement(count > 0 ? "Receipt read, \(count) items" : "Receipt read").post()
        guard !readCardVisible else { return }
        let mode = ReceiptReadingPill.Mode.done(items: count, total: amount > 0 ? Currency.format(amount, code: currencyCode) : nil)
        readDonePill = mode
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if readDonePill == mode { readDonePill = nil }
        }
    }

    /// Stops a slow read. The photo stays attached; nothing it would have filled changes.
    private func cancelReceiptRead() {
        receiptReadToken += 1
        receiptReadTask?.cancel()
        receiptReadTask = nil
        scanErrorMessage = nil
        withAnimation(.snappy(duration: 0.25)) { receiptOCRInFlight = false }
    }

    /// Resolve a category name (e.g. from FM output) to one of the
    /// user's active categories. Tries exact match first, then partial
    /// overlap. Returns nil when nothing reasonable matches.
    private func resolveCategory(named name: String) -> Category? {
        let target = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }

        // Pass 1: exact case-insensitive match
        if let exact = activeCategories.first(where: { $0.name.lowercased() == target }) {
            return exact
        }

        // Pass 2: substring overlap — either direction. Picks the
        // category whose name is contained in the FM output OR vice
        // versa. "Food" matches "Food & Drinks" and "Food" matches
        // "Foods". Sorted shortest-first so "Food" wins over "Food
        // & Drinks" when both match.
        let overlaps = activeCategories
            .filter { cat in
                let catLower = cat.name.lowercased()
                return target.contains(catLower) || catLower.contains(target)
            }
            .sorted { $0.name.count < $1.name.count }
        return overlaps.first
    }

    /// Match the receipt's card/bank info to one of the user's accounts.
    /// Strategies tried in priority order:
    /// 1. **Exact 4-digit match** — strongest signal, unambiguous.
    /// 2. **Partial digit suffix + card-name match** — when AI extracts
    ///    only 2-3 digits (e.g. "43"), combine with name matching for
    ///    a confident result. Requires BOTH signals to avoid false positives.
    /// 3. **Name-word match on paymentMode** — distinctive words from the
    ///    account name ("IndusInd", "HDFC") matched against the AI's
    ///    paymentMode string.
    /// 4. **Name-word match on raw OCR text** (FM mode only).
    private func resolveAccountFromReceipt(paymentMode: String?, cardLast4: String?, rawText: String?) -> Account? {
        // Strategy 1: direct last-4-digit match from Gemini.
        if let digits = cardLast4, digits.count == 4 {
            for account in activeAccounts {
                guard let acctDigits = account.last4Digits, acctDigits.count >= 2 else { continue }
                if acctDigits.suffix(4) == digits { return account }
            }
        }

        // Build a haystack from all text sources for name matching.
        var haystack = ""
        if let pm = paymentMode { haystack += " " + pm.lowercased() }
        if let raw = rawText { haystack += " " + raw.lowercased() }

        let generic: Set<String> = [
            "bank", "card", "credit", "debit", "cash", "wallet",
            "account", "savings", "current", "the", "my", "upi"
        ]

        // Strategy 2: partial digit suffix (2-3 digits) + name match.
        // When the AI only extracted 2-3 digits, we combine that with
        // card-name matching for confidence. "43" alone is ambiguous,
        // but "43" + "HDFC" in the payment mode is a strong match
        // against an account named "HDFC Bank" with last4 "8743".
        if let digits = cardLast4, digits.count >= 2, digits.count < 4, !haystack.isEmpty {
            for account in activeAccounts {
                guard let acctDigits = account.last4Digits, acctDigits.count >= 2 else { continue }
                // Check if the account's stored digits end with the
                // extracted digits (suffix match).
                guard acctDigits.hasSuffix(digits) else { continue }
                // Also require at least one distinctive name-word match
                // to avoid false positives from digit coincidence.
                let words = account.name
                    .lowercased()
                    .components(separatedBy: .alphanumerics.inverted)
                    .filter { $0.count >= 3 && !generic.contains($0) }
                let nameMatch = words.contains { haystack.contains($0) }
                if nameMatch { return account }
            }
        }

        // Strategy 3 & 4: name-word fuzzy match only.
        guard !haystack.isEmpty else { return nil }

        var bestAccount: Account?
        var bestScore = 0
        for account in activeAccounts {
            let words = account.name
                .lowercased()
                .components(separatedBy: .alphanumerics.inverted)
                .filter { $0.count >= 3 && !generic.contains($0) }
            var score = words.filter { haystack.contains($0) }.count
            // Boost accounts that have a digit suffix match even without
            // meeting the full Strategy 2 bar — a partial digit match
            // alongside a name match is a stronger signal than name alone.
            if let digits = cardLast4, digits.count >= 2,
               let acctDigits = account.last4Digits,
               acctDigits.hasSuffix(digits) {
                score += 2
            }
            if score > bestScore {
                bestScore = score
                bestAccount = account
            }
        }
        return bestAccount
    }

    /// The editor's rows as line items, in their order.
    /// Sorts the bill's items into categories, from the bill's category, the
    /// person's remembered choices and the keywords.
    private var sortContext: ItemSortContext {
        ItemSortContext(bill: selectedCategory, categories: queriedCategories, rules: itemRules)
    }

    /// The expense follows its items: while every item has a price and they
    /// added up before the edit, the amount moves by what the items changed by,
    /// keeping tax, discount and rounding as they were. With no amount yet, the
    /// items are the amount. Otherwise it stays as entered and the tally shows the gap.
    private func applyItemsTotal(previous: ItemsTally?) {
        let named = items.filter { !$0.trimmedName.isEmpty }
        guard !named.isEmpty, named.allSatisfy({ $0.price != nil }) else { return }
        let sum = named.compactMap(\.price).reduce(0, +)
        let next: Double
        if amount <= 0 {
            next = sum
        } else if let previous, previous.matches {
            next = ((amount + sum - previous.items) * 100).rounded() / 100
        } else {
            return
        }
        guard next > 0, next != amount else { return }
        withAnimation(.snappy(duration: 0.2)) { amount = next }
    }

    /// The items to save, each sorted; a choice the person made is remembered
    /// for the next time an item of that name turns up.
    private func savedItems() -> [LineItem] {
        let sorter = sortContext
        let rows = items.filter { !$0.trimmedName.isEmpty }
        let saved = LineItem.sequence(rows.map { ($0.trimmedName, $0.price, $0.quantity) })
        for (row, item) in zip(rows, saved) {
            let placement = sorter.resolve(row)
            item.categoryID = placement.categoryID
            item.subcategory = placement.subcategory
            if row.placedByUser {
                ItemRules.remember(row.trimmedName, category: sorter.category(of: placement)?.id,
                                   subcategory: placement.subcategory, in: context)
            }
        }
        return saved
    }

    // MARK: - Delete (edit mode only)

    private var deleteButton: some View {
        Button(role: .destructive) {
            Haptics.warning()
            showingDeleteConfirm = true
        } label: {
            HStack {
                Image(systemName: "trash")
                Text("Delete Expense").font(.tula(.subheadline, weight: .semibold))
            }
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity)
            .padding(.vertical, Spacing.md + 2)
            .background(
                RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                    .fill(Color.red.opacity(0.10))
            )
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
        // On the button itself: it used to hang off the empty receipt row, so an
        // expense with a receipt attached had nowhere to show it.
        .confirmationDialog("Delete this expense?",
                            isPresented: $showingDeleteConfirm,
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This action can't be undone.")
        }
    }

    // MARK: - Account Priority

    /// Account display order in the strip:
    /// 1. **Selected first** so the chosen pill is always at the leading edge.
    /// 2. **Most-recently-used next** — recency uses the latest date among
    ///    that account's expenses + incoming + outgoing transfers.
    /// 3. **`sortOrder` fallback** for accounts that have never been used.
    private var prioritizedAccounts: [Account] {
        let active = activeAccounts
        return active.sorted { lhs, rhs in
            if let selectedID = selectedAccount?.id {
                if lhs.id == selectedID && rhs.id != selectedID { return true }
                if rhs.id == selectedID && lhs.id != selectedID { return false }
            }
            let lDate = latestActivityDate(for: lhs)
            let rDate = latestActivityDate(for: rhs)
            switch (lDate, rDate) {
            case let (.some(a), .some(b)): return a > b
            case (.some, .none): return true
            case (.none, .some): return false
            case (.none, .none):
                return lhs.sortOrder < rhs.sortOrder
            }
        }
    }

    /// Latest activity date for an account — looks at expenses,
    /// incoming transfers, and outgoing transfers. Returns nil for
    /// accounts that have never been touched.
    private func latestActivityDate(for account: Account) -> Date? {
        let expenseLatest = account.expenses.map(\.date).max()
        let outgoingLatest = account.outgoingTransfers.map(\.date).max()
        let incomingLatest = account.incomingTransfers.map(\.date).max()
        return [expenseLatest, outgoingLatest, incomingLatest]
            .compactMap { $0 }
            .max()
    }

    /// The account with the most expenses — used as default for split rows.
    private var mostFrequentAccount: Account? {
        activeAccounts.max(by: { $0.expenses.count < $1.expenses.count })
    }

    // MARK: - Category Priority

    /// Sort categories with three tiers:
    /// 1. **"Other" always last** — fallback bucket, shouldn't displace real categories.
    /// 2. **Usage frequency (last 30 days), descending** — most-picked rises.
    /// 3. **Alphabetical** for ties.
    /// Uses per category over the last 30 days, counted once per
    /// presentation from the spending index (newest first, so the walk
    /// stops at the cutoff) instead of walking each category's expenses on
    /// every redraw.
    private static func recentCategoryUse() -> [UUID: Int] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: .now) ?? .now
        var counts: [UUID: Int] = [:]
        for record in SpendingIndex.shared.untrackedRecords {
            if record.date > .now { continue }
            guard record.date >= cutoff else { break }
            if let id = record.categoryID { counts[id, default: 0] += 1 }
        }
        return counts
    }

    private var prioritizedCategories: [Category] {
        let useCounts = categoryUseCounts
        return activeCategories.sorted { lhs, rhs in
            let lIsOther = lhs.name.localizedCaseInsensitiveCompare("Other") == .orderedSame
            let rIsOther = rhs.name.localizedCaseInsensitiveCompare("Other") == .orderedSame
            if lIsOther != rIsOther {
                return !lIsOther
            }
            let l = useCounts[lhs.id] ?? 0
            let r = useCounts[rhs.id] ?? 0
            if l != r { return l > r }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    // MARK: - Logic

    private func setupDefaults() {
        if isEditing { return }
        if selectedAccount == nil {
            if !lastUsedAccountID.isEmpty,
               let uuid = UUID(uuidString: lastUsedAccountID),
               let match = activeAccounts.first(where: { $0.id == uuid }) {
                selectedAccount = match
            } else {
                selectedAccount = activeAccounts.first
            }
        }
        // The time-of-day category default is applied with the suggestion
        // history in `loadSuggestionHistoryIfNeeded`.
    }

    /// Returns the user's most commonly used category for the current
    /// time-of-day bucket, based on recent expense history. Returns nil
    /// if no clear pattern exists (fewer than 3 data points).
    private func timeBasedDefaultCategory(recent: [ExpenseRecord]) -> Category? {
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: .now)
        let bucket: ClosedRange<Int>
        switch hour {
        case 5...9:   bucket = 5...9    // Morning
        case 10...13: bucket = 10...13  // Lunch
        case 14...17: bucket = 14...17  // Afternoon
        case 18...22: bucket = 18...22  // Evening/Dinner
        default:      return nil        // Late night — no default
        }
        let matching = recent.compactMap { record -> UUID? in
            guard let categoryID = record.categoryID,
                  bucket.contains(calendar.component(.hour, from: record.date)) else { return nil }
            return categoryID
        }
        guard matching.count >= 3 else { return nil }
        let counts = Dictionary(matching.map { ($0, 1) }, uniquingKeysWith: +)
        guard let top = counts.max(by: { $0.value < $1.value }),
              top.value >= 2,
              Double(top.value) / Double(matching.count) >= 0.3 else { return nil }
        return activeCategory(withID: top.key)
    }

    /// Live category prediction while the merchant is typed: merchant rule
    /// first (user rules before defaults), else the known merchant's
    /// most-used category. Shares the engine with the suggestion chips so
    /// typing a name and tapping its chip always pick the same category.
    private func applyMerchantRule(for input: String) {
        guard !categoryManuallySet else { return }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            selectedCategory = nil
            return
        }
        guard let category = activeCategory(
            withID: suggestionEngine.predictedCategoryID(forMerchant: trimmed)
        ) else { return }
        if selectedCategory?.id != category.id {
            withAnimation(AppAnimation.snappy) { selectedCategory = category }
        }
    }

    private func save() {
        // Split mode: create N independent expenses, one per split row.
        // Each row has its own category and account.
        if splitModeActive {
            guard splitIsValid else { return }
            let receiptData = receiptImage.flatMap { ReceiptStorage.compress($0) }

            for (i, row) in splitRows.enumerated() {
                guard let account = row.account else { continue }
                let expense = Expense(
                    amount: row.amount, date: date,
                    merchant: merchant.isEmpty ? nil : merchant,
                    note: note.isEmpty ? nil : note,
                    source: .manual,
                    category: row.category, account: account
                )
                expense.tax = nil
                expense.discount = nil
                // Attach receipt to first split only — avoids N copies of same blob.
                if i == 0 { expense.receiptImageData = receiptData }
                context.insert(expense)
                if i == 0 { recordReceiptFingerprint(for: expense) }
                UserLearningEngine.learn(
                    merchant: expense.merchant,
                    category: expense.category?.name,
                    amount: expense.amount,
                    hour: Calendar.current.component(.hour, from: expense.date)
                )
            }

            context.safeSave()
            if let first = splitRows.first?.account {
                lastUsedAccountID = first.id.uuidString
            }
            Haptics.success()
            dismiss()
            runAfterSaveWork()
            return
        }

        guard let account = selectedAccount, amount > 0 else { return }
        // Compress the receipt image if one was attached. Done here (not
        // on attach) because we don't want to spend CPU compressing
        // photos the user might still discard before saving. Returns nil
        // on encode failure or when no receipt was attached.
        let receiptData: Data? = receiptImage.flatMap { ReceiptStorage.compress($0) }
        var created: Expense?

        if let existingExpense {
            existingExpense.amount = amount
            existingExpense.date = date
            existingExpense.merchant = merchant.isEmpty ? nil : merchant
            existingExpense.note = note.isEmpty ? nil : note
            // A new category re-sorts the items, so they're saved again too.
            if items != originalItems || selectedCategory?.id != existingExpense.category?.id {
                for old in existingExpense.items { context.delete(old) }
                existingExpense.items = savedItems()
            }
            existingExpense.category = selectedCategory
            existingExpense.account = account
            existingExpense.tax = tax > 0 ? tax : nil
            existingExpense.discount = discount > 0 ? discount : nil
            if reimburse != ReimburseDraft(existingExpense) { reimburse.apply(to: existingExpense) }
            // Receipt: update stored data to match current state.
            // If the user attached a new photo, compress and store it.
            // If the user deleted the receipt (trash button sets
            // receiptImage = nil), clear the stored blob.
            if let receiptImage, receiptImage === originalReceiptImage {
                // Unchanged photo: keep the stored bytes.
            } else if receiptImage != nil {
                existingExpense.receiptImageData = receiptData
                recordReceiptFingerprint(for: existingExpense)
            } else {
                existingExpense.receiptImageData = nil
            }
        } else {
            let expense = Expense(
                amount: amount, date: date,
                merchant: merchant.isEmpty ? nil : merchant,
                note: note.isEmpty ? nil : note,
                source: .manual,
                category: selectedCategory, account: account
            )
            expense.tax = tax > 0 ? tax : nil
            expense.discount = discount > 0 ? discount : nil
            expense.receiptImageData = receiptData
            context.insert(expense)
            if reimburse.isSet { reimburse.apply(to: expense) }
            expense.items = savedItems()
            recordReceiptFingerprint(for: expense)
            created = expense
            UserLearningEngine.learn(
                merchant: expense.merchant,
                category: expense.category?.name,
                amount: expense.amount,
                hour: Calendar.current.component(.hour, from: expense.date)
            )
        }
        // Learn from the user's choice: if they typed a merchant AND picked
        // a category, remember that mapping so the next "icecream" or
        // "office mess" auto-picks the right category. Silent — the user
        // doesn't see anything happen, but the app gets smarter with use.
        learnMerchantCategory()
        learnMerchantCorrection()
        context.safeSave()
        lastUsedAccountID = account.id.uuidString
        Haptics.success()
        NotificationCenter.default.post(name: .tulaExpenseSaved, object: nil)
        // A new payment that looks like a policy or warranty: offer to remind before it ends.
        if let created { RenewalOfferCenter.shared.consider(created, context: context) }
        dismiss()
        runAfterSaveWork()
    }

    /// Housekeeping a save triggers — widget, daily reminder, budget
    /// threshold alerts — none of which the user is waiting to see. Runs
    /// once the sheet has closed, so saving feels instant.
    private func runAfterSaveWork() {
        let context = context
        let alertsEnabled = budgetAlertsEnabled
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            WidgetRefresh.refresh(using: context)
            NotificationManager.refreshDailyReminder(using: context)
            // Fires a notification if this save pushed an active budget past
            // the attention threshold or 100%. No-op when budget alerts are off.
            guard alertsEnabled else { return }
            let budgets = (try? context.fetch(FetchDescriptor<Budget>(
                predicate: #Predicate<Budget> { $0.isActive == true }
            ))) ?? []
            NotificationManager.evaluateBudgetThresholds(
                budgets: budgets,
                expenses: NotificationManager.expensesInBudgetWindows(budgets, context: context)
            )
        }
    }

    /// User-learning hook: upserts a user-defined MerchantRule when the
    /// expense has both a merchant string and a category. Filters out
    /// pollution (very short merchants, merchant equal to category name,
    /// purely numeric merchants).
    ///
    /// Upsert semantics:
    /// - If a user-defined rule exists for this merchant → update its category.
    /// - If only a default rule exists → leave defaults alone; create a
    ///   higher-priority user rule. The parser checks user rules first, so
    ///   the user's choice wins.
    /// - If no rule exists → create one.
    private func learnMerchantCategory() {
        let trimmed = merchant.trimmingCharacters(in: .whitespaces).lowercased()
        guard let category = selectedCategory,
              !trimmed.isEmpty,
              trimmed.count >= 3,
              // Avoid storing pure numbers ("100" → Food) which add no value.
              !trimmed.allSatisfy({ $0.isNumber || $0.isWhitespace }),
              // Avoid storing rules where merchant equals the category name —
              // these add no new information and could collide.
              trimmed != category.name.lowercased()
        else { return }

        // Look up existing user-defined rule for this exact pattern.
        let fetch = FetchDescriptor<MerchantRule>()
        let allRules = (try? context.fetch(fetch)) ?? []
        let existingUserRule = allRules.first {
            $0.isUserDefined && $0.pattern == trimmed
        }

        if let existing = existingUserRule {
            // Update the category if the user picked a different one this time.
            if existing.category?.id != category.id {
                existing.category = category
            }
        } else {
            // Brand new — insert a user-defined rule. Default rules with the
            // same pattern are left untouched; the parser sees user rules
            // first and they win.
            let rule = MerchantRule(pattern: trimmed,
                                    category: category,
                                    isUserDefined: true)
            context.insert(rule)
        }
    }

    /// Voice-correction learning hook: when the user edits the merchant
    /// name of a voice-sourced expense (source == .nlp or .smartParsed),
    /// store the original→corrected mapping in UserDefaults. These
    /// corrections feed back into:
    /// - `contextualStrings` on SFSpeechRecognitionRequest (Phase 1)
    /// - FM correction hints via FMContextBuilder (Phase 3)
    /// creating a virtuous cycle: correct once → never wrong again.
    private func learnMerchantCorrection() {
        guard let existing = existingExpense,
              existing.source == .nlp || existing.source == .smartParsed
        else { return }

        let originalMerchant = (existing.merchant ?? "").trimmingCharacters(in: .whitespaces)
        let newMerchant = merchant.trimmingCharacters(in: .whitespaces)

        // Only learn when the merchant actually changed and both values
        // are meaningful (non-empty, not purely numeric).
        guard !originalMerchant.isEmpty,
              !newMerchant.isEmpty,
              originalMerchant.lowercased() != newMerchant.lowercased(),
              !originalMerchant.allSatisfy({ $0.isNumber || $0.isWhitespace }),
              !newMerchant.allSatisfy({ $0.isNumber || $0.isWhitespace })
        else { return }

        UserLearningEngine.learnMerchantCorrection(
            raw: originalMerchant, corrected: newMerchant
        )
    }

    private func delete() {
        Haptics.success()
        deletePending = true
        dismiss()
    }

    private func finishPendingDelete() {
        guard deletePending, let existingExpense else { return }
        deletePending = false
        withAnimation {
            context.delete(existingExpense)
            context.safeSave()
        }
        WidgetRefresh.refresh(using: context)
        NotificationManager.refreshDailyReminder(using: context)
    }
}

// MARK: - Zoomable receipt viewer

/// A UIScrollView-backed image viewer with pinch-to-zoom, pan, and
/// double-tap-to-zoom. Used by AddExpenseView's full-screen receipt cover.
private struct ZoomableReceiptView: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.minimumZoomScale = 1.0
        scroll.maximumZoomScale = 6.0
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.backgroundColor = .black
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delegate = context.coordinator
        scroll.bouncesZoom = true

        let imageView = UIImageView(image: image)
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        scroll.addSubview(imageView)
        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scroll

        // Double-tap: zoom in 3× at tap point, or reset if already zoomed.
        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(doubleTap)

        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        guard let imageView = context.coordinator.imageView else { return }
        DispatchQueue.main.async {
            let size = scroll.bounds.size
            guard size.width > 0, size.height > 0 else { return }
            let img = image.size
            let scale = min(size.width / img.width, size.height / img.height)
            let w = img.width * scale
            let h = img.height * scale
            imageView.frame = CGRect(
                x: (size.width - w) / 2,
                y: (size.height - h) / 2,
                width: w, height: h
            )
            scroll.contentSize = size
            scroll.zoomScale = 1.0
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var imageView: UIImageView?
        weak var scrollView: UIScrollView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

        // Keep the image centered while zooming.
        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            guard let iv = imageView else { return }
            let bounds = scrollView.bounds.size
            var frame = iv.frame
            frame.origin.x = frame.size.width < bounds.width
                ? (bounds.width - frame.size.width) / 2 : 0
            frame.origin.y = frame.size.height < bounds.height
                ? (bounds.height - frame.size.height) / 2 : 0
            iv.frame = frame
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scroll = scrollView else { return }
            if scroll.zoomScale > 1.0 {
                scroll.setZoomScale(1.0, animated: true)
            } else {
                let point = gesture.location(in: imageView)
                let zoomRect = CGRect(
                    x: point.x - 40, y: point.y - 40,
                    width: 80, height: 80
                )
                scroll.zoom(to: zoomRect, animated: true)
            }
        }
    }
}

// MARK: - Account Pill (used in this view)

struct AccountPill: View {
    let account: Account
    let isSelected: Bool

    private var color: Color { Color(hex: account.colorHex) }

    private var outlinedIconKey: String {
        account.iconKey.replacingOccurrences(of: ".fill", with: "")
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isSelected ? account.iconKey : outlinedIconKey)
                .font(.tula(.subheadline, weight: .medium))
            Text(account.name)
                .font(.tula(.subheadline, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, 10)
        .foregroundStyle(isSelected ? .white : .secondary)
        .background(
            Capsule().fill(isSelected ? color : Color.tulaCardSurface)
        )
        .shadow(color: isSelected ? color.opacity(0.3) : .clear, radius: 6, y: 2)
        .scaleEffect(isSelected ? 1.03 : 1.0)
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel("\(account.name) account")
    }
}

// MARK: - Account Chip (used by TransferFormView)
// Kept for backward compatibility — TransferFormView relies on this name.

struct AccountChip: View {
    let account: Account
    let isSelected: Bool

    private var color: Color { Color(hex: account.colorHex) }

    private var outlinedIconKey: String {
        account.iconKey.replacingOccurrences(of: ".fill", with: "")
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: isSelected ? account.iconKey : outlinedIconKey)
                .font(.tula(.subheadline, weight: .medium))
            Text(account.name)
                .font(.tula(.subheadline, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, 12)
        .foregroundStyle(isSelected ? .white : .secondary)
        .background(
            Capsule().fill(isSelected ? color : Color.tulaCardSurface)
        )
        .shadow(color: isSelected ? color.opacity(0.3) : .clear, radius: 6, x: 0, y: 2)
        .scaleEffect(isSelected ? 1.04 : 1.0)
        .animation(AppAnimation.bouncy, value: isSelected)
    }
}

// MARK: - Category Grid Item

struct CategoryGridItem: View {
    let category: Category
    let isSelected: Bool

    private var color: Color { Color(hex: category.colorHex) }

    var body: some View {
        VStack(spacing: Spacing.xs) {
            ZStack {
                Circle()
                    .fill(isSelected ? color : color.opacity(0.15))
                    .frame(width: 50, height: 50)
                Image(systemName: category.iconKey)
                    .font(.tula(.title3, weight: .medium))
                    .foregroundStyle(isSelected ? .white : color)
                    .symbolEffect(.bounce, value: isSelected)
            }
            .shadow(color: isSelected ? color.opacity(0.4) : .clear, radius: 8, y: 3)

            Text(category.name)
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
                .fill(isSelected ? color.opacity(0.08) : Color.clear)
        )
        .scaleEffect(isSelected ? 1.08 : 1.0)
        .animation(AppAnimation.bouncy, value: isSelected)
        .contentShape(Rectangle())
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel("\(category.name) category")
    }
}

/// A receipt PDF's text layer, read on device.
nonisolated struct PDFReceiptText: Sendable {
    let markdown: String
    let lines: [String]
}

struct PDFNotice: Equatable {
    let title: String
    let message: String
}
