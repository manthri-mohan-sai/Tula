//
//  AppMessageCenter.swift
//  Tula
//
//  Which server message shows, where a tapped one goes, and how many were seen.
//

import Foundation
import Observation

@MainActor
@Observable
final class AppMessageCenter {
    static let shared = AppMessageCenter()

    private static let seenKey = "messages.seen"
    private static let eventsKey = "messages.events"

    enum Sheet: Equatable, Identifiable {
        case page(AppMessage, AppPage)
        case screen(AppMessage.Destination)

        var id: String {
            switch self {
            case .page(let message, _): "page-\(message.id)"
            case .screen(let destination): destination.rawValue
            }
        }
    }

    /// The one on Home.
    private(set) var banner: AppMessage?
    /// Opens by itself as soon as nothing is over Home.
    private(set) var pageDue: AppMessage?
    /// Waits here until launch and unlock are over; `AppMessagePages` takes it.
    private(set) var opening: Sheet?
    /// What a message opened.
    var sheet: Sheet?

    @ObservationIgnored private var served: [AppMessage] = []
    /// Came by push while Tula was open. They may not be in the server's list.
    @ObservationIgnored private var arrived: [AppMessage] = []
    /// Came by push and have a page: asked for, and shown without it if the server no longer has it.
    @ObservationIgnored private var awaitingPage: [AppMessage] = []
    /// The tapped push whose page isn't here yet.
    @ObservationIgnored private var tappedID: String?
    /// The page on screen that opened by itself: it counts as seen once it's closed.
    @ObservationIgnored private var selfOpened: AppMessage?
    /// One page by itself per launch is enough.
    @ObservationIgnored private var hasShownPage = false
    /// The server has been asked at least once since launch.
    @ObservationIgnored private var hasRefreshed = false
    @ObservationIgnored private var isSendingEvents = false

    /// No message is opening anything or showing it.
    var isIdle: Bool { opening == nil && sheet == nil }

    private init() {}

    // MARK: Coming in

    /// The server's whole list: one that's gone from it was stopped.
    func update(_ messages: [AppMessage]) {
        served = messages
        arrived.removeAll { message in messages.contains { $0.id == message.id } }
        settle()
    }

    /// Instead of a system notification while Tula is open.
    func arrive(_ message: AppMessage, wantsPage: Bool) {
        if wantsPage, withPage(message.id) == nil {
            awaitingPage.append(message)
            return askServer()
        }
        guard !served.contains(where: { $0.id == message.id }) else { return settle() }
        arrived.removeAll { $0.id == message.id }
        arrived.insert(message, at: 0)
        settle()
    }

    /// After every try to reach the server, answered or not.
    func refreshed() {
        hasRefreshed = true
        let late = awaitingPage
        awaitingPage = []
        late.forEach { arrive($0, wantsPage: false) }
        if let id = tappedID {
            tappedID = nil
            opening = withPage(id).flatMap(Self.pageSheet) ?? .screen(.home)
        }
    }

    /// The first answer after launch is already on its way; asking before it would push it aside.
    private func askServer() {
        guard hasRefreshed else { return }
        Task { await EntitlementsStore.shared.refresh() }
    }

    /// Picks what shows. Not during launch or the statement reveal, which needs the rows to stay where they are.
    func settle() {
        guard StatementReveal.shared.launchFinished, !StatementReveal.shared.isActive else { return }
        let showable = MessageRules.showable(served: served, arrived: arrived, seen: seen, news: PushCenter.wantsNews, now: .now)
        let nextBanner = showable.first { $0.show == .banner }
        let nextPage = hasShownPage ? nil : showable.first { $0.show == .page && $0.page != nil }
        if banner != nextBanner { banner = nextBanner }
        if pageDue != nextPage { pageDue = nextPage }
    }

    /// Another account's messages are not this one's.
    func reset() {
        served = []
        arrived = []
        awaitingPage = []
        banner = nil
        pageDue = nil
    }

    // MARK: Using one

    /// Its ✕.
    func close(_ message: AppMessage) {
        count(.closed, message)
        markSeen(message)
    }

    /// Its button on Home, or the notification itself.
    func open(_ message: AppMessage, wantsPage: Bool = false) {
        count(.opened, message)
        markSeen(message)
        if wantsPage, withPage(message.id) == nil {
            tappedID = message.id
            askServer()
        } else if wantsPage || message.open == .page {
            opening = Self.pageSheet(withPage(message.id) ?? message)
        } else {
            opening = message.open.map(Sheet.screen)
        }
    }

    func showPage(of message: AppMessage) {
        guard let page = Self.pageSheet(message) else { return }
        hasShownPage = true
        pageDue = nil
        selfOpened = message
        sheet = page
    }

    /// A button on the page: the page goes, then its place opens.
    func leavePage(_ message: AppMessage, for destination: AppMessage.Destination) {
        count(.opened, message)
        markSeen(message)
        selfOpened = nil
        sheet = nil
        opening = .screen(destination)
    }

    func sheetClosed() {
        if let selfOpened { close(selfOpened) }
        selfOpened = nil
    }

    func finishOpening(_ next: Sheet?) {
        sheet = next
        opening = nil
    }

    private func withPage(_ id: String) -> AppMessage? { served.first { $0.id == id && $0.page != nil } }

    private static func pageSheet(_ message: AppMessage) -> Sheet? { message.page.map { .page(message, $0) } }

    private func markSeen(_ message: AppMessage) {
        seen = MessageRules.seen(seen, adding: message.id)
        settle()
    }

    private var seen: [String] {
        get { UserDefaults.standard.stringArray(forKey: Self.seenKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: Self.seenKey) }
    }

    // MARK: Counting

    func count(_ type: MessageEvents.Kind, _ message: AppMessage) {
        var changed = events
        changed.record(type, of: message)
        events = changed
    }

    /// After the server answered. What doesn't arrive goes with the next one.
    func sendEvents() {
        guard !isSendingEvents, !events.waiting.isEmpty else { return }
        isSendingEvents = true
        Task {
            defer { isSendingEvents = false }
            while !events.waiting.isEmpty {
                let batch = events.nextBatch
                do {
                    try await AppServices.shared.backend.messageEvents(batch)
                } catch BackendError.invalidArgument {
                    // The server will never take these.
                } catch {
                    return
                }
                var left = events
                left.sent(batch)
                events = left
            }
        }
    }

    private var events: MessageEvents {
        get { UserDefaults.standard.data(forKey: Self.eventsKey).flatMap { try? JSONDecoder().decode(MessageEvents.self, from: $0) } ?? MessageEvents() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: Self.eventsKey) }
    }
}
