import SingYourWayUpCore
import SwiftUI

/// Idle insight card: "音域". Compares this line's range (accent bar, the part
/// above the user's comfortable top turns review-brown) with the top note the
/// user has actually sung comfortably (ink bar). The footnote carries the one
/// actionable link — "降 N 个半音试试" — which applies that transpose right away.
///
/// Both bars share one semitone axis built from the phrase range plus the
/// comfortable top, so the overhang above the user's limit is visible at a
/// glance instead of hidden behind two unrelated progress bars.
struct VocalRangeCard: View {
    let range: PhraseVocalRange
    let comfortableHigh: Double?
    let suggestion: Int?
    let applied: Bool
    let accent: Color
    let review: Color
    let onApply: (Int) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale

    private var ink2: Color { .primary.opacity(scheme == .dark ? 0.64 : 0.62) }
    private var ink3: Color { .primary.opacity(0.46) }
    private var hairline: Color { .primary.opacity(scheme == .dark ? 0.08 : 0.07) }
    private var track: Color { .primary.opacity(scheme == .dark ? 0.07 : 0.05) }

    private var comfortableNote: String? {
        guard let comfortableHigh, comfortableHigh.isFinite, comfortableHigh > 0 else { return nil }
        return VocalRangeAnalyzer.noteName(forFrequency: comfortableHigh)
    }

    private var rangeHeader: String {
        String(format: LocalizedStringResource("%@ – %@ · %lld 个半音").inLocale(locale),
               range.lowNote, range.highNote, Int64(range.spanSemitones))
    }

    private var footnote: String {
        if let comfortableNote {
            return String(format: LocalizedStringResource("你舒服到 %@，这句最高 %@").inLocale(locale),
                          comfortableNote, range.highNote)
        }
        return LocalizedStringResource("打开「音准」唱一遍，会告诉你这句要不要换个调。").inLocale(locale)
    }

    private func midi(_ frequency: Double) -> CGFloat {
        guard frequency.isFinite, frequency > 0 else { return 0 }
        return CGFloat(69 + 12 * log2(frequency / 440))
    }

    /// Semitone axis: the phrase range widened by half a semitone on each side
    /// (and by the comfortable top when it sits outside the range).
    private var domain: (low: CGFloat, high: CGFloat) {
        let low = midi(range.lowFrequency)
        let high = max(low + 0.5, midi(range.highFrequency))
        let comfy: CGFloat? = {
            guard let comfortableHigh, comfortableHigh.isFinite, comfortableHigh > 0 else { return nil }
            return midi(comfortableHigh)
        }()
        let domainLow = min(low, comfy ?? low) - 0.5
        let domainHigh = max(high, comfy ?? high) + 0.5
        return (domainLow, max(domainLow + 0.01, domainHigh))
    }

    private func fraction(_ value: CGFloat) -> CGFloat {
        let scale = domain
        return max(0, min(1, (value - scale.low) / (scale.high - scale.low)))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("音域")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ink2)
                Spacer(minLength: 4)
                Text(verbatim: rangeHeader)
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(ink2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .fixedSize()
            }
            .frame(height: 16)

            rangeRow(label: "本句") { phraseBar }
            rangeRow(label: "你") { userBar }

            HStack(alignment: .center, spacing: 6) {
                Text(verbatim: footnote)
                    .font(.system(size: 10.5))
                    .foregroundStyle(ink3)
                    .lineSpacing(2)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                trailingAction
            }
            .padding(.top, 2)
        }
        .padding(.horizontal, 10)
        .padding(.top, 7)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(scheme == .dark ? 0.05 : 0.03), in: shape)
        .overlay {
            shape.strokeBorder(hairline, lineWidth: 1).allowsHitTesting(false)
        }
    }

    private func rangeRow<Bar: View>(label: LocalizedStringKey, @ViewBuilder bar: () -> Bar) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(ink3)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 48, alignment: .leading)
            bar()
        }
        .frame(height: 14)
    }

    /// Phrase bar: accent 75% up to the comfortable top, review 85% for the
    /// portion above it (the part the singer has to stretch for).
    private var phraseBar: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let lowX = fraction(midi(range.lowFrequency)) * width
            let highX = max(lowX + 2, fraction(midi(range.highFrequency)) * width)
            ZStack(alignment: .leading) {
                Capsule().fill(track).frame(width: width, height: 6)
                if let comfortableHigh, comfortableHigh > range.lowFrequency, comfortableHigh < range.highFrequency {
                    let splitX = max(lowX, min(highX, fraction(midi(comfortableHigh)) * width))
                    RoundedRectangle(cornerRadius: 3)
                        .fill(accent.opacity(0.75))
                        .frame(width: max(0, splitX - lowX), height: 6)
                        .offset(x: lowX)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(review.opacity(0.85))
                        .frame(width: max(0, highX - splitX), height: 6)
                        .offset(x: splitX)
                } else {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(accent.opacity(0.75))
                        .frame(width: max(2, highX - lowX), height: 6)
                        .offset(x: lowX)
                }
            }
        }
        .frame(height: 6)
    }

    /// User bar: ink 50% from the line's lowest note to the comfortable top,
    /// capped with a dot so the ceiling is readable without labels.
    private var userBar: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let lowX = fraction(midi(range.lowFrequency)) * width
            ZStack(alignment: .leading) {
                Capsule().fill(track).frame(width: width, height: 6)
                if let comfortableHigh, comfortableHigh.isFinite, comfortableHigh > 0 {
                    let endX = max(lowX + 2, fraction(midi(comfortableHigh)) * width)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.primary.opacity(0.50))
                        .frame(width: endX - lowX, height: 6)
                        .offset(x: lowX)
                    Circle()
                        .fill(Color.primary.opacity(0.64))
                        .frame(width: 6, height: 6)
                        .offset(x: max(0, min(width - 6, endX - 3)))
                }
            }
        }
        .frame(height: 6)
    }

    @ViewBuilder private var trailingAction: some View {
        if let suggestion {
            if applied {
                // Applied is a done state, so it takes ink instead of the
                // action accent: red stays reserved for "do this now".
                Text(verbatim: String(format: LocalizedStringResource("已换调：降 %lld 半音").inLocale(locale), abs(suggestion)))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(scheme == .dark ? 0.78 : 0.72))
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityIdentifier("transpose-suggestion-applied")
            } else {
                Button {
                    onApply(suggestion)
                } label: {
                    Text(verbatim: String(format: LocalizedStringResource("降 %lld 个半音试试").inLocale(locale), abs(suggestion)))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .fixedSize()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("把播放音高降下来，让最高音落在你舒服的范围里")
                .accessibilityIdentifier("range-try-key")
            }
        }
    }
}
