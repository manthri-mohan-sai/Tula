import SwiftUI

/// Tula's mark: two saffron blocks stacked into an S, the lower one tucked
/// under the upper. Drawn from the app icon's source outlines (Dec 2026), so it stays sharp
/// at any size. `.mono` is for watermarks and small tinted spots, where the
/// gradients and the fold would turn to mush.
struct TulaMark: View {
    enum Style {
        case color
        case mono(Color)
        /// One colour with the fold at 70%, for small tiles (the Settings Replay Onboarding row).
        case glyph(Color)
    }

    var style: Style = .color

    /// Width over height of the mark's outline.
    static let aspectRatio: CGFloat = 571.46 / 500

    var body: some View {
        ZStack {
            switch style {
            case .color:
                TulaMarkPiece(part: .fold)
                TulaMarkSoftFold()
                TulaMarkPiece(part: .lower)
                TulaMarkPiece(part: .upper)
            case .mono(let color):
                TulaMarkPart.lower.fill(color)
                TulaMarkPart.upper.fill(color)
            case .glyph(let color):
                TulaMarkPart.fold.fill(color.opacity(0.7))
                TulaMarkPart.lower.fill(color)
                TulaMarkPart.upper.fill(color)
            }
        }
        .aspectRatio(Self.aspectRatio, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tula")
    }
}

/// One coloured piece of the mark, filling the mark's whole frame so pieces
/// can be stacked or animated separately and still line up.
struct TulaMarkPiece: View {
    let part: TulaMarkPart

    var body: some View {
        part.fill(gradient)
    }

    private var gradient: LinearGradient {
        switch part {
        case .upper:
            LinearGradient(stops: [
                .init(color: Color(hex: "FFC232"), location: 0),
                .init(color: Color(hex: "FF9A1F"), location: 0.45),
                .init(color: Color(hex: "FF6A0E"), location: 1),
            ], startPoint: UnitPoint(x: 0.097, y: 0.061), endPoint: UnitPoint(x: 0.613, y: 0.693))
        case .lower:
            LinearGradient(stops: [
                .init(color: Color(hex: "FF6A0C"), location: 0),
                .init(color: Color(hex: "F44A15"), location: 0.5),
                .init(color: Color(hex: "D9301A"), location: 1),
            ], startPoint: UnitPoint(x: 0.215, y: 0.971), endPoint: UnitPoint(x: 0.607, y: 0.316))
        case .fold:
            // The strip of the lower block that sits in the upper one's shadow.
            LinearGradient(stops: [
                .init(color: Color(hex: "4A0E03"), location: 0),
                .init(color: Color(hex: "A9300B"), location: 0.6),
                .init(color: Color(hex: "F0621A"), location: 1),
            ], startPoint: UnitPoint(x: 0.304, y: 0.326), endPoint: UnitPoint(x: 0.304, y: 0.628))
        }
    }
}

/// The fold's finish, drawn over the fold, matching the app icon:
/// - a blurred copy of the fold, kept inside its own outline, so the inside
///   softens while the ends stay crisp against the blocks;
/// - a soft shadow cast by the lower block's top edge onto the fold, so the
///   fold's warm bottom doesn't melt into the lower block.
/// Sizes scale with the mark, so it looks the same at every size.
struct TulaMarkSoftFold: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack {
                TulaMarkPiece(part: .fold)
                    .blur(radius: w * 0.01)
                TulaMarkPart.lower
                    .fill(Color(hex: "3A0A02").opacity(0.5))
                    .offset(x: -w * 0.007, y: -w * 0.009)
                    .blur(radius: w * 0.005)
            }
            .clipShape(TulaMarkPart.fold)
        }
    }
}

/// The mark's outlines, in a frame of `TulaMark.aspectRatio`.
enum TulaMarkPart: Shape {
    case upper, lower, fold

    func path(in rect: CGRect) -> Path {
        var path = Path()
        switch self {
        case .upper:
            path.move(to: p(rect, 0.0493, 0.6074))
            path.addCurve(to: p(rect, 0.0091, 0.5472), control1: p(rect, 0.0023, 0.6074), control2: p(rect, -0.0111, 0.5873))
            path.addLine(to: p(rect, 0.1806, 0.2286))
            path.addCurve(to: p(rect, 0.4936, 0.0000), control1: p(rect, 0.2716, 0.0462), control2: p(rect, 0.3522, 0.0000))
            path.addLine(to: p(rect, 0.9337, 0.0000))
            path.addCurve(to: p(rect, 0.9621, 0.0508), control1: p(rect, 0.9687, 0.0000), control2: p(rect, 0.9782, 0.0169))
            path.addLine(to: p(rect, 0.8510, 0.3072))
            path.addCurve(to: p(rect, 0.7864, 0.3510), control1: p(rect, 0.8376, 0.3364), control2: p(rect, 0.8160, 0.3510))
            path.addLine(to: p(rect, 0.5542, 0.3510))
            path.addCurve(to: p(rect, 0.2312, 0.6074), control1: p(rect, 0.4028, 0.3510), control2: p(rect, 0.3825, 0.6074))
            path.addLine(to: p(rect, 0.0493, 0.6074))
            path.closeSubpath()
        case .lower:
            path.move(to: p(rect, 0.1066, 1.0000))
            path.addCurve(to: p(rect, 0.0863, 0.9538), control1: p(rect, 0.0742, 1.0000), control2: p(rect, 0.0675, 0.9846))
            path.addLine(to: p(rect, 0.1974, 0.7230))
            path.addCurve(to: p(rect, 0.2681, 0.6696), control1: p(rect, 0.2135, 0.6874), control2: p(rect, 0.2370, 0.6696))
            path.addLine(to: p(rect, 0.3690, 0.6696))
            path.addCurve(to: p(rect, 0.7325, 0.4112), control1: p(rect, 0.5507, 0.6696), control2: p(rect, 0.5708, 0.4112))
            path.addLine(to: p(rect, 0.9607, 0.4112))
            path.addCurve(to: p(rect, 0.9908, 0.4734), control1: p(rect, 0.9997, 0.4112), control2: p(rect, 1.0097, 0.4319))
            path.addLine(to: p(rect, 0.8333, 0.7738))
            path.addCurve(to: p(rect, 0.5507, 1.0000), control1: p(rect, 0.7628, 0.9122), control2: p(rect, 0.7082, 1.0000))
            path.addLine(to: p(rect, 0.1066, 1.0000))
            path.closeSubpath()
        case .fold:
            path.move(to: p(rect, 0.3501, 0.4423))
            path.addCurve(to: p(rect, 0.5534, 0.3352), control1: p(rect, 0.4828, 0.4423), control2: p(rect, 0.4207, 0.3352))
            path.addLine(to: p(rect, 0.8763, 0.0820))
            path.addCurve(to: p(rect, 0.7545, 0.4423), control1: p(rect, 0.9045, 0.0911), control2: p(rect, 0.7760, 0.3925))
            path.addLine(to: p(rect, 0.7270, 0.4423))
            path.addLine(to: p(rect, 0.6996, 0.4423))
            path.addCurve(to: p(rect, 0.3663, 0.7054), control1: p(rect, 0.5578, 0.4423), control2: p(rect, 0.5255, 0.7054))
            path.addLine(to: p(rect, 0.1377, 0.9480))
            path.addCurve(to: p(rect, 0.3501, 0.4423), control1: p(rect, 0.1188, 0.9378), control2: p(rect, 0.3572, 0.4716))
            path.closeSubpath()
            // A copy nudged up closes the hairline under the upper block.
            path.move(to: p(rect, 0.3501, 0.4303))
            path.addCurve(to: p(rect, 0.5534, 0.3232), control1: p(rect, 0.4828, 0.4303), control2: p(rect, 0.4207, 0.3232))
            path.addLine(to: p(rect, 0.8763, 0.0700))
            path.addCurve(to: p(rect, 0.7545, 0.4303), control1: p(rect, 0.9045, 0.0791), control2: p(rect, 0.7760, 0.3805))
            path.addLine(to: p(rect, 0.7270, 0.4303))
            path.addLine(to: p(rect, 0.6996, 0.4303))
            path.addCurve(to: p(rect, 0.3663, 0.6934), control1: p(rect, 0.5578, 0.4303), control2: p(rect, 0.5255, 0.6934))
            path.addLine(to: p(rect, 0.1377, 0.9360))
            path.addCurve(to: p(rect, 0.3501, 0.4303), control1: p(rect, 0.1188, 0.9258), control2: p(rect, 0.3572, 0.4596))
            path.closeSubpath()
        }
        return path
    }

    private func p(_ rect: CGRect, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
    }
}

#Preview {
    VStack(spacing: 32) {
        TulaMark().frame(width: 160)
        TulaMark(style: .mono(.secondary)).frame(width: 60)
    }
    .padding()
}
