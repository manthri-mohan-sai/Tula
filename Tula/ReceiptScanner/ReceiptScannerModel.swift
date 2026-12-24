//
//  ReceiptScannerModel.swift
//  Tula
//
//  State of one trip through the receipt scanner: camera, capture, review,
//  one receipt per scan.
//

import SwiftUI
import UIKit

@Observable
final class ReceiptScannerModel {
    enum Phase: Equatable {
        case preparing
        case scanning
        case capturing
        case review
        case accessDenied
        case unavailable
    }

    /// What the camera screen tells the user to do next.
    enum Guidance: Equatable {
        case searching
        case moveCloser
        case holdSteady
        case tapToCapture

        var message: String {
            switch self {
            case .searching: "Position the receipt in view"
            case .moveCloser: "Move closer"
            case .holdSteady: "Hold steady"
            case .tapToCapture: "Tap the button to capture"
            }
        }
    }

    struct Page: Identifiable {
        let id = UUID()
        /// The upright photo as taken, kept so the crop can be redone.
        let photo: UIImage
        var quad: DocumentQuad
        var filter: ReceiptScanFilter
        /// Clockwise quarter turns applied after flattening: set upright
        /// on capture, then by the Rotate button.
        var quarterTurns: Int
        /// `photo` cropped to `quad`, flattened, filtered and turned.
        var scan: UIImage
    }

    private(set) var phase: Phase = .preparing
    private(set) var liveQuad: DocumentQuad?
    private(set) var frameSize: CGSize = .zero
    private(set) var holdProgress: Double = 0
    private(set) var guidance: Guidance = .searching
    private(set) var page: Page?
    private(set) var isTorchOn = false
    /// Set when a photo could not be taken; the camera keeps running.
    var captureFailed = false

    private(set) var isAutoCapture: Bool


    let session = ReceiptScannerSession()
    /// Fixed for the life of the scanner; see `ScannerOrientation`.
    let rotationAngle: CGFloat
    @ObservationIgnored private var isSuspended = false
    /// Latest unsmoothed detection: the crop fallback when the page can't
    /// be found again in the still.
    @ObservationIgnored private var lastDetection: DocumentQuad?

    init(rotationAngle: CGFloat) {
        self.rotationAngle = rotationAngle
        isAutoCapture = UserDefaults.standard.object(forKey: Self.autoCaptureKey) as? Bool ?? true
    }

    // MARK: - Camera

    func startScanning() async {
        phase = .preparing
        liveQuad = nil
        lastDetection = nil
        holdProgress = 0
        guidance = .searching
        guard await ReceiptScannerSession.requestAccess() else {
            phase = .accessDenied
            return
        }
        do {
            try await session.start(rotationAngle: rotationAngle) { [weak self] frame in
                Task { @MainActor [weak self] in self?.consume(frame) }
            }
            phase = .scanning
        } catch {
            phase = .unavailable
        }
    }

    func stop() {
        session.stop()
        isTorchOn = false
    }

    /// The app went to the background: release the camera.
    func suspend() {
        guard phase == .scanning else { return }
        stop()
        phase = .preparing
        isSuspended = true
    }

    /// Back in the foreground: take the camera back only if `suspend`
    /// took it away, so this never races the first start.
    func resume() async {
        guard isSuspended else { return }
        isSuspended = false
        await startScanning()
    }

    func toggleAutoCapture() {
        isAutoCapture.toggle()
        UserDefaults.standard.set(isAutoCapture, forKey: Self.autoCaptureKey)
    }

    func toggleTorch() async {
        isTorchOn = await session.setTorch(on: !isTorchOn)
    }

    private func consume(_ frame: ScannerFrame) {
        guard phase == .scanning else { return }
        let reading = frame.reading
        liveQuad = reading.quad
        lastDetection = reading.detected ?? reading.quad
        frameSize = frame.frameSize
        holdProgress = isAutoCapture ? reading.progress : 0
        guidance = Self.guidance(for: reading, isAutoCapture: isAutoCapture)
        if reading.shouldCapture, isAutoCapture {
            Task { await capture() }
        }
    }

    private static func guidance(for reading: DocumentStabilityTracker.Reading, isAutoCapture: Bool) -> Guidance {
        guard reading.quad != nil else { return .searching }
        if reading.isTooSmall { return .moveCloser }
        return isAutoCapture ? .holdSteady : .tapToCapture
    }

    // MARK: - Capture

    /// Takes the photo, finds the page in it and moves to review. Used by
    /// both the shutter button and auto-capture.
    func capture() async {
        guard phase == .scanning else { return }
        phase = .capturing
        let liveDetection = lastDetection
        do {
            let photo = try await session.capturePhoto()
            let filter = Self.defaultFilter
            let (quad, turns, scan) = await Self.findPage(in: photo, fallback: liveDetection, filter: filter)
            page = Page(photo: photo, quad: quad, filter: filter, quarterTurns: turns, scan: scan)
            Haptics.impact()
            stop()
            phase = .review
        } catch {
            captureFailed = true
            session.resetTracking()
            phase = .scanning
        }
    }

    /// Detects on the still itself (sharper than the live frame), then
    /// falls back to the last live detection, then to the whole
    /// photo, so a capture always yields something the user can crop.
    /// A receipt shot lying sideways is turned upright.
    private static func findPage(
        in photo: UIImage,
        fallback: DocumentQuad?,
        filter: ReceiptScanFilter
    ) async -> (DocumentQuad, Int, UIImage) {
        await Task.detached(priority: .userInitiated) {
            let detected = photo.cgImage.flatMap { DocumentDetector().detectPrecisely(in: $0) }
            let quad = detected ?? fallback ?? .full
            let flat = ReceiptRectifier.rectify(photo, quad: quad, filter: filter) ?? photo
            let turns = ReceiptOrientation.uprightTurns(for: flat)
            return (quad, turns, ReceiptOrientation.rotated(flat, quarterTurns: turns))
        }.value
    }

    // MARK: - Review

    /// Re-renders the page being reviewed with a new crop and/or filter.
    func updatePage(quad: DocumentQuad? = nil, filter: ReceiptScanFilter? = nil) async {
        guard let current = page else { return }
        let newQuad = quad ?? current.quad
        let newFilter = filter ?? current.filter
        let photo = current.photo
        let turns = current.quarterTurns
        let scan = await Task.detached(priority: .userInitiated) {
            ReceiptRectifier.rectify(photo, quad: newQuad, filter: newFilter)
                .map { ReceiptOrientation.rotated($0, quarterTurns: turns) }
        }.value
        // The page was retaken while this rendered.
        guard page?.id == current.id, let scan else { return }
        page?.quad = newQuad
        page?.filter = newFilter
        page?.scan = scan
    }

    /// Turns the page being reviewed a quarter turn clockwise.
    func rotatePage() async {
        guard let current = page else { return }
        let scan = current.scan
        let turned = await Task.detached(priority: .userInitiated) {
            ReceiptOrientation.rotated(scan, quarterTurns: 1)
        }.value
        // Retaken, or re-rendered with a new crop or filter, meanwhile.
        guard page?.id == current.id, page?.scan === scan else { return }
        page?.quarterTurns = (current.quarterTurns + 1) % 4
        page?.scan = turned
    }

    func retake() async {
        page = nil
        await startScanning()
    }

    // MARK: - Constants

    /// Unfiltered by default: the scan is what Tula AI reads, and how the
    /// enhancer affects reading accuracy hasn't been measured yet.
    private static let defaultFilter: ReceiptScanFilter = .original
    private static let autoCaptureKey = "receiptScanner.autoCapture"
}
