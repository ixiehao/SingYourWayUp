import AppKit
import SwiftUI

extension Color {
    /// Multiplies the sRGB channels to build a hover or pressed step from a
    /// fill colour, so stateful buttons do not need a second palette entry.
    func scaled(_ factor: CGFloat) -> Color {
        guard let color = NSColor(self).usingColorSpace(.sRGB) else { return self }
        return Color(red: Double(color.redComponent * factor),
                     green: Double(color.greenComponent * factor),
                     blue: Double(color.blueComponent * factor),
                     opacity: Double(color.alphaComponent))
    }
}

enum PhraseControl {
    static let height: CGFloat = 34
    static let smallHeight: CGFloat = 28
    static let smallFontSize: CGFloat = 12
    static let spacing: CGFloat = 8
    static let icon: CGFloat = 16
    static let chevron: CGFloat = 14
    static let inset: CGFloat = 12
    static let valueWidth: CGFloat = 120
    static let settingWidth: CGFloat = 168
    static let calibrationWidth: CGFloat = 224
    static let font = Font.system(size: 13, weight: .medium)
}

enum PracticePanel {
    static let width: CGFloat = 300
    static let inset: CGFloat = 14
    static let contentWidth = width - inset * 2
    /// Two-column grid cell. The console deck and every option row below it use
    /// this one width so their edges line up: (272 − 8) / 2 = 132.
    static let half = (contentWidth - PhraseControl.spacing) / 2
    /// Corner radius for in-panel notice cards; sits between the 8 pt controls
    /// and the 12 pt panel shell.
    static let noticeRadius: CGFloat = 10
    /// Radius of the panel shell and the lyric card, which sit side by side.
    static let cardRadius: CGFloat = 12

    /// Column widths that add up to the 272 pt content width without half
    /// pixels: 85 + 8 + 179 for the settings grid, 3 × 85 + 2 × 8 = 271 for the
    /// calibration triple. The old formula produced 85.33 / 178.67.
    static func columns(_ count: Int) -> CGFloat {
        switch count {
        case 1: return 85
        case 2: return contentWidth - 85 - PhraseControl.spacing
        default: return contentWidth
        }
    }
}

/// 28 pt section row that discloses a block in place: 11 pt semibold label,
/// hairline, chevron. The old outlined 34 pt button read like an input field
/// next to the section headers it had to sit beside.
struct PhraseDisclosureRow: View {
    let title: LocalizedStringKey
    let expanded: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Rectangle()
                    .fill(.primary.opacity(0.08))
                    .frame(height: 1)
                    .accessibilityHidden(true)
                Tabler(name: "chevron-down", size: 12)
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
            }
            .frame(height: PhraseControl.smallHeight)
            .frame(maxWidth: .infinity)
            .background(.primary.opacity(hovered ? 0.03 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: expanded)
        .accessibilityValue(expanded ? Text("已展开") : Text("已收起"))
    }
}

/// 28 pt quiet glyph button: no plate until hover, ink steps down to the
/// disabled tier instead of fading the whole button. Used for the "locate
/// current line" affordance so it stops reading like a fourth size button.
struct PhraseIconButton: View {
    let title: LocalizedStringKey
    let icon: String
    var size: CGFloat = 28
    var iconSize: CGFloat = 16
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Tabler(name: icon, size: iconSize)
                .foregroundStyle(ink)
                .frame(width: size, height: size)
                .background(.primary.opacity(hovered && enabled ? (scheme == .dark ? 0.05 : 0.03) : 0),
                            in: RoundedRectangle(cornerRadius: 6))
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }

    private var ink: Color {
        guard enabled else { return .primary.opacity(scheme == .dark ? 0.28 : 0.26) }
        return .primary.opacity(scheme == .dark ? 0.82 : 0.76)
    }
}

/// Quiet text action. Neutral by default (secondary ink that darkens and
/// underlines on hover) so blue stays reserved for the playhead; pass `color`
/// only for actions that genuinely belong to a tinted track such as the
/// playhead or the current phrase.
struct PhraseTextLink: View {
    let title: LocalizedStringKey
    var color: Color?
    var compact = false
    /// Footer links inside a column: 24 pt tall with 4 pt of side inset so the
    /// hit area still reaches the column edge without pushing the label.
    var dense = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: compact ? 11 : PhraseControl.smallFontSize, weight: .medium))
                .foregroundStyle(enabled ? (color ?? (hovered ? Color.primary : Color.secondary)) : Color.secondary)
                .underline(color == nil && hovered && enabled)
                .lineLimit(1)
                .minimumScaleFactor(compact ? 0.8 : 0.86)
                .padding(.horizontal, dense ? 4 : 0)
                .padding(.trailing, compact ? 0 : (dense ? 4 : 8))
                .frame(minHeight: dense ? 24 : PhraseControl.smallHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

struct PracticeButtonStyle: ButtonStyle {
    var highlight: Color?
    var prominent = false
    /// Fill used when `prominent`. Defaults to `highlight`; pass a deeper value
    /// when the tint was lightened for dark mode and would leave white label
    /// text below 4.5:1.
    var solid: Color?
    var symbolOnly = false
    var compact = false
    var quiet = false
    var small = false
    /// Active toggles keep the neutral plate and take the tint on the border
    /// and label only, so a switch never competes with the primary button.
    var outline = false
    /// Filter / selection chips: accent-tint plate with a tint-stroke border
    /// and tinted label (accent-tint .10/.16, stroke .36/.42).
    var tint = false
    /// Subtle press feedback (e.g. 0.985 on the 62 pt solid button): the
    /// label gives a little under the pointer over 160 ms ease-out, which
    /// reads as a physical key without changing the plate colour.
    var pressScale: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            // Quiet actions sit in toolbars next to each other, so they take the
            // tighter inset: 12 pt of padding made two adjacent quiet labels
            // read as one word.
            .padding(.horizontal, symbolOnly ? 0 : (quiet ? 8 : (compact ? 10 : PhraseControl.inset)))
            .frame(minWidth: symbolOnly ? PhraseControl.height : compact ? 0 : 68)
            .scaleEffect(pressScale.map { configuration.isPressed ? $0 : 1 } ?? 1)
            .animation(.easeOut(duration: 0.16), value: configuration.isPressed)
            .modifier(PhraseControlSurface(highlight: highlight, solid: solid, prominent: prominent, quiet: quiet,
                                           outline: outline, pressed: configuration.isPressed, small: small,
                                           field: false, font: nil, tint: tint))
    }
}

/// Segmented control drawn with the app's own tokens. AppKit's segmented style
/// brought a fourth visual language into a window that already mixes custom
/// buttons, pop-ups and sliders, so the same 28 pt track + thumb is used for the
/// library sort and the phrase / full-song scope.
struct PhraseSegmented<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> LocalizedStringKey
    var accessibilityTitle: LocalizedStringKey?
    var identifier: ((Value) -> String)?
    var width: CGFloat?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var height: CGFloat { PhraseControl.smallHeight }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button { selection = option } label: {
                    Text(label(option))
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.86)
                        .frame(maxWidth: .infinity)
                        .frame(height: height - 4)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(scheme == .dark ? Color.primary.opacity(0.12) : Color.white)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 6)
                                            .strokeBorder(.primary.opacity(0.10))
                                            .allowsHitTesting(false)
                                    }
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .modifier(OptionalAccessibilityIdentifier(value: identifier?(option)))
            }
        }
        .padding(2)
        .frame(width: width)
        .frame(height: height)
        .background(.primary.opacity(scheme == .dark ? 0.07 : 0.06), in: RoundedRectangle(cornerRadius: 8))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selection)
        .accessibilityElement(children: .contain)
        .modifier(OptionalAccessibilityLabel(title: accessibilityTitle))
    }
}

private struct OptionalAccessibilityLabel: ViewModifier {
    let title: LocalizedStringKey?

    func body(content: Content) -> some View {
        if let title { content.accessibilityLabel(title) } else { content }
    }
}

private struct OptionalAccessibilityIdentifier: ViewModifier {
    let value: String?

    func body(content: Content) -> some View {
        if let value { content.accessibilityIdentifier(value) } else { content }
    }
}

private struct PhraseControlSurface: ViewModifier {
    var highlight: Color?
    var solid: Color?
    var prominent = false
    var quiet = false
    var outline = false
    var pressed = false
    var small = false
    /// Text fields share the 8 pt radius but take the sunken fill-1 plate, a
    /// hairline border and a 1.5 pt focus edge instead of a control plate.
    var field = false
    var font: Font?
    var tint = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        let look = appearance()
        content
            .font(font ?? (small ? .system(size: PhraseControl.smallFontSize, weight: .medium) : PhraseControl.font))
            .frame(minHeight: field ? PhraseControl.height : (small ? PhraseControl.smallHeight : PhraseControl.height))
            .foregroundStyle(look.ink)
            .background(look.fill, in: shape)
            .overlay {
                shape.strokeBorder(focused && enabled ? Color.accentColor : look.stroke,
                                   lineWidth: focused && enabled ? (field ? 1.5 : 2) : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .onHover { hovered = $0 }
            .opacity(enabled || prominent || field ? 1 : 0.45)
    }

    private func appearance() -> (fill: Color, stroke: Color, ink: Color) {
        // Neutral plate steps: .05 / .07 / .10 light, .07 / .10 / .13 dark.
        let base = scheme == .dark ? 0.07 : 0.05
        let hoverBase = scheme == .dark ? 0.10 : 0.07
        let pressBase = scheme == .dark ? 0.13 : 0.10
        let neutralStroke = Color.primary.opacity(scheme == .dark ? 0.10 : 0.06)
        let quietFill = hovered && enabled ? 0.08 : 0
        let neutral = Color.primary.opacity(pressed ? pressBase : (quiet ? quietFill : (hovered && enabled ? hoverBase : base)))
        if field {
            // fill-1 plate + hairline: the field reads as a slot, not a button.
            return (Color.primary.opacity(scheme == .dark ? 0.05 : 0.03),
                    Color.primary.opacity(scheme == .dark ? 0.08 : 0.07),
                    Color.primary.opacity(scheme == .dark ? 0.92 : 0.88))
        }
        if !enabled, prominent {
            // A disabled primary action becomes a neutral plate with tertiary
            // ink. Fading the red to pink read as "broken" rather than "off".
            return (Color.primary.opacity(scheme == .dark ? 0.05 : 0.045),
                    Color.primary.opacity(scheme == .dark ? 0.08 : 0.06),
                    Color.primary.opacity(0.35))
        }
        if prominent {
            let baseFill = solid ?? highlight ?? .accentColor
            let fill = pressed ? baseFill.scaled(0.78) : (hovered && enabled ? baseFill.scaled(0.88) : baseFill)
            return (fill, .clear, Color.white)
        }
        if outline, let highlight {
            return (neutral, highlight.opacity(0.42), highlight)
        }
        if tint, let highlight {
            return (highlight.opacity(pressed ? 0.22 : (scheme == .dark ? 0.16 : 0.10)),
                    highlight.opacity(scheme == .dark ? 0.42 : 0.36),
                    highlight)
        }
        if quiet {
            return (neutral, .clear, highlight ?? .primary)
        }
        return (highlight?.opacity(pressed ? 0.25 : 0.13) ?? neutral,
                highlight?.opacity(0.40) ?? neutralStroke,
                highlight ?? .primary)
    }
}

struct PhraseFieldStyle: TextFieldStyle {
    var small = false
    var font: Font?

    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .padding(.horizontal, small ? 10 : PhraseControl.inset)
            .modifier(PhraseControlSurface(prominent: false, quiet: false, outline: false, pressed: false,
                                           small: small, field: true, font: font))
    }
}
