import SingYourWayUpCore
import SwiftUI

struct CalibrationView: View {
    static let preciseControlsID = "precise-phrase-boundaries"

    let model: PracticeModel
    let phrase: Phrase
    let accent: Color
    let playheadColor: Color
    let showsRomanization: Bool
    let editStructure: (LyricStructureAction) -> Void
    var lyricSizes = LyricTextSizes()
    /// Design probe: open with the precise form already expanded.
    var opensPrecise = false
    var revealPreciseControls: () -> Void = {}
    /// Card mode: the waveform takes the remaining height of the calibration
    /// card instead of the fixed 76 pt strip of the narrow column.
    var stretches = false
    /// The calibration card header owns the "edit lyric" pencil, so the time
    /// row no longer repeats it as a text link.
    var showsEditLink = true
    /// Shows the previous / next line timing check under the waveform.
    var showsNeighborCheck = false
    /// Lifts split / merge / restore out of the tool menu into a link row.
    var inlineStructureLinks = false
    /// The calibration card header owns "句界工具 ∨", so the time row does not
    /// repeat it inside the card.
    var showsBoundaryMenu = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @GestureState private var waveEdit: WaveEdit?
    @FocusState private var waveformFocused: Bool
    @FocusState private var lyricFocus: Bool
    @State private var text = ""
    @State private var unmarkedCenter: Double?
    @State private var exact = false
    @State private var startText = ""
    @State private var endText = ""

    private enum WaveEdit {
        case playhead(Double)
        case boundary(Span)
    }

    private let playheadHandleHeight: CGFloat = 16
    private var duration: Double {
        let length = model.song?.duration ?? 0
        return length.isFinite ? max(0, length) : 0
    }
    private var center: Double {
        let time = unmarkedCenter ?? model.position
        return time.isFinite ? max(0, min(duration, time)) : 0
    }
    private var isEditing: Bool { model.editingPhraseID == phrase.id }
    private var showsLyricEditor: Bool { isEditing && model.editsLyricText }
    private var base: Span {
        let duration = duration
        let center = center
        return phrase.span?.bounded(by: duration)
            ?? Span(max(0, min(center, duration - 0.5)), min(duration, center + 1.5))
    }
    private var current: Span {
        if case .boundary(let span) = waveEdit { return span }
        return base
    }

    private var playheadTime: Double {
        if case .playhead(let time) = waveEdit { return time }
        return model.position
    }

    // Card tokens shared with the lyric card: ink2/ink3, hairline, fill-1.
    private var ink2: Color { .primary.opacity(scheme == .dark ? 0.64 : 0.62) }
    private var ink3: Color { .primary.opacity(0.46) }
    private var hairline: Color { .primary.opacity(scheme == .dark ? 0.08 : 0.07) }
    private var fill1: Color { .primary.opacity(scheme == .dark ? 0.05 : 0.03) }
    /// Seam / halo colour: the surface the waveform sits on, used for the gaps
    /// around the boundary handles and the playhead.
    private var seam: Color {
        scheme == .dark ? Color(red: 0.125, green: 0.141, blue: 0.196) : .white
    }
    /// Blue edit edge for focused inputs and the row being edited.
    private var editStroke: Color { playheadColor.opacity(scheme == .dark ? 0.62 : 0.66) }
    /// Deeper red for the tinted submit label: accent text on an accent-tint
    /// plate only reaches 4.0:1 in light mode, this one clears 5.0:1.
    private var submitInk: Color {
        scheme == .dark ? accent : Color(red: 0.761, green: 0.129, blue: 0.251)
    }

    private var window: Span {
        Self.waveformWindow(for: phrase.span, center: center, duration: duration)
    }

    static func waveformWindow(for span: Span?, center: Double, duration: Double) -> Span {
        guard duration.isFinite, duration > 0 else { return Span(0, 0) }
        let center = center.isFinite ? max(0, min(duration, center)) : 0
        let base = span?.bounded(by: duration) ?? Span(max(0, center - 8), min(duration, center + 10))
        let padding = max(1.5, min(6, base.duration * 0.52))
        return Span(max(0, base.start - padding), min(duration, base.end + padding))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsLyricEditor {
                lyricField
                    .padding(.bottom, 10)
                    .task {
                        await Task.yield()
                        if !Task.isCancelled { lyricFocus = true }
                    }
            }
            timeRow
                .padding(.bottom, 8)
            waveformPanel
            editActions
                .padding(.top, 8)
            if showsNeighborCheck {
                neighborCheck
                    .padding(.top, 12)
            }
            if exact {
                preciseControls
                    .id(Self.preciseControlsID)
                    .padding(.top, 10)
                    .task {
                        await Task.yield()
                        revealPreciseControls()
                    }
            }
            if inlineStructureLinks {
                structureLinks
                    .padding(.top, 12)
                Text("拖动红色手柄改句界，蓝色播放头定位；选中波形后 ← → 每次微调 0.01 秒。改完直接切回「练唱」，不用保存。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(ink3)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
        }
        .onAppear {
            text = phrase.text
            unmarkedCenter = model.position
            fill(current)
            if opensPrecise || stretches { exact = true }
        }
        .onDisappear(perform: commitText)
        .onChange(of: lyricFocus) { _, focused in
            if !focused { commitText() }
        }
        .onChange(of: current) { _, span in fill(span) }
        .onChange(of: model.position) { _, position in
            if phrase.span == nil, waveEdit == nil, !model.isPlaying, !(window.start...window.end).contains(position) {
                unmarkedCenter = position
                fill(current)
            }
        }
        .onChange(of: phrase.text) { previous, revised in if text == previous { text = revised } }
    }

    /// Data + two peer actions on one 28 pt row: the range in 11 pt mono ink,
    /// "修改歌词" as a quiet link with no trailing pad, "句界工具" as the only
    /// full-ink item (same family as the top bar's "歌词工具").
    private var timeRow: some View {
        HStack(spacing: 8) {
            Text("\(clockLabel(current.start, precise: true)) – \(clockLabel(current.end, precise: true))")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(ink2)
                .lineLimit(1)
                .minimumScaleFactor(0.86)
                .fixedSize()
            if stretches {
                Text(verbatim: String(format: LocalizedStringResource("%@ 秒").inLocale(locale), durationText(current.duration)))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(ink3)
                    .lineLimit(1)
                    .fixedSize()
                if let line = sourceLine {
                    Text(verbatim: sourceLineLabel(line))
                        .font(.system(size: 11))
                        .foregroundStyle(ink3)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .fixedSize()
                }
            }
            Spacer(minLength: 4)
            if showsEditLink && !showsLyricEditor { editLyricsLink }
            // The tool menu belongs with the header controls, not below the
            // waveform: everything that is not the waveform itself lives on
            // this one row. In card mode the structure actions live in the
            // link row below, precise controls are already open and the card
            // header carries the menu, so this row only shows it in the narrow
            // column (or when the anchor item is the only one available).
            if showsBoundaryMenu && (!stretches || model.canAnchorFirstLyric) { boundaryMenu }
        }
        .frame(height: 28)
    }

    /// The source lyric line this phrase came from, when it can be resolved.
    private var sourceLine: SourceLine? {
        guard let lines = model.song?.lyrics?.lines else { return nil }
        return lines.first { phrase.sourceIDs.contains($0.id) }
    }

    private func sourceLineLabel(_ line: SourceLine) -> String {
        let format = (model.song?.lyrics?.format ?? "").uppercased()
        if format.isEmpty {
            return String(format: LocalizedStringResource("第 %lld 行").inLocale(locale), Int64(line.number))
        }
        return String(format: LocalizedStringResource("%@ 第 %lld 行").inLocale(locale), format, Int64(line.number))
    }

    private func durationText(_ duration: Double) -> String {
        max(0, duration).formatted(.number.locale(locale).precision(.fractionLength(2)))
    }

    /// Previous / next line timing, so a boundary edit can be checked against
    /// its neighbours without leaving the card.
    private var neighborCheck: some View {
        let bounds = current
        return VStack(alignment: .leading, spacing: 4) {
            if let index = model.phrases.firstIndex(where: { $0.id == phrase.id }) {
                neighborRow(title: "上一句",
                            neighbor: model.phrases[..<index].last { $0.span?.bounded(by: duration) != nil },
                            overlap: { prev in prev.end - bounds.start },
                            gap: { prev in bounds.start - prev.end })
                neighborRow(title: "下一句",
                            neighbor: model.phrases[(index + 1)...].first { $0.span?.bounded(by: duration) != nil },
                            overlap: { next in bounds.end - next.start },
                            gap: { next in next.start - bounds.end })
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func neighborRow(title: LocalizedStringKey, neighbor: Phrase?,
                             overlap: (Span) -> Double, gap: (Span) -> Double) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(ink3)
                .frame(width: 36, alignment: .leading)
            if let span = neighbor?.span?.bounded(by: duration) {
                Text("\(clockLabel(span.start, precise: true)) – \(clockLabel(span.end, precise: true))")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(ink2)
                    .lineLimit(1)
                Spacer(minLength: 6)
                let overlapSeconds = overlap(span)
                let gapSeconds = gap(span)
                if overlapSeconds > 0.015 {
                    Text(verbatim: LocalizedStringResource("重叠 \(secondsText(overlapSeconds)) 秒").inLocale(locale))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(reviewInk)
                } else if gapSeconds > 0.6 {
                    Text(verbatim: LocalizedStringResource("空隙 \(secondsText(gapSeconds)) 秒").inLocale(locale))
                        .font(.system(size: 10.5))
                        .foregroundStyle(ink3)
                } else {
                    Text("✓ 接得上，无重叠")
                        .font(.system(size: 10.5))
                        .foregroundStyle(ink3)
                }
            } else {
                Text(verbatim: "—")
                    .font(.system(size: 10.5))
                    .foregroundStyle(ink3)
                Spacer(minLength: 0)
            }
        }
        .frame(height: 16)
    }

    private func secondsText(_ seconds: Double) -> String {
        max(0, seconds).formatted(.number.locale(locale).precision(.fractionLength(2)))
    }

    private var reviewInk: Color {
        scheme == .dark ? Color(red: 0.89, green: 0.72, blue: 0.47) : Color(red: 0.48, green: 0.30, blue: 0.10)
    }

    /// Card mode's inline structure actions: the same three edits that used to
    /// hide inside "句界工具", visible at the place where the boundary was
    /// just adjusted.
    private var structureLinks: some View {
        HStack(spacing: 14) {
            structureLink("拆分这句…", icon: "scissors", action: .split,
                          enabled: LyricStructureAction.split.draft(for: phrase.id, in: model.phrases, playhead: model.position) != nil)
            structureLink("与下一句合并…", icon: "arrows-shuffle", action: .mergeNext,
                          enabled: LyricStructureAction.mergeNext.draft(for: phrase.id, in: model.phrases, playhead: model.position) != nil)
            Button {
                if model.editingPhraseID != phrase.id { model.editPhrase(phrase.id, editText: false) }
                model.restoreAutomaticForSelected()
            } label: {
                Text("恢复自动句界")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(canRestore ? ink : ink3)
                    .lineLimit(1)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .disabled(!canRestore)
            .help("回到自动校准给出的句界")
            Spacer(minLength: 4)
            if model.canUndoEdit {
                Button(action: undo) {
                    HStack(spacing: 4) {
                        PhraseKeycap(text: "⌥⌘Z", style: .inline)
                        Text(model.canUndoMerge ? "撤销合并" : "撤销")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(ink)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .buttonStyle(.plain)
                .help("撤销上一步歌词与句界修改")
                .accessibilityIdentifier("undo-calibration-edit")
            }
        }
        .frame(height: 24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var canRestore: Bool {
        model.song?.analysis?.phrases.contains(where: { $0.id == phrase.id && $0.text == phrase.text }) == true
    }

    private var ink: Color { .primary.opacity(scheme == .dark ? 0.88 : 0.82) }

    private func structureLink(_ title: LocalizedStringKey, icon: String, action: LyricStructureAction, enabled: Bool) -> some View {
        Button {
            lyricFocus = false
            editStructure(action)
        } label: {
            HStack(spacing: 4) {
                Tabler(name: icon, size: 12).foregroundStyle(ink3)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(enabled ? ink : ink3)
                    .lineLimit(1)
                    .fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help("改完不会丢，可随时撤销")
    }

    /// Only "撤销合并" survives here: the lyric editor's own 关闭/Esc ends
    /// editing, and the precise form owns the single 应用 submit, so two
    /// same-named buttons never share the screen.
    @ViewBuilder private var editActions: some View {
        if model.canUndoMerge && !inlineStructureLinks {
            HStack(spacing: PhraseControl.spacing) {
                Button(action: undo) { rowLabel("撤销合并") }
                    .buttonStyle(PracticeButtonStyle(compact: true, quiet: true, small: true))
                    .disabled(!model.canUndoEdit)
                    .help("撤销合并")
                Spacer(minLength: 0)
            }
        }
    }

    /// Neutral ink on purpose: the playhead is the only blue element in this
    /// block, and a blue label here read as a hyperlink rather than an action.
    private var editLyricsLink: some View {
        PhraseTextLink(title: "修改歌词", compact: true, dense: true) {
            model.editPhrase(phrase.id, preservePosition: true)
        }
        .accessibilityIdentifier("edit-current-lyric")
    }

    private func undo() {
        model.undoEdit()
        if let revised = model.phrases.first(where: { $0.id == phrase.id }) {
            text = revised.text
        }
    }

    private func rowLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .lineLimit(1)
            .minimumScaleFactor(0.86)
    }

    private func setBoundary(isStart: Bool) {
        let time = model.position
        let span = isStart ? Span(time, current.end) : Span(current.start, time)
        if model.editingPhraseID != phrase.id {
            model.editPhrase(phrase.id, editText: false, preservePosition: true)
        }
        model.setBounds(span)
    }

    private var boundaryMenu: some View {
        var items: [PhraseMenuItem] = stretches ? []
            : [.init(exact ? "收起精确调整" : "精确调整…") { exact.toggle() }]
        if !inlineStructureLinks {
            let structureActions: [LyricStructureAction] = [.split, .mergeNext]
            items += structureActions.map { action in
                let title: LocalizedStringResource = action == .split ? "拆分这句…" : action.title
                return .init(title, enabled: action.draft(for: phrase.id, in: model.phrases, playhead: model.position) != nil) {
                    lyricFocus = false
                    editStructure(action)
                }
            }
            items.append(.init("恢复自动句界",
                               enabled: model.song?.analysis?.phrases.contains(where: { $0.id == phrase.id && $0.text == phrase.text }) == true) {
                if model.editingPhraseID != phrase.id { model.editPhrase(phrase.id, editText: false) }
                model.restoreAutomaticForSelected()
            })
        }
        if model.canAnchorFirstLyric {
            items.insert(.init("设为首句锚点") { model.anchorFirstLyricAtPlayhead() }, at: min(1, items.count))
        }
        return PhraseMenu(title: "句界工具", items: items, quiet: true)
    }

    /// Inline editor: 36 pt field (grows to 3 lines), sunken fill-1 plate,
    /// 1.5 pt blue edge while focused, placeholder "歌词", cursor at the end of
    /// the existing text and nothing pre-selected; hint 11/ink3 + 关闭 12/ink2.
    private var lyricField: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("歌词", text: Binding(get: { text }, set: { value in
                text = value
                model.updateLyric(id: phrase.id, text: value, typing: true)
            }), axis: .vertical)
            .lineLimit(1...3)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.primary.opacity(scheme == .dark ? 0.92 : 0.88))
            .lineSpacing(3)
            .focused($lyricFocus)
            .modifier(InlineLyricFieldStyle(focused: lyricFocus, stroke: editStroke, hairline: hairline, fill: fill1))
            .accessibilityLabel("当前句歌词")
            if showsRomanization {
                RomanizedLyric(text: phrase.text, language: phrase.language, trackLanguage: model.lyricLanguage,
                               pointSize: min(12, lyricSizes.points(for: .romanization)),
                               cantonese: model.usesCantonesePronunciation && CantonesePronunciation.applies(to: phrase)).equatable()
            }
            HStack(spacing: 8) {
                Text("在这里修改歌词，可以实时保存")
                    .font(.system(size: 11))
                    .foregroundStyle(ink3)
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
                    .frame(maxWidth: .infinity, alignment: .leading)
                PhraseTextLink(title: "关闭", dense: true, action: closeLyricEditor)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("close-lyric-editor")
            }
            .frame(height: 24)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Top hairline, 11/600 title, two numeric fields side by side and a tinted
    /// submit. In the narrow column the submit takes the full width below the
    /// fields; in the calibration card the three sit on one row.
    private var preciseControls: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(hairline).frame(height: 1).accessibilityHidden(true)
            Text("精确调整")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(ink2)
                .padding(.top, 10)
                .padding(.bottom, 8)
            if stretches {
                HStack(alignment: .bottom, spacing: 8) {
                    timingField("起点（秒）", text: $startText).frame(width: 132)
                    timingField("终点（秒）", text: $endText).frame(width: 132)
                    applyButton.frame(width: 84)
                    Spacer(minLength: 0)
                }
            } else {
                HStack(alignment: .top, spacing: 8) {
                    timingField("起点（秒）", text: $startText)
                    timingField("终点（秒）", text: $endText)
                }
                .padding(.bottom, 8)
                applyButton
            }
        }
    }

    private var applyButton: some View {
        Button { _ = saveExact() } label: {
            Text("应用")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(submitInk)
                .frame(maxWidth: .infinity)
                .frame(height: stretches ? 32 : PhraseControl.height)
                .background(accent.opacity(scheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(accent.opacity(scheme == .dark ? 0.42 : 0.36), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("apply-exact-boundaries")
    }

    private func timingField(_ title: LocalizedStringKey, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(ink2)
                .lineLimit(1)
                .minimumScaleFactor(0.86)
            TextField(title, text: text)
                .textFieldStyle(PhraseFieldStyle(small: true,
                                                 font: .system(size: 13, weight: .medium, design: .monospaced)))
                .onSubmit { saveExact() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var waveActionDivider: some View {
        Rectangle().fill(hairline).frame(width: 1, height: 12).accessibilityHidden(true)
    }

    private var waveformPanel: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return VStack(spacing: 0) {
            waveform
            // A hairline keeps the action strip from floating on the selection
            // band when the marked phrase fills the whole waveform window.
            Rectangle().fill(hairline).frame(height: 1)
            HStack(spacing: 0) {
                WaveActionButton("设句首") { setBoundary(isStart: true) }
                    .help("用播放头设为句首")
                    .disabled(!model.playable || model.position >= current.end - 0.04)
                waveActionDivider
                WaveActionButton("试听选区", icon: "player-play", prominent: true) {
                    model.previewExactBounds(current)
                }
                .help("仅播放标记的起止区间")
                .disabled(!model.playable || phrase.span == nil)
                waveActionDivider
                WaveActionButton("设句尾") { setBoundary(isStart: false) }
                    .help("用播放头设为句尾")
                    .disabled(!model.playable || model.position <= current.start + 0.04)
            }
            .frame(height: 34)
        }
        .background(fill1, in: shape)
        .clipShape(shape)
        .overlay { shape.strokeBorder(hairline, lineWidth: 1).allowsHitTesting(false) }
    }

    private var waveform: some View {
        let window = window
        let bounds = current
        let duration = duration
        let levels = model.levels
        let playheadTime = playheadTime
        let band = accent.opacity(scheme == .dark ? 0.14 : 0.09)
        return GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let low = pixel(bounds.start, width: width, in: window)
            let high = pixel(bounds.end, width: width, in: window)
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(band)
                    .frame(width: max(0, high - low)).offset(x: low)
                Canvas { context, size in
                    drawWaveform(context, size: size, window: window, duration: duration,
                                 levels: levels, selectionStart: low, selectionEnd: high)
                }
                boundaryHandle(at: low, width: width, height: height)
                boundaryHandle(at: high, width: width, height: height)
                if window.duration > 0, window.start <= playheadTime, playheadTime <= window.end {
                    playhead(at: pixel(playheadTime, width: width, in: window), width: width, height: height)
                }
                if waveformFocused {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(1)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .gesture(waveGesture(width: width))
            .coordinateSpace(name: "lyric-waveform")
            .clipped()
            .allowsHitTesting(model.playable)
        }
        .frame(minHeight: stretches ? 190 : 76, maxHeight: stretches ? .infinity : 76)
        .focusable(model.playable)
        .focused($waveformFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            nudgePlayhead(by: press.key == .rightArrow ? 0.01 : -0.01)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("波形播放位置")
        .accessibilityValue(Text(verbatim: playheadSeconds))
        .accessibilityAdjustableAction { direction in
            nudgePlayhead(by: direction == .increment ? 0.1 : -0.1)
        }
        .help("拖动蓝色播放头定位，左右方向键微调，红色手柄调整句界")
    }

    /// Amplitude band sits between y 24 and 68 (centre 46, half 22), leaving
    /// the top lane (0–20) to the playhead handle and the bottom to the handle
    /// pins. Ladder: selection band < unselected < selected < boundary < playhead.
    private func drawWaveform(_ context: GraphicsContext, size: CGSize, window: Span, duration: Double,
                              levels: [Float], selectionStart: CGFloat, selectionEnd: CGFloat) {
        let center: CGFloat = stretches ? size.height / 2 : 46
        let halfHeight: CGFloat = stretches ? max(16, size.height / 2 - 26) : 22
        let gridTop: CGFloat = stretches ? 24 : 20
        let gridBottom: CGFloat = stretches ? size.height - 12 : 72
        let gridInk = scheme == .dark ? Color.white.opacity(0.07) : Color.primary.opacity(0.06)
        var grid = Path()
        for index in 1...7 {
            let x = min(size.width - 1, 34 * CGFloat(index))
            grid.move(to: CGPoint(x: x, y: gridTop))
            grid.addLine(to: CGPoint(x: x, y: gridBottom))
        }
        grid.move(to: CGPoint(x: 0, y: center))
        grid.addLine(to: CGPoint(x: size.width, y: center))
        context.stroke(grid, with: .color(gridInk), lineWidth: 1)
        guard window.duration > 0, duration > 0, !levels.isEmpty else { return }

        let columns = max(2, Int(size.width / 2.5))
        let top = (0...columns).map { index -> CGPoint in
            let fraction = Double(index) / Double(columns)
            let time = window.start + fraction * window.duration
            let bucket = min(levels.count - 1, Int(time / duration * Double(levels.count)))
            let level = CGFloat(levels[bucket])
            let amplitude = level.isFinite ? sqrt(max(0, min(1, level))) * halfHeight : 0
            return CGPoint(x: fraction * size.width, y: center - amplitude)
        }
        var envelope = Path()
        envelope.addLines(top)
        for point in top.reversed() {
            envelope.addLine(to: CGPoint(x: point.x, y: 2 * center - point.y))
        }
        envelope.closeSubpath()

        let baseColor = scheme == .dark ? Color.white.opacity(0.18) : Color.primary.opacity(0.16)
        context.fill(envelope, with: .color(baseColor))
        guard selectionEnd > selectionStart else { return }
        var selected = context
        selected.clip(to: Path(CGRect(x: selectionStart, y: 0, width: selectionEnd - selectionStart, height: size.height)))
        // Flat rose, not full-saturation red: separation from the boundary
        // handles comes from the 1 pt seam and the saturation step, not value.
        selected.fill(envelope, with: .color(accent.opacity(scheme == .dark ? 0.62 : 0.55)))
    }

    private func pixel(_ time: Double, width: Double, in window: Span) -> Double {
        max(0, min(width, (time - window.start) / max(0.001, window.duration) * width))
    }

    /// 3 pt handle (y 12→66) with a 1 pt seam each side and a 7 pt pin at the
    /// bottom; stays out of the 0–20 lane the playhead handle owns.
    private func boundaryHandle(at x: Double, width: Double, height: CGFloat) -> some View {
        let handleHeight: CGFloat = stretches ? max(54, height - 22) : 54
        return ZStack {
            Capsule().fill(seam).frame(width: 5, height: handleHeight)
            Capsule().fill(accent).frame(width: 3, height: handleHeight)
        }
        .frame(height: handleHeight)
        .overlay(alignment: .bottom) {
            ZStack {
                Circle().fill(seam).frame(width: 9, height: 9)
                Circle().fill(accent).frame(width: 7, height: 7)
            }
        }
        .position(x: min(width - 2.5, max(2.5, x)), y: 12 + handleHeight / 2)
    }

    private var playheadSeconds: String {
        playheadTime.formatted(.number.grouping(.never).precision(.fractionLength(3)))
    }

    /// 2 pt blue line (y 8→72) with a 1 pt seam, 14×16 head with 2 pt ring and
    /// two 8×1.5 grip slits in the seam colour; head centred at y=10.
    private func playhead(at x: Double, width: Double, height: CGFloat) -> some View {
        let isScrubbing: Bool
        if case .playhead = waveEdit { isScrubbing = true } else { isScrubbing = false }
        let lineHeight: CGFloat = stretches ? max(64, height - 12) : 64
        let lineCenter = 8 + lineHeight / 2

        return ZStack(alignment: .topLeading) {
            Capsule().fill(seam).frame(width: 4, height: lineHeight)
                .position(x: x, y: lineCenter)
            Capsule().fill(playheadColor).frame(width: 2, height: lineHeight)
                .position(x: x, y: lineCenter)
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(seam).frame(width: 18, height: 20)
                RoundedRectangle(cornerRadius: 4).fill(playheadColor).frame(width: 14, height: 16)
                    .overlay {
                        VStack(spacing: 2.5) {
                            Capsule().frame(width: 8, height: 1.5)
                            Capsule().frame(width: 8, height: 1.5)
                        }
                        .foregroundStyle(seam)
                    }
            }
            .position(x: min(width - 9, max(9, x)), y: 10)
            if isScrubbing {
                Text(verbatim: playheadSeconds)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(seam)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(playheadColor, in: RoundedRectangle(cornerRadius: 5))
                    .position(x: x < width / 2 ? min(width - 36, x + 44) : max(36, x - 44), y: stretches ? height - 13 : 63)
            }
        }
        .allowsHitTesting(false)
    }

    private func waveGesture(width: Double) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("lyric-waveform"))
            .updating($waveEdit) { value, edit, _ in edit = waveformEdit(value, width: width) }
            .onEnded { value in
                guard model.playable, model.phrases.contains(where: { $0.id == phrase.id }) else { return }
                switch waveformEdit(value, width: width) {
                case .playhead(let time):
                    waveformFocused = true
                    model.seekForCalibration(time, phraseID: phrase.id)
                case .boundary(let span):
                    if model.editingPhraseID != phrase.id { model.editPhrase(phrase.id, editText: false) }
                    model.setBounds(span)
                }
            }
    }

    private func waveformEdit(_ value: DragGesture.Value, width: Double) -> WaveEdit {
        let window = window
        let span = base
        let low = pixel(span.start, width: width, in: window)
        let high = pixel(span.end, width: width, in: window)
        let leftDistance = abs(value.startLocation.x - low)
        let rightDistance = abs(value.startLocation.x - high)
        let movesBoundary = value.startLocation.y >= playheadHandleHeight
            && min(leftDistance, rightDistance) <= 8 && abs(value.translation.width) >= 2
        guard movesBoundary else {
            return .playhead(window.start + max(0, min(1, value.location.x / max(1, width))) * window.duration)
        }

        let movesStart = leftDistance <= rightDistance
        let edge = movesStart ? span.start : span.end
        let moved = min(window.end, max(window.start, edge + value.translation.width / max(1, width) * window.duration))
        return .boundary(movesStart ? Span(min(moved, span.end - 0.04), span.end) : Span(span.start, max(moved, span.start + 0.04)))
    }

    private func nudgePlayhead(by offset: Double) {
        guard model.playable else { return }
        model.seekForCalibration(min(window.end, max(window.start, model.position + offset)), phraseID: phrase.id)
    }

    private func fill(_ span: Span) {
        startText = formatSeconds(span.start)
        endText = formatSeconds(span.end)
    }

    private func formatSeconds(_ time: Double) -> String {
        String(format: "%.3f", time)
    }

    private func closeLyricEditor() {
        lyricFocus = false
        model.finishPhraseEdit()
    }

    @discardableResult
    private func saveExact() -> Bool {
        guard let start = Double(startText), let end = Double(endText) else {
            model.message = "请输入以秒为单位的数字。"
            return false
        }
        if model.editingPhraseID != phrase.id { model.editPhrase(phrase.id, editText: false) }
        return model.setBounds(Span(start, end))
    }

    private func commitText() {
        model.endLyricTyping()
    }
}

private struct InlineLyricFieldStyle: ViewModifier {
    let focused: Bool
    let stroke: Color
    let hairline: Color
    let fill: Color

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 36, alignment: .leading)
            .background(fill, in: shape)
            .overlay {
                shape.strokeBorder(focused ? stroke : hairline, lineWidth: focused ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
    }
}

/// One third of the 272×34 strip under the waveform: equal flex cells, whole
/// cell is the hit target, icon 12 + 4 pt gap, 12/600 ink1 for the single
/// primary cell and 12/500 ink2 for the neighbours; hover lifts ink to ink1
/// with a fill-2 wash. Disabled steps down to ink4 instead of fading the cell.
private struct WaveActionButton: View {
    let title: LocalizedStringKey
    let icon: String?
    let prominent: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var hovered = false

    init(_ title: LocalizedStringKey, icon: String? = nil, prominent: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.prominent = prominent
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Tabler(name: icon, size: 12) }
                Text(title)
                    .font(.system(size: 12, weight: prominent ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.primary.opacity(hovered && enabled ? (scheme == .dark ? 0.08 : 0.05) : 0))
            .contentShape(Rectangle())
            .overlay {
                if focused {
                    Rectangle()
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(1)
                        .allowsHitTesting(false)
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .focused($focused)
    }

    private var ink: Color {
        guard enabled else { return .primary.opacity(scheme == .dark ? 0.28 : 0.26) }
        if prominent { return .primary.opacity(scheme == .dark ? 0.92 : 0.88) }
        if hovered { return .primary.opacity(scheme == .dark ? 0.92 : 0.88) }
        return .primary.opacity(scheme == .dark ? 0.64 : 0.62)
    }
}
