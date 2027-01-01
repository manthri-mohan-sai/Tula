//
//  StatementRevealHaptics.swift
//  Tula
//
//  What the reveal feels like, played by the haptic engine as one piece so no beat
//  arrives late: ticks as the cards tremble and peel off, a knock for each landing,
//  a rip as the paper tears, and a soft stop as the sheet settles.
//

import CoreHaptics

@MainActor
final class StatementRevealHaptics {
    private let engine: CHHapticEngine?
    private var player: CHHapticPatternPlayer?
    /// Ignores an engine that was still starting when it was stopped or skipped.
    private var run = 0

    init() {
        guard Haptics.isEnabled, CHHapticEngine.capabilitiesForHardware().supportsHaptics, let engine = try? CHHapticEngine() else {
            self.engine = nil
            return
        }
        engine.playsHapticsOnly = true
        engine.isAutoShutdownEnabled = true
        self.engine = engine
    }

    /// Everything still to come, in step with an animation that began at `startedAt`.
    func play(_ beats: [StatementRevealMotion.Beat], startedAt: Date) {
        guard let engine else { return }
        stopPlayer()
        run += 1
        let thisRun = run
        Task {
            do {
                try await engine.start()
                guard thisRun == run else { return }
                let now = Date.now.timeIntervalSince(startedAt)
                let events = beats.filter { $0.time >= now }.flatMap { Self.events(for: $0, at: $0.time - now) }
                guard !events.isEmpty else { return }
                player = try engine.makePlayer(with: CHHapticPattern(events: events, parameters: []))
                try player?.start(atTime: CHHapticTimeImmediate)
            } catch {
                // The reveal is complete without it.
            }
        }
    }

    func stop() {
        run += 1
        stopPlayer()
        engine?.stop()
    }

    private func stopPlayer() {
        try? player?.stop(atTime: CHHapticTimeImmediate)
        player = nil
    }

    private static func events(for beat: StatementRevealMotion.Beat, at time: TimeInterval) -> [CHHapticEvent] {
        switch beat.kind {
        case .tick:
            [hit(time, beat.strength, sharpness: 0.6)]
        case .thud:
            // The knock, then the table's own hum: longer and deeper the heavier it lands.
            [hit(time, beat.strength, sharpness: 0.55 - 0.35 * beat.strength),
             hum(time + 0.01, 0.55 * beat.strength, duration: 0.04 + 0.12 * beat.strength * beat.strength)]
        case .tear:
            [0, 0.03, 0.06].map { hit(time + $0, beat.strength * (1 - 5 * $0), sharpness: 1) }
        case .settle:
            [hit(time, beat.strength, sharpness: 0.1)]
        }
    }

    private static func hit(_ time: TimeInterval, _ strength: Double, sharpness: Double) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient, parameters: parameters(strength, sharpness), relativeTime: time)
    }

    private static func hum(_ time: TimeInterval, _ strength: Double, duration: TimeInterval) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticContinuous, parameters: parameters(strength, 0.1), relativeTime: time, duration: duration)
    }

    private static func parameters(_ strength: Double, _ sharpness: Double) -> [CHHapticEventParameter] {
        [CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(strength)),
         CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(sharpness))]
    }
}
