import SwiftUI

/// A segmented control whose segments carry their own totals. The figures stay where they are;
/// picking one moves only the highlight and whatever the caller shows below.
struct FigureTabs<Value: Hashable>: View {
    struct Item: Identifiable {
        let id: Value
        let title: String
        let value: String
    }

    let items: [Item]
    @Binding var selection: Value

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static var thumbColor: Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemGray2 : .white })
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                tab(item)
            }
        }
        .background { thumb }
        .padding(3)
        .background(Color(uiColor: .tertiarySystemFill),
                    in: RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
    }

    /// One shape that slides. Drawing it inside the selected tab would fade it out of one and into
    /// the other, which flickers. The animation stays on the thumb: animating the change itself
    /// would also animate the caller's whole list as it swaps.
    private var thumb: some View {
        GeometryReader { proxy in
            let width = proxy.size.width / CGFloat(max(items.count, 1))
            let index = items.firstIndex { $0.id == selection } ?? 0
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Self.thumbColor)
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                .frame(width: width)
                .offset(x: width * CGFloat(index))
                .animation(reduceMotion ? nil : AppAnimation.snappy, value: index)
        }
    }

    private func tab(_ item: Item) -> some View {
        let isSelected = item.id == selection
        return Button {
            guard !isSelected else { return }
            Haptics.selection()
            selection = item.id
        } label: {
            VStack(spacing: 2) {
                Text(item.title)
                    .font(.tula(.caption, weight: .semibold))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                Text(item.value)
                    .font(.tula(.body, weight: .bold))
                    .monospacedDigit()
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, Spacing.xs)
            .frame(maxWidth: .infinity, minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }
}

/// Colour fading down from the top of a screen, as on Accounts.
struct TopTint: View {
    let color: Color

    var body: some View {
        ZStack {
            Color.tulaBackground
            VStack(spacing: 0) {
                LinearGradient(colors: [color.opacity(0.25), color.opacity(0.08), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 420)
                Spacer(minLength: 0)
            }
        }
        .ignoresSafeArea()
    }
}

/// Round button with its name underneath.
struct CircleActionLabel: View {
    let title: String
    let icon: String
    let color: Color

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(Circle().fill(color.opacity(0.85)))
            Text(title)
                .font(.tula(.caption, weight: .medium))
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}
