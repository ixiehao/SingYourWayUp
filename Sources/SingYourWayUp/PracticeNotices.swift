import SwiftUI

/// Tone of an in-panel notice. The palette stays within the three accents the
/// rest of the window already uses: brand red for guided flow, amber for voice
/// care, and neutral ink for plain facts. Blue stays reserved for the playhead.
enum PracticeNoticeTone {
    case accent
    case review
    case neutral
}

/// Section label with a hairline rule, plus an optional trailing readout
/// (demo progress, minutes practised today). Matches the 11 pt semibold
/// labels macOS uses for grouped settings and the panel's own dividers.
struct PracticeSectionHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var trailing: () -> Trailing

    init(_ title: LocalizedStringKey, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityAddTraits(.isHeader)
            Rectangle()
                .fill(.primary.opacity(0.08))
                .frame(height: 1)
                .accessibilityHidden(true)
            trailing()
        }
    }
}

extension PracticeSectionHeader where Trailing == EmptyView {
    init(_ title: LocalizedStringKey) {
        self.init(title) { EmptyView() }
    }
}

/// One notice at a time: tinted surface with a leading marker bar, an optional
/// headline, body copy, and inline actions that wrap on narrow panels.
struct PracticeNoticeCard<Actions: View>: View {
    let tone: PracticeNoticeTone
    let accent: Color
    let review: Color
    var title: Text?
    let message: Text
    @ViewBuilder var actions: () -> Actions

    init(tone: PracticeNoticeTone, accent: Color, review: Color,
         title: Text? = nil, message: Text,
         @ViewBuilder actions: @escaping () -> Actions) {
        self.tone = tone
        self.accent = accent
        self.review = review
        self.title = title
        self.message = message
        self.actions = actions
    }

    private var tint: Color {
        switch tone {
        case .accent: return accent
        case .review: return review
        case .neutral: return .primary
        }
    }

    @Environment(\.colorScheme) private var scheme

    private var fillOpacity: Double {
        if tone == .neutral { return scheme == .dark ? 0.05 : 0.04 }
        return scheme == .dark ? 0.09 : 0.05
    }
    private var strokeOpacity: Double {
        if tone == .neutral { return scheme == .dark ? 0.12 : 0.08 }
        return scheme == .dark ? 0.20 : 0.14
    }
    private var barOpacity: Double { tone == .neutral ? 0.22 : 0.85 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PracticePanel.noticeRadius)
        VStack(alignment: .leading, spacing: 2) {
            if let title {
                title
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            message
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if Actions.self != EmptyView.self {
                // Text actions carry 6 pt of their own inset so the hover
                // plate has room; the negative leading pulls the first label
                // back onto the message's left edge.
                PracticeWrapRow(spacing: 2, lineSpacing: 0) { actions() }
                    .padding(.leading, -6)
                    .padding(.top, 4)
            }
        }
        .padding(.vertical, 11)
        .padding(.leading, 12)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(fillOpacity), in: shape)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(tint.opacity(barOpacity))
                .frame(width: 2)
                .padding(.vertical, 11)
                .padding(.leading, 1)
                .allowsHitTesting(false)
        }
        .overlay {
            shape.strokeBorder(tint.opacity(strokeOpacity), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// Action inside a notice card: a quiet accent text button with a 24 pt hit
/// area. The outlined red mini button it replaces fought the primary button
/// for the same "red and bordered" slot.
struct PracticeNoticeAction: View {
    let title: LocalizedStringKey
    let icon: String?
    let trailingIcon: String?
    let color: Color?
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    init(_ title: LocalizedStringKey, icon: String? = nil, trailingIcon: String? = nil,
         color: Color? = nil, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.trailingIcon = trailingIcon
        self.color = color
        self.action = action
    }

    var body: some View {
        let tint = color ?? .accentColor
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Tabler(name: icon, size: 12) }
                Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                if let trailingIcon { Tabler(name: trailingIcon, size: 12) }
            }
            .foregroundStyle(enabled ? tint : Color.primary.opacity(0.34))
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(tint.opacity(hovered && enabled ? 0.10 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

extension PracticeNoticeCard where Actions == EmptyView {
    init(tone: PracticeNoticeTone, accent: Color, review: Color,
         title: Text? = nil, message: Text) {
        self.init(tone: tone, accent: accent, review: review, title: title, message: message) {
            EmptyView()
        }
    }
}

/// Row background that answers the pointer. Selection is a neutral wash plus a
/// leading accent bar supplied by the caller — not a tinted block — so a
/// selected lyric reads as "you are here" instead of "this row has a problem".
struct PhraseRowBackground: View {
    var selected: Bool
    var radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(fill)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
    }

    private var fill: Color {
        if selected { return Color.primary.opacity(scheme == .dark ? 0.10 : 0.06) }
        return hovered ? Color.primary.opacity(scheme == .dark ? 0.05 : 0.03) : .clear
    }
}

/// Left-to-right row that wraps onto another line instead of clipping or
/// truncating, used for the action links inside a notice card.
struct PracticeWrapRow: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
