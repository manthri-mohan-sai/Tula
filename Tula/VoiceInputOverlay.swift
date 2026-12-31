import SwiftData
import SwiftUI

/// Speak an expense, check it, save it. Hosted in a `NavigationStack`, whose bar it uses.
struct VoiceInputOverlay: View {
    let accounts: [Account]
    let categories: [Category]
    let merchantRules: [MerchantRule]
    var itemRules: [ItemRule] = []
    let defaultAccount: Account?
    let currencyCode: String
    let topMerchants: [String]
    let onSave: (Expense) -> Void
    let onEdit: (Expense) -> Void
    var onSaveMany: ([Expense]) -> Void = { _ in }
    let onDismiss: () -> Void

    private enum Phase { case listening, finishing, review }

    private struct ReviewItem: Identifiable {
        let id = UUID()
        var draft: ExpenseDraft
        /// The shop as it was read, so an edit can be learned on save.
        let readMerchant: String

        init(_ draft: ExpenseDraft) {
            self.draft = draft
            readMerchant = draft.merchant ?? ""
        }
    }

    @StateObject private var speech = SpeechRecognizer()
    @State private var phase = Phase.listening
    @State private var hearing = Hearing.listening
    @State private var timesReady = 0
    /// The words the expenses were read from.
    @State private var heard = ""
    /// The same words while they are being corrected.
    @State private var words = ""
    @FocusState private var isEditingWords: Bool
    /// What the microphone gave and what in it made no sense, so a correction can be learned on save.
    @State private var misheard: (text: String, odd: [String])?
    @State private var items: [ReviewItem] = []
    /// Of several expenses, the one that is open.
    @State private var openItem: UUID?
    /// The rows as they were read. After one is removed or merged, the other reading no longer applies.
    @State private var readItems: [UUID] = []
    /// The other whole reading, when it could be one expense or two.
    @State private var alternative: [ExpenseDraft] = []
    /// A word the person fixed before was fixed again. Holds the reading of what was really heard, for Undo.
    @State private var correction: (fix: VoiceRepair.Fix, heard: ExpenseReading, odd: [String])?
    @State private var showingPermissionDenied = false
    @State private var wave = VoiceWaveMotion()
    /// Where on the wave each expense's icon starts, while they fly in.
    @State private var origins: [CGPoint] = []
    @State private var landing: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    var body: some View {
        ZStack {
            if phase == .review { review } else { listening }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { TulaGlow() }
        .safeAreaInset(edge: .bottom) {
            if phase == .review { reviewBar } else { listeningBar }
        }
        .navigationTitle("Voice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Close", systemImage: "xmark", action: cancel).tint(.primary)
            }
            if phase == .review {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Speak Again", systemImage: "mic", action: startOver).tint(.primary)
                }
            }
        }
        .toolbarBackground(.hidden, for: .navigationBar)
        .alert("Microphone Is Off", isPresented: $showingPermissionDenied) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            Button("Cancel", role: .cancel, action: cancel)
        } message: {
            Text("Allow the microphone and speech recognition for Tula in Settings to add expenses by voice.")
        }
        .onAppear(perform: beginListening)
        .onDisappear { landing?.cancel() }
    }

    // MARK: Listening

    private var listening: some View {
        VStack(alignment: .leading, spacing: Spacing.lg) {
            if speech.transcript.isEmpty { prompt } else { transcript }
            if let problem = speech.errorMessage {
                Text(problem).font(.tula(.subheadline)).foregroundStyle(.secondary)
            }
            Spacer(minLength: Spacing.lg)
            VoiceWave(motion: wave, level: speech.audioLevel, isActive: speech.isRecording || phase == .finishing)
                .frame(height: 170)
            Spacer(minLength: Spacing.lg)
        }
        .task(id: [speech.transcript, speech.unsettled]) { await followHearing() }
        .padding(.top, Spacing.xxl)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaptiveContentWidth(compactPadding: Spacing.xxl)
        .transition(.opacity)
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("Say what you spent")
                .font(.tulaDisplay(size: 38, relativeTo: .largeTitle))
                .foregroundStyle(.primary)
            VoiceExamples(examples: examples)
        }
    }

    /// Short, and each shows one thing that can be said. The last names an account of theirs, as those are known by name.
    private var examples: [VoiceExamples.Example] {
        var all = [
            VoiceExamples.Example(say: "Lunch 220", shows: "What it was, and how much"),
            VoiceExamples.Example(say: "Milk 60, petrol 500", shows: "Several in one go"),
            VoiceExamples.Example(say: "Haircut 200 in cash", shows: "How you paid"),
            VoiceExamples.Example(say: "Auto 80 yesterday", shows: "Another day"),
        ]
        if let account = accounts.first(where: { !$0.isArchived && !$0.isVault && $0.kind != .cash && $0.name.count <= 16 }) {
            all.append(VoiceExamples.Example(say: "Groceries 640 using \(account.name)", shows: "Your own accounts, by name"))
        }
        return all
    }

    /// Scrolls only when it is too long, and stays on the latest words.
    private var transcript: some View {
        let changing = shownHearing != .ready && speech.transcript.hasSuffix(speech.unsettled) ? speech.unsettled : ""
        let words = HeardText(settled: String(speech.transcript.dropLast(changing.count)), changing: changing, isChecking: shownHearing == .checking)
            .font(.tula(.title, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
        return ViewThatFits(in: .vertical) {
            words.fixedSize(horizontal: false, vertical: true)
            ScrollView { words }.defaultScrollAnchor(.bottom)
        }
        .frame(maxHeight: 280, alignment: .top)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var listeningBar: some View {
        let hasFailed = phase == .listening && speech.errorMessage != nil && !speech.isRecording && !hasTranscript
        return HStack(spacing: Spacing.md) {
            clearButton
                .opacity(hasTranscript && phase == .listening ? 1 : 0)
                .disabled(!hasTranscript || phase != .listening)
                .motionSafeAnimation(AppAnimation.snappy, value: hasTranscript)
                .frame(maxWidth: .infinity, alignment: .leading)

            if hasFailed {
                roundButton("arrow.clockwise", label: "Try again", action: startOver)
            } else {
                roundButton("checkmark", label: phase == .finishing ? "Finishing" : "Done",
                            isEnabled: hasTranscript, isBusy: phase == .finishing, action: finish)
            }

            HearingStatus(hearing: shownHearing, level: speech.audioLevel)
                .opacity(speech.isRecording || phase == .finishing ? 1 : 0)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.bottom, Spacing.lg)
        .adaptiveContentWidth(compactPadding: Spacing.xxl)
    }

    private var clearButton: some View {
        Button {
            Haptics.selection()
            speech.clearTranscript()
        } label: {
            HStack(spacing: Spacing.xs + 2) {
                Image(systemName: "eraser").font(.tula(.footnote, weight: .semibold)).accessibilityHidden(true)
                Text("Clear").font(.tula(.subheadline, weight: .semibold))
            }
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.horizontal, Spacing.lg)
            .frame(minHeight: 44)
            .background(Capsule().fill(Color.tulaCardSurface))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableScaleStyle(scale: 0.95))
    }

    private func roundButton(_ icon: String, label: String, isEnabled: Bool = true, isBusy: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                if isBusy {
                    ProgressView().tint(Color.onBrand)
                } else {
                    Image(systemName: icon).font(.system(size: 28, weight: .bold))
                        .symbolEffect(.bounce, value: AppAnimation.reduceMotion ? 0 : timesReady)
                }
            }
            .foregroundStyle(isEnabled ? Color.onBrand : Color.secondary)
            .frame(width: 76, height: 76)
            .background(Circle().fill(isEnabled ? Color.tulaBrandFallback : Color(.tertiarySystemFill)))
            .contentShape(Circle())
        }
        .buttonStyle(PressableScaleStyle(scale: 0.92))
        .disabled(!isEnabled || isBusy)
        .motionSafeAnimation(AppAnimation.snappy, value: isEnabled)
        .accessibilityLabel(label)
    }

    // MARK: Review

    private var review: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.md) {
                    if items.isEmpty {
                        TulaFormHero(icon: "waveform", tint: .secondary, title: "No amount heard", subtitle: "Correct the words below, or speak again.")
                            .padding(.vertical, Spacing.lg)
                    } else {
                        ReviewTotal(count: items.count, total: items.reduce(0) { $0 + $1.draft.amount }, currencyCode: currencyCode)
                            .padding(.horizontal, Spacing.sm)
                    }
                    saidField
                    if !items.isEmpty { expenses }
                    if !alternative.isEmpty, items.map(\.id) == readItems { SwitchReadingButton(count: alternative.count, action: switchReading) }
                }
                .padding(.vertical, Spacing.md)
                .adaptiveContentWidth(compactPadding: Spacing.lg)
            }
            // The icons start on the wave, which can be outside the scrolling area.
            .scrollClipDisabled(!origins.isEmpty)
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: openItem) { _, id in
                if let id { withAnimation(AppAnimation.adaptive(AppAnimation.gentle)) { proxy.scrollTo(id) } }
            }
        }
        .transition(.opacity)
    }

    /// What was heard, in the same field as Home's, open for correction. The expenses are read again from the new words.
    private var saidField: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: Spacing.sm) {
                TextField("What did you spend?", text: $words, axis: .vertical)
                    .font(.tula(.body))
                    .foregroundStyle(.primary)
                    .focused($isEditingWords)
                    .submitLabel(.done)
                    .onChange(of: words) { _, typed in
                        // Return would add a line; it means done here.
                        guard typed.contains(where: \.isNewline) else { return }
                        words = typed.filter { !$0.isNewline }
                        readCorrectedWords()
                    }
                    .accessibilityLabel("What you said")
                Button {
                    if hasNewWords { readCorrectedWords() } else { isEditingWords = true }
                } label: {
                    Image(systemName: hasNewWords ? "arrow.up" : "pencil")
                        .font(.tula(.subheadline, weight: .bold))
                        .contentTransition(.symbolEffect(.replace))
                        .foregroundStyle(hasNewWords ? Color.onBrand : Color.secondary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(hasNewWords ? Color.tulaBrandFallback : Color.clear))
                        .contentShape(Circle())
                }
                .buttonStyle(PressableScaleStyle(scale: 0.92))
                .motionSafeAnimation(AppAnimation.snappy, value: hasNewWords)
                .accessibilityLabel(hasNewWords ? "Update" : "Edit what you said")
            }
            .padding(.leading, Spacing.lg)
            .padding(.trailing, Spacing.xs + 2)
            .padding(.vertical, Spacing.xs + 2)
            .background(Color.tulaCardSurface, in: RoundedRectangle(cornerRadius: CornerRadius.xLarge, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: CornerRadius.xLarge, style: .continuous)
                    .strokeBorder(isEditingWords ? Color.tulaBrandFallback.opacity(0.55) : Color.primary.opacity(0.06), lineWidth: 1)
            }
            if let correction, !hasNewWords {
                HStack(alignment: .firstTextBaseline) {
                    Text("Read as “\(correction.fix.text)”")
                        .font(.tula(.footnote))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Spacing.sm)
                    Button("Undo", action: undoCorrection)
                        .buttonStyle(.tulaLink)
                        .accessibilityLabel("Undo, use what was heard")
                }
                .padding(.horizontal, Spacing.sm)
            }
        }
    }

    private var expenses: some View {
        EditableExpenseCard(
            items: $items,
            draft: \.draft,
            openItem: $openItem,
            accounts: accounts,
            categories: categories,
            currencyCode: currencyCode,
            interpreter: { interpreter },
            origins: origins,
            onMoreDetails: items.count == 1 ? { editInFull() } : nil
        )
    }

    private var reviewBar: some View {
        Group {
            if hasNewWords {
                // Saving now would save what was read from the old words.
                wideButton("Update", action: readCorrectedWords)
            } else if items.isEmpty {
                wideButton("Speak Again", action: startOver)
            } else {
                wideButton(items.count > 1 ? "Save \(items.count) Expenses" : "Save", action: save)
            }
        }
        .padding(.top, Spacing.xxl)
        .padding(.bottom, Spacing.sm)
        .adaptiveContentWidth(compactPadding: Spacing.lg)
        .background {
            LinearGradient(colors: [Color.tulaBackground.opacity(0), Color.tulaBackground], startPoint: .top, endPoint: .center)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    private func wideButton(_ title: String, isEnabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.tula(.body, weight: .bold))
                .contentTransition(.numericText())
                .foregroundStyle(isEnabled ? Color.onBrand : Color.secondary)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(Capsule().fill(isEnabled ? Color.tulaBrandFallback : Color(.tertiarySystemFill)))
        }
        .buttonStyle(PressableScaleStyle(scale: 0.98))
        .disabled(!isEnabled)
    }

    // MARK: Listening steps

    /// After "Done" the last words are being checked, whatever was going on before.
    private var shownHearing: Hearing { phase == .finishing ? .checking : hearing }

    /// Runs again whenever the text changes, so a pause is simply this not being interrupted.
    private func followHearing() async {
        guard hasTranscript else { hearing = .listening; return }
        if hearing != .checking || !speech.unsettled.isEmpty {
            hearing = .listening
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            if !speech.unsettled.isEmpty {
                hearing = .checking
                // The engine can sit on its last words until it is told that is all. "Done" tells it, so don't hold people up.
                try? await Task.sleep(for: .seconds(2.5))
                guard !Task.isCancelled else { return }
            }
        }
        hearing = .ready
        timesReady += 1
    }

    private var hasTranscript: Bool { !speech.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func beginListening() {
        Task {
            guard await speech.requestAuthorization() else {
                Haptics.error()
                showingPermissionDenied = true
                return
            }
            speech.contextualPhrases = knownNames
            speech.start()
        }
    }

    /// Accounts and categories first: they are few, and the limit must never drop them. Shops fill what is left.
    private var knownNames: [String] {
        let active = accounts.filter { !$0.isArchived }.map(\.name)
        // The single words too, so "SBI" and "HDFC" aren't spelled out.
        let accountWords = active.flatMap { $0.components(separatedBy: .whitespaces) }.filter { $0.count > 1 }
        let shops = (topMerchants + UserLearningEngine.allMerchantCorrections.values).map(UserLearningEngine.cleanName)
        let all = active + accountWords + categories.filter { !$0.isArchived }.map(\.name) + ["scratch that", "never mind", "start over", "clear that"] + shops
        var seen = Set<String>()
        // Apple reads at most 100.
        return Array(all.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.prefix(100))
    }

    private func finish() {
        guard phase == .listening else { return }
        Haptics.impact()
        phase = .finishing
        Task {
            if await speech.finishListening() { read() }
        }
    }

    private func startOver() {
        Haptics.tap()
        landing?.cancel()
        origins = []
        items = []
        alternative = []
        correction = nil
        openItem = nil
        misheard = nil
        heard = ""
        words = ""
        speech.clearTranscript()
        withAnimation(AppAnimation.adaptive(AppAnimation.gentle)) { phase = .listening }
        beginListening()
    }

    private func cancel() {
        speech.stop()
        onDismiss()
        dismiss()
    }

    // MARK: Reading

    private var interpreter: ExpenseInterpreter {
        ExpenseInterpreter(accounts: accounts, categories: categories, merchantRules: merchantRules, defaultAccount: defaultAccount, itemRules: itemRules)
    }

    /// On the phone, and the same reading every surface uses. What AI adds comes after saving (`EnrichmentQueue`).
    private func read() {
        let text = speech.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        var reading = interpreter.read(text, alternatives: speech.alternatives, spoken: true)
        heard = reading.text
        misheard = (heard, interpreter.unknownItems(in: reading))
        if let fix = VoiceRepair.remembered(for: reading, heard: heard, interpreter: interpreter) {
            correction = (fix, reading, interpreter.unknownItems(in: reading))
            reading = fix.reading
        }
        show(reading)
        land()
        withAnimation(AppAnimation.adaptive(AppAnimation.gentle)) { phase = .review }
        if items.isEmpty { Haptics.error() } else { Haptics.success() }
        let spokenResult = items.isEmpty ? "No amount heard"
            : items.map { [Currency.format($0.draft.amount, code: currencyCode), $0.draft.question].compactMap { $0 }.joined(separator: ". ") }.joined(separator: ", ")
        AccessibilityNotification.Announcement(spokenResult).post()
    }

    /// The icons fly from the wave to their rows. The row with a question opens after that, so nothing moves under them.
    private func land() {
        guard !AppAnimation.reduceMotion else { return }
        origins = wave.startPoints(count: items.count)
        let asking = openItem
        openItem = nil
        landing = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            origins = []
            guard openItem == nil, let asking, items.contains(where: { $0.id == asking }) else { return }
            withAnimation(AppAnimation.cardPhysics) { openItem = asking }
        }
    }

    /// The reading's drafts, with its overall question on the first card.
    private func show(_ reading: ExpenseReading) {
        var drafts = reading.drafts
        if !drafts.isEmpty { drafts[0].question = drafts[0].question ?? reading.question }
        items = drafts.map(ReviewItem.init)
        readItems = items.map(\.id)
        openItem = items.count > 1 ? items.first { $0.draft.question != nil }?.id : nil
        alternative = reading.alternative
        words = heard
    }

    private var hasNewWords: Bool {
        let typed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return !typed.isEmpty && typed != heard
    }

    /// Typed words are taken as written: nothing here was misheard.
    private func readCorrectedWords() {
        isEditingWords = false
        guard hasNewWords else { words = heard; return }
        Haptics.selection()
        let reading = interpreter.read(words.trimmingCharacters(in: .whitespacesAndNewlines))
        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
            heard = reading.text
            correction = nil
            show(reading)
        }
    }

    /// "SPI" corrected to "SBI" is remembered, so it is fixed next time. "Lunch" changed to "dinner" is a change of mind:
    /// only words that made no sense, and now do, count as misheard.
    private func learnCorrectedWords() {
        guard let misheard, misheard.text != heard, !misheard.odd.isEmpty else { return }
        let odd = interpreter.unknownItems(in: interpreter.read(heard))
        if odd.count < misheard.odd.count { EntryRepairMemory().learn(heard: misheard.text, fixed: heard) }
    }

    private func switchReading() {
        Haptics.selection()
        let shown = items.map(\.draft)
        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
            // Choosing the other one answers the question.
            items = alternative.map { draft in
                var draft = draft
                draft.question = draft.waitingQuestion
                return ReviewItem(draft)
            }
            readItems = items.map(\.id)
            openItem = nil
            alternative = shown
        }
    }

    private func undoCorrection() {
        guard let correction else { return }
        Haptics.selection()
        EntryRepairMemory().markFine(correction.odd)
        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) {
            show(correction.heard)
            self.correction = nil
        }
    }

    // MARK: Saving

    private func save() {
        // One that can't be saved is shown, never left behind.
        if let unready = items.first(where: { !$0.draft.isValid }) {
            Haptics.warning()
            withAnimation(AppAnimation.adaptive(AppAnimation.cardPhysics)) { openItem = unready.id }
            return
        }
        // Saved as corrected, so the same mishearing is fixed on this phone next time.
        if let correction { EntryRepairMemory().learn(heard: heard, fixed: correction.fix.text) } else { learnCorrectedWords() }
        let expenses = items.map { item in
            var draft = item.draft
            draft.merchant = draft.merchant.map(UserLearningEngine.cleanName).flatMap { $0.isEmpty ? nil : $0 }
            learnMerchantCorrection(from: item.readMerchant, to: draft.merchant)
            ItemRules.learn(from: draft, in: modelContext)
            let expense = Expense(draft, source: .smartParsed)
            // Queued with the expense, which the host inserts right after this.
            EnrichmentQueue.add(expense, from: draft, alsoHeard: speech.alternatives, meaning: interpreter.meaning, in: modelContext)
            return expense
        }
        if expenses.count > 1 { onSaveMany(expenses) } else if let expense = expenses.first { onSave(expense) }
        dismiss()
    }

    private func editInFull() {
        guard let item = items.first, item.draft.isValid else { return }
        Haptics.selection()
        onEdit(Expense(item.draft, source: .smartParsed))
        dismiss()
    }

    /// A shop's name that was changed here is remembered, so the same mishearing resolves next time.
    private func learnMerchantCorrection(from raw: String, to corrected: String?) {
        guard let corrected, !raw.isEmpty, raw.lowercased() != corrected.lowercased() else { return }
        UserLearningEngine.learnMerchantCorrection(raw: raw, corrected: corrected)
    }
}

/// Things to say, one at a time, until something is said.
private struct VoiceExamples: View {
    struct Example: Equatable {
        let say: String
        let shows: String
    }

    let examples: [Example]
    @State private var index = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The tallest one keeps the space, so nothing below moves as they change.
        ZStack(alignment: .topLeading) {
            ForEach(examples.indices, id: \.self) { i in line(examples[i]).hidden() }
            line(examples[min(index, examples.count - 1)])
                .id(index)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .offset(y: 14).combined(with: .opacity),
                                                                  removal: .offset(y: -10).combined(with: .opacity)))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("For example: " + examples.map(\.say).joined(separator: ". "))
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3.2))
                guard !Task.isCancelled else { return }
                withAnimation(AppAnimation.adaptive(AppAnimation.gentle)) { index = (index + 1) % examples.count }
            }
        }
    }

    private func line(_ example: Example) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text("“\(example.say)”").font(.tula(.title3, weight: .semibold)).foregroundStyle(.primary)
            Text(example.shows).font(.tula(.subheadline)).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What the microphone is doing with what it hears.
private enum Hearing {
    case listening
    /// A pause, with the last words still being settled.
    case checking
    /// A pause, and nothing left to settle. It still listens.
    case ready

    var name: String {
        switch self {
        case .listening: "Listening"
        case .checking: "Checking"
        case .ready: "Got it"
        }
    }
}

/// A dot that breathes, and swells with the voice; moving dots while words are checked; a tick when they are in.
private struct HearingStatus: View {
    let hearing: Hearing
    /// 0 to 1.
    let level: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: Spacing.sm) {
            mark.frame(width: 20, height: 20).accessibilityHidden(true)
            Text(hearing.name)
                .font(.tula(.footnote, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .contentTransition(.opacity)
        }
        .motionSafeAnimation(AppAnimation.snappy, value: hearing)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var swell: CGFloat { reduceMotion ? 0 : 0.35 * min(level, 1) }

    @ViewBuilder private var mark: some View {
        switch hearing {
        case .listening:
            TimelineView(.animation(paused: reduceMotion)) { timeline in
                let breath = reduceMotion ? 0.5 : (sin(timeline.date.timeIntervalSinceReferenceDate * 2.4) + 1) / 2
                ZStack {
                    Circle().fill(Color.tulaBrandFallback.opacity(0.25))
                        .scaleEffect(0.5 + 0.15 * CGFloat(breath) + swell)
                    Circle().fill(Color.tulaBrandFallback).frame(width: 8, height: 8)
                }
            }
            .transition(.scale.combined(with: .opacity))
        case .checking:
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(Color.tulaBrandFallback)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion)
                .transition(.scale.combined(with: .opacity))
        case .ready:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .transition(.scale.combined(with: .opacity))
        }
    }
}

/// How many and how much, set like Home's month total. It counts up when it appears.
private struct ReviewTotal: View {
    let count: Int
    let total: Double
    let currencyCode: String
    @State private var hasAppeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(count == 1 ? "New expense" : "\(count) expenses")
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
            HeroAmountText(amount: hasAppeared ? total : 0, currencyCode: currencyCode, size: 40)
        }
        .onAppear { hasAppeared = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count == 1 ? "New expense" : "\(count) expenses"), \(Currency.format(total, code: currencyCode))")
        .accessibilityAddTraits(.isHeader)
    }
}
