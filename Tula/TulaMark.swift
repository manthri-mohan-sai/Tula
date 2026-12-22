import SwiftUI

/// Tula's mark: two saffron blocks stacked into an S, the lower one tucked
/// under the upper. Drawn from the logo's source outlines, so it stays sharp
/// at any size. `.mono` is for watermarks and small tinted spots, where the
/// gradients and the fold would turn to mush.
struct TulaMark: View {
    enum Style {
        case color
        case mono(Color)
    }

    var style: Style = .color

    /// Width over height of the mark's outline.
    static let aspectRatio: CGFloat = 520 / 433

    var body: some View {
        ZStack {
            switch style {
            case .color:
                TulaMarkPiece(part: .fold)
                TulaMarkPiece(part: .lower)
                TulaMarkPiece(part: .upper)
            case .mono(let color):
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
            ], startPoint: UnitPoint(x: 0.115, y: 0.035), endPoint: UnitPoint(x: 0.942, y: 0.427))
        case .lower:
            LinearGradient(stops: [
                .init(color: Color(hex: "FF6A0C"), location: 0),
                .init(color: Color(hex: "F44A15"), location: 0.5),
                .init(color: Color(hex: "D9301A"), location: 1),
            ], startPoint: UnitPoint(x: 0.154, y: 0.935), endPoint: UnitPoint(x: 0.962, y: 0.450))
        case .fold:
            // The strip of the lower block that sits in the upper one's shadow.
            LinearGradient(stops: [
                .init(color: Color(hex: "4A0E03"), location: 0),
                .init(color: Color(hex: "A9300B"), location: 0.55),
                .init(color: Color(hex: "F0621A"), location: 1),
            ], startPoint: UnitPoint(x: 0.500, y: 0.393), endPoint: UnitPoint(x: 0.577, y: 0.635))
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
            path.move(to: p(rect, 0.0769, 0.6074))
            path.addQuadCurve(to: p(rect, 0.0385, 0.5473), control: p(rect, 0.0096, 0.6074))
            path.addLine(to: p(rect, 0.2019, 0.2286))
            path.addCurve(to: p(rect, 0.5000, 0.0000), control1: p(rect, 0.2885, 0.0462), control2: p(rect, 0.3654, 0.0000))
            path.addLine(to: p(rect, 0.9192, 0.0000))
            path.addQuadCurve(to: p(rect, 0.9462, 0.0508), control: p(rect, 0.9692, 0.0000))
            path.addLine(to: p(rect, 0.8404, 0.3072))
            path.addQuadCurve(to: p(rect, 0.7788, 0.3510), control: p(rect, 0.8212, 0.3510))
            path.addLine(to: p(rect, 0.5577, 0.3510))
            path.addCurve(to: p(rect, 0.2500, 0.6074), control1: p(rect, 0.4135, 0.3510), control2: p(rect, 0.3942, 0.6074))
            path.closeSubpath()
        case .lower:
            path.move(to: p(rect, 0.1346, 1.0000))
            path.addQuadCurve(to: p(rect, 0.1154, 0.9538), control: p(rect, 0.0885, 1.0000))
            path.addLine(to: p(rect, 0.2212, 0.7229))
            path.addQuadCurve(to: p(rect, 0.2885, 0.6697), control: p(rect, 0.2442, 0.6697))
            path.addLine(to: p(rect, 0.3846, 0.6697))
            path.addCurve(to: p(rect, 0.7308, 0.4111), control1: p(rect, 0.5577, 0.6697), control2: p(rect, 0.5769, 0.4111))
            path.addLine(to: p(rect, 0.9481, 0.4111))
            path.addQuadCurve(to: p(rect, 0.9769, 0.4734), control: p(rect, 1.0038, 0.4111))
            path.addLine(to: p(rect, 0.8269, 0.7737))
            path.addCurve(to: p(rect, 0.5577, 1.0000), control1: p(rect, 0.7596, 0.9122), control2: p(rect, 0.7077, 1.0000))
            path.closeSubpath()
        case .fold:
            path.move(to: p(rect, 0.2500, 0.6074))
            path.addCurve(to: p(rect, 0.5577, 0.3510), control1: p(rect, 0.3942, 0.6074), control2: p(rect, 0.4135, 0.3510))
            path.addLine(to: p(rect, 0.8115, 0.3510))
            path.addQuadCurve(to: p(rect, 0.7615, 0.4111), control: p(rect, 0.8000, 0.3949))
            path.addLine(to: p(rect, 0.7308, 0.4111))
            path.addCurve(to: p(rect, 0.3846, 0.6697), control1: p(rect, 0.5769, 0.4111), control2: p(rect, 0.5577, 0.6697))
            path.addLine(to: p(rect, 0.2923, 0.6697))
            path.addQuadCurve(to: p(rect, 0.2500, 0.6074), control: p(rect, 0.2615, 0.6536))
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
