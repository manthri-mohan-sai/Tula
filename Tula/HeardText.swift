import Foundation
import SwiftUI

/// What was heard. Words that can still change are lighter. While they are checked a small wave runs through them, letter by
/// letter, like the one the voice made; when they are final they come to rest and turn full.
struct HeardText: View {
    let settled: String
    let changing: String
    let isChecking: Bool

    /// Where the lighter words begin. Kept after they settle, so they can come to rest where they are.
    @State private var start = 0
    @State private var lightness = 0.0
    @State private var strength = 0.0
    @State private var began = Date.now
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: strength == 0)) { timeline in
            Text(settled + changing)
                .textRenderer(CheckingWave(start: start, time: timeline.date.timeIntervalSince(began), tint: .tulaBrandFallback,
                                           strength: strength, lightness: lightness))
        }
        .onChange(of: changing.isEmpty ? nil : settled.count, initial: true) { _, place in
            if let place {
                start = place
                lightness = 1
            } else {
                withAnimation(AppAnimation.gentle) { lightness = 0 }
            }
        }
        .onChange(of: isChecking, initial: true) { _, isChecking in
            guard !reduceMotion else { return }
            if isChecking {
                // After "Done" nothing may be left to change, and then it is all of it that is being read.
                if changing.isEmpty { start = 0 }
                began = .now
                withAnimation(AppAnimation.gentle) { strength = 1 }
            } else {
                withAnimation(AppAnimation.settle) { strength = 0 }
            }
        }
    }
}

nonisolated private struct CheckingWave: TextRenderer {
    let start: Int
    let time: TimeInterval
    let tint: Color
    /// 0 is still, 1 is the full wave.
    var strength: Double
    /// 1 draws the words from `start` lighter.
    var lightness: Double

    private static let height = 5.0
    /// How many letters the crest covers to each side, and how many go by between one crest and the next.
    private static let width = 2.6, gap = 7.0

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(strength, lightness) }
        set { (strength, lightness) = (newValue.first, newValue.second) }
    }

    /// Room for the letters to rise out of their line.
    var displayPadding: EdgeInsets { EdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        let letters = layout.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } }
        var index = 0
        for line in layout {
            for run in line {
                for letter in run {
                    defer { index += 1 }
                    draw(letter, at: index, of: letters, in: context)
                }
            }
        }
    }

    private func draw(_ letter: Text.Layout.RunSlice, at index: Int, of letters: Int, in context: GraphicsContext) {
        guard index >= start else { return context.draw(letter) }
        let crest = strength * Self.crest(at: index - start, of: letters - start, time: time)
        var context = context
        // The crest is full, what it hasn't reached is lighter.
        context.opacity = 1 - 0.5 * lightness * (1 - crest)
        context.translateBy(x: 0, y: -Self.height * crest)
        guard crest > 0.02 else { return context.draw(letter) }
        context.drawLayer { layer in
            layer.draw(letter)
            layer.blendMode = .sourceAtop
            layer.fill(Path(letter.typographicBounds.rect.insetBy(dx: -4, dy: -4)), with: .color(tint.opacity(crest)))
        }
    }

    /// One pass takes about a second and a half at most, however long the text.
    static func crest(at index: Int, of count: Int, time: TimeInterval) -> Double {
        let path = Double(count) + gap
        let speed = max(13, path / 1.5)
        let away = Double(index) + gap / 2 - (time * speed).truncatingRemainder(dividingBy: path)
        return exp(-(away * away) / (width * width))
    }
}
