import Testing
@testable import Tula

@Suite("Shake to Hide")
struct ShakeGateTests {
    @Test("counts a shake while Tula is in front")
    func inFront() {
        var gate = ShakeGate()
        gate.setInFront(true, at: 10)
        gate.began(at: 11)
        let counts = gate.ended(at: 12)
        #expect(counts)
    }

    @Test("ignores a shake in the background")
    func background() {
        var gate = ShakeGate()
        gate.setInFront(true, at: 10)
        gate.setInFront(false, at: 20)
        gate.began(at: 21)
        let counts = gate.ended(at: 22)
        #expect(!counts)
    }

    @Test("ignores a background shake that iOS reports after Tula is opened again")
    func reportedLate() {
        var gate = ShakeGate()
        gate.setInFront(true, at: 30)
        gate.began(at: 21)
        let counts = gate.ended(at: 22)
        #expect(!counts)
    }

    @Test("ignores a shake that was under way while Tula opened or closed")
    func acrossTheSwitch() {
        var gate = ShakeGate()
        gate.setInFront(true, at: 10)
        gate.began(at: 9)
        let counts = gate.ended(at: 11)
        #expect(!counts)
        gate.began(at: 12)
        gate.setInFront(false, at: 13)
        gate.setInFront(true, at: 14)
        let countsLater = gate.ended(at: 15)
        #expect(!countsLater)
    }

    @Test("one shake counts once")
    func once() {
        var gate = ShakeGate()
        gate.setInFront(true, at: 10)
        gate.began(at: 11)
        _ = gate.ended(at: 12)
        let counts = gate.ended(at: 13)
        #expect(!counts)
    }
}
