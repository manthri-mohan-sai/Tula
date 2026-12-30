import SwiftUI
import UIKit

/// Root view shown inside the Tula share extension. Compact, branded,
/// Apple-quality preview of a parsed expense before the user commits it.
///
/// **Design principles**:
/// - Hero amount dominates — it's the irreducible truth of the expense
/// - Brand accent for active/AI states, system gray for everything else
/// - ✨ sparkle = AI contributed; no sparkle = pure regex/OCR
/// - Category visualization via icon + color, not just text
/// - Primary action (Add) is the hero button; cancel demotes to text link
/// - Loading state has personality — animated text, not just a spinner
struct ShareRootView: View {
    @ObservedObject var session: ShareSession

    /// Theme + currency resolved once from the App Group. Theme.swift /
    /// SharedAppearance.swift aren't compiled into the TulaShare target,
    /// so a tiny private lookup (`ShareBrand`) mirrors the preset table.
    private let brand = ShareBrand.current.color
    private let onBrand = ShareBrand.onBrand
    @State private var currencyCode: String = WidgetStorage.read().currencyCode

    // Hero amount editing
    @State private var editingAmount = false
    @State private var amountText = ""
    @FocusState private var amountFocused: Bool

    // Locked PDF
    @State private var pdfPassword = ""
    @FocusState private var passwordFocused: Bool

    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = 52
    @ScaledMetric(relativeTo: .largeTitle) private var savedGlyphSize: CGFloat = 64
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(brand)
        .onChange(of: session.phase) { _, newPhase in
            announce(phase: newPhase)
        }
    }

    // MARK: - Header

    /// Compact branded header. Cancel left, "Tula" wordmark + sparkle center,
    /// invisible spacer right for symmetry. The wordmark gives brand
    /// presence without requiring an icon asset bundled in the extension.
    private var headerBar: some View {
        HStack {
            Button {
                session.cancel()
            } label: {
                Text("Cancel")
                    .font(.subheadline)
                    .foregroundStyle(brand)
                    .frame(width: 64, height: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(brand)
                    .accessibilityHidden(true)
                Text("Tula")
                    .font(.subheadline.weight(.semibold))
            }
            .accessibilityAddTraits(.isHeader)
            Spacer()
            Color.clear.frame(width: 64, height: 44)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    // MARK: - Content router

    @ViewBuilder
    private var content: some View {
        switch session.phase {
        case .loading, .parsing:
            loadingView
        case .preview:
            previewView
        case .expenses:
            if let review = session.review {
                SharedExpensesView(review: review, brand: brand, onBrand: onBrand, currencyCode: currencyCode,
                                   onSave: { session.saveReviewed() }, onCancel: { session.cancel() })
            }
        case .saving:
            savingView
        case .saved:
            savedView
        case .failed(let reason):
            failedView(reason: reason)
        case .needsPassword(let wrongAttempt):
            passwordView(wrongAttempt: wrongAttempt)
        case .notice(let title, let message):
            noticeView(title: title, message: message)
        }
    }

    // MARK: - Loading

    /// Animated loading state. Branded breathing-dots animation plus
    /// phase-aware status text. Avoids the dull system spinner since
    /// this is the visible moment where Tula's AI is "thinking" and
    /// the user is judging trust.
    private var loadingView: some View {
        VStack(spacing: 28) {
            ReceiptScanAnimation(color: brand)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(loadingText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: loadingText)
                    .id(loadingText)
                BreathingDotsView(color: brand)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var loadingText: String {
        if !session.parsingStatus.isEmpty {
            return session.parsingStatus
        }
        switch session.phase {
        case .loading: return "Reading what you shared…"
        case .parsing: return "Understanding the receipt…"
        default: return ""
        }
    }

    // MARK: - Preview

    /// Hero amount + metadata + optional receipt + actions. Sized to
    /// fit a standard share-sheet height (~620pt on iPhone 15) without
    /// scroll in the common case. Long item lists fall back to scroll.
    private var previewView: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 16) {
                    hero
                    if let warning = session.parseWarning {
                        warningBanner(warning)
                    }
                    primaryCard
                    itemsSection
                    secondaryCard
                    if case .image(let image) = session.content {
                        receiptPreview(image)
                    } else if case .pdf(.some(let image), _) = session.content {
                        receiptPreview(image)
                    }
                    Label(SensitiveDataCopy.message, systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(KeyboardDismissOnTap(isKept: { _ in false }))
            actionBar
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                if amountFocused {
                    Spacer()
                    Button("Done") { amountFocused = false }
                }
            }
        }
    }

    /// Soft warning banner shown when the parse confidence is medium
    /// or low. Color: amber (matches Tula brand) but at low saturation —
    /// not alarming, just attention-getting. Icon: exclamation-tinted-
    /// triangle. Text comes from `ParseResult.confidenceReason` so the
    /// user knows specifically what looked off.
    ///
    /// We deliberately don't BLOCK saving here — the user might know
    /// the parsed values are correct even when our heuristics are
    /// uncertain. The banner is a heads-up, not a gate.
    private func warningBanner(_ text: String) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "info.circle.fill")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Heads Up")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            if session.canRetryAIGate {
                Button {
                    session.retryAIGateBypass()
                } label: {
                    Text("Try Again")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(brand)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .background(brand.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
    }

    /// Hero amount block. Big rounded numerals (scaled with Dynamic Type)
    /// that double as the amount editor: tap → inline decimal field. ✨
    /// glyph appears when the smart parser contributed.
    private var hero: some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                ZStack {
                    // Always-present field keeps a single identity so focus
                    // survives the display/edit swap.
                    TextField("0", text: $amountText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.center)
                        .font(.system(size: fittedHeroSize, weight: .bold, design: .rounded))
                        // Whole digits, a separator and two decimals; the
                        // value itself is checked again on commit.
                        .onChange(of: amountText) { _, newValue in
                            let limit = AmountLimits.maxWholeDigits + 3
                            if newValue.count > limit { amountText = String(newValue.prefix(limit)) }
                        }
                        .foregroundStyle(.primary)
                        .focused($amountFocused)
                        // A TextField is horizontally greedy; while hidden it
                        // must not widen the row, or the ✨ glyph is pushed to
                        // the trailing edge instead of hugging the amount.
                        .fixedSize(horizontal: !editingAmount, vertical: false)
                        .opacity(editingAmount ? 1 : 0)
                        .onSubmit(commitAmount)
                        .onChange(of: amountFocused) { _, focused in
                            if focused {
                                amountText = session.amount > 0 ? editableAmountString(session.amount) : ""
                                editingAmount = true
                            } else {
                                commitAmount()
                            }
                        }
                        .accessibilityLabel("Amount")
                        .accessibilityValue(session.amount > 0 ? amountString : "not read")
                        .accessibilityHint("Double tap to edit")

                    if !editingAmount {
                        Text(amountString)
                            .font(.system(size: fittedHeroSize, weight: .bold, design: .rounded))
                            .foregroundStyle(session.amount > 0 ? .primary : .secondary)
                            .monospacedDigit()
                            .contentTransition(.numericText(value: session.amount))
                            .animation(reduceMotion ? nil : .snappy(duration: 0.35), value: session.amount)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    guard !editingAmount else { return }
                    amountFocused = true
                }
                if session.usedSmartParser {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(brand)
                        .accessibilityLabel("Filled by AI")
                }
            }
            if session.amount == 0 && !editingAmount {
                Text("Couldn't read an amount — tap to enter it")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !session.merchant.isEmpty {
                Text(session.merchant)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    /// Metadata card. Icon + label + value rows with dividers.
    /// Category row uses its actual category icon (mapped from name)
    /// for at-a-glance recognition.
    @State private var showAllItems = false

    private var primaryCard: some View {
        VStack(spacing: 0) {
            editableRow(
                icon: "storefront",
                label: "Merchant",
                placeholder: "Add merchant",
                text: $session.merchant,
                disableAutocorrect: true
            )
            Divider().padding(.leading, 52)
            categoryPickerRow
            Divider().padding(.leading, 52)
            accountPickerRow
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
    }

    private var secondaryCard: some View {
        VStack(spacing: 0) {
            editableRow(
                icon: "note.text",
                label: "Note",
                placeholder: "Add note",
                text: $session.note
            )
            Divider().padding(.leading, 52)
            metadataRow(
                icon: "calendar",
                label: "Date",
                value: dateString
            )
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
    }

    @State private var showingItemsEditor = false
    @State private var itemSortContext: ItemSortContext = .empty

    /// The receipt's items, editable in the same sheet as the app's
    /// Add Expense; an "Add items" row when there are none.
    private var itemsSection: some View {
        Group {
            if session.items.isEmpty {
                Button {
                    openItemsEditor()
                } label: {
                    Label("Add items", systemImage: "plus")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(brand)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(brand.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        )
                }
                .buttonStyle(.plain)
            } else {
                itemsCard
            }
        }
        .sheet(isPresented: $showingItemsEditor) {
            ItemsEditorSheet(
                initial: session.items.map(editableItem),
                amount: session.amount,
                tax: session.tax,
                discount: session.discount,
                sortContext: itemSortContext,
                onDone: { rows in
                let kept = rows.filter { !$0.trimmedName.isEmpty }
                for row in kept where row.placedByUser {
                    // Stored with the item's own category, so a later change of the bill's doesn't move it.
                    let category = itemSortContext.category(of: row.placement)?.id
                    session.itemChoices[ItemTaxonomy.key(row.trimmedName)] = ItemPlacement(categoryID: category, subcategory: row.placement.subcategory)
                }
                let previous = Dictionary(session.items.map { (ItemTaxonomy.key($0.name), $0) }, uniquingKeysWith: { first, _ in first })
                session.items = kept.map { row in
                    let was = previous[ItemTaxonomy.key(row.trimmedName)]
                    return ReceiptLineItem(name: row.trimmedName, price: row.price ?? 0, quantity: row.quantity,
                                           category: was?.category, subcategory: was?.subcategory)
                }
            },
                onNewSubcategory: { categoryID, name in session.addSubcategory(name, to: categoryID) }
            )
        }
    }

    private func openItemsEditor() {
        itemSortContext = session.itemSortContext()
        showingItemsEditor = true
    }

    /// A share-sheet item for the editor, placed as it would be saved.
    private func editableItem(_ line: ReceiptLineItem) -> EditableItem {
        var item = EditableItem(name: line.name, price: line.price > 0 ? line.price : nil, quantity: line.quantity)
        if let chosen = session.itemChoices[ItemTaxonomy.key(line.name)] {
            let category = chosen.categoryID.flatMap { id in itemSortContext.categories.first { $0.id == id } }
            item.placement = itemSortContext.placement(category: category, subcategory: chosen.subcategory)
            item.placedByUser = true
        } else {
            item.placement = itemSortContext.place(line.name, suggestedCategory: line.category, suggestedSubcategory: line.subcategory)
        }
        return item
    }

    private var itemsCard: some View {
        let visibleItems = showAllItems ? session.items : Array(session.items.prefix(4))
        let hasMore = session.items.count > 4
        let hasBreakdown = session.discount > 0 || session.tax > 0

        return VStack(spacing: 0) {
            HStack {
                HStack {
                    Text("Items")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Text("\(session.items.count)")
                        .font(.footnote.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("^[\(session.items.count) item](inflect: true)")
                .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Edit") { openItemsEditor() }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(brand)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)

            ForEach(Array(visibleItems.enumerated()), id: \.offset) { index, item in
                if index > 0 {
                    Divider().padding(.leading, 16)
                }
                HStack(spacing: 8) {
                    Text(item.name)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if item.quantity > 1 {
                        Text("×\(item.quantity)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(brand)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule().fill(brand.opacity(0.12))
                            )
                            .accessibilityLabel("quantity \(item.quantity)")
                    }
                    Spacer()
                    Text(formatPrice(item.price))
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }

            if hasMore {
                Divider().padding(.leading, 16)
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        showAllItems.toggle()
                    }
                } label: {
                    HStack {
                        // Separate `Text`s: a ternary of literals types as `String`,
                        // which shows the inflection markup verbatim.
                        (showAllItems ? Text("Show less") : Text("^[\(session.items.count - 4) more item](inflect: true)"))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(brand)
                        Spacer()
                        Image(systemName: showAllItems ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(brand)
                    }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 44)
                }
            }

            if hasBreakdown {
                Divider()
                VStack(spacing: 6) {
                    if session.discount > 0 {
                        summaryRow(label: "Discount", value: "−\(formatPrice(session.discount))", color: .secondary)
                    }
                    if session.tax > 0 {
                        summaryRow(label: "Tax", value: formatPrice(session.tax), color: .secondary)
                    }
                    summaryRow(
                        label: "Total",
                        value: formatPrice(session.amount),
                        color: .primary,
                        bold: true
                    )
                }
                .padding(.vertical, 10)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
    }

    private func summaryRow(label: String, value: String, color: Color, bold: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(bold ? .subheadline.weight(.semibold) : .footnote)
                .foregroundStyle(bold ? .primary : .secondary)
            Spacer()
            Text(value)
                .font(bold ? .subheadline.weight(.semibold).monospacedDigit() : .footnote.monospacedDigit())
                .foregroundStyle(color)
        }
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }

    private func formatPrice(_ value: Double) -> String {
        Currency.format(value, code: currencyCode)
    }

    private var categoryPickerRow: some View {
        let icon = categoryIcon(for: session.categoryName)
        return Menu {
            ForEach(session.availableCategories, id: \.self) { name in
                Button {
                    session.categoryName = name
                } label: {
                    HStack {
                        Text(name)
                        if session.categoryName == name {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .accessibilityAddTraits(session.categoryName == name ? .isSelected : [])
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                Text("Category")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Spacer()
                HStack(spacing: 4) {
                    Text(session.categoryName ?? "Select")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
        }
        .tint(.primary)
        .accessibilityLabel("Category, \(session.categoryName ?? "not set")")
        .accessibilityHint("Double tap to change")
    }

    private var accountPickerRow: some View {
        Menu {
            ForEach(session.availableAccounts, id: \.id) { account in
                Button {
                    session.selectedAccountID = account.id
                } label: {
                    HStack {
                        Text(account.name)
                        if session.selectedAccountID == account.id {
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .accessibilityAddTraits(session.selectedAccountID == account.id ? .isSelected : [])
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "creditcard")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                Text("Account")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                Spacer()
                HStack(spacing: 4) {
                    Text(session.selectedAccountName ?? "No account")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 44)
        }
        .tint(.primary)
        .accessibilityLabel("Account, \(session.selectedAccountName ?? "none")")
        .accessibilityHint("Double tap to change")
    }

    /// Map a category name to an outlined icon for the row.
    /// Best-effort visual matching against common labels. The actual
    /// category object gets resolved against SwiftData at save time
    /// (see ShareSession.performSave), so this is purely cosmetic.
    private func categoryIcon(for name: String?) -> String {
        guard let raw = name?.lowercased() else { return "tag" }
        switch true {
        case raw.contains("food") || raw.contains("dining") || raw.contains("restaurant"):
            return "fork.knife"
        case raw.contains("grocer"):
            return "basket"
        case raw.contains("transport") || raw.contains("travel") || raw.contains("taxi"):
            return "car"
        case raw.contains("fuel"):
            return "fuelpump"
        case raw.contains("health") || raw.contains("medical") || raw.contains("pharma"):
            return "cross.case"
        case raw.contains("shop"):
            return "bag"
        case raw.contains("entertain"):
            return "tv"
        case raw.contains("util") || raw.contains("bill"):
            return "bolt"
        case raw.contains("home") || raw.contains("rent"):
            return "house"
        case raw.contains("educ"):
            return "book"
        case raw.contains("personal") || raw.contains("care"):
            return "scissors"
        default:
            return "tag"
        }
    }

    /// Icon + label + trailing TextField. Switches to a vertical layout at
    /// accessibility text sizes so the field keeps its full width.
    private func editableRow(icon: String, label: String, placeholder: String,
                             text: Binding<String>, disableAutocorrect: Bool = false) -> some View {
        let isAX = dynamicTypeSize.isAccessibilitySize
        let layout = isAX
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
            }
            if !isAX { Spacer() }
            TextField(placeholder, text: text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .multilineTextAlignment(isAX ? .leading : .trailing)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled(disableAutocorrect)
                .submitLabel(.done)
                .accessibilityLabel(label)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 44)
    }

    private func metadataRow(icon: String, label: String, value: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
            Text(value ?? "—")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(value ?? "not set")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    /// Receipt photo preview with paperclip caption confirming it'll
    /// be attached on save. Subtle shadow gives a polaroid-like feel.
    /// Capped at 200pt height so portrait receipts don't dominate.
    @State private var showingReceiptFullscreen = false

    @ViewBuilder
    private func receiptPreview(_ image: UIImage) -> some View {
        if session.attachPhoto {
            attachedPreview(image)
        } else {
            // Detached: the photo was only read. One tap keeps it after all.
            HStack(spacing: 10) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .opacity(0.6)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Photo won't be saved").font(.subheadline.weight(.medium))
                    Text(session.isPaymentScreenshot ? "Payment screenshots are read, not kept." : "Only the details are saved.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(session.isPaymentScreenshot ? "Attach" : "Undo") {
                    withAnimation(.snappy) { session.attachPhoto = true }
                }
                .font(.subheadline.weight(.semibold))
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemBackground)))
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Attach photo") { session.attachPhoto = true }
        }
    }

    private func attachedPreview(_ image: UIImage) -> some View {
        VStack(spacing: 6) {
            Button {
                showingReceiptFullscreen = true
            } label: {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .frame(maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Receipt photo")
            .accessibilityHint("Double tap to view full screen")
            .overlay(alignment: .topTrailing) {
                Button {
                    withAnimation(.snappy) { session.attachPhoto = false }
                } label: {
                    Image(systemName: "trash.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .black.opacity(0.45))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Don't save photo")
            }
            HStack(spacing: 4) {
                Image(systemName: "paperclip")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text("Receipt will be saved")
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(.secondary)
        }
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .fullScreenCover(isPresented: $showingReceiptFullscreen) {
            ZStack(alignment: .topTrailing) {
                Color.black.ignoresSafeArea()
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .ignoresSafeArea()
                    .accessibilityLabel("Receipt photo, full screen")
                Button {
                    showingReceiptFullscreen = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .white.opacity(0.3))
                        .frame(minWidth: 44, minHeight: 44)
                        .padding(8)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Close")
            }
        }
    }

    /// Asymmetric action bar — hero Add button + smaller text Cancel.
    /// Glow shadow on Add when enabled (brand, subtle) gives it the
    /// "this is the action you want" weight. Cancel is text-only so it
    /// doesn't compete visually, but still a 44pt target.
    private var actionBar: some View {
        VStack(spacing: 4) {
            Button {
                if editingAmount { amountFocused = false }
                session.save()
            } label: {
                Text("Add Expense")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(session.amount > 0 ? onBrand : .secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .frame(minHeight: 50)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(session.amount > 0 ? brand : Color(.tertiarySystemFill))
                    )
            }
            .disabled(session.amount == 0)
            .accessibilityHint(session.amount == 0 ? "Enter an amount first" : "Saves this expense to Tula")

            Button {
                session.cancel()
            } label: {
                Text("Cancel")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .padding(.top, 8)
        .background(
            LinearGradient(
                stops: [
                    .init(color: Color(.systemBackground).opacity(0), location: 0),
                    .init(color: Color(.systemBackground), location: 0.35)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    // MARK: - Saving / Saved

    private var savingView: some View {
        VStack(spacing: 20) {
            BreathingDotsView(color: brand)
                .accessibilityHidden(true)
            Text("Saving to Tula…")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 60)
    }

    /// Brand checkmark with bounce + glow, "Logged in Tula" confirmation,
    /// amount echo. The session auto-dismisses shortly after.
    private var savedView: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: savedGlyphSize))
                .foregroundStyle(brand)
                .symbolEffect(.bounce, value: reduceMotion ? false : session.phase == .saved)
                .shadow(color: brand.opacity(0.3), radius: 12, y: 4)
                .accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("Logged in Tula")
                    .font(.title3.weight(.semibold))
                if session.amount > 0 {
                    Text(amountString)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 40)
    }

    // MARK: - Failed

    /// Locked PDFs (most bank statements and some e-bills). The password
    /// unlocks this copy in memory only and is never stored.
    private func passwordView(wrongAttempt: Bool) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.doc.fill")
                .font(.largeTitle)
                .foregroundStyle(brand)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("This PDF is locked")
                    .font(.headline)
                Text(wrongAttempt ? "That password didn't work. Try again." : "Enter its password to read it. Tula doesn't keep it.")
                    .font(.subheadline)
                    .foregroundStyle(wrongAttempt ? Color.red : Color.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            SecureField("Password", text: $pdfPassword)
                .textContentType(.password)
                .submitLabel(.go)
                .focused($passwordFocused)
                .onSubmit(unlock)
                .padding(12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(.horizontal, 32)
            Button(action: unlock) {
                Text("Unlock")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(onBrand)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(brand, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .disabled(pdfPassword.isEmpty)
            .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 40)
        .onAppear { passwordFocused = true }
    }

    private func unlock() {
        guard !pdfPassword.isEmpty else { return }
        let password = pdfPassword
        pdfPassword = ""
        session.unlockPDF(with: password)
    }

    /// Something Tula recognised but can't take yet (bank statements).
    /// Calm, not an error: nothing went wrong.
    private func noticeView(title: String, message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.largeTitle)
                .foregroundStyle(brand)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text(title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Button("Close") {
                session.cancel()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(brand)
            .frame(minHeight: 44)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 40)
    }

    private func failedView(reason: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(spacing: 6) {
                Text("Couldn't add")
                    .font(.headline)
                Text(reason)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Button("Close") {
                session.cancel()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(brand)
            .frame(minHeight: 44)
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 40)
    }

    // MARK: - Amount editing

    private var fittedHeroSize: CGFloat {
        AmountHeroSize.fontSize(for: session.amount, currencyCode: currencyCode, base: heroSize, width: 300)
    }

    private func commitAmount() {
        let cleaned = amountText
            .replacingOccurrences(of: Currency.locale(for: currencyCode).groupingSeparator ?? ",", with: "")
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
            .trimmingCharacters(in: .whitespaces)
        if let value = Double(cleaned), AmountLimits.isAcceptable(value) {
            session.amount = (value * 100).rounded() / 100
        }
        editingAmount = false
    }

    /// Plain digits for the editor (no symbol / grouping).
    private func editableAmountString(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.2f", value)
    }

    // MARK: - Announcements

    private func announce(phase: ShareSession.Phase) {
        let message: String
        switch phase {
        case .loading: return
        case .parsing: message = "Reading the receipt"
        case .preview: message = session.amount > 0
            ? "Ready to review. Amount \(amountString)."
            : "Ready to review. Couldn't read an amount."
        case .expenses:
            let count = session.review?.rows.count ?? 0
            message = count == 0 ? session.review?.notice ?? "Nothing to add" : count == 1 ? "Ready to review. 1 expense." : "Ready to review. \(count) expenses."
        case .saving: message = "Saving"
        case .saved: message = "Logged in Tula, \(amountString)"
        case .failed(let reason): message = "Couldn't add. \(reason)"
        case .needsPassword(let wrongAttempt):
            message = wrongAttempt ? "Wrong password. Try again." : "This PDF is locked. Enter its password."
        case .notice(let title, let message_):
            message = "\(title). \(message_)"
        }
        AccessibilityNotification.Announcement(message).post()
    }

    // MARK: - Formatting

    private var amountString: String {
        Currency.format(session.amount, code: currencyCode)
    }

    private var dateString: String {
        let cal = Calendar.current
        if cal.isDateInToday(session.date) { return "Today" }
        if cal.isDateInYesterday(session.date) { return "Yesterday" }
        return session.date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

// MARK: - Brand lookup (extension-local)

/// Mirrors `TulaTheme.presets` for the share extension, which doesn't
/// compile Theme.swift / SharedAppearance.swift. Reads the selected preset
/// id from the App Group (written by `TulaTheme.select`) and builds an
/// adaptive light/dark colour. Keep the hex table in sync with
/// SharedAppearance.swift.
private struct ShareBrand {
    let lightHex: String
    let darkHex: String

    private static let table: [String: ShareBrand] = [
        "saffron": ShareBrand(lightHex: "B45309", darkHex: "F59E0B"),
        "ocean":   ShareBrand(lightHex: "2563EB", darkHex: "3B82F6"),
        "emerald": ShareBrand(lightHex: "047857", darkHex: "10B981"),
        "rose":    ShareBrand(lightHex: "E11D48", darkHex: "FB7185"),
        "violet":  ShareBrand(lightHex: "7C3AED", darkHex: "8B5CF6"),
        "teal":    ShareBrand(lightHex: "0F766E", darkHex: "14B8A6"),
        "coral":   ShareBrand(lightHex: "C2410C", darkHex: "FB923C"),
        "slate":   ShareBrand(lightHex: "475569", darkHex: "94A3B8"),
    ]

    static var current: ShareBrand {
        let id = UserDefaults(suiteName: WidgetStorage.appGroupID)?.string(forKey: "themePresetID")
            ?? UserDefaults.standard.string(forKey: "themePresetID")
            ?? "saffron"
        return table[id] ?? table["saffron"]!
    }

    var color: Color {
        let light = Self.uiColor(hex: lightHex)
        let dark = Self.uiColor(hex: darkHex)
        return Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? dark : light
        })
    }

    /// Foreground for text drawn on the brand fill: white on the darkened
    /// light hexes, near-black on the bright dark hexes (both ≥ 4.5:1).
    static var onBrand: Color {
        Color(uiColor: UIColor { trait in
            trait.userInterfaceStyle == .dark ? Self.uiColor(hex: "0B0B0F") : .white
        })
    }

    private static func uiColor(hex: String) -> UIColor {
        var value: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&value)
        return UIColor(
            red: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }
}

// MARK: - Receipt Scan Animation

private struct ReceiptScanAnimation: View {
    let color: Color
    @State private var scanOffset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let receiptWidth: CGFloat = 80
    private let receiptHeight: CGFloat = 100

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(.tertiarySystemBackground))
                .frame(width: receiptWidth, height: receiptHeight)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(color.opacity(0.3), lineWidth: 1)
                )
                .overlay(receiptLines)

            RoundedRectangle(cornerRadius: 1)
                .fill(color.opacity(0.6))
                .frame(width: receiptWidth - 8, height: 2)
                .shadow(color: color.opacity(0.5), radius: 6, y: 0)
                .offset(y: scanOffset)
        }
        .frame(width: receiptWidth, height: receiptHeight)
        .clipped()
        .onAppear {
            // Reduce Motion: park the scan line mid-receipt instead of sweeping.
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                scanOffset = (receiptHeight / 2) - 8
            }
        }
    }

    private var receiptLines: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.secondary.opacity(0.15))
                .frame(width: 40, height: 4)
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.secondary.opacity(0.1))
                .frame(width: 55, height: 3)
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.secondary.opacity(0.1))
                .frame(width: 48, height: 3)
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.secondary.opacity(0.1))
                .frame(width: 52, height: 3)
            Spacer()
            HStack {
                Spacer()
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: 30, height: 4)
            }
        }
        .padding(12)
    }
}

// MARK: - Loading Animation

/// Three-dot breathing animation. Each dot pulses opacity + scale with
/// a staggered phase offset, creating a wave that signals "Tula is
/// working" more personally than a system progress spinner.
///
/// Implementation note: uses a single `phase` state that drives all
/// three dots via offset sin curves. One animation, three visual
/// outputs — cheaper and smoother than three separate animations
/// each managing their own state.
private struct BreathingDotsView: View {
    let color: Color
    @State private var phase: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(color)
                    .frame(width: 12, height: 12)
                    .scaleEffect(reduceMotion ? 1 : scale(for: index))
                    .opacity(reduceMotion ? 0.8 : opacity(for: index))
            }
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                phase = 1
            }
        }
    }

    private func scale(for index: Int) -> Double {
        let offset = Double(index) * 0.15
        let t = (phase + offset).truncatingRemainder(dividingBy: 1)
        return 0.7 + 0.5 * sin(t * .pi)
    }

    private func opacity(for index: Int) -> Double {
        let offset = Double(index) * 0.15
        let t = (phase + offset).truncatingRemainder(dividingBy: 1)
        return 0.4 + 0.6 * sin(t * .pi)
    }
}
