import SingYourWayUpCore
import SwiftUI

/// Matching, low-emphasis actions below the primary practice button.
struct ConsoleActionStyle: ButtonStyle {
    let accent: Color
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .foregroundStyle(enabled ? accent : Color.secondary.opacity(0.55))
            .background(accent.opacity(enabled ? (configuration.isPressed ? 0.16 : (scheme == .dark ? 0.12 : 0.07)) : 0.025),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(accent.opacity(enabled ? (scheme == .dark ? 0.28 : 0.20) : 0.08))
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Key cap shown next to an action ("空格", "⌘↩"). Two recipes: an inline
/// hint inside dark/quiet text rows, and a reversed cap that sits on the red
/// primary button where a normal ink plate would disappear into the fill.
struct PhraseKeycap: View {
    enum Style {
        case inline, onSolid, large
    }

    let text: String
    var style: Style = .inline
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale

    var body: some View {
        Text(verbatim: text == "空格" ? LocalizedStringResource("空格").inLocale(locale) : text)
            .font(.system(size: style == .large ? 11 : 9.5, weight: .semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, style == .large ? 6 : 4)
            .frame(height: style == .large ? 20 : 16)
            .background(style == .onSolid ? Color.white.opacity(0.16) : Color.primary.opacity(scheme == .dark ? 0.05 : 0.03),
                        in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(style == .onSolid ? Color.white.opacity(0.30) : Color.primary.opacity(scheme == .dark ? 0.10 : 0.08),
                                  lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .fixedSize()
            .accessibilityHidden(true)
    }

    private var ink: Color {
        switch style {
        case .inline: return .primary.opacity(scheme == .dark ? 0.52 : 0.46)
        case .onSolid: return .white.opacity(0.80)
        case .large: return .primary.opacity(scheme == .dark ? 0.62 : 0.58)
        }
    }
}

/// One line of the keyboard hint: key cap(s) followed by what they do.
struct PhraseKeyHint: View {
    let keys: [String]
    let title: LocalizedStringKey

    var body: some View {
        HStack(spacing: 3) {
            ForEach(keys, id: \.self) { PhraseKeycap(text: $0) }
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.primary.opacity(0.46))
                .lineLimit(1)
                .fixedSize()
        }
    }
}

/// Counted filter chip: `未过关 5`. Selection uses the tint grammar of the
/// chip's own semantic colour (accent for progress, review for calibration)
/// so a selected chip never looks like the primary button.
struct PhraseFilterChip: View {
    let title: LocalizedStringKey
    let count: Int
    let selected: Bool
    let tint: Color
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                Text(count.formatted())
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(selected ? tint.opacity(0.72) : Color.primary.opacity(0.46))
                    .fixedSize()
            }
            .foregroundStyle(selected ? tint : Color.primary.opacity(scheme == .dark ? 0.64 : 0.62))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(fill, in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(stroke, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .opacity(enabled ? 1 : 0.45)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var fill: Color {
        if selected { return tint.opacity(scheme == .dark ? 0.16 : 0.10) }
        return Color.primary.opacity(hovered ? (scheme == .dark ? 0.10 : 0.07) : (scheme == .dark ? 0.07 : 0.05))
    }

    private var stroke: Color {
        if selected { return tint.opacity(scheme == .dark ? 0.42 : 0.36) }
        return Color.primary.opacity(scheme == .dark ? 0.09 : 0.07)
    }
}

/// The three filters shared by the lyric card and the calibration list:
/// 未过关 / 待校准 / 难句, each carrying its own count.
struct PhraseFilterChipBar: View {
    @Bindable var model: PracticeModel
    let accent: Color
    let reviewColor: Color
    var identifierPrefix = "practice-filter"
    @Environment(\.locale) private var locale

    var body: some View {
        let stats = model.practiceStats
        let needsReview = model.phrases.count { $0.needsBoundaryReview }
        HStack(spacing: 6) {
            if model.tracksPass {
                PhraseFilterChip(title: LocalizedStringKey("未过关"), count: stats.notPassed,
                                 selected: model.practiceFilter == .notPassed, tint: accent) {
                    model.practiceFilter = model.practiceFilter == .notPassed ? .all : .notPassed
                }
                .accessibilityIdentifier("\(identifierPrefix)-unpassed")
                .help("只看还没过关的句子")
            }

            PhraseFilterChip(title: LocalizedStringKey("待校准"), count: needsReview,
                             selected: model.practiceFilter == .needsReview, tint: reviewColor) {
                model.practiceFilter = model.practiceFilter == .needsReview ? .all : .needsReview
            }
            .disabled(needsReview == 0)
            .accessibilityIdentifier("\(identifierPrefix)-review")
            .help("只看句界还没校准的句子")

            PhraseFilterChip(title: LocalizedStringKey("难句"), count: stats.hard,
                             selected: model.practiceFilter == .hard, tint: reviewColor) {
                model.practiceFilter = model.practiceFilter == .hard ? .all : .hard
            }
            .disabled(stats.hard == 0)
            .accessibilityIdentifier("\(identifierPrefix)-hard")
            .help("只看标了难句的句子")
        }
    }
}

/// One option inside a console parameter menu.
struct ConsoleParamOption: Identifiable {
    let id = UUID()
    let label: String
    var selected = false
    var enabled = true
    let action: () -> Void
}

/// 40 pt parameter cell: tiny key label over the value, opening a popover with
/// the choices. The popover replaces the 2×2 option grid so the console keeps
/// one rhythm for "slow" settings while every value stays one click away.
struct ConsoleParamCell: View {
    let title: LocalizedStringKey
    let value: String
    var active = false
    var compact = false
    let accent: Color
    let accessibilityTitle: LocalizedStringResource
    let options: [ConsoleParamOption]
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.locale) private var locale
    @State private var open = false
    @State private var hovered = false

    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 2) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(active ? accent.opacity(0.82) : Color.primary.opacity(0.46))
                        .lineLimit(1)
                    Text(verbatim: value)
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(active ? accent : Color.primary.opacity(scheme == .dark ? 0.92 : 0.88))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
                if !compact {
                    Tabler(name: "chevron-down", size: 8)
                        .foregroundStyle(Color.primary.opacity(0.38))
                }
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: compact ? 36 : 40)
            .background(fill, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(stroke, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .opacity(enabled ? 1 : 0.45)
        .accessibilityLabel(Text(verbatim: "\(accessibilityTitle.inLocale(locale)) \(value)"))
        .accessibilityValue(Text(verbatim: value))
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(options) { option in
                    ConsoleParamOptionRow(option: option, accent: accent) { open = false }
                }
            }
            .padding(6)
            .frame(width: 176)
        }
    }

    private var fill: Color {
        if active { return accent.opacity(scheme == .dark ? 0.14 : 0.08) }
        if hovered { return Color.primary.opacity(scheme == .dark ? 0.08 : 0.05) }
        return Color.primary.opacity(scheme == .dark ? 0.05 : 0.03)
    }

    private var stroke: Color {
        if active { return accent.opacity(scheme == .dark ? 0.42 : 0.34) }
        return Color.primary.opacity(scheme == .dark ? 0.09 : 0.07)
    }
}

private struct ConsoleParamOptionRow: View {
    let option: ConsoleParamOption
    let accent: Color
    let dismiss: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        Button {
            dismiss()
            option.action()
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: option.label)
                    .font(.system(size: 12.5, weight: option.selected ? .semibold : .regular))
                    .foregroundStyle(option.selected ? accent : Color.primary.opacity(scheme == .dark ? 0.90 : 0.86))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if option.selected {
                    Tabler(name: "check", size: 12).foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(hovered ? (scheme == .dark ? 0.08 : 0.05) : 0),
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .disabled(!option.enabled)
    }
}
