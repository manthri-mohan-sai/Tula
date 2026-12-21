import AVFoundation
import SwiftUI
import UIKit
import Vision

/// The card scanner's camera: the back camera's video frames read by Vision,
/// with language correction off so digits stay digits. Frames only, never
/// photos, so there's no shutter sound. A few frames a second are read; a frame
/// that arrives while one is being read is dropped.
nonisolated final class CardCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    /// Text lines of each read frame, in reading order.
    let lines: AsyncStream<[String]>
    private let continuation: AsyncStream<[String]>.Continuation

    override init() {
        (lines, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        super.init()
    }

    private let queue = DispatchQueue(label: "com.app.tula.cardcamera")
    // Touched only on `queue`.
    private var configured = false
    private var lastRead: CFAbsoluteTime = 0

    func start() {
        queue.async { [self] in
            if !configured { configure() }
            if !session.isRunning { session.startRunning() }
        }
    }

    func stop() {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
        }
        continuation.finish()
    }

    private func configure() {
        configured = true
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device) else { return }
        session.beginConfiguration()
        session.sessionPreset = .hd1920x1080
        if session.canAddInput(input) { session.addInput(input) }
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        Self.fitCardInFocus(device)
    }

    /// Phone cameras can't focus closer than their minimum focus distance. Zoom
    /// so that a card filling most of the frame sits at least that far away
    /// (Apple's barcode-scanning recipe), and prefer near focus.
    private static func fitCardInFocus(_ device: AVCaptureDevice) {
        guard (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isAutoFocusRangeRestrictionSupported { device.autoFocusRangeRestriction = .near }
        let minFocus = Float(device.minimumFocusDistance)   // mm; -1 when unknown
        guard minFocus > 0 else { return }
        // videoFieldOfView spans the sensor's long side; held upright, the screen's
        // width is its short side (16:9 frames).
        let halfLong = device.activeFormat.videoFieldOfView / 2 * .pi / 180
        let halfShort = atan(tan(halfLong) * 9 / 16)
        // A card is 85.6 mm wide; let it fill 80% of the frame's width.
        let distanceToFill = (85.6 / 0.8) / (2 * tan(halfShort))
        guard distanceToFill < minFocus else { return }
        let zoom = CGFloat(minFocus / distanceToFill)
        device.videoZoomFactor = min(max(zoom, device.minAvailableVideoZoomFactor), min(device.maxAvailableVideoZoomFactor, 4))
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastRead > Self.readInterval, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        lastRead = now
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        // Portrait: the sensor's frames arrive rotated.
        try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: .right).perform([request])
        let found = Self.readingOrder(request.results ?? [])
        if !found.isEmpty { continuation.yield(found) }
    }

    /// Rows top to bottom (lines within half a line of each other share a row),
    /// then left to right. Vision's origin is bottom-left.
    static func readingOrder(_ observations: [VNRecognizedTextObservation]) -> [String] {
        let found = observations.compactMap { obs -> (text: String, box: CGRect)? in
            obs.topCandidates(1).first.map { ($0.string, obs.boundingBox) }
        }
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

    private static let readInterval: CFAbsoluteTime = 0.25
}

/// Shows the camera's preview, filling its frame.
struct CardCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
