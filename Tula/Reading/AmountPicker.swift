import Foundation

/// Which figure of an order or bill was paid, asked when no label settles it (CONTRACT.md v3.3). The answer is a
/// position in the list of figures the phone found, so AI can't bring in an amount the message doesn't have.
struct AmountQuestion: Equatable {
    static let longestText = 2_000
    static let mostFigures = 20

    let text: String
    let figures: [String]
    let amounts: [Double]

    /// Nil when there is nothing to choose from.
    init?(_ message: String) {
        var seen = Set<Double>()
        let found = MoneyFigure.all(in: message)
            .filter { $0.role != .reference && AmountLimits.isAcceptable($0.value) && seen.insert($0.value).inserted }
        guard !found.isEmpty, found.count <= Self.mostFigures, message.count <= Self.longestText else { return nil }
        // Phone, order and account numbers say nothing about the amount, so they stay on the phone.
        text = Self.masked(message)
        figures = found.map { String(Self.masked($0.excerpt).suffix(80)) }
        amounts = found.map(\.value)
    }

    private static func masked(_ text: String) -> String { text.replacingOccurrences(of: #"\d{8,}"#, with: "#", options: .regularExpression) }

    /// The position chosen, or -1 for none of them. Nil for any reply that isn't exactly that.
    func choice(in json: [String: Any]) -> Int? {
        guard Set(json.keys) == ["i"], let i = json["i"] as? Int, i == -1 || amounts.indices.contains(i) else { return nil }
        return i
    }
}
