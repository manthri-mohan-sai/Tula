//
//  PushRules.swift
//  Tula
//
//  What to show, register and subscribe to. Foundation only, so the tests need no Firebase.
//

import Foundation

/// A push from the server, as iOS hands it over.
nonisolated enum ServerPush: Equatable, Sendable {
    /// `wantsPage`: a tap opens its page, which a push is too small to carry.
    case message(AppMessage, wantsPage: Bool)
    /// Ours, but of a kind this version doesn't know: shown nowhere.
    case unknown

    /// Nil when it isn't one of Tula's own, such as one written in the Firebase console.
    init?(userInfo: [AnyHashable: Any], title: String, body: String) {
        guard let id = userInfo["messageId"] as? String else { return nil }
        func text(_ key: String) -> String? { userInfo[key] as? String }
        self = AppMessage(id: id, kind: text("kind"), title: title, body: body, open: text("open"), expiresAt: text("expiresAt"))
            .map { .message($0, wantsPage: text("open") == AppMessage.Destination.page.rawValue) } ?? .unknown
    }
}

nonisolated enum MessageRules {
    static let seenKept = 100

    /// What may be shown, in order: the server's newest first, after any that just arrived by push.
    static func showable(served: [AppMessage], arrived: [AppMessage], seen: [String], news: Bool, now: Date) -> [AppMessage] {
        var ids = Set(seen)
        return (arrived + served).filter { message in
            message.expiresAt > now && (news || message.kind != .news) && ids.insert(message.id).inserted
        }
    }

    /// The last ones seen, oldest first.
    static func seen(_ seen: [String], adding id: String) -> [String] {
        Array((seen.filter { $0 != id } + [id]).suffix(seenKept))
    }
}

/// What to count: seen for a second, its button or push used, closed. Totals only; the server keeps nothing about who.
nonisolated struct MessageEvents: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case seen, opened, closed }

    struct Event: Codable, Equatable, Sendable {
        let id: String
        let type: Kind
    }

    private static let batch = 20
    /// Every kind for as many messages as are remembered as seen.
    private static let kept = MessageRules.seenKept * 3

    /// Waiting to be sent, oldest first.
    private(set) var waiting: [Event] = []
    /// Each one counts once on this phone.
    private(set) var counted: [Event] = []

    var nextBatch: [Event] { Array(waiting.prefix(Self.batch)) }

    /// A message about someone's own plan is never counted.
    mutating func record(_ type: Kind, of message: AppMessage) {
        let event = Event(id: message.id, type: type)
        guard message.kind != .plan, !counted.contains(event) else { return }
        counted = (counted + [event]).suffix(Self.kept)
        waiting = (waiting + [event]).suffix(Self.kept)
    }

    mutating func sent(_ batch: [Event]) {
        waiting.removeAll { batch.contains($0) }
    }
}

/// What the server knows about this phone (`registerPushDevice`).
nonisolated struct PushRegistration: Codable, Equatable, Sendable {
    let token: String
    let uid: String
    let news: Bool
    let appVersion: String?

    struct Record: Codable, Equatable, Sendable {
        let registration: PushRegistration
        let date: Date
    }

    private static let lifetime: TimeInterval = 30 * 24 * 60 * 60

    /// When something changed, or 30 days passed. A date in the future is a clock that was wrong.
    func isDue(after last: Record?, now: Date) -> Bool {
        guard let last, last.registration == self else { return true }
        let age = now.timeIntervalSince(last.date)
        return age < 0 || age >= Self.lifetime
    }
}

/// The topics this phone's token is subscribed to, as far as Firebase confirmed.
nonisolated struct PushTopics: Codable, Equatable, Sendable {
    static let service = "service"
    static let news = "news"

    var token: String
    /// Missing means unknown: an earlier install may have left it on.
    var subscribed: [String: Bool] = [:]

    struct Change: Equatable, Sendable {
        let topic: String
        let subscribes: Bool
    }

    /// The next thing to ask Firebase for; nil once everything is as wanted.
    func nextChange(news: Bool) -> Change? {
        [Change(topic: Self.service, subscribes: true), Change(topic: Self.news, subscribes: news)]
            .first { subscribed[$0.topic] != $0.subscribes }
    }
}
