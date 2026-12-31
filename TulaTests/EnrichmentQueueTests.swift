import Foundation
import SwiftData
import Testing
@testable import Tula

@MainActor
@Suite("Enrichment queue")
struct EnrichmentQueueTests {
    /// Stands in for the AI, the network and the clock.
    @MainActor
    private final class World {
        var online = true
        var now = Date(timeIntervalSince1970: 1_798_650_000)
        var asked: [EnrichmentRequest] = []
        var reply: Result<String, EnrichmentFailure> = .success("Groceries")
        /// Runs while the answer is on its way.
        var meanwhile: () async -> Void = {}
        /// What the AI thinks was said instead.
        var meant: String?
        let memory = EntryRepairMemory(defaults: UserDefaults(suiteName: "EnrichmentQueueTests.\(UUID())")!)
        let container: ModelContainer
        private(set) var queue: EnrichmentQueue!

        init() throws {
            container = try EnrichmentQueueTests.makeContainer()
            queue = makeQueue()
            let context = ModelContext(container)
            for name in ["Groceries", "Health"] { context.insert(Category(name: name, iconKey: "cart.fill", colorHex: "#000000")) }
            try context.save()
        }

        func makeQueue() -> EnrichmentQueue {
            EnrichmentQueue(ask: { [self] request in
                asked.append(request)
                await meanwhile()
                switch reply {
                case .failure(let failure): return .failure(failure)
                case .success(let category):
                    let rows = request.subjects.enumerated().map { ["i": $0.offset, "name": meant ?? $0.element.name, "category": category, "sure": true] as [String: Any] }
                    return EnrichmentAnswer(json: ["items": rows], for: request).map(Result.success) ?? .failure(.invalid)
                }
            }, memory: memory, isOnline: { [self] in online }, now: { [self] in now })
        }

        @discardableResult
        func log(_ item: String, setUp: (Expense) -> Void = { _ in }) throws -> UUID {
            let context = ModelContext(container)
            let expense = Expense(amount: 180)
            expense.items = [LineItem(name: item)]
            expense.rawInput = "\(item) 180"
            setUp(expense)
            context.insert(expense)
            EnrichmentQueue.add(expense, in: context, now: now)
            try context.save()
            return expense.id
        }

        func edit(_ id: UUID, _ change: (Expense, ModelContext) throws -> Void) throws {
            let context = ModelContext(container)
            try change(#require(context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.id == id })).first), context)
            try context.save()
        }

        func category(_ id: UUID) throws -> String? {
            try ModelContext(container).fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.id == id })).first?.category?.name
        }
        var tasks: [EnrichmentTask] { get throws { try ModelContext(container).fetch(FetchDescriptor<EnrichmentTask>()) } }

        func run() async { queue.attach(container); await queue.drain(); await queue.drain() }
    }

    private static func makeContainer() throws -> ModelContainer {
        try ModelContainer(for: SharedStorage.schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    @Test("an answer fills the category and ends the task")
    func answered() async throws {
        let world = try World(), id = try world.log("ghee")
        #expect(try world.category(id) == nil)
        await world.run()
        #expect(try world.category(id) == "Groceries")
        #expect(try world.tasks.isEmpty)
        #expect(world.asked.count == 1)
    }

    @Test("offline: saved, nothing sent, asked when the network is back")
    func offline() async throws {
        let world = try World(), id = try world.log("ghee")
        world.online = false
        await world.run()
        #expect(world.asked.isEmpty)
        #expect(try world.tasks.count == 1)
        world.online = true
        await world.queue.drain()
        #expect(try world.category(id) == "Groceries")
    }

    @Test("work left when Tula was closed is picked up by the next launch")
    func relaunch() async throws {
        let world = try World(), id = try world.log("ghee")
        world.reply = .failure(.busy)
        await world.run()
        world.reply = .success("Groceries")
        world.now += 31
        let next = world.makeQueue()
        next.attach(world.container)
        await next.drain()
        await next.drain()
        #expect(try world.category(id) == "Groceries")
    }

    @Test("a failure is retried under the same id, not before its time, and not for ever")
    func retries() async throws {
        let world = try World(), id = try world.log("ghee")
        world.reply = .failure(.busy)
        await world.run()
        #expect(world.asked.count == 1)
        for _ in 0..<20 { world.now += 86_400 / 2; await world.queue.drain() }
        #expect(try world.tasks.isEmpty)
        #expect(world.asked.count == 7)
        #expect(Set(world.asked.map(\.taskID)).count == 1)
        #expect(try world.category(id) == nil)
    }

    @Test("adding the same expense twice, or waking twice, asks once")
    func duplicates() async throws {
        let world = try World(), id = try world.log("ghee")
        try world.edit(id) { expense, context in EnrichmentQueue.add(expense, in: context) }
        #expect(try world.tasks.count == 1)
        world.meanwhile = { await world.queue.drain() }
        await world.run()
        #expect(world.asked.count == 1)
    }

    @Test("a payment message is never sent to AI")
    func paymentMessage() async throws {
        let world = try World()
        try world.log("ghee") {
            $0.items = []
            $0.merchant = "KAVYA S"
            $0.rawInput = "Your A/c XX9876 is debited with INR 180.00 on 30-12-26. Avl Bal INR 12,345.67. Info: UPI/P2A/434512345678/KAVYA S"
        }
        #expect(try world.tasks.isEmpty)
        await world.run()
        #expect(world.asked.isEmpty)
    }

    @Test("a late second answer to a finished task changes nothing")
    func secondAnswer() async throws {
        let world = try World(), id = try world.log("ghee")
        let other = world.makeQueue()
        var nested = false
        world.meanwhile = {
            guard !nested else { return }
            nested = true
            other.attach(world.container)
            await other.drain()
            world.reply = .success("Health")
        }
        world.queue.attach(world.container)
        await world.queue.drain()
        #expect(world.asked.count == 2)
        #expect(try world.category(id) == "Groceries")
    }

    @Test("what the person changed while waiting stands", arguments: ["category", "item", "reviewed", "shop"])
    func staleAnswer(change: String) async throws {
        let world = try World(), id = try world.log("ghee")
        world.meanwhile = {
            try? world.edit(id) { expense, context in
                switch change {
                case "category": expense.category = try context.fetch(FetchDescriptor<Tula.Category>()).first { $0.name == "Health" }
                case "item": expense.items[0].name = "cough syrup"
                case "reviewed": expense.reviewedAt = .now
                default: expense.merchant = "Apollo"
                }
            }
        }
        await world.run()
        #expect(try world.category(id) == (change == "category" ? "Health" : nil))
        #expect(try world.tasks.isEmpty)
    }

    @Test("a changed amount doesn't throw the answer away, and the answer doesn't touch the amount")
    func amountEdited() async throws {
        let world = try World(), id = try world.log("ghee")
        world.meanwhile = { try? world.edit(id) { expense, _ in expense.amount = 250 } }
        await world.run()
        #expect(try world.category(id) == "Groceries")
        try world.edit(id) { expense, _ in #expect(expense.amount == 250) }
    }

    @Test("deleted while waiting: stays deleted")
    func deleted() async throws {
        let world = try World(), id = try world.log("ghee")
        world.meanwhile = { try? world.edit(id) { expense, context in context.delete(expense) } }
        await world.run()
        #expect(try ModelContext(world.container).fetch(FetchDescriptor<Expense>()).isEmpty)
        #expect(try world.tasks.isEmpty)
    }

    @Test("a private expense is never asked about")
    func privateExpense() async throws {
        let world = try World()
        try world.log("ghee") { $0.isPrivate = true }
        await world.run()
        #expect(world.asked.isEmpty)
        #expect(try world.tasks.isEmpty)
    }

    @Test("private categories and vault accounts are not named in a request")
    func privateNames() throws {
        let expense = Expense(amount: 180)
        expense.items = [LineItem(name: "ghee")]
        expense.rawInput = "ghee 180 from Locker"
        let task = EnrichmentTask(expenseID: expense.id, stamp: "", alsoHeard: ["gee 180 from locker", "gee 180"], now: .now)
        var scope = PrivacyScope()
        scope.vaultAccountNames = ["locker"]
        let request = EnrichmentRequest(task: task, expense: expense, categories: [], scope: scope)
        #expect(request.text == "ghee")
        #expect(request.alternatives == ["gee 180"])
    }

    // MARK: Guesses

    private func queued(_ item: String, guess: String?, picked: Bool = false, isOn: Bool = true, in world: World) throws -> UUID {
        let context = ModelContext(world.container)
        let categories = try context.fetch(FetchDescriptor<Tula.Category>())
        var draft = ExpenseDraft(amount: 180, date: world.now, merchant: nil, note: nil, items: [ItemDraft(name: item)],
                                 category: categories.first { $0.name == guess }, account: nil, rawInput: "\(item) 180",
                                 confidence: ParseConfidence(amount: .high, merchant: .low, category: .low, account: .low))
        if picked, let category = draft.category { draft.pick(category) }
        let expense = Expense(amount: 180)
        expense.items = [LineItem(name: item)]
        expense.rawInput = draft.rawInput
        expense.category = draft.category
        context.insert(expense)
        EnrichmentQueue.add(expense, from: draft, meaning: ItemMeaning(categories: categories, rules: [], remembered: [:]), in: context, isOn: isOn)
        try context.save()
        world.now = .now
        return expense.id
    }

    @Test("AI is asked only about what isn't known, isn't picked and isn't on Free")
    func whoIsAsked() throws {
        let world = try World()
        _ = try queued("sugar medicines", guess: "Groceries", picked: true, in: world)
        _ = try queued("sugar medicines", guess: "Groceries", isOn: false, in: world)
        let known = try queued("milk", guess: nil, in: world)
        #expect(try world.category(known) == "Groceries")
        #expect(try world.tasks.isEmpty)
        _ = try queued("sugar medicines", guess: "Groceries", in: world)
        #expect(try world.tasks.count == 1)
    }

    @Test("a guessed category gives way to a sure answer")
    func guesses() async throws {
        let world = try World()
        world.reply = .success("Health")
        let guessed = try queued("sugar medicines", guess: "Groceries", in: world)
        await world.run()
        #expect(try world.category(guessed) == "Health")
        #expect(world.asked.count == 1)
    }

    @Test("a guess the person corrects while waiting stays corrected")
    func correctedGuess() async throws {
        let world = try World(), id = try queued("sugar medicines", guess: "Groceries", in: world)
        world.meanwhile = {
            try? world.edit(id) { expense, context in expense.category = try context.fetch(FetchDescriptor<Tula.Category>()).first { $0.name == "Health" } }
        }
        await world.run()
        #expect(try world.category(id) == "Health")
    }

    // MARK: Did you mean…?

    @Test("a misheard word is offered, not applied, and accepting it changes the item, its category and nothing else")
    func accept() async throws {
        let world = try World(), id = try world.log("Pioneer")
        world.meant = "paneer"
        await world.run()
        let offer = try #require(world.queue.offers.first)
        #expect(offer.heard == "Pioneer" && offer.meant == "paneer" && offer.expenseID == id)
        try world.edit(id) { expense, _ in #expect(expense.items[0].name == "Pioneer" && expense.category == nil) }

        world.queue.accept(offer, in: ModelContext(world.container))
        try world.edit(id) { expense, _ in
            #expect(expense.items[0].name == "Paneer")
            #expect(expense.amount == 180)
            #expect(expense.category?.name == "Groceries")
        }
        #expect(world.queue.offers.isEmpty)
        #expect(try world.tasks.isEmpty)
        #expect(world.memory.fix("pioneer 90") == "paneer 90")
    }

    @Test("an offer survives closing Tula, and is asked for only once")
    func offerSurvives() async throws {
        let world = try World()
        try world.log("Pioneer")
        world.meant = "paneer"
        await world.run()
        let next = world.makeQueue()
        next.attach(world.container)
        await next.drain()
        #expect(next.offers.count == 1)
        #expect(world.asked.count == 1)
    }

    @Test("\"keep it\" is remembered: the same word isn't questioned again")
    func decline() async throws {
        let world = try World(), id = try world.log("Pioneer")
        world.meant = "paneer"
        await world.run()
        world.queue.decline(try #require(world.queue.offers.first), in: ModelContext(world.container))
        try world.edit(id) { expense, _ in #expect(expense.items[0].name == "Pioneer") }
        try world.log("Pioneer")
        await world.run()
        #expect(world.queue.offers.isEmpty)
    }

    @Test("an offer goes when the person edits the item, or after a week")
    func offerExpires() async throws {
        let world = try World(), id = try world.log("Pioneer")
        world.meant = "paneer"
        try world.log("pie near")
        await world.run()
        #expect(world.queue.offers.count == 2)
        try world.edit(id) { expense, _ in expense.items[0].name = "Speaker" }
        await world.queue.drain()
        #expect(world.queue.offers.count == 1)
        world.now += 8 * 86_400
        await world.queue.drain()
        #expect(world.queue.offers.isEmpty)
        #expect(try world.tasks.isEmpty)
    }

    @Test("nothing is queued when the category is known")
    func known() throws {
        let world = try World(), context = ModelContext(world.container)
        let expense = Expense(amount: 10)
        expense.items = [LineItem(name: "ghee")]
        expense.category = try context.fetch(FetchDescriptor<Tula.Category>()).first
        context.insert(expense)
        EnrichmentQueue.add(expense, in: context)
        try context.save()
        #expect(try world.tasks.isEmpty)
    }
}
