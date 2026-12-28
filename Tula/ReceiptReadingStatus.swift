import SwiftUI

/// What the reader is doing, from how long it has been at it. The text moves on so a slow
/// read never looks stuck.
enum ReceiptReadStage {
    case total, items, slow

    static let slowAfter: TimeInterval = 20
    /// Most reads finish before this; a count from the first second makes them feel slow.
    static let showsSecondsAfter: TimeInterval = 8

    init(elapsed: TimeInterval) {
        self = elapsed >= Self.slowAfter ? .slow : (elapsed >= 4 ? .items : .total)
    }

    var text: String {
        switch self {
        case .total: "Finding the total…"
        case .items: "Finding items…"
        case .slow: "Taking longer than usual"
        }
    }
}

/// Top of Add expense while a receipt is read: the photo with a scan line, the stage, the
/// seconds once it has taken a while, and Cancel once it's slow. On failure it says so, with Try again.
struct ReceiptReadingCard: View {
    let image: UIImage
    let startedAt: Date
    /// Set when the read failed: shown in place of the progress.
    let failure: String?
    let onCancel: () -> Void
    let onRetry: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            ReceiptScanThumbnail(image: image, scanning: failure == nil)
            if let failure {
                failed(failure)
            } else {
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(startedAt))
                    reading(ReceiptReadStage(elapsed: elapsed), seconds: Int(elapsed))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous).fill(Color.tulaCardSurface))
    }

    private func reading(_ stage: ReceiptReadStage, seconds: Int) -> some View {
        // Two compact lines: what's happening, then the stage (and Cancel when slow).
        // Text on the left; the spinner, later with seconds (or Cancel once slow), centred on the right.
        HStack(alignment: .center, spacing: Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Reading receipt")
                    .font(.tula(.subheadline, weight: .semibold))
                Text(stage.text)
                    .font(.tula(.footnote))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.25), value: stage.text)
            }
            Spacer(minLength: 0)
            if stage == .slow {
                Button("Cancel", action: onCancel)
                    .font(.tula(.footnote, weight: .semibold))
                    .foregroundStyle(Color.tulaBrandFallback)
                    .frame(minHeight: 32)
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).tint(Color.tulaBrandFallback)
                    if TimeInterval(seconds) >= ReceiptReadStage.showsSecondsAfter {
                        Text("\(seconds) s")
                            .font(.tula(.footnote))
                            .monospacedDigit()
                            .foregroundStyle(Color.tulaBrandFallback)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: TimeInterval(seconds) >= ReceiptReadStage.showsSecondsAfter)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("Couldn't read this receipt")
                    .font(.tula(.subheadline, weight: .semibold))
                Spacer(minLength: 0)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.tula(.footnote, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            Text(message)
                .font(.tula(.footnote))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again", action: onRetry)
                .font(.tula(.footnote, weight: .semibold))
                .foregroundStyle(Color.tulaBrandFallback)
                .frame(minHeight: 32)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The picked photo, small, with a line sweeping down it while it's read. With Reduce Motion
/// the line rests in the middle.
private struct ReceiptScanThumbnail: View {
    let image: UIImage
    let scanning: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var down = false

    var body: some View {
        Color.black.opacity(0.04)
            .frame(width: 40, height: 52)
            .overlay { Image(uiImage: image).resizable().scaledToFill() }
            .overlay(alignment: .top) {
                if scanning {
                    GeometryReader { geo in
                        Capsule()
                            .fill(Color.tulaBrandFallback)
                            .frame(height: 3)
                            .offset(y: reduceMotion ? geo.size.height / 2 : (down ? geo.size.height - 3 : 0))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: CornerRadius.small, style: .continuous))
            .accessibilityHidden(true)
            .onAppear { startSweep() }
            .onChange(of: scanning) { startSweep() }
            .onChange(of: reduceMotion) { startSweep() }
    }

    private func startSweep() {
        guard scanning, !reduceMotion else { down = false; return }
        down = false
        withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { down = true }
    }
}

/// Pinned under the title bar once the reading card has scrolled away: the stage while it
/// reads, then what was read for a few seconds. Tapping brings the card or the items back.
struct ReceiptReadingPill: View {
    enum Mode: Equatable {
        case reading(startedAt: Date)
        case done(items: Int, total: String?)
    }
    let mode: Mode
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: Spacing.sm) {
                switch mode {
                case .reading(let startedAt):
                    ProgressView().controlSize(.mini).tint(Color.tulaBrandFallback)
                    TimelineView(.periodic(from: startedAt, by: 1)) { context in
                        let elapsed = max(0, context.date.timeIntervalSince(startedAt))
                        HStack(spacing: Spacing.sm) {
                            Text(ReceiptReadStage(elapsed: elapsed).text)
                                .font(.tula(.footnote, weight: .semibold))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                            if elapsed >= ReceiptReadStage.showsSecondsAfter {
                                Text("\(Int(elapsed)) s")
                                    .font(.tula(.footnote))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                case .done(let count, let total):
                    Image(systemName: "checkmark")
                        .font(.tula(.footnote, weight: .bold))
                        .foregroundStyle(.green)
                    Text(doneText(count: count, total: total))
                        .font(.tula(.footnote, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Text("Review")
                        .font(.tula(.footnote, weight: .semibold))
                        .foregroundStyle(Color.tulaBrandFallback)
                }
            }
            .padding(.horizontal, Spacing.md)
            .frame(minHeight: 40)
            .background(Capsule().fill(.regularMaterial))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, Spacing.xl)
        .padding(.top, Spacing.xs)
    }

    private func doneText(count: Int, total: String?) -> String {
        var parts = [count > 0 ? "Read \(count) item\(count == 1 ? "" : "s")" : "Receipt read"]
        if let total { parts.append(total) }
        return parts.joined(separator: " · ")
    }
}

/// Inside a field the reader is about to fill: a soft moving bar and "Reading…".
struct ReadingShimmer: View {
    var width: CGFloat = 90
    /// "Reading…" beside the bar; off where the bar sits inside the field itself.
    var showsLabel = true

    var body: some View {
        HStack(spacing: Spacing.sm) {
            ReadingBar(width: width, height: 12)
            if showsLabel {
                Text("Reading…")
                    .font(.tula(.caption))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Reading from receipt")
    }
}

/// A soft pulsing block standing in for a value while the receipt is read. Still with Reduce Motion.
struct ReadingBar: View {
    var width: CGFloat
    var height: CGFloat
    /// Nil draws a capsule.
    var cornerRadius: CGFloat? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false

    var body: some View {
        shape
            .frame(width: width, height: height)
            .accessibilityHidden(true)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { phase = true }
            }
    }

    @ViewBuilder
    private var shape: some View {
        let fill = Color.secondary.opacity(phase ? 0.28 : 0.14)
        if let cornerRadius {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(fill)
        } else {
            Capsule().fill(fill)
        }
    }
}

/// A quiet note under a field: "typed by you" while reading, "from receipt" after.
struct FieldSourceCaption: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.tula(.caption2))
            .foregroundStyle(.tertiary)
    }
}
