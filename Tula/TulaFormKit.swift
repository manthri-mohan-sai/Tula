//
//  TulaFormKit.swift
//  Tula
//
//  The pieces sheet forms are built from: a hero, cards of labelled rows,
//  a segmented choice, a stepper and chips. Renewals, Money back and Deliveries use
//  them so spacing, type, haptics and motion stay the same across forms.
//

import SwiftUI

// MARK: - Hero

/// What the form is about, at the top: a tinted icon tile, the name in the
/// display serif and one line that follows the fields as they change.
struct TulaFormHero: View {
    let icon: String
    var tint: Color = .tulaBrandFallback
    let title: String
    var placeholder: String = ""
    var subtitle: String? = nil
    /// A count or amount: set in Manrope with even-width digits, which roll as the value changes.
    var numericTitle = false
    @ScaledMetric(relativeTo: .title) private var tile: CGFloat = 64

    var body: some View {
        VStack(spacing: Spacing.sm) {
            Image(systemName: icon)
                .font(.system(size: tile * 0.44, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: tile, height: tile)
                .background(RoundedRectangle(cornerRadius: tile * 0.28, style: .continuous).fill(tint.opacity(0.16)))
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
            Text(title.isEmpty ? placeholder : title)
                .font(numericTitle ? .tula(.title, weight: .bold).monospacedDigit() : .tulaDisplay(size: 30, relativeTo: .title))
                .contentTransition(numericTitle ? .numericText() : .identity)
                .foregroundStyle(title.isEmpty ? Color.secondary : Color.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            if let subtitle {
                Text(subtitle)
                    .font(.tula(.subheadline, weight: .medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .contentTransition(.numericText())
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Cards and rows

/// A card of rows. Put a `TulaFormDivider` between rows.
struct TulaFormCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity)
            .background(Color.tulaCardSurface)
            .clipShape(RoundedRectangle(cornerRadius: CornerRadius.medium, style: .continuous))
    }
}

/// Starts under the row's label, past its icon.
struct TulaFormDivider: View {
    var body: some View {
        Divider().padding(.leading, Spacing.lg + 22 + Spacing.md)
    }
}

/// Icon, label, and the value or control on the trailing side.
struct TulaFormRow<Trailing: View>: View {
    let icon: String
    let label: String
    var tint: Color = .tulaBrandFallback
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: Spacing.md) {
            Image(systemName: icon)
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(label)
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(.primary)
                .fixedSize()
            trailing
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, Spacing.lg)
        .frame(minHeight: 50)
    }
}

/// A labelled text field: the label stays visible once something is typed.
struct TulaFormTextRow: View {
    let icon: String
    let label: String
    let placeholder: String
    @Binding var text: String
    var limit: Int = TextLimits.name
    var capitalization: TextInputAutocapitalization = .sentences

    var body: some View {
        TulaFormRow(icon: icon, label: label) {
            TextField(placeholder, text: $text)
                .font(.tula(.subheadline, weight: .medium))
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(capitalization)
                .limitText($text, to: limit)
                .frame(minHeight: 44)
        }
    }
}

/// The current value of a `Menu` row, with the up-down chevron.
struct TulaMenuValue: View {
    let text: String

    var body: some View {
        HStack(spacing: Spacing.xs) {
            Text(text)
                .font(.tula(.subheadline, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.tula(.caption2, weight: .semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// Small rounded label for a date or a count inside a row.
struct TulaFormCapsule: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.tula(.caption, weight: .semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color(.tertiarySystemFill)))
    }
}

/// A value in its own colour that can be changed with a tap: a category, an account, a day.
struct TulaPill: View {
    let icon: String
    var text: String? = nil
    let tint: Color
    var opensMenu = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.tula(.caption2, weight: .semibold))
            if let text { Text(text).font(.tula(.caption, weight: .semibold)).lineLimit(1) }
            if opensMenu {
                Image(systemName: "chevron.down")
                    .font(.tula(.caption2, weight: .bold))
                    .opacity(0.6)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(tint.legibleInk())
        .padding(.horizontal, 10)
        .frame(minHeight: 30)
        .background(Capsule().fill(tint.opacity(0.15)))
        // 44 pt to tap, without the pill looking that tall.
        .contentShape(Rectangle().inset(by: -7))
    }
}

/// Why Save is off, or what a setting means.
struct TulaFormHint: View {
    let text: String
    var icon: String = "info.circle"
    var color: Color = .secondary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.sm) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(text)
        }
        .font(.tula(.footnote))
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Spacing.xs)
    }
}

// MARK: - Choices

/// Equal-width segments with a sliding selection. `selection` may be nil
/// when none of the options applies (a custom value).
struct TulaSegmented<Value: Hashable>: View {
    let options: [Value]
    let selection: Value?
    let label: (Value) -> String
    let onSelect: (Value) -> Void
    /// Kept for call sites; the system segmented control shows text only.
    var icon: (Value) -> String? = { _ in nil }

    /// The system segmented control: Liquid Glass with press-and-slide on iOS 26, the standard control before.
    /// Its font is Tula's, set once in `TulaType.applyAppearance()`.
    var body: some View {
        Picker("", selection: Binding(
            get: { selection ?? options.first },
            set: { value in
                guard let value, value != selection else { return }
                Haptics.selection()
                withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { onSelect(value) }
            }
        )) {
            ForEach(options, id: \.self) { option in
                Text(label(option)).tag(Optional(option))
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

/// Steps through values that come in order, such as months: a round chevron
/// on each side of a title and a note. The row keeps its height, and the
/// label slides the way you step.
struct TulaFormStepper: View {
    let title: String
    let note: String
    let canStepBack: Bool
    let canStepForward: Bool
    let backLabel: String
    let forwardLabel: String
    /// -1 for the value before, 1 for the one after.
    let onStep: (Int) -> Void
    /// Set when tapping the title does something, such as opening exact entry.
    var onTapTitle: (() -> Void)? = nil
    @State private var direction = -1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 56

    var body: some View {
        HStack(spacing: Spacing.sm) {
            chevron("chevron.left", label: backLabel, enabled: canStepBack, step: -1)
            ZStack {
                VStack(spacing: 2) {
                    Text(title)
                        .font(.tula(.subheadline, weight: .bold))
                        .foregroundStyle(.primary)
                    Text(note)
                        .font(.tula(.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .id(title)
                .transition(labelTransition)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { onTapTitle?() }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(onTapTitle == nil ? [] : .isButton)
            chevron("chevron.right", label: forwardLabel, enabled: canStepForward, step: 1)
        }
        .padding(.horizontal, Spacing.sm)
        .frame(height: height)
        .contentShape(Rectangle())
        // Swipe left for later, right for earlier, as on Stats. Simultaneous so the form still scrolls.
        .simultaneousGesture(
            DragGesture(minimumDistance: 40)
                .onEnded { value in
                    let h = value.translation.width
                    guard abs(h) > abs(value.translation.height) * 1.5 else { return }
                    let delta = h < 0 ? 1 : -1
                    guard delta > 0 ? canStepForward : canStepBack else { return }
                    step(delta)
                }
        )
    }

    private var labelTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let forward = direction > 0
        return .asymmetric(
            insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)
        )
    }

    private func chevron(_ symbol: String, label: String, enabled: Bool, step delta: Int) -> some View {
        Button {
            step(delta)
        } label: {
            // Bare chevrons, as on Stats, inside a 44 pt tap target.
            Image(systemName: symbol)
                .font(.tula(.subheadline, weight: .semibold))
                .foregroundStyle(enabled ? Color.primary : Color(uiColor: .tertiaryLabel))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableScaleStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
        .accessibilityValue(title)
    }

    private func step(_ delta: Int) {
        Haptics.selection()
        guard delta != direction else { return move(delta) }
        // The outgoing label slides out with the transition it was last drawn with,
        // so a change of direction has to be drawn before the label is swapped.
        direction = delta
        Task { move(delta) }
    }

    private func move(_ delta: Int) {
        withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { onStep(delta) }
    }
}

/// A capsule choice: outlined, tinted when selected.
struct TulaChoiceChip: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.selection()
            withAnimation(AppAnimation.adaptive(AppAnimation.snappy)) { action() }
        } label: {
            Text(title)
                .font(.tula(.footnote, weight: .bold))
                .lineLimit(1)
                .foregroundStyle(.primary)
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .background(Capsule().fill(selected ? Color.tulaBrandFallback.opacity(0.16) : Color.clear))
                .overlay(Capsule().strokeBorder(selected ? Color.tulaBrandFallback : Color(.separator), lineWidth: 1.5))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
