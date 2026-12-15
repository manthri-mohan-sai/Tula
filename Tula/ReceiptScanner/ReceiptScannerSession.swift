//
//  ReceiptScannerSession.swift
//  Tula
//
//  The camera behind the receipt scanner: live frames for page detection,
//  full-quality stills for the scan itself.
//

import AVFoundation
import UIKit

/// One analysed camera frame.
nonisolated struct ScannerFrame: Sendable {
    var reading: DocumentStabilityTracker.Reading
    /// Pixel size of the frame the reading's outline is normalised against.
    var frameSize: CGSize
}

nonisolated enum ReceiptScannerError: Error {
    case cameraUnavailable
    case captureFailed
}

/// Owns the capture session.
///
/// Not an actor: AVFoundation calls back on its own queues and those
/// callbacks can't suspend. Instead every piece of state belongs to exactly
/// one serial queue, which is what makes `@unchecked Sendable` sound:
/// - `sessionQueue`: configuration, start/stop, the device, in-flight photos
/// - `videoQueue`: the stability tracker and the frame handler
///
/// The preview layer is the only outside user of `captureSession`, and it
/// only reads from it.
nonisolated final class ReceiptScannerSession: NSObject, @unchecked Sendable {
    let captureSession = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "com.app.tula.scanner.session")
    private let videoQueue = DispatchQueue(label: "com.app.tula.scanner.video", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let detector = DocumentDetector()

    // sessionQueue
    private var camera: AVCaptureDevice?
    private var isConfigured = false
    private var photoCaptures: [Int64: PhotoCapture] = [:]

    // videoQueue
    private var liveCamera: AVCaptureDevice?
    private var tracker = DocumentStabilityTracker()
    private var frameHandler: (@Sendable (ScannerFrame) -> Void)?

    static var isCameraAvailable: Bool {
        AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
    }

    /// Asks for camera access if it hasn't been decided yet.
    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .video)
        default: false
        }
    }

    // MARK: - Lifecycle

    /// Starts the camera and delivers one `ScannerFrame` per analysed frame
    /// on a background queue.
    ///
    /// - Parameter rotationAngle: Degrees that make frames and stills
    ///   upright for the current interface orientation (90 in portrait).
    func start(rotationAngle: CGFloat, onFrame: @escaping @Sendable (ScannerFrame) -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async {
                do {
                    try self.configureIfNeeded()
                    self.applyRotation(rotationAngle)
                    let camera = self.camera
                    self.videoQueue.sync {
                        self.liveCamera = camera
                        self.tracker.reset()
                        self.frameHandler = onFrame
                    }
                    if !self.captureSession.isRunning {
                        self.captureSession.startRunning()
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Stops the camera. The torch goes off with it.
    func stop() {
        sessionQueue.async {
            self.videoQueue.sync { self.frameHandler = nil }
            if self.captureSession.isRunning {
                self.captureSession.stopRunning()
            }
        }
    }

    /// Makes the next page earn its hold from scratch.
    func resetTracking() {
        videoQueue.async { self.tracker.reset() }
    }

    /// - Returns: Whether the torch is now on (false when there isn't one).
    func setTorch(on: Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            sessionQueue.async {
                guard let camera = self.camera, camera.hasTorch, camera.isTorchAvailable,
                      (try? camera.lockForConfiguration()) != nil else {
                    continuation.resume(returning: false)
                    return
                }
                camera.torchMode = on ? .on : .off
                camera.unlockForConfiguration()
                continuation.resume(returning: on)
            }
        }
    }

    // MARK: - Capture

    /// Takes a still. A dedicated photo, not the last video frame: it is
    /// sharper, properly exposed and has the resolution small print needs.
    ///
    /// - Returns: The photo upright and capped in size
    ///   (`ReceiptRectifier.normalized`).
    func capturePhoto() async throws -> UIImage {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async {
                guard self.captureSession.isRunning else {
                    continuation.resume(throwing: ReceiptScannerError.captureFailed)
                    return
                }
                let settings = AVCapturePhotoSettings()
                let captureID = settings.uniqueID
                let capture = PhotoCapture { [weak self] result in
                    self?.sessionQueue.async { self?.photoCaptures[captureID] = nil }
                    continuation.resume(with: result)
                }
                // AVFoundation holds the delegate weakly.
                self.photoCaptures[captureID] = capture
                self.photoOutput.capturePhoto(with: settings, delegate: capture)
            }
        }
    }

    // MARK: - Configuration (sessionQueue)

    private func configureIfNeeded() throws {
        guard !isConfigured else { return }
        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: camera) else {
            throw ReceiptScannerError.cameraUnavailable
        }

        captureSession.beginConfiguration()
        // `.photo` gives 4:3 video frames with the same field of view as the
        // still, so an outline found on a live frame also fits the photo.
        captureSession.sessionPreset = .photo
        guard captureSession.canAddInput(input) else {
            captureSession.commitConfiguration()
            throw ReceiptScannerError.cameraUnavailable
        }
        captureSession.addInput(input)
        guard captureSession.canAddOutput(videoOutput), captureSession.canAddOutput(photoOutput) else {
            captureSession.commitConfiguration()
            throw ReceiptScannerError.cameraUnavailable
        }
        // Detection that can't keep up drops frames instead of queueing them.
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
        captureSession.addOutput(videoOutput)
        captureSession.addOutput(photoOutput)
        captureSession.commitConfiguration()

        self.camera = camera
        configureForCloseUp(camera)
        isConfigured = true
    }

    private func applyRotation(_ angle: CGFloat) {
        for output in [videoOutput, photoOutput] as [AVCaptureOutput] {
            guard let connection = output.connection(with: .video),
                  connection.isVideoRotationAngleSupported(angle) else { continue }
            connection.videoRotationAngle = angle
        }
    }

    /// Receipts are read from a hand's length away, closer than some wide
    /// cameras can focus. Following Apple's barcode-scanning guidance
    /// (WWDC21 "What's new in camera capture"): when a narrow receipt
    /// filling the frame would sit inside the minimum focus distance, zoom
    /// in so the user naturally holds the phone further back.
    private func configureForCloseUp(_ camera: AVCaptureDevice) {
        guard (try? camera.lockForConfiguration()) != nil else { return }
        defer { camera.unlockForConfiguration() }

        if camera.isFocusModeSupported(.continuousAutoFocus) {
            camera.focusMode = .continuousAutoFocus
        }
        if camera.isAutoFocusRangeRestrictionSupported {
            camera.autoFocusRangeRestriction = .near
        }
        if camera.isExposureModeSupported(.continuousAutoExposure) {
            camera.exposureMode = .continuousAutoExposure
        }

        let minimumFocusDistance = Float(camera.minimumFocusDistance) // mm, -1 when unknown
        guard minimumFocusDistance > 0 else { return }
        let halfFieldOfView = camera.activeFormat.videoFieldOfView / 2 * .pi / 180
        let distanceToFillFrame = (CloseUp.narrowReceiptWidth / CloseUp.frameFill) / tan(halfFieldOfView)
        guard distanceToFillFrame < minimumFocusDistance else { return }
        let zoom = CGFloat(minimumFocusDistance / distanceToFillFrame)
        camera.videoZoomFactor = min(zoom, CloseUp.maximumZoom, camera.activeFormat.videoMaxZoomFactor)
    }

    private enum CloseUp {
        /// Width of the narrowest common thermal roll, in millimetres.
        static let narrowReceiptWidth: Float = 58
        /// Share of the frame width that receipt is expected to fill.
        static let frameFill: Float = 0.6
        /// Past this the frame is too tight for a long bill.
        static let maximumZoom: CGFloat = 1.6
    }
}

// MARK: - Live frames (videoQueue)

extension ReceiptScannerSession: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let frameHandler, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        let isSettled = liveCamera.map { !$0.isAdjustingFocus && !$0.isAdjustingExposure } ?? true
        let reading = tracker.ingest(detector.detect(in: pixelBuffer), at: time, isCameraSettled: isSettled)
        let frameSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        frameHandler(ScannerFrame(reading: reading, frameSize: frameSize))
    }
}

// MARK: - Still capture

/// Bridges one photo capture's delegate callbacks to a single completion.
nonisolated private final class PhotoCapture: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let completion: (Result<UIImage, Error>) -> Void
    // Both callbacks arrive on AVFoundation's one delegate queue.
    private var image: UIImage?

    init(completion: @escaping (Result<UIImage, Error>) -> Void) {
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation(), let photoImage = UIImage(data: data) else { return }
        image = ReceiptRectifier.normalized(photoImage)
    }

    // Always the last callback of a capture, with or without a photo, so
    // the completion runs exactly once.
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if let image {
            completion(.success(image))
        } else {
            completion(.failure(error ?? ReceiptScannerError.captureFailed))
        }
    }
}
