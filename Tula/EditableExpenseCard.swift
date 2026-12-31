import SwiftData
import SwiftUI

/// Expenses that were read but not saved yet, for every screen that shows them: one card, a row each, corrected in place.
/// A lone expense is always open; of several, one at a time. Swiping takes one out, and dropping one on another makes them
/// one expense; both can be undone. It owns no saving.
struct EditableExpenseCard<Item: Identifiable>: View {
    @Binding var items: [Item]
    /// Where an item keeps its draft.
    let draft: WritableKeyPath<Item, ExpenseDraft>
    @Binding var openItem: Item.ID?
    let accounts: [Account]
    let categories: [Category]
    let currencyCode: String
    /// Reads the category again after items change. A closure, so it is only built when that happens.
    let interpreter: () -> ExpenseInterpreter
    /// Points on the screen the icons fly in from, one for each row. Empty when they are simply there.
    var origins: [CGPoint] = []
    /// Whether the last one can be taken out too.
    var allowsEmpty = false
    /// Set where the full form can be opened instead.
    var onMoreDetails: (() -> Void)? = nil

    private struct Drag {
        let id: Item.ID
        var offset: CGFloat = 0
        /// Leans back from the way it is moving, like a card held at its edge.
        var tilt: Double = 0
        var target: Item.ID?
        /// Going into the target, or back to its place.
        var isEnding = false
        var isMerging = false
    }

    private struct Undo {
        let message: String
        let removed: Item
        let index: Int
        /// The one it was merged into, as it was.
        var target: Item?
        /// The rows this was offered for. Any other rows, and it no longer applies.
        let rows: [Item.ID]
    }

    /// Row frames, for finding what a drag is over. Not state: nothing is drawn from them.
    private final class Frames {
        var rows: [Item.ID: CGRect] = [:]
        var speed = DragSpeed()
        var levelling: Task<Void, Never>?
    }

    @State private var drag: Drag?
    @State private var undo: Undo?
    @State private var frames = Frames()
    @State private var hints: [Item.ID: Int] = [:]
    @State private var landing = Landing()
    @AppStorage("expenseMergeHintsShown") private var hintsShown = 0
    @AppStorage("hasMergedExpenses") private var hasMerged = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            card
            if let undo {
                undoRow(undo).transition(.opacity)
            } else if items.count > 1, !hasMerged {
                TulaFormHint(text: "Hold an expense and drop it on another to make them one.", icon: "hand.draw")
                    .padding(.horizontal, Spacing.sm)
                    .transition(.opacity)
            }
        }
        .onChange(of: items.map(\.id)) { _, rows in
            // The rows were read again while one was held.
            if let drag, !rows.contains(drag.id) { self.drag = nil }
            if let undo, undo.rows != rows { self.undo = nil }
        }
        .task { await landIcons() }
        .task(id: canHint) { await hintAtDragging() }
    }

    private var card: some View {
        // Nothing is clipped while the icons fly in from outside, or a row is held over the edge.
        let clip: CGFloat = origins.isEmpty && drag == nil ? 0 : -2000
        return VStack(spacing: 0) {
            ForEach(items) { item in
                row(item, clip: clip)
            }
        }
        .coordinateSpace(.named("editableExpenses"))
        .frame(maxWidth: .infinity)
        .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: CornerRadius.large, style: .continuous).inset(by: clip))
    }

    private func row(_ item: Item, clip: CGFloat) -> some View {
        let id = item.id, index = items.firstIndex { $0.id == id } ?? 0, isListed = items.count > 1
        let isHeld = drag?.id == id
        let remove: (() -> Void)? = isListed || allowsEmpty ? { self.remove(id) } : nil
        return VStack(spacing: 0) {
            if index > 0 { Divider().opacity(drag == nil ? 1 : 0) }
            EditableExpenseRow(
                draft: binding(for: item),
                accounts: accounts,
                categories: categories,
                currencyCode: currencyCode,
                interpreter: interpreter,
                isOpen: !isListed || openItem == id,
                dropNote: dropNote(on: item),
                origin: origins.indices.contains(index) ? origins[index] : nil,
                landingDelay: Double(index) * 0.07,
                onToggle: isListed ? { toggle(id) } : nil,
                onHold: { phase, offset in hold(id, phase, offset) },
                onRemove: remove,
                onMoreDetails: onMoreDetails
            )
            .swipeToRemove(drag == nil ? remove : nil)
        }
        .clipShape(Rectangle().inset(by: clip))
        .overlay { if let drag, drag.id != id, !drag.isEnding { dropOutline(isTarget: drag.target == id) } }
        .hintsAtDragging(trigger: hints[id] ?? 0) { touchDown(on: id, weight: 0.4) }
        .modifier(LiftedRow(lift: isHeld && drag?.isEnding == false ? 1 : 0, offset: isHeld ? drag?.offset ?? 0 : 0,
                            tilt: isHeld ? drag?.tilt ?? 0 : 0, scale: isHeld && drag?.isMerging == true ? 0.86 : 1))
        .jolted(by: landing.pushes[AnyHashable(id)])
        .opacity(isHeld && drag?.isMerging == true ? 0 : 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("editableExpenses")) } action: { frames.rows[id] = $0 }
        .zIndex(isHeld ? 1 : 0)
        .accessibilityActions {
            if index > 0 { Button("Merge with the expense above") { merge(id, into: items[index - 1].id) } }
        }
        // Gone at once: it has already left the screen or gone into another. Fading out, a quick Undo would get it back half gone.
        .transition(.asymmetric(insertion: .opacity, removal: .identity))
        .id(id)
    }

    /// Every other row shows it can take the held one; the one under it fills in.
    private func dropOutline(isTarget: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous)
        return shape
            .fill(Color.tulaBrandFallback.opacity(isTarget ? 0.1 : 0))
            .overlay {
                shape.strokeBorder(Color.tulaBrandFallback.opacity(isTarget ? 1 : 0.4),
                                   style: StrokeStyle(lineWidth: isTarget ? 2 : 1.5, dash: isTarget ? [] : [5, 4]))
            }
            .padding(Spacing.xs)
            .allowsHitTesting(false)
            .transition(.opacity)
    }

    /// What dropping now would make it. On the held row, which covers the one it is over.
    private func dropNote(on item: Item) -> String? {
        guard let drag, drag.id == item.id, !drag.isEnding, let target = items.first(where: { $0.id == drag.target }) else { return nil }
        return "Together \(Currency.format(item[keyPath: draft].amount + target[keyPath: draft].amount, code: currencyCode))"
    }

    /// By id: a row that is on its way out still reads its draft.
    private func binding(for item: Item) -> Binding<ExpenseDraft> {
        Binding {
            (items.first { $0.id == item.id } ?? item)[keyPath: draft]
        } set: { changed in
            guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
            items[index][keyPath: draft] = changed
        }
    }

    private func toggle(_ id: Item.ID) {
        Haptics.selection()
        withAnimation(AppAnimation.adaptive(AppAnimation.cardPhysics)) { openItem = openItem == id ? nil : id }
    }

    // MARK: Dragging

    private func hold(_ id: Item.ID, _ phase: HoldToDrag.Phase, _ offset: CGFloat) {
        switch phase {
        case .began:
            guard drag == nil, items.count > 1 else { return }
            Haptics.impact()
            frames.speed = DragSpeed()
            withAnimation(AppAnimation.adaptive(AppAnimation.lift)) { drag = Drag(id: id) }
        case .moved:
            guard let current = drag, current.id == id, !current.isEnding else { return }
            follow(offset)
            let target = target(of: id, offset: offset)
            guard target != current.target else { return }
            if target != nil { Haptics.selection() }
            withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { drag?.target = target }
        case .dropped:
            guard let current = drag, current.id == id, !current.isEnding else { return }
            if let target = current.target { drop(id, into: target) } else { putBack() }
        case .cancelled:
            guard drag?.id == id, drag?.isEnding == false else { return }
            putBack()
        }
    }

    /// The row under the top of the held one, which is where the finger holds it.
    private func target(of id: Item.ID, offset: CGFloat) -> Item.ID? {
        guard let held = frames.rows[id] else { return nil }
        let y = held.minY + min(held.height, 64) / 2 + offset
        return items.first { item in
            guard item.id != id, let frame = frames.rows[item.id] else { return false }
            return frame.minY <= y && y < frame.maxY
        }?.id
    }

    /// A step behind the finger, and leaning, as something with weight would. It levels out when the finger rests.
    private func follow(_ offset: CGFloat) {
        frames.speed.move(to: offset)
        guard !reduceMotion else { drag?.offset = offset; return }
        withAnimation(.interactiveSpring(response: 0.1, dampingFraction: 0.85)) {
            drag?.offset = offset
            drag?.tilt = max(-7, min(7, Double(frames.speed.value) / 130))
        }
        frames.levelling?.cancel()
        frames.levelling = Task {
            try? await Task.sleep(for: .seconds(0.08))
            guard !Task.isCancelled else { return }
            withAnimation(AppAnimation.settle) { drag?.tilt = 0 }
        }
    }

    /// Back to its place with the speed it was let go at, and down onto the card.
    private func putBack() {
        guard let held = drag else { return }
        frames.levelling?.cancel()
        drag?.target = nil
        let spring = Animation.interpolatingSpring(duration: 0.36, bounce: 0.26, initialVelocity: frames.speed.share(of: -held.offset))
        withAnimation(AppAnimation.adaptive(spring)) {
            drag?.isEnding = true
            drag?.offset = 0
            drag?.tilt = 0
        } completion: {
            drag = nil
        }
        Task {
            try? await Task.sleep(for: .seconds(AppAnimation.touchdown))
            touchDown(on: held.id, weight: 0.8)
        }
    }

    /// Something came down on this row: it gives, and the ones around it are pushed away, less the further they are.
    private func touchDown(on id: Item.ID, weight: CGFloat) {
        guard !reduceMotion else { return }
        Haptics.soft()
        landing.cameDown(on: id, among: items.map(\.id), weight: weight)
    }

    /// Each icon that flies in from the wave gives its row a small knock.
    private func landIcons() async {
        guard !origins.isEmpty, !reduceMotion else { return }
        for (index, item) in items.enumerated() {
            try? await Task.sleep(for: .seconds(index == 0 ? AppAnimation.touchdown : 0.07))
            guard !Task.isCancelled else { return }
            landing.cameDown(on: item.id, among: [item.id], weight: 0.6)
        }
    }

    /// The held row goes into the one under it, and then they are one.
    private func drop(_ id: Item.ID, into target: Item.ID) {
        let distance = (frames.rows[target]?.minY ?? 0) - (frames.rows[id]?.minY ?? 0)
        frames.levelling?.cancel()
        withAnimation(AppAnimation.adaptive(AppAnimation.fall)) {
            drag?.isEnding = true
            drag?.isMerging = true
            drag?.offset = distance
            drag?.tilt = 0
        } completion: {
            merge(id, into: target)
        }
    }

    private func merge(_ id: Item.ID, into target: Item.ID) {
        defer { drag = nil }
        guard let from = items.firstIndex(where: { $0.id == id }), let to = items.firstIndex(where: { $0.id == target }), from != to else { return }
        let held = items[from], whole = items[to]
        let merged = whole[keyPath: draft].merged(with: held[keyPath: draft], interpreter: interpreter())
        Haptics.success()
        landing.cameDown(on: target, among: items.map(\.id).filter { $0 != id }, weight: reduceMotion ? 0 : 1.2)
        withAnimation(AppAnimation.adaptive(AppAnimation.cardPhysics)) {
            items[to][keyPath: draft] = merged
            items.remove(at: from)
            openItem = target
            hasMerged = true
            undo = Undo(message: "Merged into one expense", removed: held, index: from, target: whole, rows: items.map(\.id))
        }
        AccessibilityNotification.Announcement("Merged. \(Currency.format(merged.amount, code: currencyCode))").post()
    }

    // MARK: Removing and undoing

    private func remove(_ id: Item.ID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        let removed = items[index]
        withAnimation(AppAnimation.adaptive(AppAnimation.cardPhysics)) {
            items.remove(at: index)
            if openItem == id { openItem = nil }
            undo = items.isEmpty ? nil : Undo(message: "Removed", removed: removed, index: index, rows: items.map(\.id))
        }
    }

    private func undoRow(_ undo: Undo) -> some View {
        HStack {
            Text(undo.message).font(.tula(.footnote)).foregroundStyle(.secondary)
            Spacer()
            Button("Undo") { putBack(undo) }.buttonStyle(.tulaLink)
        }
        .padding(.horizontal, Spacing.sm)
    }

    private func putBack(_ undo: Undo) {
        Haptics.selection()
        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
            if let target = undo.target, let index = items.firstIndex(where: { $0.id == target.id }) { items[index] = target }
            items.insert(undo.removed, at: min(undo.index, items.count))
            openItem = nil
            self.undo = nil
        }
    }

    // MARK: Hint

    private var canHint: Bool { items.count > 1 && origins.isEmpty }

    /// Shows, rather than says, that a row can be moved: the second and the third lift for a moment, one after the other.
    /// Only until the first merge, and a few times at most. Touching anything ends it.
    private func hintAtDragging() async {
        guard canHint, !hasMerged, !reduceMotion, hintsShown < 5 else { return }
        try? await Task.sleep(for: .seconds(0.9))
        let open = openItem
        let closed = items.map(\.id).filter { $0 != open }
        let rows = Array(items.dropFirst().map(\.id).filter { $0 != open }.prefix(2))
        for id in rows.isEmpty ? Array(closed.prefix(1)) : rows {
            guard !Task.isCancelled, drag == nil, openItem == open, items.contains(where: { $0.id == id }) else { return }
            if id == rows.first || rows.isEmpty { hintsShown += 1 }
            hints[id, default: 0] += 1
            try? await Task.sleep(for: .seconds(2.5))
        }
    }
}

/// What was bought, where from and how much. Open, everything about it can be changed.
private struct EditableExpenseRow: View {
    @Binding var draft: ExpenseDraft
    let accounts: [Account]
    let categories: [Category]
    let currencyCode: String
    let interpreter: () -> ExpenseInterpreter
    let isOpen: Bool
    /// Said in place of the details while this one is held over another.
    let dropNote: String?
    let origin: CGPoint?
    let landingDelay: Double
    let onToggle: (() -> Void)?
    let onHold: (HoldToDrag.Phase, CGFloat) -> Void
    let onRemove: (() -> Void)?
    let onMoreDetails: (() -> Void)?

    @State private var hasLanded: Bool
    @State private var amountText = ""
    @State private var isPickingDate = false
    @State private var isEditingItems = false
    /// The items as the sheet opened with them. Kept, because their ids are how the edited ones are matched.
    @State private var sheetItems: [EditableItem] = []
    @Environment(\.modelContext) private var modelContext
    @FocusState private var amountFocused: Bool
    @FocusState private var merchantFocused: Bool
    @ScaledMetric(relativeTo: .subheadline) private var disc: CGFloat = 38
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(draft: Binding<ExpenseDraft>, accounts: [Account], categories: [Category], currencyCode: String,
         interpreter: @escaping () -> ExpenseInterpreter, isOpen: Bool, dropNote: String?, origin: CGPoint?, landingDelay: Double,
         onToggle: (() -> Void)?, onHold: @escaping (HoldToDrag.Phase, CGFloat) -> Void, onRemove: (() -> Void)?, onMoreDetails: (() -> Void)?) {
        _draft = draft
        self.accounts = accounts
        self.categories = categories
        self.currencyCode = currencyCode
        self.interpreter = interpreter
        self.isOpen = isOpen
        self.dropNote = dropNote
        self.origin = origin
        self.landingDelay = landingDelay
        self.onToggle = onToggle
        self.onHold = onHold
        self.onRemove = onRemove
        self.onMoreDetails = onMoreDetails
        _hasLanded = State(initialValue: origin == nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isOpen { drawer.transition(.opacity) }
        }
        .onAppear {
            guard !hasLanded else { return }
            withAnimation(AppAnimation.bouncy.delay(landingDelay)) { hasLanded = true }
        }
        .sheet(isPresented: $isEditingItems) { itemsEditor }
    }

    // MARK: Header

    private var header: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.sm)) : AnyLayout(HStackLayout(spacing: Spacing.md))
        return layout {
            icon
            Group {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.tula(.body, weight: .semibold)).foregroundStyle(.primary)
                    subtitle
                }
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAction(named: isOpen ? "Close" : "Open") { onToggle?() }
                amount
            }
            .opacity(hasLanded ? 1 : 0)
            .offset(y: hasLanded ? 0 : 10)
            .animation(AppAnimation.adaptive(AppAnimation.gentle.delay(landingDelay + 0.18)), value: hasLanded)
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .contentShape(Rectangle())
        .onTapGesture { onToggle?() }
        .gesture(HoldToDrag(isEnabled: onToggle != nil && !amountFocused, onChange: onHold))
        .accessibilityElement(children: isOpen ? .contain : .combine)
        .accessibilityAddTraits(isOpen ? [] : .isButton)
    }

    private var icon: some View {
        let tint = draft.category.map { Color(hex: $0.colorHex).legibleTint() } ?? .secondary
        return Image(systemName: draft.category?.iconKey ?? "questionmark")
            .font(.system(size: disc * 0.42, weight: .medium))
            .foregroundStyle(tint)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: disc, height: disc)
            .background(Circle().fill(tint.opacity(0.16)))
            .visualEffect { [origin, hasLanded] content, proxy in
                let frame = proxy.frame(in: .global)
                let start = origin ?? CGPoint(x: frame.midX, y: frame.midY)
                return content
                    .scaleEffect(hasLanded ? 1 : 0.26)
                    .offset(x: hasLanded ? 0 : start.x - frame.midX, y: hasLanded ? 0 : start.y - frame.midY)
            }
            .accessibilityHidden(true)
    }

    private var itemNames: String { draft.items.map(\.title).joined(separator: ", ") }

    private var title: String {
        if let merchant = draft.merchant, !merchant.isEmpty { return merchant }
        return itemNames.isEmpty ? draft.category?.name ?? "Uncategorized" : itemNames
    }

    /// What it can't be saved without.
    private var missing: String? {
        draft.isValid ? nil : AmountLimits.isAcceptable(draft.amount) ? "Choose an account" : "Add the amount"
    }

    /// The question while the row is closed, so it can't be missed. Open, the question has its own place below.
    @ViewBuilder private var subtitle: some View {
        if let missing, dropNote == nil {
            Label(missing, systemImage: "exclamationmark.circle.fill")
                .font(.tula(.footnote, weight: .semibold))
                .foregroundStyle(Color.orange.legibleInk())
        } else if let dropNote {
            Text(dropNote).font(.tula(.footnote, weight: .semibold)).foregroundStyle(Color.tulaBrandFallback.legibleInk())
        } else if !isOpen, let question = draft.question ?? (draft.categoryChoices.count > 1 ? "Which category?" : nil) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text(question).foregroundStyle(.primary)
            }
            .font(.tula(.footnote))
        } else {
            let day = Calendar.current.isDateInToday(draft.date) ? nil : draft.date.formatted(.dateTime.day().month(.abbreviated))
            let detail = [title == itemNames ? nil : itemNames, draft.account?.name, day].compactMap { $0 }.filter { !$0.isEmpty }
            if !detail.isEmpty {
                Text(detail.joined(separator: " · ")).font(.tula(.footnote)).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Amount

    /// Open, it is a field: the formatted amount keeps the space and is drawn until the field is tapped.
    private var amount: some View {
        Text(Currency.format(draft.amount, code: currencyCode))
            .contentTransition(.numericText(value: draft.amount))
            .lineLimit(1)
            .fixedSize()
            .frame(minWidth: isOpen ? 56 : nil, alignment: .trailing)
            .opacity(amountFocused ? 0 : 1)
            .accessibilityHidden(isOpen)
            .overlay { if isOpen { amountField } }
            .font(.tula(.headline).monospacedDigit())
            .foregroundStyle(.primary)
            // Drawn past its own edges, so opening the row doesn't move the number.
            .background {
                Capsule().fill(Color(.tertiarySystemFill))
                    .padding(.horizontal, -10)
                    .padding(.vertical, -7)
                    .opacity(isOpen ? 1 : 0)
            }
            .padding(.trailing, isOpen ? 10 : 0)
            .motionSafeAnimation(AppAnimation.snappy, value: draft.amount)
    }

    private var amountField: some View {
        TextField("0", text: $amountText)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .focused($amountFocused)
            .opacity(amountFocused ? 1 : 0.02)
            .contentShape(Rectangle().inset(by: -12))
            .onTapGesture { amountFocused = true }
            .accessibilityLabel("Amount")
            .accessibilityValue(Currency.format(draft.amount, code: currencyCode))
            .accessibilityHint(draft.confidence.amount < .high ? "Please check" : "Double tap to edit")
            .onChange(of: amountFocused) { _, focused in
                if focused { amountText = draft.amount > 0 ? Self.plain(draft.amount) : "" }
            }
            // Changed from outside while it is being typed in: a merge, or an answer to the question.
            .onChange(of: draft.amount) { _, amount in
                if amountFocused, abs((typedAmount(amountText) ?? 0) - amount) > 0.004 { amountText = Self.plain(amount) }
            }
            // As it is typed, so tapping Save straight from the field saves what is on screen.
            .onChange(of: amountText) { if amountFocused { commitAmount() } }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    if amountFocused {
                        Spacer()
                        Button("Done") { amountFocused = false }.font(.tula(.subheadline, weight: .semibold))
                    }
                }
            }
    }

    private func commitAmount() {
        let value = typedAmount(amountText) ?? 0
        // Focusing the field fills in the same amount; that settles nothing.
        guard abs(value - draft.amount) > 0.004 else { return }
        draft.settle(amount: value)
    }

    private static func plain(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.2f", value)
    }

    // MARK: Drawer

    private var drawer: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            DraftQuestion(draft: $draft, currencyCode: currencyCode)
            CategoryQuestion(choices: draft.categoryChoices) { draft.pick($0) }
            if draft.items.count > 1 { itemList }
            merchantField
            WrapLayout(spacing: Spacing.sm, alignment: .leading) {
                categoryPill
                accountPill
                datePill
                if draft.items.count < 2 {
                    Button(action: editItems) {
                        TulaPill(icon: "list.bullet", text: draft.items.isEmpty ? "Add Items" : "Items", tint: .secondary)
                    }
                    .buttonStyle(PressableScaleStyle())
                    .accessibilityLabel(draft.items.isEmpty ? "Add items" : "Edit items")
                }
                if let onMoreDetails {
                    Button("More Details", action: onMoreDetails)
                        .buttonStyle(.tulaLink)
                        .disabled(!draft.isValid)
                }
                if let onRemove {
                    Button(action: onRemove) { TulaPill(icon: "trash", tint: .secondary) }
                        .buttonStyle(PressableScaleStyle())
                        .accessibilityLabel("Remove this expense")
                }
            }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.top, Spacing.xs)
        .padding(.bottom, Spacing.lg)
    }

    /// Like a bill. All of it is one button: adding, renaming, pricing and sorting happen in the items sheet.
    private var itemList: some View {
        Button(action: editItems) {
            VStack(alignment: .leading, spacing: Spacing.sm) {
                ForEach(Array(draft.items.prefix(Self.itemsShown).enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
                        Text(item.count > 1 ? "\(item.title) × \(item.count)" : item.title)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: Spacing.sm)
                        if let price = item.linePrice {
                            Text(Currency.format(price, code: currencyCode)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                HStack {
                    if draft.items.count > Self.itemsShown {
                        Text("\(draft.items.count - Self.itemsShown) more").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label("Edit Items", systemImage: "pencil")
                        .font(.tula(.footnote, weight: .semibold))
                        .foregroundStyle(Color.tulaBrandFallback.legibleInk())
                }
            }
            .font(.tula(.subheadline, weight: .medium))
            .padding(Spacing.md)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
        .accessibilityHint("Opens the items to edit")
    }

    private static let itemsShown = 6

    private func editItems() {
        Haptics.selection()
        sheetItems = draft.items.map { item in
            var row = EditableItem(name: item.title, priceText: item.linePrice.map(EditableItem.editable) ?? "", quantity: item.count)
            row.placement = ItemPlacement(categoryID: item.categoryID, subcategory: item.subcategory)
            row.placedByUser = item.isPlaced
            return row
        }
        isEditingItems = true
    }

    private var itemsEditor: some View {
        ItemsEditorSheet(
            initial: sheetItems,
            amount: draft.amount,
            sortContext: ItemSortContext(bill: draft.category, categories: categories, rules: interpreter().itemRules),
            onDone: saveItems,
            onNewSubcategory: { id, name in
                categories.first { $0.id == id }?.addSubcategory(name)
                modelContext.safeSave()
            }
        )
        .presentationDragIndicator(.visible)
    }

    private func saveItems(_ rows: [EditableItem]) {
        let read = Dictionary(uniqueKeysWithValues: zip(sheetItems.map(\.id), draft.items))
        let edited = rows.map { row in
            // Untouched ones keep what was read about them, such as "2 kg".
            if let was = read[row.id], sheetItems.contains(row) { return was }
            return ItemDraft(name: row.trimmedName, quantity: row.quantity > 1 ? Double(row.quantity) : nil, linePrice: row.price,
                             categoryID: row.placement.categoryID, subcategory: row.placement.subcategory, isPlaced: row.placedByUser)
        }
        let interpreter = interpreter()
        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { draft.replaceItems(edited, interpreter: interpreter) }
    }

    private var merchantField: some View {
        let isUnsure = draft.confidence.merchant < .high && draft.merchant?.isEmpty == false
        return HStack(spacing: Spacing.sm) {
            Image(systemName: isUnsure ? "questionmark.circle.fill" : "storefront")
                .font(.tula(.footnote, weight: .semibold))
                .foregroundStyle(isUnsure ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            TextField("Add merchant", text: merchant)
                .font(.tula(.subheadline, weight: .medium))
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .limitText(merchant, to: TextLimits.merchant)
                .focused($merchantFocused)
                .accessibilityLabel("Merchant")
                .accessibilityHint(isUnsure ? "Please check" : "")
                .onChange(of: merchantFocused) { _, focused in
                    if !focused { merchant.wrappedValue = merchant.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) }
                }
        }
        .padding(.horizontal, Spacing.md)
        .frame(minHeight: 44)
        .background(Capsule().fill(Color(.tertiarySystemFill)))
        .contentShape(Capsule())
        .onTapGesture { merchantFocused = true }
    }

    private var merchant: Binding<String> {
        Binding(get: { draft.merchant ?? "" }, set: { name in
            guard name != draft.merchant ?? "" else { return }
            draft.merchant = name.isEmpty ? nil : name
            draft.confidence.merchant = .high
        })
    }

    // MARK: Pills

    private var categoryPill: some View {
        Menu {
            ForEach(categories.filter { !$0.isArchived }, id: \.id) { category in
                Button {
                    Haptics.selection()
                    draft.pick(category)
                } label: { Label(category.name, systemImage: category.iconKey) }
            }
        } label: {
            TulaPill(icon: draft.confidence.category < .high ? "questionmark.circle.fill" : draft.category?.iconKey ?? "tag",
                     text: draft.category?.name ?? "Category",
                     tint: draft.category.map { Color(hex: $0.colorHex) } ?? .orange, opensMenu: true)
        }
        .accessibilityLabel("Category, \(draft.category?.name ?? "not set")")
    }

    private var accountPill: some View {
        Menu {
            ForEach(accounts.filter { !$0.isArchived }, id: \.id) { account in
                Button {
                    Haptics.selection()
                    draft.account = account
                    draft.confidence.account = .high
                    // With the amount certain, the account was what the question was about.
                    draft.answer(.account)
                    if draft.confidence.amount == .high, draft.otherQuestions.isEmpty { draft.question = nil }
                } label: { Label(account.name, systemImage: account.kindIcon) }
            }
        } label: {
            TulaPill(icon: draft.confidence.account == .low ? "questionmark.circle.fill" : draft.account?.kindIcon ?? "creditcard",
                     text: draft.account?.name ?? "Account",
                     tint: draft.account.map { Color(hex: $0.colorHex) } ?? .orange, opensMenu: true)
        }
        .accessibilityLabel("Account, \(draft.account?.name ?? "not set")")
    }

    private var datePill: some View {
        let day = Calendar.current.isDateInToday(draft.date) ? "Today"
            : Calendar.current.isDateInYesterday(draft.date) ? "Yesterday" : draft.date.formatted(.dateTime.day().month(.abbreviated))
        return Button {
            Haptics.selection()
            isPickingDate = true
        } label: { TulaPill(icon: "calendar", text: day, tint: .secondary, opensMenu: true) }
            .buttonStyle(PressableScaleStyle())
            .accessibilityLabel("Date, \(day)")
            .popover(isPresented: $isPickingDate) {
                DatePicker("Date", selection: $draft.date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .frame(width: 320)
                    .padding(Spacing.sm)
                    .presentationCompactAdaptation(.popover)
                    .onChange(of: draft.date) {
                        draft.answer(.date)
                        isPickingDate = false
                    }
                    // The day it already had can be the right one.
                    .onDisappear { draft.answer(.date) }
            }
    }
}

extension Account {
    /// For the kind of account, not the icon chosen for this one.
    var kindIcon: String {
        switch kind {
        case .creditCard: "creditcard.fill"
        case .bank: "building.columns.fill"
        case .cash: "banknote.fill"
        case .wallet: "wallet.bifold.fill"
        }
    }
}
