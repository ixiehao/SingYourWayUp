import SingYourWayUpCore
import SwiftUI

enum SongTimingEdit: Identifiable {
    case offset(Song)
    case restore(Song)

    var id: String {
        switch self {
        case .offset(let song): "offset-\(song.id)"
        case .restore(let song): "restore-\(song.id)"
        }
    }
}

struct OffsetLyricsSheet: View {
    let song: Song
    let highlight: Color
    let apply: (Double) -> Bool
    @Environment(\.locale) private var locale
    @State private var offset = 0.0
    @State private var selectedRange = 5.0

    private var ranges: [Double] {
        let maximum = max(5, (song.duration / 5).rounded(.up) * 5)
        return Array(Set([5, min(30, maximum), maximum])).sorted()
    }

    private var outsideCount: Int {
        song.phrases.reduce(0) { count, phrase in
            guard let span = phrase.span else { return count }
            return count + ((span.start + offset < 0 || span.end + offset > song.duration) ? 1 : 0)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("整体偏移").font(.title3.weight(.semibold))
                Text("向左提前，向右延后。应用后，所有已有句界一起移动。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            VStack(spacing: 9) {
                HStack(spacing: 10) {
                    Text(seconds(offset))
                        .font(.system(size: 20, weight: .semibold, design: .monospaced))
                        .foregroundStyle(highlight)
                        .contentTransition(.numericText())
                    Spacer()
                    PhraseChoice(title: "偏移范围", selection: $selectedRange, options: ranges,
                                 width: PhraseControl.valueWidth) { range in
                        let amount = range.formatted(.number.locale(locale).precision(.fractionLength(0)))
                        return LocalizedStringResource("±\(amount) 秒").inLocale(locale)
                    }
                }
                Slider(value: Binding(get: { offset }, set: { offset = ($0 * 100).rounded() / 100 }),
                       in: -selectedRange...selectedRange) {
                    Text("整体偏移")
                }
                .labelsHidden()
                .tint(highlight)
                .accessibilityValue(Text(seconds(offset)))
                HStack {
                    Text(seconds(-selectedRange))
                    Spacer()
                    Text("0")
                    Spacer()
                    Text(seconds(selectedRange))
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
            .padding(13)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            .onChange(of: selectedRange) { _, range in offset = max(-range, min(range, offset)) }
            if let span = song.phrases.compactMap(\.span).first {
                HStack(spacing: 7) {
                    Text("首个已有句首")
                    Text(seconds(span.start, signed: false))
                    Text("→").accessibilityHidden(true)
                    Text(seconds(max(0, min(song.duration, span.start + offset)), signed: false))
                        .foregroundStyle(highlight)
                }
                .font(.callout.monospacedDigit())
            }
            if outsideCount > 0 {
                Text("有 \(outsideCount) 句会被截短或超出音频范围。").font(.caption).foregroundStyle(.secondary)
            }
            LyricSheetActions(title: "应用偏移", highlight: highlight, canApply: offset != 0) { apply(offset) }
        }
        .padding(22)
        .frame(width: 500)
    }

    private func seconds(_ time: Double, signed: Bool = true) -> String {
        let magnitude = abs(time).formatted(.number.locale(locale).precision(.fractionLength(2)))
        let sign = time < 0 ? "−" : (signed && time > 0 ? "+" : "")
        return LocalizedStringResource("\(sign + magnitude) 秒").inLocale(locale)
    }
}

struct RestoreLyricsTimingSheet: View {
    let highlight: Color
    let apply: () -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("恢复导入时间").font(.title3.weight(.semibold))
            Text("将可匹配且未手动校准的句子恢复到导入时的时间。歌词和手动校准过的句界会保留。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LyricSheetActions(title: "确认恢复", highlight: highlight, apply: apply)
        }
        .padding(22)
        .frame(width: 445)
    }
}
