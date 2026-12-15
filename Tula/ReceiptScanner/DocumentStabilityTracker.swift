//
//  DocumentStabilityTracker.swift
//  Tula
//
//  Decides when a page has been held still long enough to capture itself.
//

import CoreGraphics
import Foundation

/// Turns a stream of per-frame detections into a steady outline, a hold
/// progress and a single "capture now".
///
/// Stillness is measured against an **anchor** (where the page was when it
/// last settled), not against the previous frame. Comparing neighbouring
/// frames lets a slow pan through: every step is small, yet the page ends
/// up somewhere else and the shot is blurred.
///
/// Time comes from the caller (the frame's presentation timestamp), so the
/// tracker is deterministic and unaffected by wall-clock changes.
nonisolated struct DocumentStabilityTracker: Sendable {
    struct Configuration: Equatable, Sendable {
        /// Seconds the page must stay put before it captures itself.
        var holdDuration: TimeInterval = 0.7
        /// How far a corner may wander from the anchor (share of the frame)
        /// and still count as held still. Covers ordinary hand tremor.
        var driftTolerance: CGFloat = 0.02
        /// Weight of the newest frame in the drawn outline while the page
        /// is at rest: low, so sensor noise doesn't make the outline
        /// shimmer. Display only; stillness is judged on the raw detection.
        var restingSmoothingWeight: CGFloat = 0.15
        /// Gap between outline and detection (share of the frame) at which
        /// the outline stops smoothing and jumps to the detection, so it
        /// never trails a page that is really moving.
        var catchUpDistance: CGFloat = 0.04
        /// Longest the capture waits, after the hold, for focus and
        /// exposure to settle. A camera that keeps hunting must not block
        /// the scan for good.
        var maximumSettleWait: TimeInterval = 1.0
        /// Frames without a detection before the outline is dropped, so one
        /// missed frame doesn't make it flicker.
        var missedFrameGrace = 4
        /// Smallest page (share of the frame) worth capturing; below this
        /// the text is too small to read reliably.
        var minimumCaptureArea: CGFloat = 0.12
    }

    struct Reading: Equatable, Sendable {
        /// Smoothed outline to draw, nil when there is no page in view.
        var quad: DocumentQuad?
        /// This frame's detection as found, for cropping. The drawn outline
        /// trails it, so it must not be used to cut the photo.
        var detected: DocumentQuad?
        /// 0...1 towards `holdDuration`.
        var progress: Double = 0
        /// True on exactly one frame per held-still page.
        var shouldCapture = false
        /// A page is in view but too far away to capture.
        var isTooSmall = false
    }

    var configuration = Configuration()

    private var displayed: DocumentQuad?
    private var anchor: (quad: DocumentQuad, time: TimeInterval)?
    private var missedFrames = 0
    private var hasFired = false

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
    }

    mutating func reset() {
        displayed = nil
        anchor = nil
        missedFrames = 0
        hasFired = false
    }

    /// - Parameter isCameraSettled: False while focus or exposure is still
    ///   adjusting. The hold keeps counting, but the capture waits (up to
    ///   `maximumSettleWait`) so the photo is sharp.
    mutating func ingest(_ detection: DocumentQuad?, at time: TimeInterval, isCameraSettled: Bool = true) -> Reading {
        guard let detection else { return ingestMiss() }
        missedFrames = 0
        displayed = smoothed(toward: detection)

        guard detection.area >= configuration.minimumCaptureArea else {
            anchor = nil
            return Reading(quad: displayed, detected: detection, isTooSmall: true)
        }

        guard let anchor, detection.maxCornerDistance(to: anchor.quad) <= configuration.driftTolerance else {
            // Moved (or first sighting): settle here and start the hold again.
            anchor = (detection, time)
            hasFired = false
            return Reading(quad: displayed, detected: detection)
        }

        let held = time - anchor.time
        let progress = min(max(held / configuration.holdDuration, 0), 1)
        let waitedLongEnough = held >= configuration.holdDuration + configuration.maximumSettleWait
        let shouldCapture = progress >= 1 && !hasFired && (isCameraSettled || waitedLongEnough)
        if shouldCapture { hasFired = true }
        return Reading(quad: displayed, detected: detection, progress: progress, shouldCapture: shouldCapture)
    }

    /// Smooths in proportion to how far the detection is from the outline:
    /// a small gap is noise and is damped, a large one is real movement
    /// and is followed at once. A fixed weight can't do both; it either
    /// shimmers at rest or trails behind the page.
    private func smoothed(toward detection: DocumentQuad) -> DocumentQuad {
        guard let displayed else { return detection }
        let gap = displayed.maxCornerDistance(to: detection)
        let urgency = min(gap / configuration.catchUpDistance, 1)
        let rest = configuration.restingSmoothingWeight
        return displayed.interpolated(toward: detection, weight: rest + (1 - rest) * urgency)
    }

    /// A short dropout keeps the outline but the hold has to be earned
    /// again; a long one means the page has gone.
    private mutating func ingestMiss() -> Reading {
        missedFrames += 1
        anchor = nil
        guard missedFrames <= configuration.missedFrameGrace, let displayed else {
            reset()
            return Reading()
        }
        return Reading(quad: displayed)
    }
}
