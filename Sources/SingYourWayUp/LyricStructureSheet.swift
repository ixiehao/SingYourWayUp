import AppKit
import CoreText
import SingYourWayUpCore
import SwiftUI

enum LyricStructureAction: CaseIterable, Hashable {
    case split, mergePrevious, mergeNext

    var title: LocalizedStringResource {
        switch self {
        case .split: "拆分这句"
        case .mergePrevious: "与上一句合并"
        case .mergeNext: "与下一句合并"
        }
    }

    func draft(for id: UUID, in phrases: [Phrase], playhead: Double) -> LyricStructureEdit? {
        guard let index = phrases.firstIndex(where: { $0.id == id }) else { return nil }
        let phrase = phrases[index]
        switch self {
        case .split:
            guard !LyricDivision(phrase.text).availableCuts.isEmpty else { return nil }
            return .split(phrase, playhead: playhead)
        case .mergePrevious:
            guard index > phrases.startIndex else { return nil }
            return .merge(first: phrases[index - 1], second: phrase, withPrevious: true)
        case .mergeNext:
            guard index + 1 < phrases.count else { return nil }
            return .merge(first: phrase, second: phrases[index + 1], withPrevious: false)
        }
    }
}

enum LyricStructureEdit: Identifiable {
    case split(Phrase, playhead: Double)
    case merge(first: Phrase, second: Phrase, withPrevious: Bool)

    var id: UUID {
        switch self {
        case .split(let phrase, _): phrase.id
        case .merge(let first, let second, let withPrevious): withPrevious ? second.id : first.id
        }
    }
}

struct SplitLyricSheet: View {
    let phrase: Phrase
    let playhead: Double
    let color: Color
    let apply: ([Int]) -> Bool
    @State private var cuts: [Int] = []
    @State private var selected: Int?
    @State private var drag: MarkerDrag?
    @State private var failed = false
    @State private var previewHeight: CGFloat?

    private enum MarkerDrag { case add, move(Int) }
    private let sheetWidth: CGFloat = 540
    private let sheetInset: CGFloat = 22

    var body: some View {
        let division = LyricDivision(phrase.text)
        let segments = division.segments(at: cuts) ?? []
        let spans = LyricDivision.spans(for: segments, within: phrase.span, playhead: playhead)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("拆分句子").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text("点击字间添加分割线，拖动分割线调整位置。").font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                splitTrack(division)
                HStack(spacing: PhraseControl.spacing) {
                    Button("添加分割线") { addCut(in: division) }
                        .disabled(cuts.count == division.availableCuts.count)
                    Button("删除分割线", action: removeCut)
                        .disabled(selected == nil)
                }
                .buttonStyle(PracticeButtonStyle(compact: true, quiet: true, small: true))
            }
            preview(segments, spans: spans)
            if failed {
                Text("歌词已变化，请关闭后重试。").font(.caption).foregroundStyle(.secondary)
            } else if spans == nil {
                Text("本句时长不足，请减少分割线。").font(.caption).foregroundStyle(.secondary)
            } else if !cuts.isEmpty {
                let usesPlayhead = cuts.count == 1 && phrase.span.map {
                    playhead >= $0.start + 0.041 && playhead <= $0.end - 0.041
                } == true
                VStack(alignment: .leading, spacing: 3) {
                    if phrase.span != nil {
                        Text(usesPlayhead ? "分割时间使用当前播放头。" : "分割时间按各段字数估算，可随后试听调整。")
                    }
                    if phrase.translation != nil { Text("译文保留在第一段。") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            LyricSheetActions(title: "确认拆分", highlight: color,
                              canApply: !cuts.isEmpty && spans != nil && !failed, prominent: true) {
                let applied = apply(cuts)
                failed = !applied
                return applied
            }
        }
        .buttonStyle(PracticeButtonStyle())
        .padding(sheetInset)
        .frame(width: sheetWidth)
        .onAppear { if cuts.isEmpty { addCut(in: division) } }
    }

    private func preview(_ segments: [String], spans: [Span?]?) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("拆分预览").font(PhraseControl.font).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text("拆分为 \(segments.count) 句").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                previewRows(segments, spans: spans)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { previewHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(132, previewHeight ?? CGFloat(segments.count) * 32))
        }
    }

    private func previewRows(_ segments: [String], spans: [Span?]?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                if index > 0 { Divider() }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: JapaneseReading.writtenForm(segment)).font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let span = spans?[index] {
                        Text("\(clockLabel(span.start, precise: true)) – \(clockLabel(span.end, precise: true))")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
        .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }

    private func splitTrack(_ division: LyricDivision) -> some View {
        let track = SplitTrackLayout(division.visibleUnits)
        let trackHeight: CGFloat = 62
        let edges = [0] + cuts + [division.visibleUnits.count]
        return ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                ForEach(Array(edges.indices.dropLast()), id: \.self) { index in
                    if index.isMultiple(of: 2), edges.count > 2 {
                        let x = track.x(at: edges[index])
                        Rectangle().fill(color.opacity(0.07))
                            .frame(width: max(0, track.x(at: edges[index + 1]) - x), height: trackHeight)
                            .offset(x: x)
                    }
                }
                Text(verbatim: track.text)
                    .font(Font(SplitTrackLayout.font))
                    .lineLimit(1)
                    .fixedSize()
                    .position(x: track.inset + track.textWidth / 2, y: 33)
                ForEach(cuts, id: \.self) { cut in
                    let ink = color.opacity(cut == selected ? 1 : 0.54)
                    ZStack(alignment: .top) {
                        Capsule().fill(ink).frame(width: cut == selected ? 2 : 1, height: 50)
                        Capsule().fill(ink).frame(width: 10, height: 5)
                    }
                    .frame(width: 13, height: 50)
                    .position(x: track.x(at: cut), y: 31)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: max(sheetWidth - sheetInset * 2, track.textWidth + track.inset * 2), height: trackHeight)
            .contentShape(Rectangle())
            .gesture(splitDrag(track: track, division: division))
            .coordinateSpace(name: "lyric-split-track")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: track.text))
            .accessibilityIdentifier("lyric-split-track")
            .accessibilityAdjustableAction { direction in
                guard let selected else { return }
                let allowed = movableCuts(from: selected, in: division)
                let updated = direction == .increment
                    ? allowed.first { $0 > selected }
                    : allowed.last { $0 < selected }
                if let updated { moveCut(from: selected, to: updated) }
            }
        }
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func splitDrag(track: SplitTrackLayout, division: LyricDivision) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("lyric-split-track"))
            .onChanged { event in
                if drag == nil {
                    if let marker = track.nearest(to: event.startLocation.x, in: cuts),
                       abs(track.x(at: marker) - event.startLocation.x) < 11 {
                        selected = marker
                        drag = .move(marker)
                    } else {
                        drag = .add
                    }
                }
                guard case .move(let origin) = drag, let selected,
                      abs(event.translation.width) >= 1,
                      let updated = track.nearest(to: track.x(at: origin) + event.translation.width,
                                                  in: movableCuts(from: selected, in: division)) else { return }
                moveCut(from: selected, to: updated)
            }
            .onEnded { event in
                if case .add = drag, abs(event.translation.width) < 4, abs(event.translation.height) < 4,
                   (track.inset...track.inset + track.textWidth).contains(event.location.x),
                   let cut = track.nearest(to: event.location.x, in: division.availableCuts) {
                    insertCut(cut)
                }
                drag = nil
            }
    }

    private func movableCuts(from cut: Int, in division: LyricDivision) -> [Int] {
        let lower = cuts.last { $0 < cut } ?? 0
        let upper = cuts.first { $0 > cut } ?? division.visibleUnits.count
        return division.availableCuts.filter { lower < $0 && $0 < upper }
    }

    private func moveCut(from cut: Int, to updated: Int) {
        if updated != cut {
            cuts.removeAll { $0 == cut }
            insertCut(updated)
        }
    }

    private func insertCut(_ cut: Int) {
        if !cuts.contains(cut) { cuts = (cuts + [cut]).sorted() }
        selected = cut
    }

    private func addCut(in division: LyricDivision) {
        let count = division.visibleUnits.count
        let remaining = division.availableCuts.filter { !cuts.contains($0) }
        let edges = [0] + cuts + [count]
        let midpoint: Double
        let candidates: [Int]
        if cuts.isEmpty, let span = phrase.span, playhead > span.start, playhead < span.end {
            midpoint = Double(count) * (playhead - span.start) / span.duration
            candidates = remaining
        } else {
            let room = zip(edges, edges.dropFirst()).max { $0.1 - $0.0 < $1.1 - $1.0 }
            midpoint = room.map { Double($0.0 + $0.1) / 2 } ?? 0
            let inside = room.map { range in remaining.filter { range.0 < $0 && $0 < range.1 } } ?? []
            candidates = inside.isEmpty ? remaining : inside
        }
        let wordBreaks = candidates.filter { division.visibleUnits[$0 - 1].last?.isWhitespace == true }
        let preferred = wordBreaks.isEmpty ? candidates : wordBreaks
        if let cut = preferred.min(by: { abs(Double($0) - midpoint) < abs(Double($1) - midpoint) }) {
            insertCut(cut)
        }
    }

    private func removeCut() {
        guard let selected else { return }
        cuts.removeAll { $0 == selected }
        self.selected = cuts.min { abs($0 - selected) < abs($1 - selected) }
    }
}

private struct SplitTrackLayout {
    static let font = NSFont.systemFont(ofSize: 19, weight: .medium)
    let inset: CGFloat = 16
    let text: String
    let textWidth: CGFloat
    let offsets: [CGFloat]

    init(_ units: [String]) {
        let display = units.map { $0.replacingOccurrences(of: "\n", with: "  ").replacingOccurrences(of: "\t", with: "  ") }
        text = display.joined()
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: Self.font]))
        textWidth = ceil(CTLineGetTypographicBounds(line, nil, nil, nil))
        var offset = 0
        offsets = display.map { unit in
            defer { offset += unit.utf16.count }
            return CTLineGetOffsetForStringIndex(line, offset, nil)
        }
    }

    func x(at cut: Int) -> CGFloat { (cut == offsets.count ? textWidth : offsets[cut]) + inset }

    func nearest(to x: CGFloat, in cuts: [Int]) -> Int? {
        cuts.min { abs(self.x(at: $0) - x) < abs(self.x(at: $1) - x) }
    }
}

struct MergeLyricSheet: View {
    let first: Phrase
    let second: Phrase
    let withPrevious: Bool
    let accent: Color
    let apply: () -> Bool
    @Environment(\.locale) private var locale
    @State private var failed = false

    var body: some View {
        let direction: LyricStructureAction = withPrevious ? .mergePrevious : .mergeNext
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: direction.title.inLocale(locale)).font(.title3.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    preview(withPrevious ? "上一句" : "当前句", phrase: first)
                    preview(withPrevious ? "当前句" : "下一句", phrase: second)
                }
            }
            .frame(height: 166)
            if failed { Text("歌词已变化，请关闭后重试。").font(.caption).foregroundStyle(.secondary) }
            LyricSheetActions(title: "确认合并", highlight: accent, canApply: !failed) {
                let applied = apply()
                failed = !applied
                return applied
            }
        }
        .buttonStyle(PracticeButtonStyle())
        .padding(22)
        .frame(width: 480)
    }

    private func preview(_ title: LocalizedStringKey, phrase: Phrase) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title).font(.caption.weight(.semibold))
                Spacer()
                if let span = phrase.span {
                    Text("\(clockLabel(span.start, precise: true)) – \(clockLabel(span.end, precise: true))")
                        .font(.caption.monospacedDigit())
                }
            }
            .foregroundStyle(.secondary)
            Text(verbatim: JapaneseReading.writtenForm(phrase.text)).font(.body)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct LyricSheetActions: View {
    let title: LocalizedStringKey
    let highlight: Color
    var canApply = true
    var prominent = false
    let apply: () -> Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: PhraseControl.spacing) {
            Spacer()
            Button("取消", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button(title) { if apply() { dismiss() } }
                .buttonStyle(PracticeButtonStyle(highlight: highlight, prominent: prominent && scheme == .light))
                .keyboardShortcut(.defaultAction)
                .disabled(!canApply)
        }
        .buttonStyle(PracticeButtonStyle())
    }
}
