//
//  ReceiptScanReviewView.swift
//  Tula
//
//  What the scanner shows after a capture: the flattened page, with crop
//  adjustment, filters and retake.
//

import SwiftUI
import UIKit

struct ReceiptScanReviewView: View {
    let page: ReceiptScannerModel.Page
    /// New crop and/or filter for this page; nil leaves that part as it is.
    let onUpdate: (DocumentQuad?, ReceiptScanFilter?) -> Void
    let onRetake: () -> Void
    let onRotate: () -> Void
    let onDone: () -> Void

    /// Non-nil while the user is dragging corners; applied on "Apply".
    @State private var cropDraft: DocumentQuad?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: Spacing.lg) {
            header
            pageArea
            if cropDraft == nil {
                filterStrip
                actions
            } else {
                cropActions
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.lg)
        .foregroundStyle(.white)
        .animation(reduceMotion ? nil : AppAnimation.gentle, value: cropDraft == nil)
    }

    private var header: some View {
        HStack {
            Button("Retake", action: onRetake)
            Spacer()
            Button {
                Haptics.tap()
                onRotate()
            } label: {
                Image(systemName: "rotate.right")
                    .font(.tula(.body, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .disabled(cropDraft != nil)
            .opacity(cropDraft == nil ? 1 : 0)
            .accessibilityLabel("Rotate")
        }
        .overlay {
            Text("Receipt")
                .font(.tula(.headline))
        }
        .font(.tula(.body, weight: .medium))
    }

    @ViewBuilder
    private var pageArea: some View {
        if let draft = cropDraft {
            QuadEditor(photo: page.photo, quad: Binding(get: { draft }, set: { cropDraft = $0 }))
                .transition(.opacity)
        } else {
            Image(uiImage: page.scan)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: CornerRadius.small))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.opacity)
                .accessibilityLabel("Scanned receipt")
        }
    }

    private var filterStrip: some View {
        HStack(spacing: Spacing.sm) {
            ForEach(ReceiptScanFilter.allCases) { filter in
                let isSelected = filter == page.filter
                Button {
                    Haptics.selection()
                    onUpdate(nil, filter)
                } label: {
                    Text(filter.title)
                        .font(.tula(.footnote, weight: .semibold))
                        .padding(.horizontal, Spacing.md)
                        .padding(.vertical, Spacing.sm)
                        .foregroundStyle(isSelected ? Color.onBrand : .white)
                        .background(isSelected ? AnyShapeStyle(Color.tulaBrandFallback) : AnyShapeStyle(.ultraThinMaterial), in: Capsule())
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var actions: some View {
        HStack(spacing: Spacing.md) {
            secondaryButton("Adjust crop", systemImage: "crop") {
                cropDraft = page.quad
            }
            primaryButton("Use receipt", action: onDone)
        }
    }

    private var cropActions: some View {
        HStack(spacing: Spacing.md) {
            secondaryButton("Cancel", systemImage: "xmark") {
                cropDraft = nil
            }
            primaryButton("Apply crop") {
                if let cropDraft { onUpdate(cropDraft, nil) }
                cropDraft = nil
                Haptics.tap()
            }
        }
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.tula(.body, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: Layout.buttonHeight)
                .foregroundStyle(Color.onBrand)
                .background(Color.tulaBrandFallback, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
        }
        .buttonStyle(PressableScaleStyle())
    }

    private func secondaryButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.tula(.subheadline, weight: .semibold))
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: Layout.buttonHeight)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: CornerRadius.medium))
        }
        .buttonStyle(PressableScaleStyle())
    }

    private enum Layout {
        static let buttonHeight: CGFloat = 50
    }
}

// MARK: - Crop editor

/// The original photo with four draggable corners. A drag that would fold
/// the outline over itself is ignored, so the crop can always be flattened.
private struct QuadEditor: View {
    let photo: UIImage
    @Binding var quad: DocumentQuad

    var body: some View {
        GeometryReader { proxy in
            let mapping = ContentMapping(contentSize: photo.size, containerSize: proxy.size, mode: .fit)
            let points = mapping.containerPoints(for: quad)
            ZStack {
                Image(uiImage: photo)
                    .resizable()
                    .frame(width: mapping.contentRect.width, height: mapping.contentRect.height)
                    .position(x: mapping.contentRect.midX, y: mapping.contentRect.midY)
                dimming(around: points, in: mapping.contentRect)
                QuadShape(points: points)
                    .stroke(Color.tulaBrandFallback, style: StrokeStyle(lineWidth: Layout.outlineWidth, lineJoin: .round))
                ForEach(Array(DocumentQuad.Corner.allCases.enumerated()), id: \.offset) { index, corner in
                    handle(for: corner, mapping: mapping)
                        .position(points[index])
                }
            }
            .coordinateSpace(name: Layout.space)
        }
        // Room for the handles of a page that reaches the photo's edge.
        .padding(Layout.handle / 2)
    }

    private func dimming(around points: [CGPoint], in rect: CGRect) -> some View {
        Path { path in
            path.addRect(rect)
            path.addLines(points)
            path.closeSubpath()
        }
        .fill(.black.opacity(Layout.dimming), style: FillStyle(eoFill: true))
        .allowsHitTesting(false)
    }

    private func handle(for corner: DocumentQuad.Corner, mapping: ContentMapping) -> some View {
        Circle()
            .fill(.white)
            .overlay(Circle().stroke(Color.tulaBrandFallback, lineWidth: Layout.outlineWidth))
            .frame(width: Layout.handle, height: Layout.handle)
            // Bigger than it looks: a fingertip covers the dot.
            .padding(Layout.handleTouchPadding)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Layout.space))
                    .onChanged { value in
                        move(corner, to: mapping.normalizedPoint(for: value.location))
                    }
                    .onEnded { _ in Haptics.selection() }
            )
            .accessibilityLabel(accessibilityName(for: corner))
    }

    private func move(_ corner: DocumentQuad.Corner, to point: CGPoint) {
        var candidate = quad
        candidate[corner] = point
        guard candidate.isConvex else { return }
        quad = candidate
    }

    private func accessibilityName(for corner: DocumentQuad.Corner) -> String {
        switch corner {
        case .topLeft: "Top left corner"
        case .topRight: "Top right corner"
        case .bottomRight: "Bottom right corner"
        case .bottomLeft: "Bottom left corner"
        }
    }

    private enum Layout {
        static let space = "receiptCropEditor"
        static let handle: CGFloat = 24
        static let handleTouchPadding: CGFloat = 10
        static let outlineWidth: CGFloat = 2
        static let dimming = 0.55
    }
}
