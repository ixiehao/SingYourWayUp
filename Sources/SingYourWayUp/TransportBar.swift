import SingYourWayUpCore
import SwiftUI

/// 44 pt bottom bar with one job: play the whole song and scrub through it.
/// Per-line transport (red button, pass, next line) lives in the console, so
/// the bar no longer mirrors it. A 44 pt bar with three controls cannot be
/// mistaken for a second practice console.
struct TransportBar: View {
    @Bindable var model: PracticeModel
    let song: Song
    let accent: Color
    let surface: Color
    let isNarrow: Bool
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @State private var scrubbed: Double?
    @State private var showsShortcuts = false

    private var displayed: Double { scrubbed ?? model.position }

    var body: some View {
        HStack(spacing: isNarrow ? 8 : 12) {
            Button { model.toggleWholeSong() } label: {
                HStack(spacing: 5) {
                    Tabler(name: model.isWholeSongPlaying ? "player-pause" : "player-play", size: 13)
                    Text(model.isWholeSongPlaying ? "暂停" : "整首")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .buttonStyle(PracticeButtonStyle(compact: true, small: true))
            .frame(height: 28)
            .disabled(!model.playable)
            .help("从头听整首歌，不逐句循环")
            .accessibilityLabel(model.isWholeSongPlaying ? "暂停" : "听整首")
            .accessibilityIdentifier("transport-whole-song")

            Text(clockLabel(displayed))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .frame(width: isNarrow ? 42 : 46, alignment: .trailing)

            PhraseScrubber(duration: song.duration, position: displayed, phrases: song.phrases,
                           currentPhraseID: model.selected?.id, accent: accent, enabled: model.playable,
                           onBegin: {
                               guard model.song?.id == song.id else { return }
                               scrubbed = model.position
                           },
                           onMove: { time in
                               guard model.song?.id == song.id else { return }
                               if scrubbed == nil { scrubbed = model.position }
                               scrubbed = time
                           },
                           onEnd: { time in
                               guard model.song?.id == song.id else { return }
                               scrubbed = nil
                               model.seek(time)
                           },
                           onSelectPhrase: { id in
                               guard model.song?.id == song.id else { return }
                               scrubbed = nil
                               model.select(id, play: false)
                           })
                .frame(height: 20)
                .accessibilityLabel("播放位置")
                .accessibilityValue(Text(verbatim: clockLabel(displayed, precise: true)))
                .accessibilityIdentifier("transport-scrubber")

            Text(clockLabel(song.duration))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: isNarrow ? 34 : 38, alignment: .leading)

            Button { showsShortcuts = true } label: {
                HStack(spacing: 5) {
                    Tabler(name: "keyboard", size: 14)
                    if !isNarrow {
                        Text("快捷键").font(.system(size: 11, weight: .medium)).lineLimit(1)
                    }
                }
            }
            .buttonStyle(PracticeButtonStyle(quiet: true))
            .frame(height: 28)
            .help("键盘快捷键")
            .accessibilityLabel("快捷键")
            .accessibilityIdentifier("transport-shortcuts")
            .popover(isPresented: $showsShortcuts, arrowEdge: .top) {
                ShortcutPopover(showsPass: model.tracksPass).environment(\.locale, locale)
            }
        }
        .frame(height: isNarrow ? 40 : 44)
        .padding(.horizontal, isNarrow ? 14 : 20)
        .background(surface)
        .overlay(alignment: .top) {
            Rectangle().fill(.primary.opacity(0.08)).frame(height: 1).accessibilityHidden(true)
        }
    }
}

/// The song scrubber drawn with the app's tokens: 4 pt track, phrase ticks,
/// a red band for the selected phrase and an 11 pt knob. Native `Slider`
/// could not show where the lines are, which is the one thing this bar is for.
private struct PhraseScrubber: View {
    let duration: Double
    let position: Double
    let phrases: [Phrase]
    let currentPhraseID: UUID?
    let accent: Color
    let enabled: Bool
    let onBegin: () -> Void
    let onMove: (Double) -> Void
    let onEnd: (Double) -> Void
    /// Double-click on a phrase tick makes that phrase the current one.
    let onSelectPhrase: (UUID) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let fraction = duration > 0.01 ? min(1, max(0, position / duration)) : 0
            let x = width * fraction
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(scheme == .dark ? 0.13 : 0.10))
                    .frame(height: 4)
                Capsule()
                    .fill(Color.primary.opacity(scheme == .dark ? 0.42 : 0.34))
                    .frame(width: x, height: 4)
                ForEach(timedPhrases) { phrase in
                    if let span = phrase.span, duration > 0.01 {
                        let startX = width * min(1, max(0, span.start / duration))
                        Rectangle()
                            .fill(Color.primary.opacity(0.24))
                            .frame(width: 1, height: 8)
                            .offset(x: startX)
                    }
                }
                if let current = timedPhrases.first(where: { $0.id == currentPhraseID })?.span, duration > 0.01 {
                    let startX = width * min(1, max(0, current.start / duration))
                    let endX = width * min(1, max(0, current.end / duration))
                    RoundedRectangle(cornerRadius: 2)
                        .fill(accent.opacity(0.88))
                        .frame(width: max(3, endX - startX), height: 4)
                        .offset(x: startX)
                }
                Circle()
                    .fill(scheme == .dark ? Color(red: 0.894, green: 0.906, blue: 0.941) : .white)
                    .frame(width: 11, height: 11)
                    .overlay {
                        Circle().strokeBorder(Color.primary.opacity(scheme == .dark ? 0.20 : 0.28), lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.18), radius: 1.2, y: 0.8)
                    .offset(x: min(width - 11, max(0, x - 5.5)))
            }
            .frame(width: width, height: 20)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard enabled else { return }
                        if dragging == false { dragging = true; onBegin() }
                        onMove(time(at: value.location.x, width: width))
                    }
                    .onEnded { value in
                        dragging = false
                        guard enabled else { return }
                        onEnd(time(at: value.location.x, width: width))
                    }
            )
            // Double-click a tick to make that line the current one (without
            // starting the whole song). SpatialTapGesture runs alongside the
            // drag so scrubbing keeps working.
            .simultaneousGesture(
                SpatialTapGesture(count: 2)
                    .onEnded { value in
                        guard enabled, duration > 0.01 else { return }
                        let target = time(at: value.location.x, width: width)
                        if let phrase = phrase(at: target) {
                            onSelectPhrase(phrase.id)
                        }
                    }
            )
        }
        .focusable(enabled)
        .focusEffectDisabled()
        .accessibilityElement(children: .ignore)
        .accessibilityAdjustableAction { direction in
            guard enabled, duration > 0.01 else { return }
            let delta = direction == .increment ? 2.0 : -2.0
            onEnd(min(duration, max(0, position + delta)))
        }
        .opacity(enabled ? 1 : 0.45)
    }

    @State private var dragging = false

    private var timedPhrases: [Phrase] {
        phrases.filter { $0.span != nil }
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        let fraction = min(1, max(0, x / max(1, width)))
        return fraction * max(0, duration)
    }

    /// The line under a time position: the phrase whose span contains it, or
    /// the nearest phrase start when the click lands in a gap.
    private func phrase(at time: Double) -> Phrase? {
        let timed = timedPhrases
        if let inside = timed.first(where: { phrase in
            guard let span = phrase.span else { return false }
            return time >= span.start && time < span.end
        }) { return inside }
        return timed.min { first, second in
            abs((first.span?.start ?? 0) - time) < abs((second.span?.start ?? 0) - time)
        }
    }
}

/// Keyboard reference opened from the bottom bar. Kept short on purpose: the
/// keys shown here are the ones the practice loop actually uses.
private struct ShortcutPopover: View {
    /// Whether the opt-in "学习过关" row (⌘↩ 过关) is listed.
    var showsPass = false
    @Environment(\.colorScheme) private var scheme

    private struct Row: Identifiable {
        let id = UUID()
        let keys: [String]
        let title: LocalizedStringKey
    }

    private var rows: [Row] {
        var rows: [Row] = [
            .init(keys: ["空格"], title: "唱这句 / 暂停"),
            .init(keys: ["⏎"], title: "下句")
        ]
        if showsPass {
            rows.append(.init(keys: ["⌘↩"], title: "过关"))
        }
        rows += [
            .init(keys: ["←", "→"], title: "上一句 / 下一句"),
            .init(keys: ["L"], title: "循环当前句"),
            .init(keys: ["E"], title: "校准当前句"),
            .init(keys: ["Esc"], title: "完成校准"),
            .init(keys: ["⌘↑", "⌘↓"], title: "上一句 / 下一句"),
            .init(keys: ["⌘E"], title: "编辑当前歌词…"),
            .init(keys: ["⌥⌘Z"], title: "撤销歌词与句界修改"),
            .init(keys: ["⌘O"], title: "添加歌曲…"),
            .init(keys: ["⇧⌘O"], title: "打开歌词…")
        ]
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("快捷键")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
            ForEach(rows) { row in
                HStack(spacing: 8) {
                    HStack(spacing: 3) {
                        ForEach(row.keys, id: \.self) { PhraseKeycap(text: $0, style: .large) }
                    }
                    .frame(width: 74, alignment: .leading)
                    Text(row.title)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.primary.opacity(scheme == .dark ? 0.90 : 0.86))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(height: 24)
            }
        }
        .padding(14)
        .frame(width: 280)
    }
}
