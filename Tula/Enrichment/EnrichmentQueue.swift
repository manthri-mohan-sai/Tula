import Foundation
import Observation
import SwiftData

/// Asks what was bought, for expenses that are already saved. The work list is `EnrichmentTask` rows, not memory, so
/// a task outlives the app being closed: every launch, foreground and return of the network picks up what is left.
@MainActor
@Observable
final class EnrichmentQueue {
    typealias Ask = @MainActor (EnrichmentRequest) async -> Result<EnrichmentAnswer, EnrichmentFailure>

    /// Sync ranks saves by this author below any edit a person made (`CloudSyncCenter.ingestHistory`).
    nonisolated static let author = "enrichment"
    /// The shortest pause between two rounds.
    private static let shortestWait: TimeInterval = 30

    static let shared = EnrichmentQueue(ask: EnrichmentReader.ask, isOnline: { NetworkMonitor.shared.isConnected },
                                        onApplied: { WidgetRefresh.refresh(using: $0) })

    /// A word that was probably said instead. Nothing changes until the person taps it.
    struct Offer: Identifiable, Equatable {
        let id: UUID
        let expenseID: UUID
        let heard: String
        let meant: String
        let amount: Double
        let currencyCode: String
    }

    private(set) var offers: [Offer] = []

    private let ask: Ask
    private let memory: EntryRepairMemory
    private let isOnline: @MainActor () -> Bool
    private let now: @MainActor () -> Date
    private let onApplied: @MainActor (ModelContext) -> Void

    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private var isDraining = false
    /// Woken during a round: look again before stopping.
    @ObservationIgnored private var again = false
    @ObservationIgnored private var timer: Task<Void, Never>?

    init(ask: @escaping Ask, memory: EntryRepairMemory = EntryRepairMemory(), isOnline: @escaping @MainActor () -> Bool, now: @escaping @MainActor () -> Date = { .now },
         onApplied: @escaping @MainActor (ModelContext) -> Void = { _ in }) {
        self.ask = ask
        self.memory = memory
        self.isOnline = isOnline
        self.now = now
        self.onApplied = onApplied
    }

    // MARK: Adding

    /// For an entry just read from text or speech. What is known for certain needs no AI; a guess is kept, and checked.
    static func add(_ expense: Expense, from draft: ExpenseDraft, alsoHeard: [String] = [], meaning: ItemMeaning, in context: ModelContext,
                    isOn: Bool? = nil) {
        guard !draft.categoryPicked else { return }
        switch meaning.verdict(items: draft.items, shop: draft.merchant) {
        case .settled(let category): expense.category = expense.category ?? category
        case .mixed: break
        case .unknown:
            guard isOn ?? EnrichmentReader.isOn else { return }
            add(expense, isGuess: true, alsoHeard: alsoHeard, in: context)
        }
    }

    /// Adds the question to `context` without saving, so the caller's one save stores the expense and its task together.
    /// - Parameter isGuess: the category came from a rule of thumb, so a sure answer may replace it.
    static func add(_ expense: Expense, isGuess: Bool = false, alsoHeard: [String] = [], in context: ModelContext, now: Date = .now) {
        guard expense.category == nil || isGuess, expense.reviewedAt == nil, !expense.enrichmentSubjects.isEmpty else { return }
        // A payment message holds account digits, a balance and often a person's name.
        guard !TextEvidence(expense.rawInput ?? "").hasPaymentTrace else { return }
        let id = expense.id
        for old in (try? context.fetch(FetchDescriptor<EnrichmentTask>(predicate: #Predicate { $0.expenseID == id }))) ?? [] {
            if old.stamp == expense.enrichmentStamp { return }
            context.delete(old)
        }
        context.insert(EnrichmentTask(expenseID: id, stamp: expense.enrichmentStamp, alsoHeard: alsoHeard, now: now))
    }

    // MARK: Running

    func attach(_ container: ModelContainer) {
        self.container = container
        wake()
    }

    func wake() { Task { await drain() } }

    func drain() async {
        guard let container else { return }
        guard !isDraining else { again = true; return }
        isDraining = true
        repeat {
            again = false
            guard isOnline() else { break }
            for id in due(in: container) { await run(id, in: container) }
        } while again
        isDraining = false
        refreshOffers(in: container)
        scheduleNext(in: container)
    }

    private func due(in container: ModelContainer) -> [UUID] {
        let now = now()
        let tasks = try? makeContext(container).fetch(FetchDescriptor<EnrichmentTask>(predicate: #Predicate { $0.suggestion == nil && $0.nextTry <= now },
                                                                                     sortBy: [SortDescriptor(\.createdAt)]))
        return (tasks ?? []).map(\.id)
    }

    private func run(_ id: UUID, in container: ModelContainer) async {
        guard let request = request(for: id, in: makeContext(container)) else { return }
        let result = await ask(request)
        // Anything may have happened while waiting, so the task and the expense are read again.
        finish(id, request, result, in: makeContext(container))
    }

    private func request(for id: UUID, in context: ModelContext) -> EnrichmentRequest? {
        guard let (task, expense) = open(id, in: context) else { return nil }
        let request = EnrichmentRequest(task: task, expense: expense, categories: askable(in: context), scope: PrivacyScope.make(in: context))
        guard request.isSendable else { drop(task, in: context); return nil }
        return request
    }

    private func finish(_ id: UUID, _ request: EnrichmentRequest, _ result: Result<EnrichmentAnswer, EnrichmentFailure>, in context: ModelContext) {
        guard let (task, expense) = open(id, in: context) else { return }
        switch result {
        case .success(let answer):
            let changed = apply(answer, to: expense, categories: askable(in: context))
            if let (heard, meant, category) = suggestion(in: answer, for: request, categories: askable(in: context)) {
                task.suggestion = meant
                task.suggestedFor = heard
                task.suggestedCategoryID = category?.id
                try? context.save()
            } else {
                drop(task, in: context)
            }
            if changed { onApplied(context) }
        case .failure(let failure):
            switch EnrichmentRetry.next(after: failure, attempts: task.attempts, savedAt: task.createdAt, now: now()) {
            case .stop: drop(task, in: context)
            case .retry(let at, let counts):
                task.nextTry = at
                if counts { task.attempts += 1 }
                try? context.save()
            }
        }
    }

    /// Only categories. A suggested name is never written here.
    private func apply(_ answer: EnrichmentAnswer, to expense: Expense, categories: [Category]) -> Bool {
        let items = expense.enrichmentItems
        guard let name = answer.billCategory(prices: items.map(\.price)), let category = categories.first(where: { $0.name == name }) else { return false }
        expense.category = category
        for (item, read) in zip(items, answer.items) where item.categoryID == nil && read.category != name {
            item.categoryID = categories.first { $0.name == read.category }?.id
        }
        return true
    }

    /// The first word that looks misheard, unless the person already said it was right.
    private func suggestion(in answer: EnrichmentAnswer, for request: EnrichmentRequest, categories: [Category]) -> (heard: String, meant: String, category: Category?)? {
        for (subject, item) in zip(request.subjects, answer.items) {
            guard let meant = item.suggestion, !memory.isFine(subject.name.lowercased()) else { continue }
            // Which category a bill of several items belongs to is not one item's to say.
            return (subject.name, meant, request.subjects.count == 1 ? categories.first { $0.name == item.category } : nil)
        }
        return nil
    }

    /// The task and its expense, while the question still stands. Deleted, made private, or its items, shop or category
    /// changed by the person: the task goes, and so does any answer on its way.
    private func open(_ id: UUID, in context: ModelContext) -> (EnrichmentTask, Expense)? {
        guard let task = try? context.fetch(FetchDescriptor<EnrichmentTask>(predicate: #Predicate { $0.id == id })).first else { return nil }
        let expenseID = task.expenseID
        guard let expense = try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.id == expenseID })).first,
              expense.enrichmentStamp == task.stamp, !PrivacyScope.make(in: context).isPrivate(expense) else {
            drop(task, in: context)
            return nil
        }
        return (task, expense)
    }

    private func drop(_ task: EnrichmentTask, in context: ModelContext) {
        context.delete(task)
        try? context.save()
    }

    private func askable(in context: ModelContext) -> [Category] {
        ((try? context.fetch(FetchDescriptor<Category>())) ?? []).filter { !$0.isArchived && !$0.isPrivate && (1...60).contains($0.name.count) }
    }

    private func makeContext(_ container: ModelContainer) -> ModelContext {
        let context = ModelContext(container)
        context.author = Self.author
        context.autosaveEnabled = false
        return context
    }

    private func scheduleNext(in container: ModelContainer) {
        timer?.cancel()
        // Offline: the network coming back wakes the queue.
        guard isOnline() else { return }
        var descriptor = FetchDescriptor<EnrichmentTask>(predicate: #Predicate { $0.suggestion == nil }, sortBy: [SortDescriptor(\.nextTry)])
        descriptor.fetchLimit = 1
        guard let next = try? makeContext(container).fetch(descriptor).first?.nextTry else { return }
        let wait = max(next.timeIntervalSince(now()), Self.shortestWait)
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            if !Task.isCancelled { self?.wake() }
        }
    }
}

// MARK: - Did you mean…?

extension EnrichmentQueue {
    /// The offers that still stand. One goes when its expense is edited or deleted, or after a week.
    private func refreshOffers(in container: ModelContainer) {
        let context = makeContext(container)
        let answered = (try? context.fetch(FetchDescriptor<EnrichmentTask>(predicate: #Predicate { $0.suggestion != nil }, sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        let standing = answered.map(\.id).compactMap { id -> Offer? in
            guard let (task, expense) = open(id, in: context), let heard = task.suggestedFor, let meant = task.suggestion else { return nil }
            guard now().timeIntervalSince(task.createdAt) < EnrichmentRetry.lifetime else { drop(task, in: context); return nil }
            return Offer(id: id, expenseID: expense.id, heard: heard, meant: meant, amount: expense.amount, currencyCode: expense.account?.currencyCode ?? "INR")
        }
        if standing != offers { offers = standing }
    }

    /// The person's own edit, so it is saved without this queue's author and wins in sync.
    func accept(_ offer: Offer, in context: ModelContext) {
        defer { close(offer, in: context) }
        let id = offer.id, expenseID = offer.expenseID
        guard let task = try? context.fetch(FetchDescriptor<EnrichmentTask>(predicate: #Predicate { $0.id == id })).first,
              let expense = try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.id == expenseID })).first,
              expense.enrichmentStamp == task.stamp, let item = expense.enrichmentItems.first(where: { $0.name == offer.heard }) else { return }
        item.name = offer.meant.capitalized
        if let categoryID = task.suggestedCategoryID,
           let category = try? context.fetch(FetchDescriptor<Category>(predicate: #Predicate { $0.id == categoryID })).first {
            expense.category = category
        }
        memory.learn(heard: offer.heard, fixed: offer.meant)
        onApplied(context)
    }

    func decline(_ offer: Offer, in context: ModelContext) {
        memory.markFine([offer.heard.lowercased()])
        close(offer, in: context)
    }

    private func close(_ offer: Offer, in context: ModelContext) {
        let id = offer.id
        if let task = try? context.fetch(FetchDescriptor<EnrichmentTask>(predicate: #Predicate { $0.id == id })).first { context.delete(task) }
        context.safeSave()
        offers.removeAll { $0.id == id }
    }
}

extension ExpenseInterpreter {
    var meaning: ItemMeaning { ItemMeaning(categories: categories.filter { !$0.isArchived }, rules: merchantRules, remembered: rememberedItems) }
}

// MARK: - What is asked

extension Expense {
    /// In a fixed order: items made in the same instant have no other.
    var enrichmentItems: [LineItem] { items.sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) } }

    var enrichmentSubjects: [EnrichmentRequest.Subject] {
        let named = enrichmentItems.map { EnrichmentRequest.Subject(kind: .item, name: String($0.name.prefix(60))) }
        if !named.isEmpty { return named.contains { $0.name.isEmpty } ? [] : named }
        return merchant.flatMap { $0.isEmpty ? nil : [.init(kind: .shop, name: String($0.prefix(60)))] } ?? []
    }

    /// What the question was about. Any screen, and sync, may change an expense, so the change is seen here instead of
    /// every one of them having to count versions.
    var enrichmentStamp: String {
        let parts = [category?.id.uuidString, reviewedAt.map { "\($0.timeIntervalSinceReferenceDate)" }, merchant]
            + enrichmentItems.flatMap { [$0.name, $0.categoryID?.uuidString] }
        return parts.map { $0 ?? "-" }.joined(separator: "\u{1F}")
    }
}

extension EnrichmentRequest {
    init(task: EnrichmentTask, expense: Expense, categories: [Category], scope: PrivacyScope) {
        let hidden = scope.vaultAccountNames.union(scope.privateCategoryNames)
        func isOpen(_ text: String) -> Bool { let text = text.lowercased(); return !hidden.contains { text.contains($0) } }

        let subjects = expense.enrichmentSubjects, listed = Array(categories.prefix(40))
        // The sentence helps, but it may be long, or name an account that never leaves the phone.
        let said = expense.rawInput?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let plain = subjects.map(\.name).joined(separator: ", ") + (subjects.first?.kind == .item ? expense.merchant.map { " at \($0)" } ?? "" : "")
        self.init(taskID: task.id, text: !said.isEmpty && said.count <= Self.longestText && isOpen(said) ? said : plain,
                  subjects: subjects, categories: listed.map(\.name),
                  alternatives: Array(task.alsoHeard.filter { $0.count <= Self.longestText && isOpen($0) }.prefix(3)),
                  categoryGuide: CategoryHint.formatList(listed.map { ($0.name, $0.iconKey) }))
    }
}
