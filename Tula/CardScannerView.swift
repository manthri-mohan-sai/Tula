import SwiftUI
import VisionKit
import Vision
import AVFoundation

/// Live camera that reads a payment card (VisionKit's text scanner, on the
/// phone). Finishes by itself once the number is confirmed; "Flip card" is
/// for cards with the number on the back, and what the front showed (bank,
/// credit/debit) is kept. Main app only: VisionKit must stay out of the share
/// extension (see VisionKitRecognizer.swift).
struct CardScannerView: View {
    let onFinish: (CardReading) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    @State private var accumulator = CardScanAccumulator()
    @State private var showingBack = false
    @State private var offerFlip = false
    /// Nil until the camera permission is known.
    @State private var cameraAllowed: Bool?
    @State private var finished = false
    /// The number is in but the bank isn't: keep reading (often the other side
    /// names it) until it shows up or the user taps Done.
    @State private var waitingForBank = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if cameraAllowed == false {
                deniedView
            } else if cameraAllowed == nil {
                ProgressView().tint(.white)
            } else if DataScannerViewController.isSupported {
                CardDataScanner(onLines: handle)
                    .ignoresSafeArea()
                overlay
            } else {
                unsupportedView
            }
        }
        .task {
            cameraAllowed = await Self.requestCamera()
            // Most cards show the number on the front; if not, say so.
            try? await Task.sleep(for: .seconds(5))
            if !accumulator.isComplete { withAnimation { offerFlip = true } }
        }
        .statusBarHidden()
    }

    // MARK: Overlay

    private var overlay: some View {
        VStack(spacing: Spacing.lg) {
            HStack {
                Button("Cancel") { dismiss() }
                    .foregroundStyle(.white)
                    .frame(minHeight: 44)
                Spacer()
            }
            .padding(.horizontal, Spacing.lg)

            Spacer()

            Text(hint)
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Spacing.xl)
                .contentTransition(.opacity)
                .accessibilityAddTraits(.updatesFrequently)

            CardFrame(found: accumulator.isComplete)
                .rotation3DEffect(.degrees(showingBack ? 180 : 0), axis: (x: 0, y: 1, z: 0))
                .padding(.horizontal, Spacing.xl)
                .accessibilityHidden(true)

            foundChips

            Spacer()

            VStack(spacing: Spacing.sm) {
                if (offerFlip && !accumulator.isComplete) || waitingForBank {
                    Button(action: flip) {
                        Label(showingBack ? "Flip back to the front" : "Flip card", systemImage: "arrow.left.arrow.right")
                            .font(.headline)
                            .foregroundStyle(.black)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background(.white, in: Capsule())
                    }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if waitingForBank {
                    Button("Done") { finish() }
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(minHeight: 44)
                } else if accumulator.hasAnything && !accumulator.isComplete {
                    Button("Fill without the number") { finish() }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(minHeight: 44)
                }
                Text("Read on your iPhone. Tula keeps only the last 4 digits.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.bottom, Spacing.lg)
        }
    }

    private var hint: String {
        if waitingForBank { return "Got the number. Now show the side with the bank's name." }
        if accumulator.isComplete { return "Got it" }
        if showingBack { return "Now show the back of the card" }
        return offerFlip ? "Can't see the number? It may be on the back." : "Hold the card inside the frame, a hand's length away"
    }

    @ViewBuilder
    private var foundChips: some View {
        let r = accumulator.result
        let chips = [r.issuer?.name, r.network?.displayName, r.isCredit.map { $0 ? "Credit" : "Debit" }, r.last4.map { "•• \($0)" }]
            .compactMap { $0 }
        HStack(spacing: Spacing.sm) {
            ForEach(chips, id: \.self) { chip in
                Text(chip)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.white.opacity(0.18), in: Capsule())
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .frame(minHeight: 30)
        .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.8), value: chips)
    }

    // MARK: States

    private var deniedView: some View {
        ContentUnavailableView {
            Label("Camera is off for Tula", systemImage: "camera.fill")
        } description: {
            Text("Allow camera access in Settings to scan a card, or type the last 4 digits instead.")
        } actions: {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            Button("Cancel") { dismiss() }
        }
        .foregroundStyle(.white)
    }

    private var unsupportedView: some View {
        ContentUnavailableView {
            Label("Card scanning isn't available", systemImage: "creditcard.trianglebadge.exclamationmark")
        } description: {
            Text("Type the last 4 digits instead.")
        } actions: {
            Button("OK") { dismiss() }
        }
        .foregroundStyle(.white)
    }

    // MARK: Actions

    private func handle(_ lines: [String]) {
        guard !finished else { return }
        let wasComplete = accumulator.isComplete
        let hadBank = accumulator.result.issuer != nil
        accumulator.add(CardTextReader.read(lines))
        guard accumulator.isComplete else { return }
        if !wasComplete { Haptics.success() }
        if accumulator.result.issuer != nil {
            if !wasComplete || (waitingForBank && !hadBank) { finishSoon() }
        } else if !wasComplete {
            withAnimation { waitingForBank = true }
        }
    }

    /// A beat to see "Got it" and the chips before closing.
    private func finishSoon() {
        waitingForBank = false
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            finish()
        }
    }

    private func flip() {
        Haptics.tap()
        accumulator.flipped()
        withAnimation(reduceMotion ? nil : .spring(response: 0.6, dampingFraction: 0.8)) { showingBack.toggle() }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        onFinish(accumulator.result)
        dismiss()
    }

    private static func requestCamera() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }
}

/// The card-shaped outline (ISO ID-1 proportions).
private struct CardFrame: View {
    let found: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(found ? Color.green : .white, lineWidth: 3)
            .aspectRatio(85.6 / 53.98, contentMode: .fit)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.white.opacity(0.04))
            )
            .animation(.easeOut(duration: 0.2), value: found)
    }
}

/// VisionKit's live text scanner, reporting each update's text lines.
private struct CardDataScanner: UIViewControllerRepresentable {
    let onLines: ([String]) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.text()],
            qualityLevel: .accurate,
            recognizesMultipleItems: true,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: false,
            isHighlightingEnabled: false
        )
        return scanner
    }

    /// Started here rather than in make: scanning needs the view on screen.
    func updateUIViewController(_ uiViewController: DataScannerViewController, context: Context) {
        context.coordinator.onLines = onLines
        context.coordinator.start(uiViewController)
    }

    static func dismantleUIViewController(_ uiViewController: DataScannerViewController, coordinator: Coordinator) {
        coordinator.stream?.cancel()
        coordinator.photos?.cancel()
        uiViewController.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onLines: onLines) }

    @MainActor
    final class Coordinator {
        /// Text items in reading order: rows top to bottom (items within half a
        /// line of each other share a row), then left to right. The scanner
        /// reports items in the order it found them, which splits a printed
        /// card number into groups out of order.
        static func readingOrder(_ items: [RecognizedItem]) -> [String] {
            let texts = items.compactMap { item -> (text: String, x: CGFloat, y: CGFloat, height: CGFloat)? in
                guard case .text(let text) = item else { return nil }
                let b = text.bounds
                let y = min(b.topLeft.y, b.topRight.y)
                return (text.transcript, min(b.topLeft.x, b.bottomLeft.x), y, max(b.bottomLeft.y, b.bottomRight.y) - y)
            }
            var rows: [[(text: String, x: CGFloat, y: CGFloat, height: CGFloat)]] = []
            for item in texts.sorted(by: { $0.y < $1.y }) {
                if let anchor = rows.last?.first, abs(item.y - anchor.y) < max(item.height, anchor.height) / 2 {
                    rows[rows.count - 1].append(item)
                } else {
                    rows.append([item])
                }
            }
            return rows.flatMap { row in row.sorted { $0.x < $1.x } }.map(\.text)
        }

        var onLines: ([String]) -> Void
        var stream: Task<Void, Never>?
        /// A second reader: a still every so often, read by Vision with
        /// language correction off (Live Text's correction can turn digits into letters).
        var photos: Task<Void, Never>?

        init(onLines: @escaping ([String]) -> Void) { self.onLines = onLines }

        private var attempts = 0

        func start(_ scanner: DataScannerViewController) {
            guard stream == nil else { return }
            if !scanner.isScanning {
                do {
                    try scanner.startScanning()
                } catch {
                    // Not on screen yet, or the camera is busy: try again shortly.
                    attempts += 1
                    guard attempts < 5 else { return }
                    Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(300))
                        self?.start(scanner)
                    }
                    return
                }
            }
            // Phone cameras can't focus closer than ~15–20 cm; at 2× the card fills
            // the frame from a distance where it's sharp.
            scanner.zoomFactor = min(max(2, scanner.minZoomFactor), scanner.maxZoomFactor)
            stream = Task { [weak self] in
                for await items in scanner.recognizedItems {
                    self?.onLines(Self.readingOrder(items))
                }
            }
            photos = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(1_200))
                    guard !Task.isCancelled, let image = try? await scanner.capturePhoto() else { continue }
                    let lines = await CardPhotoReader.lines(in: image)
                    if !lines.isEmpty { self?.onLines(lines) }
                }
            }
        }
    }
}

/// Reads a still with Vision, language correction off, lines in reading order.
/// Runs off the main actor.
private nonisolated enum CardPhotoReader {
    @concurrent static func lines(in image: UIImage) async -> [String] {
        guard let cgImage = image.cgImage else { return [] }
        let orientation = Self.orientation(image.imageOrientation)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        try? VNImageRequestHandler(cgImage: cgImage, orientation: orientation).perform([request])
        let found = (request.results ?? []).compactMap { obs -> (text: String, box: CGRect)? in
            obs.topCandidates(1).first.map { ($0.string, obs.boundingBox) }
        }
        // Vision's origin is bottom-left: a higher maxY is higher on the card.
        var rows: [[(text: String, box: CGRect)]] = []
        for item in found.sorted(by: { $0.box.maxY > $1.box.maxY }) {
            if let anchor = rows.last?.first, abs(item.box.maxY - anchor.box.maxY) < max(item.box.height, anchor.box.height) / 2 {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        return rows.flatMap { row in row.sorted { $0.box.minX < $1.box.minX } }.map(\.text)
    }

    private static func orientation(_ o: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch o {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
    }
}
