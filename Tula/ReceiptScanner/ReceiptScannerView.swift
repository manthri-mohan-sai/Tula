//
//  ReceiptScannerView.swift
//  Tula
//
//  Single-shot receipt scanner: live page outline, auto-capture with a
//  manual shutter, then a review step (crop, filter, add a page).
//

import AVFoundation
import SwiftUI
import UIKit

/// Full-screen scanner, one receipt per scan. Reports the finished scan
/// through `onFinish`, or an empty array when cancelled. Like
/// `ReceiptPicker`, it never dismisses itself.
struct ReceiptScannerView: View {
    let onFinish: ([UIImage]) -> Void

    @State private var model: ReceiptScannerModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(onFinish: @escaping ([UIImage]) -> Void) {
        self.onFinish = onFinish
        _model = State(initialValue: ReceiptScannerModel(rotationAngle: ScannerOrientation.currentRotationAngle))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content
        }
        .environment(\.colorScheme, .dark)
        .animation(reduceMotion ? nil : AppAnimation.gentle, value: model.phase)
        .task { await model.startScanning() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: model.suspend()
            case .active: Task { await model.resume() }
            default: break // .inactive is also the permission prompt
            }
        }
        .onDisappear { model.stop() }
        .alert("Couldn't take the photo", isPresented: $model.captureFailed) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Try again.")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .accessDenied:
            unavailable(
                title: "Camera access is off",
                message: "Allow camera access in Settings to scan receipts.",
                showsSettings: true
            )
        case .unavailable:
            unavailable(
                title: "Camera unavailable",
                message: "The camera couldn't be started. Close the scanner and try again.",
                showsSettings: false
            )
        case .review:
            if let page = model.page {
                ReceiptScanReviewView(
                    page: page,
                    onUpdate: { quad, filter in
                        Task { await model.updatePage(quad: quad, filter: filter) }
                    },
                    onRetake: { Task { await model.retake() } },
                    onRotate: { Task { await model.rotatePage() } },
                    onDone: { onFinish([page.scan]) }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        case .preparing, .scanning, .capturing:
            cameraScreen
        }
    }

    // MARK: - Camera

    private var cameraScreen: some View {
        ZStack {
            GeometryReader { proxy in
                ZStack {
                    CameraPreview(
                        session: model.session.captureSession,
                        rotationAngle: model.rotationAngle,
                        isRunning: model.phase == .scanning
                    )
                    pageOutline(in: proxy.size)
                    if model.phase == .capturing {
                        Color.white.opacity(Layout.flashOpacity).transition(.opacity)
                    }
                }
            }
            .ignoresSafeArea()

            VStack(spacing: Spacing.lg) {
                topBar
                Spacer()
                guidancePill
                bottomBar
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.vertical, Spacing.lg)
        }
    }

    @ViewBuilder
    private func pageOutline(in size: CGSize) -> some View {
        if let quad = model.liveQuad, model.frameSize != .zero {
            let mapping = ContentMapping(contentSize: model.frameSize, containerSize: size, mode: .fit)
            let shape = QuadShape(points: mapping.containerPoints(for: quad))
            let progress = model.holdProgress
            ZStack {
                shape.fill(Color.tulaBrandFallback.opacity(Layout.outlineFill + Layout.outlineFillGain * progress))
                shape.stroke(Color.tulaBrandFallback, style: StrokeStyle(lineWidth: Layout.outlineWidth + progress * 2, lineJoin: .round))
            }
            // Detections arrive every frame; a short linear blend between
            // them is what makes the outline glide instead of step.
            .animation(reduceMotion ? nil : .linear(duration: Layout.outlineBlend), value: quad)
            .transition(.opacity)
            .accessibilityHidden(true)
        }
    }

    private var topBar: some View {
        HStack {
            Button("Cancel") {
                model.stop()
                onFinish([])
            }
            .font(.tula(.body, weight: .medium))
            Spacer()
            Button {
                Haptics.selection()
                Task { await model.toggleTorch() }
            } label: {
                Image(systemName: model.isTorchOn ? "bolt.fill" : "bolt.slash.fill")
                    .frame(width: Layout.barButton, height: Layout.barButton)
            }
            .accessibilityLabel(model.isTorchOn ? "Turn torch off" : "Turn torch on")
            Button {
                Haptics.selection()
                model.toggleAutoCapture()
            } label: {
                Text(model.isAutoCapture ? "Auto" : "Manual")
                    .font(.tula(.subheadline, weight: .semibold))
                    .padding(.horizontal, Spacing.md)
                    .padding(.vertical, Spacing.sm)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .accessibilityLabel("Capture mode")
            .accessibilityValue(model.isAutoCapture ? "Automatic" : "Manual")
        }
        .foregroundStyle(.white)
    }

    private var guidancePill: some View {
        Text(model.phase == .preparing ? "Starting camera…" : model.guidance.message)
            .font(.tula(.subheadline, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, Spacing.lg)
            .padding(.vertical, Spacing.sm)
            .background(.ultraThinMaterial, in: Capsule())
            .contentTransition(.opacity)
            .animation(reduceMotion ? nil : AppAnimation.snappy, value: model.guidance)
    }

    private var bottomBar: some View {
        shutter.frame(maxWidth: .infinity)
    }

    private var shutter: some View {
        Button {
            Task { await model.capture() }
        } label: {
            ZStack {
                Circle().stroke(.white.opacity(0.35), lineWidth: Layout.shutterRing)
                Circle()
                    .trim(from: 0, to: model.holdProgress)
                    .stroke(Color.tulaBrandFallback, style: StrokeStyle(lineWidth: Layout.shutterRing, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Circle().fill(.white).padding(Layout.shutterRing + 3)
            }
            .frame(width: Layout.shutter, height: Layout.shutter)
        }
        .buttonStyle(PressableScaleStyle(scale: 0.92))
        .disabled(model.phase != .scanning)
        .opacity(model.phase == .scanning ? 1 : 0.5)
        .accessibilityLabel("Capture receipt")
    }

    // MARK: - No camera

    private func unavailable(title: String, message: String, showsSettings: Bool) -> some View {
        VStack(spacing: Spacing.lg) {
            Image(systemName: "camera.fill")
                .font(.tula(.largeTitle))
                .foregroundStyle(.secondary)
            Text(title).font(.tula(.title3, weight: .semibold))
            Text(message)
                .font(.tula(.subheadline))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if showsSettings, let settings = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { UIApplication.shared.open(settings) }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.tulaBrandFallback)
            }
            Button("Close") { onFinish([]) }
        }
        .foregroundStyle(.white)
        .padding(Spacing.xxxl)
    }

    private enum Layout {
        static let shutter: CGFloat = 76
        static let shutterRing: CGFloat = 4
        static let barButton: CGFloat = 44
        static let outlineWidth: CGFloat = 2
        static let outlineFill = 0.16
        static let outlineFillGain = 0.2
        static let outlineBlend = 0.1
        static let flashOpacity = 0.7
    }
}

// MARK: - Orientation

/// Rotation that makes the back camera's frames upright for the interface
/// orientation the scanner opened in. Tula is portrait-only on iPhone; on
/// iPad the scanner keeps the orientation it was opened in.
enum ScannerOrientation {
    static var currentRotationAngle: CGFloat {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        return rotationAngle(for: scene?.effectiveGeometry.interfaceOrientation ?? .portrait)
    }

    static func rotationAngle(for orientation: UIInterfaceOrientation) -> CGFloat {
        switch orientation {
        case .landscapeRight: 0
        case .landscapeLeft: 180
        case .portraitUpsideDown: 270
        default: 90
        }
    }
}

// MARK: - Preview layer

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    let rotationAngle: CGFloat
    /// Not read by the layer; it changes when the session comes up, which
    /// is when the preview connection first exists and can be rotated.
    let isRunning: Bool

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        // The whole frame, letterboxed: what is detected and captured is
        // exactly what the user sees. Filling the screen would hide the
        // sides of a 4:3 frame while detection still ran on them.
        view.previewLayer.videoGravity = .resizeAspect
        view.rotationAngle = rotationAngle
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        view.applyRotation()
    }

    final class PreviewView: UIView {
        var rotationAngle: CGFloat = 90

        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        // The layer class is fixed by `layerClass` above.
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }

        override func layoutSubviews() {
            super.layoutSubviews()
            applyRotation()
        }

        func applyRotation() {
            guard let connection = previewLayer.connection,
                  connection.isVideoRotationAngleSupported(rotationAngle) else { return }
            connection.videoRotationAngle = rotationAngle
        }
    }
}

// MARK: - Outline shape

/// A four-cornered path whose corners animate individually.
struct QuadShape: Shape {
    var topLeft: CGPoint
    var topRight: CGPoint
    var bottomRight: CGPoint
    var bottomLeft: CGPoint

    /// - Parameter points: Clockwise from top-left, in the shape's own
    ///   coordinate space. Anything but four points draws nothing.
    init(points: [CGPoint]) {
        let corners = points.count == 4 ? points : Array(repeating: .zero, count: 4)
        topLeft = corners[0]
        topRight = corners[1]
        bottomRight = corners[2]
        bottomLeft = corners[3]
    }

    typealias Side = AnimatablePair<CGPoint.AnimatableData, CGPoint.AnimatableData>

    var animatableData: AnimatablePair<Side, Side> {
        get {
            AnimatablePair(
                Side(topLeft.animatableData, topRight.animatableData),
                Side(bottomRight.animatableData, bottomLeft.animatableData)
            )
        }
        set {
            topLeft.animatableData = newValue.first.first
            topRight.animatableData = newValue.first.second
            bottomRight.animatableData = newValue.second.first
            bottomLeft.animatableData = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: topLeft)
            path.addLine(to: topRight)
            path.addLine(to: bottomRight)
            path.addLine(to: bottomLeft)
            path.closeSubpath()
        }
    }
}
