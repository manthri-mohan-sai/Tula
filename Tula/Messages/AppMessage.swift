//
//  AppMessage.swift
//  Tula
//
//  A message from Tula's server: a banner on Home, a page, a push, or several of them.
//  Nothing in it holds amounts, merchants, accounts or people. Everything the phone
//  schedules itself (reminders, bills, deliveries) has nothing to do with this.
//

import Foundation

nonisolated struct AppMessage: Equatable, Identifiable, Sendable {
    enum Kind: String, Sendable { case service, news, plan }

    /// Where a tap goes.
    enum Destination: String, Sendable {
        case home, plans, plan, reports, notifications, store, budgets, stats, deliveries
        case importStatement = "import"
        /// The message's own page.
        case page

        var buttonTitle: String {
            switch self {
            case .home: "Got It"
            case .plans: "See Plans"
            case .plan: "View Plan"
            case .reports: "View Reports"
            case .notifications: "Notification Settings"
            case .store: "Update Tula"
            case .budgets: "View Budgets"
            case .stats: "View Stats"
            case .deliveries: "View Deliveries"
            case .importStatement: "Import a Statement"
            case .page: "See More"
            }
        }
    }

    /// How it appears by itself. A page opens once, when nothing is over Home.
    enum Show: String, Sendable { case banner, page }

    let id: String
    let kind: Kind
    let title: String
    let body: String
    let open: Destination?
    let button: String?
    let expiresAt: Date
    let show: Show
    let page: AppPage?

    /// Nil when there's nowhere to go.
    var buttonTitle: String? { open.map { button ?? $0.buttonTitle } }

    /// Nil for a kind this version doesn't know, so a newer server never breaks an older app.
    /// An unknown destination, or a page with nothing on it, only loses its button.
    init?(id: String?, kind: String?, title: String?, body: String?, open: String?, button: String? = nil, expiresAt: String?,
          show: String? = nil, page: AppPage? = nil) {
        guard let id, !id.isEmpty, let kind = kind.flatMap(Kind.init(rawValue:)), let title, !title.isEmpty,
              let body, let expiresAt = expiresAt.flatMap(Self.date) else { return nil }
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        let destination = open.flatMap(Destination.init(rawValue:))
        self.open = destination == .page && page == nil ? nil : destination
        self.button = button.flatMap { $0.isEmpty ? nil : $0 }
        self.expiresAt = expiresAt
        self.show = show.flatMap(Show.init(rawValue:)) ?? .banner
        self.page = page
    }

    private static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601))
    }

    /// One entry of `getEntitlements.messages`. One that can't be read never costs the others, or the plan.
    struct Entry: Decodable {
        let message: AppMessage?

        private enum CodingKeys: String, CodingKey { case id, kind, title, body, open, button, expiresAt, show, page }

        init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            func text(_ key: CodingKeys) -> String? { try? c?.decodeIfPresent(String.self, forKey: key) }
            message = AppMessage(id: text(.id), kind: text(.kind), title: text(.title), body: text(.body),
                                 open: text(.open), button: text(.button), expiresAt: text(.expiresAt),
                                 show: text(.show), page: (try? c?.decodeIfPresent(AppPage.Entry.self, forKey: .page))?.page)
        }
    }
}
