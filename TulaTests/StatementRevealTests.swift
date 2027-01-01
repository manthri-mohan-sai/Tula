import Foundation
import PDFKit
import Testing
@testable import Tula

@Suite("Statement reveal")
struct StatementRevealTests {
    private let size = CGSize(width: 393, height: 852)

    private func motion(_ count: Int = 10, heaviest: Int = 2) -> StatementRevealMotion {
        let cards = (0..<count).map { index in
            StatementRevealMotion.Card(start: CGPoint(x: 196.5, y: 330 + Double(index % 5) * 70), isOwnRow: index < 5,
                                       weight: index == heaviest ? 1 : 0.2)
        }
        return StatementRevealMotion(cards: cards, size: size, slotY: 630, paperHeight: 300)
    }

    @Test("every card starts on a row of the list, its own or the one it lies under")
    func start() {
        let motion = motion()
        #expect(abs(motion.pose(0, at: 0).center.x - 196.5) < 0.01)
        #expect(abs(motion.pose(0, at: 0).center.y - 330) < 0.01)
        #expect(motion.pose(0, at: 0).xScale == 1)
        #expect(abs(motion.pose(7, at: 0).center.y - 470) < 0.01)
        #expect(motion.pose(7, at: 0).opacity == 0 && motion.pose(7, at: 0.3).opacity == 1)
        #expect(motion.pose(7, at: 0.3).depth < motion.pose(2, at: 0.3).depth)
    }

    @Test("the biggest expense lands last and hardest")
    func heaviestLast() {
        let motion = motion(heaviest: 3)
        #expect(motion.hits[3] == motion.lastHit)
        #expect(motion.hits.filter { $0 == motion.lastHit }.count == 1)
        #expect(motion.thuds.last?.strength == 1)
        #expect(motion.thuds.dropLast().allSatisfy { $0.strength < 1 })
    }

    @Test("every part of it can be felt, in order, with quiet before the first landing")
    func beats() throws {
        let motion = motion()
        let beats = motion.beats
        #expect(zip(beats, beats.dropFirst()).allSatisfy { $0.time < $1.time })
        #expect(beats.allSatisfy { (0...1).contains($0.strength) && $0.time < motion.end })
        #expect(beats.filter { $0.kind == .thud }.map(\.time) == motion.hits.sorted())
        #expect(beats.suffix(2).map(\.kind) == [.tear, .settle])
        let firstThud = try #require(beats.firstIndex { $0.kind == .thud })
        #expect(beats[firstThud].time - beats[firstThud - 1].time > 0.5)
    }

    @Test("only one card is over the slot at a time")
    func oneAtATime() {
        let motion = motion()
        for card in motion.cards.indices {
            let others = motion.cards.indices.filter { $0 != card && motion.hits[$0] > motion.hits[card] }
            let moment = motion.hits[card] - 0.01
            #expect(motion.pose(card, at: moment).center.y > 570)
            #expect(others.allSatisfy { motion.pose($0, at: moment).center.y < 550 })
        }
    }

    @Test("a landing shakes the screen and the cards still in the air")
    func thud() {
        let motion = motion()
        let first = motion.hits.min() ?? 0
        #expect(motion.shake(at: first - 0.01) == 0)
        #expect(motion.shake(at: first + 0.03) > 1)
        #expect(motion.flash(at: first - 0.01) == 0)
        #expect(motion.flash(at: first + 0.01) > 0.4)
    }

    @Test("every landing prints a line, and the last one finishes")
    func printing() {
        let motion = motion()
        #expect(motion.printed(at: motion.hits.min() ?? 0) == 0)
        #expect(motion.printed(at: motion.end) > 0.999)
        #expect(motion.landed(at: motion.lastHit) == 1)
        for card in motion.cards.indices { #expect(motion.pose(card, at: motion.end).opacity == 0) }
    }

    @Test("nothing jumps between frames", arguments: [4, 7, 10])
    func smooth(count: Int) {
        let motion = motion(count, heaviest: 1)
        for card in motion.cards.indices {
            var last = motion.pose(card, at: 0)
            for frame in 1...Int(motion.hits[card] * 120) {
                let next = motion.pose(card, at: Double(frame) / 120)
                #expect(abs(next.center.x - last.center.x) < 40 && abs(next.center.y - last.center.y) < 40)
                last = next
            }
        }
    }

    @Test("comparison says more, less, the same, or nothing")
    func comparison() {
        func make(_ total: Int, _ previous: Int, _ pct: Double?) -> StatementComparison? {
            StatementComparison(total: total, previousTotal: previous, changePct: pct, previousName: "November")
        }
        #expect(make(300, 200, 50)?.label == "More than November")
        #expect(make(300, 200, 50)?.difference == 100)
        #expect(make(150, 200, -25)?.label == "Less than November")
        #expect(make(150, 200, -25)?.difference == 50)
        #expect(make(2001, 2000, 0.1)?.label == "About the same as November")
        #expect(make(2001, 2000, 0.1)?.difference == nil)
        #expect(make(300, 0, nil) == nil)
    }
}

@MainActor
@Suite("Statement PDF")
struct StatementPDFTests {
    @Test("the password is the Tula ID in capitals without the dash")
    func password() {
        #expect(StatementLock.password(tulaID: "ab3d-9xyz") == "AB3D9XYZ")
        #expect(StatementLock.password(tulaID: "AB3D") == nil)
    }

    @Test("the file opens only with the password, and the server can see it's locked")
    func locked() throws {
        let day = TestCalendar.day(2026, 12, 15)
        let data = ExportManager.pdf(expenses: [.fixture(on: day, amount: 480), .fixture(on: day, amount: 1020)],
                                     range: .monthContaining(day), currencyCode: "INR", privateLeftOut: false, password: "AB3D9XYZ")
        #expect(data.starts(with: Data("%PDF-".utf8)))
        #expect(data.range(of: Data("/Encrypt".utf8)) != nil)
        #expect(data.count < StatementLock.largestFile)
        let file = try #require(PDFDocument(data: data))
        #expect(file.isLocked)
        #expect(!file.unlock(withPassword: "ab3d9xyz"))
        #expect(file.unlock(withPassword: "AB3D9XYZ"))
        #expect(file.pageCount > 0)
    }

    @Test("a file that was drawn open is locked before it's sent")
    func lockedAfterwards() throws {
        let day = TestCalendar.day(2026, 12, 15)
        let open = ExportManager.pdf(expenses: [.fixture(on: day)], range: .monthContaining(day), currencyCode: "INR", privateLeftOut: false)
        #expect(!StatementLock.isLocked(open))
        let locked = try #require(StatementLock.locked(open, password: "AB3D9XYZ"))
        let file = try #require(PDFDocument(data: locked))
        #expect(file.isLocked)
        #expect(file.unlock(withPassword: "AB3D9XYZ"))
    }

    @Test("an export without a password stays open")
    func unlocked() throws {
        let day = TestCalendar.day(2026, 12, 15)
        let data = ExportManager.pdf(expenses: [.fixture(on: day)], range: .monthContaining(day), currencyCode: "INR", privateLeftOut: false)
        #expect(try #require(PDFDocument(data: data)).isLocked == false)
    }
}
