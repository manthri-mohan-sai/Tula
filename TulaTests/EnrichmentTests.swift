import Foundation
import Testing
@testable import Tula

@MainActor
@Suite("Enrichment contract")
struct EnrichmentContractTests {
    private let now = Date(timeIntervalSince1970: 1_798_650_000)       // 30 Dec 2026, 17:00 UTC
    private let request = EnrichmentRequest(taskID: UUID(), text: "pioneer 180 and milk 60 at DMart",
                                            subjects: [.init(kind: .item, name: "pioneer"), .init(kind: .item, name: "milk")], categories: ["Groceries", "Health"])

    private func row(_ i: Int, _ name: String, _ category: String = "Groceries", sure: Bool = true) -> [String: Any] {
        ["i": i, "name": name, "category": category, "sure": sure]
    }
    private func answer(_ rows: [[String: Any]]) -> EnrichmentAnswer? { EnrichmentAnswer(json: ["items": rows], for: request) }

    @Test("a good answer, in any order")
    func good() {
        let got = answer([row(1, "Milk"), row(0, "paneer", sure: false)])
        #expect(got?.items.map(\.suggestion) == ["paneer", nil])
        #expect(got?.items.map(\.isSure) == [false, true])
    }

    @Test("anything outside the contract is refused whole")
    func refused() {
        var extra = row(0, "pioneer"); extra["amount"] = 47
        #expect(answer([extra, row(1, "milk")]) == nil)
        #expect(EnrichmentAnswer(json: ["items": [row(0, "pioneer"), row(1, "milk")], "account": "SBI"], for: request) == nil)
        #expect(answer([row(0, "pioneer")]) == nil)
        #expect(answer([row(0, "pioneer"), row(0, "milk")]) == nil)
        #expect(answer([row(0, "pioneer"), row(2, "milk")]) == nil)
        #expect(answer([row(0, "pioneer", "Luxury"), row(1, "milk")]) == nil)
        #expect(EnrichmentAnswer(json: ["text": "ok"], for: request) == nil)
    }

    @Test("a suggestion can't bring a new figure, and a shop never gets one")
    func suggestions() {
        #expect(answer([row(0, "paneer 500 g"), row(1, "milk")])?.items[0].suggestion == nil)
        #expect(answer([row(0, "Pioneer"), row(1, "milk")])?.items[0].suggestion == nil)
        let shop = EnrichmentRequest(taskID: UUID(), text: "80 at DMart", subjects: [.init(kind: .shop, name: "DMart")], categories: ["Groceries"])
        #expect(EnrichmentAnswer(json: ["items": [row(0, "Reliance")]], for: shop)?.items[0].suggestion == nil)
    }

    @Test("a category is set only when every item is sure and one category covers most of it")
    func bill() {
        #expect(answer([row(0, "pioneer"), row(1, "milk")])?.billCategory(prices: [nil, nil]) == "Groceries")
        #expect(answer([row(0, "pioneer", sure: false), row(1, "milk")])?.billCategory(prices: [nil, nil]) == nil)
        // The word is in doubt, so what it costs under is too.
        #expect(answer([row(0, "paneer"), row(1, "milk")])?.billCategory(prices: [nil, nil]) == nil)
        #expect(answer([row(0, "pioneer", "Health"), row(1, "milk")])?.billCategory(prices: [180, 60]) == "Health")
        #expect(answer([row(0, "pioneer", "Health"), row(1, "milk")])?.billCategory(prices: [180, nil]) == nil)
    }

    @Test("only what the server accepts is sent")
    func sendable() {
        #expect(request.isSendable)
        #expect(!EnrichmentRequest(taskID: UUID(), text: "x", subjects: [], categories: ["Food"]).isSendable)
        #expect(!EnrichmentRequest(taskID: UUID(), text: String(repeating: "x", count: 301), subjects: request.subjects, categories: ["Food"]).isSendable)
    }

    @Test("retries wait longer each time, then stop")
    func retries() {
        func next(_ f: EnrichmentFailure, _ attempts: Int = 0, savedAgo: TimeInterval = 0) -> EnrichmentRetry.Step {
            EnrichmentRetry.next(after: f, attempts: attempts, savedAt: now - savedAgo, now: now)
        }
        #expect(next(.busy) == .retry(at: now + 30, counts: true))
        #expect(next(.busy, 3) == .retry(at: now + 3_600, counts: true))
        #expect(next(.busy, 6) == .stop)
        #expect(next(.invalid) == .retry(at: now + 30, counts: true))
        #expect(next(.invalid, 1) == .stop)
        #expect(next(.notAllowed) == .stop)
        // A long flight must not use up the attempts.
        #expect(next(.offline, 5) == .retry(at: now + 60, counts: false))
        #expect(next(.offline, savedAgo: 7 * 86_400) == .stop)
        #expect(next(.dailyLimit) == .retry(at: Date(timeIntervalSince1970: 1_798_675_200), counts: false))
        #expect(next(.monthlyLimit) == .retry(at: Date(timeIntervalSince1970: 1_798_761_600), counts: false))
        #expect(next(.monthlyLimit, savedAgo: 6 * 86_400) == .stop)
    }
}

@MainActor
@Suite("What is known offline")
struct ItemMeaningTests {
    private let categories = SeedData.defaultCategories.map { Category(name: $0.name, iconKey: $0.icon, colorHex: $0.color) }

    private func verdict(_ names: [String], prices: [Double]? = nil, shop: String? = nil, remembered: [String: String] = [:]) -> String {
        let memory = remembered.compactMapValues { name in categories.first { $0.name == name } }
        let items = names.enumerated().map { ItemDraft(name: $1, linePrice: prices?[$0]) }
        switch ItemMeaning(categories: categories, rules: [], remembered: memory).verdict(items: items, shop: shop) {
        case .settled(let c): return c.name
        case .mixed(let c): return c.map(\.name).joined(separator: "+")
        case .unknown: return "?"
        }
    }

    @Test("whole names only: part of a name is never a guess", arguments: [
        ("sugar", "Groceries"), ("milk", "Groceries"), ("medicines", "Health"), ("biryani", "Food"), ("hair oil", "Personal Care"), ("toor dal", "Groceries"),
        ("rent", "Rent"), ("groceries", "Groceries"),
        ("sugar medicines", "?"), ("rice cooker", "?"), ("engine oil", "?"), ("oil for hair", "?"), ("6x", "?"), ("pioneer", "?"), ("wine glass", "?"),
    ] as [(String, String)])
    func wholeNames(item: String, expected: String) { #expect(verdict([item]) == expected) }

    @Test("the person's answer comes first")
    func memory() {
        #expect(verdict(["engine oils"], remembered: ["engine oil": "Transport"]) == "Transport")
        #expect(verdict(["milk"], remembered: ["milk": "Food"]) == "Food")
    }

    @Test("several items: the larger part decides, a draw or an unknown doesn't")
    func several() {
        #expect(verdict(["milk", "bread"]) == "Groceries")
        #expect(verdict(["milk", "medicines"]) == "Groceries+Health")
        #expect(verdict(["milk", "medicines"], prices: [60, 220]) == "Health")
        #expect(verdict(["milk", "engine oil"]) == "?")
    }
}
