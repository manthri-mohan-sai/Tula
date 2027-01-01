//
//  AppPage.swift
//  Tula
//
//  A page written on the server and drawn here in Tula's own style, so something new can be
//  shown without a release. It travels inside its message: it opens at once, and offline.
//

import Foundation

nonisolated struct AppPage: Equatable, Sendable {
    enum Block: Equatable, Sendable {
        /// Size in pixels, so its place is kept before it loads.
        case picture(url: URL, alt: String, width: Double, height: Double)
        case heading(String)
        case text(String)
        case list([String])
        case button(label: String, open: AppMessage.Destination)
    }

    let id: String
    let blocks: [Block]

    /// Nil with nothing to show.
    init?(id: String, blocks: [Block]) {
        guard !blocks.isEmpty else { return nil }
        self.id = id
        self.blocks = blocks
    }

    /// For screen readers.
    var title: String? {
        blocks.lazy.compactMap { if case .heading(let text) = $0 { text } else { nil } }.first
    }

    // MARK: Reading

    /// A block this version doesn't know, or can't read, is left out; the rest of the page stays.
    struct Entry: Decodable {
        let page: AppPage?

        private enum CodingKeys: String, CodingKey { case id, blocks }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            page = AppPage(id: try c.decode(String.self, forKey: .id),
                           blocks: try c.decode([BlockEntry].self, forKey: .blocks).compactMap(\.block))
        }
    }

    private struct BlockEntry: Decodable {
        let block: Block?

        private enum CodingKeys: String, CodingKey { case type, url, alt, width, height, text, items, label, open }

        init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            func text(_ key: CodingKeys) -> String? {
                (try? c?.decodeIfPresent(String.self, forKey: key)).flatMap { $0.isEmpty ? nil : $0 }
            }
            func number(_ key: CodingKeys) -> Double? {
                (try? c?.decodeIfPresent(Double.self, forKey: key)).flatMap { $0 > 0 ? $0 : nil }
            }
            switch text(.type) {
            case "picture":
                guard let url = text(.url).flatMap(URL.init(string:)), AppPage.allowsPicture(url),
                      let width = number(.width), let height = number(.height) else { block = nil; return }
                block = .picture(url: url, alt: text(.alt) ?? "", width: width, height: height)
            case "heading":
                block = text(.text).map(Block.heading)
            case "text":
                block = text(.text).map(Block.text)
            case "list":
                block = (try? c?.decodeIfPresent([String].self, forKey: .items)).flatMap { $0.isEmpty ? nil : .list($0) }
            case "button":
                guard let open = text(.open).flatMap(AppMessage.Destination.init(rawValue:)), open != .page else { block = nil; return }
                block = .button(label: text(.label) ?? open.buttonTitle, open: open)
            default:
                block = nil
            }
        }
    }

    // MARK: Pictures

    /// Only from the `pages/` folder of the project's own Storage: a message can't make phones call anywhere else.
    /// `bucket`: nil leaves that part unchecked, for reading before Firebase is up.
    static func allowsPicture(_ url: URL, bucket: String? = nil) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https", parts.host == "firebasestorage.googleapis.com",
              parts.port == nil, parts.user == nil, parts.password == nil else { return false }
        // /v0/b/{bucket}/o/pages/{name}, the last slash written as %2F.
        let path = parts.path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard path.count == 7, path[0].isEmpty, path[1] == "v0", path[2] == "b", path[4] == "o", path[5] == "pages",
              !path[6].isEmpty, path[6] != ".." else { return false }
        return bucket == nil || path[3] == bucket
    }
}
