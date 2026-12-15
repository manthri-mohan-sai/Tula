import CoreGraphics
import Testing
@testable import Tula

@Suite("Scanner auto-capture stability")
struct DocumentStabilityTrackerTests {
    private let frame = 1.0 / 30

    private func page(shiftedBy offset: CGFloat = 0, inset: CGFloat = 0.2) -> DocumentQuad {
        DocumentQuad(
            topLeft: CGPoint(x: inset + offset, y: inset),
            topRight: CGPoint(x: 1 - inset + offset, y: inset),
            bottomRight: CGPoint(x: 1 - inset + offset, y: 1 - inset),
            bottomLeft: CGPoint(x: inset + offset, y: 1 - inset)
        )
    }

    @Test("a page held still captures once, after the hold")
    func capturesOnceAfterHold() {
        var tracker = DocumentStabilityTracker()
        var captures: [Int] = []
        for index in 0..<60 {
            let reading = tracker.ingest(page(), at: Double(index) * frame)
            if reading.shouldCapture { captures.append(index) }
        }
        // 0.7 s at 30 fps is frame 21; never a second time for the same page.
        #expect(captures == [21])
    }

    @Test("a slow pan never captures, however small each step")
    func slowPanDoesNotCapture() {
        var tracker = DocumentStabilityTracker()
        for index in 0..<90 {
            // 0.5% of the frame per step: under the tolerance frame to frame,
            // far over it across the hold.
            let reading = tracker.ingest(page(shiftedBy: CGFloat(index) * 0.005, inset: 0.3), at: Double(index) * frame)
            #expect(!reading.shouldCapture)
            #expect(reading.progress < 1)
        }
    }

    @Test("hand tremor inside the tolerance still captures")
    func tremorStillCaptures() {
        var tracker = DocumentStabilityTracker()
        var captured = false
        for index in 0..<40 {
            let jitter: CGFloat = index.isMultiple(of: 2) ? 0.008 : -0.008
            captured = tracker.ingest(page(shiftedBy: jitter), at: Double(index) * frame).shouldCapture || captured
        }
        #expect(captured)
    }

    @Test("a page too far away is outlined but not captured")
    func smallPageIsNotCaptured() {
        var tracker = DocumentStabilityTracker()
        for index in 0..<60 {
            let reading = tracker.ingest(page(inset: 0.4), at: Double(index) * frame)
            #expect(reading.quad != nil)
            #expect(reading.isTooSmall)
            #expect(!reading.shouldCapture)
        }
    }

    @Test("one missed frame keeps the outline but restarts the hold")
    func briefDropout() {
        var tracker = DocumentStabilityTracker()
        for index in 0..<15 { _ = tracker.ingest(page(), at: Double(index) * frame) }
        let dropout = tracker.ingest(nil, at: 15 * frame)
        #expect(dropout.quad != nil)
        #expect(dropout.progress == 0)
        let back = tracker.ingest(page(), at: 16 * frame)
        #expect(back.progress == 0)
    }

    @Test("a long dropout clears the outline")
    func longDropout() {
        var tracker = DocumentStabilityTracker()
        _ = tracker.ingest(page(), at: 0)
        var last = DocumentStabilityTracker.Reading()
        for index in 1...5 { last = tracker.ingest(nil, at: Double(index) * frame) }
        #expect(last.quad == nil)
    }

    @Test("moving to a new spot allows another capture")
    func recapturesAfterMoving() {
        var tracker = DocumentStabilityTracker()
        var captures = 0
        for index in 0..<30 where tracker.ingest(page(), at: Double(index) * frame).shouldCapture { captures += 1 }
        for index in 30..<60 where tracker.ingest(page(shiftedBy: 0.1), at: Double(index) * frame).shouldCapture { captures += 1 }
        #expect(captures == 2)
    }

    @Test("the outline damps jitter but the crop uses the raw detection")
    func jitterIsDamped() throws {
        var tracker = DocumentStabilityTracker()
        _ = tracker.ingest(page(), at: 0)
        let reading = tracker.ingest(page(shiftedBy: 0.004), at: frame)
        let drawn = try #require(reading.quad)
        // A 0.4% wobble moves the outline by under a quarter of that.
        #expect(drawn.topLeft.x - 0.2 < 0.001)
        #expect(reading.detected == page(shiftedBy: 0.004))
    }

    @Test("the outline follows real movement at once")
    func movementIsFollowed() throws {
        var tracker = DocumentStabilityTracker()
        _ = tracker.ingest(page(), at: 0)
        let reading = tracker.ingest(page(shiftedBy: 0.1), at: frame)
        #expect(try #require(reading.quad) == page(shiftedBy: 0.1))
        #expect(reading.progress == 0)
    }

    @Test("capture waits for focus, but not forever")
    func waitsForCameraToSettle() {
        var tracker = DocumentStabilityTracker()
        var captures: [Int] = []
        for index in 0..<90 {
            // Focus hunts until frame 30, then settles.
            let reading = tracker.ingest(page(), at: Double(index) * frame, isCameraSettled: index >= 30)
            if reading.shouldCapture { captures.append(index) }
        }
        #expect(captures == [30])

        var hunting = DocumentStabilityTracker()
        captures = []
        for index in 0..<90 where hunting.ingest(page(), at: Double(index) * frame, isCameraSettled: false).shouldCapture {
            captures.append(index)
        }
        // 0.7 s hold + 1.0 s wait at 30 fps.
        #expect(captures == [51])
    }
}
