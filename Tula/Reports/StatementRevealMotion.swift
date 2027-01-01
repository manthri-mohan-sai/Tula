//
//  StatementRevealMotion.swift
//  Tula
//
//  The physics of the monthly statement reveal: where every card is at any moment.
//
//  The cards tremble in the list, peel off their own places and wind into a spiral
//  staircase above a slot. Only the lowest card falls, straight down the middle,
//  while the rest step down to take its place, so there's one thing to watch. Each
//  landing is a knock on a table: it jolts the cards still in the air, shakes the
//  screen and drives the paper up a line. The biggest expense lands last and hardest.
//
//  A function of time and nothing else, so a dropped frame can't change the path
//  and the tests can look at any moment.
//

import Foundation

nonisolated struct StatementRevealMotion: Sendable {
    struct Card: Sendable {
        /// Centre of the row on Home it peels off; nil only when Home shows no rows, and it comes in from the side.
        var start: CGPoint?
        /// That row is its own, so it's there from the first moment. The others lie under the rows above them.
        var isOwnRow: Bool
        /// 0…1, by amount. Heavier cards knock harder.
        var weight: Double
        var height: CGFloat = 64
    }

    struct Pose: Sendable {
        var center: CGPoint
        var xScale = 1.0
        var yScale = 1.0
        /// Radians.
        var angle = 0.0
        /// 0 in front, 1 at the back.
        var shade = 0.0
        /// Draw order, back to front.
        var depth = 0.0
        var opacity = 1.0
        /// On its way through the slot: nothing of it shows below.
        var isFalling = false
    }

    /// Something to feel.
    struct Beat: Sendable {
        enum Kind: Sendable { case tick, thud, tear, settle }
        var time: Double
        var kind: Kind
        /// 0…1
        var strength: Double
    }

    static let fewestCards = 4
    static let mostCards = 10

    private static let fall = 0.34
    /// Through the slot, once its edge has hit.
    private static let swallow = 0.13
    /// The pictures have taken over from the rows on Home, which can hide.
    static let handover = 0.18
    private static let firstHit = 1.8
    /// The first card lets go of the list; the others follow one by one.
    private static let firstLift = 0.34
    private static let liftGap = 0.05
    /// A card steps down one place on the staircase.
    private static let step = 0.18

    let cards: [Card]
    let size: CGSize
    let slotY: CGFloat
    let paperHeight: CGFloat
    /// When each card lands, by card.
    let hits: [Double]
    /// Place in the order of landing, by card; the next to fall is the lowest on the staircase.
    private let places: [Int]
    private let knocks: [Knock]

    private struct Knock: Sendable {
        var time: Double
        var strength: Double
    }

    init(cards: [Card], size: CGSize, slotY: CGFloat, paperHeight: CGFloat) {
        self.cards = cards
        self.size = size
        self.slotY = slotY
        self.paperHeight = paperHeight

        let heaviest = cards.indices.max { cards[$0].weight < cards[$1].weight }
        // From the bottom of the list up, so cards cross as little as possible.
        let order = cards.indices.reversed().filter { $0 != heaviest } + [heaviest].compactMap { $0 }
        var hits = [Double](repeating: 0, count: cards.count)
        var places = [Int](repeating: 0, count: cards.count)
        var knocks: [Knock] = []
        var time = Self.firstHit
        for (place, card) in order.enumerated() {
            let isLast = place == order.count - 1
            if place > 0 { time += isLast ? 0.36 : max(0.14, 0.24 - 0.014 * Double(place)) }
            hits[card] = time
            places[card] = place
            knocks.append(Knock(time: time, strength: isLast ? 1.6 : 0.55 + 0.45 * cards[card].weight))
        }
        self.hits = hits
        self.places = places
        self.knocks = knocks
    }

    // MARK: Timeline

    var lastHit: Double { knocks.last?.time ?? Self.firstHit }
    /// The paper comes off the slot.
    var tear: Double { lastHit + 0.3 }
    /// The sheet starts to rise.
    var sheet: Double { tear + 0.1 }
    var end: Double { sheet + 1.4 }

    /// Each landing with how hard it is, 0…1, for the haptics.
    var thuds: [(time: Double, strength: Double)] { knocks.map { ($0.time, min(1, $0.strength)) } }

    /// Everything to feel, in order. Nothing between the last card peeling off and the first landing, so that one hits.
    var beats: [Beat] {
        let trembles = [0.14, 0.19, 0.24, 0.29].enumerated().map { Beat(time: $1, kind: .tick, strength: 0.2 + 0.05 * Double($0)) }
        let peels = cards.indices.map { Beat(time: Self.firstLift + Self.liftGap * Double($0), kind: .tick, strength: 0.45) }
        let landings = thuds.map { Beat(time: $0.time, kind: .thud, strength: $0.strength) }
        // The sheet's spring first reaches its place 0.3 s after it starts.
        return trembles + peels + landings + [Beat(time: tear, kind: .tear, strength: 0.8), Beat(time: sheet + 0.3, kind: .settle, strength: 0.6)]
    }

    // MARK: Cards

    func pose(_ index: Int, at t: Double) -> Pose {
        let card = cards[index]
        let hit = hits[index]
        if t >= hit + Self.swallow { return Pose(center: CGPoint(x: size.width / 2, y: slotY), opacity: 0) }

        let lift = Self.firstLift + Self.liftGap * Double(index)
        let flown = Self.smooth((t - lift) / 0.7)
        let side: Double = index.isMultiple(of: 2) ? -1 : 1
        let start = card.start ?? CGPoint(x: size.width / 2 + side * size.width * 1.1,
                                          y: size.height * (0.15 + 0.05 * Double(index)))

        let stair = stair(places[index], at: t)
        let dropped = Self.clamp((t - (hit - Self.fall)) / Self.fall)
        // Up a little first, then down with all its weight.
        let windUp = 22 * sin(.pi * Self.clamp(dropped / 0.45))
        let plunge = pow(dropped, 3.2)
        let level = 1 - Self.smooth(dropped / 0.6)

        let scale = Self.mix(1, Self.mix(Self.mix(0.4, 0.62, stair.front), 0.66, Self.smooth(dropped)), flown)
        // In it goes at the speed it fell, slowing as the last of it is pulled through.
        let swallowed = 1 - pow(1 - Self.clamp((t - hit) / Self.swallow), 1.6)

        let air = CGPoint(x: size.width / 2 + stair.x * level,
                          y: Self.mix(stair.y - windUp, slotY - card.height / 2 * scale, plunge))
        var pose = Pose(center: CGPoint(x: Self.mix(start.x, air.x, flown), y: Self.mix(start.y, air.y, flown)))
        pose.angle = stair.turn * -0.14 * flown * level
        // A card side-on to you looks narrower.
        pose.xScale = scale * (1 - 0.25 * abs(stair.turn) * flown * level) * (1 - 0.14 * swallowed)
        pose.yScale = scale
        pose.center.y += card.height * scale * swallowed
        pose.isFalling = dropped > 0
        pose.shade = (1 - stair.front) * flown * level
        // In the list the first cards lie on top; in the air the nearest do.
        pose.depth = dropped > 0 ? 2 : Self.mix(-0.01 * Double(index), stair.front, flown)
        // Each picture fades in over its own row, and only then the ones lying under it.
        pose.opacity = card.start == nil ? Self.clamp(flown * 3)
            : Self.smooth(card.isOwnRow ? t / Self.handover : (t - Self.handover) / 0.08)

        // Trembling in the list, before it lets go.
        if card.start != nil {
            let amount = Self.smooth((t - 0.12) / 0.3) * (1 - flown)
            pose.center.x += 1.8 * amount * sin(t * 78 + Double(index) * 1.9)
            pose.angle += 0.017 * amount * sin(t * 69 + Double(index) * 2.3)
        }
        return knocked(pose, freedom: flown * level, at: t)
    }

    private struct Stair {
        var x: Double
        var y: Double
        /// 1 nearest to you, 0 furthest.
        var front: Double
        /// -1…1, how far it is turned to the side.
        var turn: Double
    }

    /// The staircase stands on the paper as it comes out, and winds down one place with every landing.
    private func stair(_ place: Int, at t: Double) -> Stair {
        let taken = knocks.reduce(0) { $0 + Self.smooth((t - $1.time) / Self.step) }
        let above = max(0, Double(place) - taken)
        // Whirls as the cards gather, and has settled before the first one falls.
        let whirl = 4.5 * pow(1 - Self.clamp((t - 0.34) / (Self.firstHit - Self.fall - 0.34)), 2)
        let angle = .pi / 2 + above * 0.9 + whirl
        let gap = min(30, size.height * 0.033)
        return Stair(x: cos(angle) * size.width * 0.27,
                     y: slotY - 80 - paperHeight * taken / Double(max(knocks.count, 1)) - above * gap,
                     front: (sin(angle) + 1) / 2, turn: cos(angle))
    }

    /// `freedom`: 1 in the air, 0 on Home or falling.
    /// Landings so far, as this card feels them: a push away from the slot that reaches near cards first.
    private func knocked(_ pose: Pose, freedom: Double, at t: Double) -> Pose {
        let dx = pose.center.x - size.width / 2
        let dy = pose.center.y - slotY
        let distance = max(1, (dx * dx + dy * dy).squareRoot())
        var push = 0.0
        for knock in knocks {
            let felt = t - knock.time - distance / 2_200
            guard felt > 0, felt < 1 else { continue }
            push += knock.strength * exp(-7 * felt) * sin(26 * felt)
        }
        push *= freedom * max(0.3, 1 - distance / 900)
        var pose = pose
        pose.center.x += 30 * push * dx / distance
        pose.center.y += 30 * push * dy / distance
        pose.angle += 0.14 * push * (dx < 0 ? -1 : 1)
        return pose
    }

    // MARK: The table

    /// How far everything on screen is knocked down, in points.
    func shake(at t: Double) -> Double {
        knocks.reduce(0) { sum, knock in
            let since = t - knock.time
            return since > 0 && since < 0.6 ? sum + 11 * knock.strength * exp(-15 * since) * sin(42 * since) : sum
        }
    }

    /// The slot flashes as a card lands: 1 at the landing, then gone.
    func flash(at t: Double) -> Double {
        guard let knock = knocks.last(where: { $0.time <= t }) else { return 0 }
        return min(1.4, knock.strength) * exp(-9 * (t - knock.time))
    }

    /// How much of the statement is out of the slot, 0…1. Every landing drives it up a line, and it bounces.
    func printed(at t: Double) -> Double {
        guard !knocks.isEmpty else { return 1 }
        let steps = knocks.reduce(0.0) { sum, knock in
            let since = t - knock.time
            return since > 0 ? sum + 1 - exp(-16 * since) * cos(22 * since) : sum
        }
        return min(1, steps / Double(knocks.count))
    }

    /// Share of the cards that have landed.
    func landed(at t: Double) -> Double {
        guard !hits.isEmpty else { return 1 }
        return Double(hits.count(where: { $0 <= t })) / Double(hits.count)
    }

    // MARK: Curves

    static func clamp(_ x: Double) -> Double { max(0, min(1, x)) }
    static func mix(_ a: Double, _ b: Double, _ p: Double) -> Double { a + (b - a) * p }
    static func smooth(_ x: Double) -> Double {
        let x = clamp(x)
        return x * x * (3 - 2 * x)
    }

    /// From 0 to rest at 1, with a little overshoot.
    static func spring(_ t: Double, speed: Double = 11, damping: Double = 0.7) -> Double {
        guard t > 0 else { return 0 }
        let wave = speed * (1 - damping * damping).squareRoot()
        return 1 - exp(-damping * speed * t) * (cos(wave * t) + damping * speed / wave * sin(wave * t))
    }
}
