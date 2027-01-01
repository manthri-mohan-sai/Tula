import Foundation
import Testing
@testable import Tula

@Suite("Messages from the server")
struct AppMessageTests {
    private let now = Date(timeIntervalSince1970: 1_798_800_000) // 2027-01-01

    private func message(_ id: String, kind: String = "service", open: String? = nil, button: String? = nil,
                         expiresAt: String = "2027-02-01T00:00:00Z") -> AppMessage? {
        AppMessage(id: id, kind: kind, title: "Title", body: "Body", open: open, button: button, expiresAt: expiresAt)
    }

    // MARK: Reading

    @Test("reads both ways of writing the date")
    func dates() {
        #expect(message("a", expiresAt: "2027-01-01T00:00:00Z")?.expiresAt == Date(timeIntervalSince1970: 1_798_761_600))
        #expect(message("a", expiresAt: "2027-01-01T00:00:00.500Z")?.expiresAt == Date(timeIntervalSince1970: 1_798_761_600.5))
        #expect(message("a", expiresAt: "soon") == nil)
    }

    @Test("a newer server never breaks it")
    func unknown() {
        #expect(message("a", kind: "survey") == nil)
        #expect(message("a", open: "moon", button: "Go") != nil)
        #expect(message("a", open: "moon", button: "Go")?.buttonTitle == nil)
    }

    @Test("a button needs somewhere to go")
    func buttons() {
        #expect(message("a", button: "Go")?.buttonTitle == nil)
        #expect(message("a", open: "plans")?.buttonTitle == "See Plans")
        #expect(message("a", open: "plans", button: "Go")?.buttonTitle == "Go")
    }

    @Test("one unreadable message costs neither the others nor the plan")
    func entitlements() throws {
        let good: [String: Any] = ["id": "good", "kind": "news", "title": "T", "body": "B", "expiresAt": "2027-02-01T00:00:00.000Z"]
        let read = try Entitlements.decode(jsonObject: ["plan": "pro", "messages": [["id": 7], "text", NSNull(), good] as [Any]])
        #expect(read.plan == .pro)
        #expect(read.messages?.map(\.id) == ["good"])
        #expect(try Entitlements.decode(jsonObject: ["plan": "pro", "messages": "none"]).plan == .pro)
        #expect(try Entitlements.decode(jsonObject: ["plan": "pro"]).messages == nil)
    }

    @Test("they aren't saved with the plan")
    func notCached() throws {
        var plan = Entitlements.free
        plan.messages = [try #require(message("a"))]
        let saved = try Entitlements.makeDecoder().decode(Entitlements.self, from: Entitlements.makeEncoder().encode(plan))
        #expect(saved.messages == nil)
    }

    @Test("tells its own pushes from others")
    func pushes() {
        let data: [AnyHashable: Any] = ["messageId": "m1", "kind": "plan", "open": "plan", "expiresAt": "2027-02-01T00:00:00Z", "aps": ["alert": "x"]]
        guard case .message(let message, wantsPage: false)? = ServerPush(userInfo: data, title: "T", body: "B") else { Issue.record("not read"); return }
        #expect(message.id == "m1" && message.open == .plan && message.title == "T" && message.body == "B")
        #expect(ServerPush(userInfo: ["messageId": "m2", "kind": "survey"], title: "T", body: "B") == .unknown)
        #expect(ServerPush(userInfo: ["gcm.message_id": "1"], title: "T", body: "B") == nil)
    }

    @Test("a push says it has a page, but never carries it")
    func pushWithPage() {
        let data: [AnyHashable: Any] = ["messageId": "m1", "kind": "news", "open": "page", "expiresAt": "2027-02-01T00:00:00Z"]
        guard case .message(let message, wantsPage: true)? = ServerPush(userInfo: data, title: "T", body: "B") else { Issue.record("not read"); return }
        #expect(message.open == nil && message.page == nil)
    }

    // MARK: Pages

    private let picture = "https://firebasestorage.googleapis.com/v0/b/tula.app/o/pages%2Fa.jpg?alt=media&token=t"

    private func read(_ blocks: [Any], open: String = "page", show: String = "page") throws -> AppMessage {
        let json: [String: Any] = ["id": "m", "kind": "news", "title": "T", "body": "B", "expiresAt": "2027-02-01T00:00:00Z",
                                   "open": open, "show": show, "page": ["id": "p", "blocks": blocks] as [String: Any]]
        let entry = try JSONDecoder().decode(AppMessage.Entry.self, from: JSONSerialization.data(withJSONObject: json))
        return try #require(entry.message)
    }

    @Test("reads every kind of block")
    func blocks() throws {
        let message = try read([
            ["type": "picture", "url": picture, "alt": "A list", "width": 1200, "height": 800],
            ["type": "heading", "text": "New"], ["type": "text", "text": "Words"], ["type": "list", "items": ["One", "Two"]],
            ["type": "button", "label": "Try It", "open": "import"],
        ])
        #expect(message.show == .page && message.open == .page && message.buttonTitle == "See More")
        #expect(message.page?.title == "New")
        #expect(message.page?.blocks == [
            .picture(url: try #require(URL(string: picture)), alt: "A list", width: 1200, height: 800),
            .heading("New"), .text("Words"), .list(["One", "Two"]), .button(label: "Try It", open: .importStatement),
        ])
    }

    @Test("leaves out what it can't draw, and keeps the rest")
    func unknownBlocks() throws {
        let message = try read([
            ["type": "video", "url": "x"], "nonsense", ["type": "button", "label": "Go", "open": "moon"], ["type": "button", "label": "Go", "open": "page"],
            ["type": "picture", "url": "https://example.com/a.jpg", "alt": "", "width": 1, "height": 1],
            ["type": "picture", "url": picture, "alt": "", "width": 0, "height": 1], ["type": "text", "text": "Still here"],
        ])
        #expect(message.page?.blocks == [.text("Still here")])
    }

    @Test("a page with nothing left has no button and never opens")
    func emptyPage() throws {
        let message = try read([["type": "video"]], show: "hologram")
        #expect(message.page == nil && message.open == nil && message.buttonTitle == nil && message.show == .banner)
    }

    @Test("pictures come from the project's own pages folder only")
    func pictureAddresses() throws {
        func allows(_ text: String, bucket: String? = "tula.app") -> Bool { URL(string: text).map { AppPage.allowsPicture($0, bucket: bucket) } ?? false }
        #expect(allows(picture))
        #expect(allows(picture, bucket: nil))
        #expect(!allows(picture, bucket: "other"))
        for bad in ["http://firebasestorage.googleapis.com/v0/b/tula.app/o/pages%2Fa.jpg",
                    "https://firebasestorage.googleapis.com.evil.com/v0/b/tula.app/o/pages%2Fa.jpg",
                    "https://me@firebasestorage.googleapis.com/v0/b/tula.app/o/pages%2Fa.jpg",
                    "https://firebasestorage.googleapis.com:8443/v0/b/tula.app/o/pages%2Fa.jpg",
                    "https://firebasestorage.googleapis.com/v0/b/tula.app/o/backups%2Fa.jpg",
                    "https://firebasestorage.googleapis.com/v0/b/tula.app/o/pages%2F..%2Fbackups%2Fa.jpg",
                    "https://firebasestorage.googleapis.com/v0/b/tula.app/o/pages%2F.."] {
            #expect(!allows(bad), "\(bad)")
        }
    }

    // MARK: Counting

    @Test("counts each thing once, and nothing about someone's plan")
    func events() throws {
        let news = try #require(message("n", kind: "news")), plan = try #require(message("p", kind: "plan"))
        var events = MessageEvents()
        events.record(.seen, of: news)
        events.record(.seen, of: news)
        events.record(.closed, of: news)
        events.record(.seen, of: plan)
        #expect(events.waiting == [.init(id: "n", type: .seen), .init(id: "n", type: .closed)])
        events.sent(events.nextBatch)
        events.record(.seen, of: news)
        #expect(events.waiting.isEmpty)
        for i in 0..<25 { events.record(.seen, of: try #require(message("m\(i)"))) }
        #expect(events.nextBatch.count == 20)
        events.sent(events.nextBatch)
        #expect(events.waiting.count == 5)
    }

    // MARK: Showing

    @Test("shows each once, and not when it's seen, over, or unwanted news")
    func showable() throws {
        let list = [message("old", expiresAt: "2026-12-31T00:00:00Z"), message("seen"), message("news", kind: "news"), message("a"), message("b")]
            .compactMap { $0 }
        let pushed = try #require(message("a"))
        func ids(news: Bool) -> [String] {
            MessageRules.showable(served: list, arrived: [pushed], seen: ["seen"], news: news, now: now).map(\.id)
        }
        #expect(ids(news: false) == ["a", "b"])
        #expect(ids(news: true) == ["a", "news", "b"])
    }

    @Test("remembers the last 100 seen")
    func seen() {
        let all = (0..<120).reduce([String]()) { MessageRules.seen($0, adding: "\($1)") }
        #expect(all.count == 100 && all.first == "20" && all.last == "119")
        #expect(MessageRules.seen(["a", "b"], adding: "a") == ["b", "a"])
    }

    // MARK: Registering

    @Test("registers when something changed, or after 30 days")
    func registration() {
        let phone = PushRegistration(token: "t", uid: "u", news: false, appVersion: "1.0")
        let record = PushRegistration.Record(registration: phone, date: now)
        let day: TimeInterval = 86_400
        #expect(phone.isDue(after: nil, now: now))
        #expect(!phone.isDue(after: record, now: now.addingTimeInterval(29 * day)))
        #expect(phone.isDue(after: record, now: now.addingTimeInterval(30 * day)))
        #expect(phone.isDue(after: record, now: now.addingTimeInterval(-day)))
        for other in [PushRegistration(token: "t2", uid: "u", news: false, appVersion: "1.0"),
                      PushRegistration(token: "t", uid: "u2", news: false, appVersion: "1.0"),
                      PushRegistration(token: "t", uid: "u", news: true, appVersion: "1.0"),
                      PushRegistration(token: "t", uid: "u", news: false, appVersion: "1.1")] {
            #expect(other.isDue(after: record, now: now))
        }
    }

    @Test("asks for each topic until it's as wanted")
    func topics() {
        var topics = PushTopics(token: "t")
        var asked: [PushTopics.Change] = []
        func settle(news: Bool) {
            asked = []
            while let change = topics.nextChange(news: news) {
                asked.append(change)
                topics.subscribed[change.topic] = change.subscribes
            }
        }
        // News is turned off even though nobody turned it on here: an earlier install may have.
        settle(news: false)
        #expect(asked == [.init(topic: "service", subscribes: true), .init(topic: "news", subscribes: false)])
        settle(news: true)
        #expect(asked == [.init(topic: "news", subscribes: true)])
        settle(news: true)
        #expect(asked.isEmpty)
    }
}
