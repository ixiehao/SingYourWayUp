import AppKit
import SingYourWayUpCore
import SwiftUI
import UniformTypeIdentifiers

struct PracticeView: View {
    @Bindable var model: PracticeModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.locale) private var locale
    @AppStorage("followLyricsDuringPlayback") private var followsPlayback = true
    @AppStorage("showLyricRomanization") private var showsRomanization = true
    @AppStorage("lyricTextSizes") private var lyricSizes = LyricTextSizes()
    @AppStorage(PracticeModel.breakHintDisabledKey) private var loopHintDisabled = false
    @State private var windowWidth: CGFloat = 1060
    @State private var lyricCardWidth: CGFloat = 500
    @State private var dropTarget = false
    @State private var scrubbedPosition: Double?
    @State private var timingEdit: SongTimingEdit?
    @State private var structureEdit: LyricStructureEdit?
    @State private var onlineLyricsSong: Song?
    @State private var selectedUpdates = Set<UUID>()
    @State private var calibrationLanguage: SongLanguage = .auto
    @State private var requestedDictionary = false
    @State private var showsMoreParams = false
    @State private var showsPronunciation = false
    @State private var showsPitchDetails = false
    @State private var showsVocalCare = false
    @FocusState private var consoleFocused: Bool

    private var isScrubbingPlayhead: Bool { scrubbedPosition != nil }
    /// v3 breakpoint: at the 880 pt minimum the library column narrows to 184
    /// and the transport bar drops its labels; above 980 the full 206 pt column
    /// returns.
    private var isNarrow: Bool { windowWidth < 980 }
    /// Card-width breakpoints from the v2 lyric-card spec: below 360 the row
    /// stacks time above the lyric; below 300 the size group's percentage
    /// degrades to an icon as well.
    private var compactLyricRows: Bool { lyricCardWidth < 360 }
    private var narrowLyricCard: Bool { lyricCardWidth < 300 }

    private var accent: Color { scheme == .dark ? Color(red: 1.0, green: 0.44, blue: 0.48) : Color(red: 0.87, green: 0.16, blue: 0.24) }
    private var backdrop: Color { scheme == .dark ? Color(red: 0.082, green: 0.090, blue: 0.129) : Color(red: 0.975, green: 0.978, blue: 0.983) }
    private var surface: Color { scheme == .dark ? Color(red: 0.125, green: 0.141, blue: 0.196) : .white }
    private var sidebarSurface: Color { scheme == .dark ? Color(red: 0.110, green: 0.125, blue: 0.188) : Color(red: 0.945, green: 0.952, blue: 0.962) }
    private var reviewColor: Color { scheme == .dark ? Color(red: 0.89, green: 0.72, blue: 0.47) : Color(red: 0.48, green: 0.30, blue: 0.10) }
    private var playheadColor: Color {
        scheme == .dark ? Color(red: 0.50, green: 0.78, blue: 1.0) : Color(red: 0.12, green: 0.32, blue: 0.67)
    }
    /// Fill for the primary filled button. In dark mode `accent` is lightened so
    /// it reads as red text on a dark surface; a filled button keeps the deep
    /// red so its white label stays above 4.5:1.
    private var solidAccent: Color {
        scheme == .dark ? Color(red: 0.87, green: 0.16, blue: 0.24) : accent
    }
    private var ink2: Color { .primary.opacity(scheme == .dark ? 0.64 : 0.62) }
    private var hairline: Color { .primary.opacity(scheme == .dark ? 0.08 : 0.07) }
    private var fill1: Color { .primary.opacity(scheme == .dark ? 0.05 : 0.03) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                SongSidebar(model: model, accent: accent, surface: surface, backdrop: sidebarSurface, reviewColor: reviewColor)
                    .frame(width: isNarrow ? 184 : 206)
                Divider()
                if let song = model.song { workspace(song) }
                else { empty }
            }
            // The bottom bar has one job: play the whole song and scrub through
            // it. Per-line transport lives in the console, so the bar no longer
            // mirrors it.
            if let song = model.song {
                TransportBar(model: model, song: song, accent: accent, surface: surface, isNarrow: isNarrow)
            }
        }
        .background(backdrop)
        .tint(accent)
        .controlSize(.regular)
        .buttonStyle(PracticeButtonStyle())
        .overlay {
            if dropTarget && model.song != nil {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(accent, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                    .padding(7)
                    .allowsHitTesting(false)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $dropTarget, perform: handleDrop)
        .onReceive(Timer.publish(every: 0.065, on: .main, in: .common).autoconnect()) { _ in
            if model.isPlaying { model.tick() }
        }
        .onChange(of: model.selected) { _, _ in
            showsPronunciation = false
            model.feedback.updateRange(model: model)
            if model.viewMode == .practice, model.editingPhraseID == nil { consoleFocused = true }
        }
        .onChange(of: model.song?.id) {
            model.showCalibrationLanguage = false
            structureEdit = nil
            onlineLyricsSong = nil
            scrubbedPosition = nil
            requestedDictionary = false
            showsMoreParams = false
            showsPronunciation = false
            showsPitchDetails = false
            showsVocalCare = false
        }
        .alert(AppBrand.name(in: locale), isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button(LocalizedStringResource("好").inLocale(locale), role: .cancel) { model.message = nil }
        } message: {
            Text(verbatim: model.message?.inLocale(locale) ?? "")
        }
        .sheet(isPresented: $model.showSource) { sourceSheet.environment(\.locale, locale) }
        .sheet(isPresented: Binding(get: { model.batchResult != nil }, set: { if !$0 { model.batchResult = nil } })) {
            if let result = model.batchResult { batchReport(result).environment(\.locale, locale) }
        }
        .sheet(item: $model.libraryAlignmentReport) { result in
            LibraryAlignmentSummary(result: result, reviewCount: model.reviewableSongIDs(for: result).count,
                                    supplementCount: model.supplementalSongIDs(for: result).count, accent: accent,
                                    review: { model.reviewLibraryAlignment(result) }, supplement: { model.supplementLibraryAlignment(result) },
                                    dismiss: { model.libraryAlignmentReport = nil })
                .environment(\.locale, locale)
        }
        .sheet(isPresented: $model.showModels) {
            DependencyPanel(model: model, showsDone: true)
                .padding(22).frame(width: 570)
                .background(backdrop)
                .environment(\.locale, locale)
        }
        .sheet(isPresented: $model.showAlignmentPreview) { alignmentSheet.environment(\.locale, locale) }
        .sheet(isPresented: $model.showCalibrationLanguage) { calibrationLanguageSheet.environment(\.locale, locale) }
        .sheet(item: $onlineLyricsSong) { song in
            OnlineLyricsView(song: song, accent: accent) { try model.saveOnlineLyrics($0, for: song.id) }
                .environment(\.locale, locale)
        }
        .sheet(item: $structureEdit) { edit in
            switch edit {
            case .split(let phrase, let playhead):
                SplitLyricSheet(phrase: phrase, playhead: playhead, color: playheadColor) { cuts in
                    model.splitPhrase(phrase, at: cuts, playhead: playhead)
                }.environment(\.locale, locale)
            case .merge(let first, let second, let withPrevious):
                MergeLyricSheet(first: first, second: second, withPrevious: withPrevious, accent: accent) {
                    model.mergeWithNext(first, next: second)
                }.environment(\.locale, locale)
            }
        }
        .sheet(item: $timingEdit) { edit in
            switch edit {
            case .offset(let song):
                OffsetLyricsSheet(song: song, highlight: accent) { seconds in
                    guard model.song?.id == song.id, model.batchProgress == nil else { return false }
                    model.offsetTimes(by: seconds)
                    return true
                }.environment(\.locale, locale)
            case .restore(let song):
                RestoreLyricsTimingSheet(highlight: accent) {
                    guard model.song?.id == song.id, model.batchProgress == nil else { return false }
                    model.restoreImportedTimes()
                    return true
                }.environment(\.locale, locale)
            }
        }
    }

    private var empty: some View {
        let importAccent = scheme == .dark ? Color(red: 0.76, green: 0.13, blue: 0.25) : accent
        return WelcomeView(surface: surface, accent: accent, dropTarget: dropTarget, notice: model.notice) {
            if let progress = model.batchProgress {
                batchProgressView(progress)
            } else if model.isLoading {
                ProgressView().controlSize(.small)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: PhraseControl.spacing) { welcomeActions(importAccent) }
                    VStack(alignment: .leading, spacing: PhraseControl.spacing) { welcomeActions(importAccent) }
                }
            }
        }
    }

    @ViewBuilder private func welcomeActions(_ color: Color) -> some View {
        Button { model.chooseFiles() } label: {
            Label { Text("添加歌曲") } icon: { Tabler(name: "folder-open", size: 17) }
        }
        .buttonStyle(PracticeButtonStyle(highlight: color, prominent: true))
        .accessibilityIdentifier("welcome-import")

        Button {
            model.openDemo(title: LocalizedStringResource("跟唱示范").inLocale(locale))
        } label: {
            Label { Text("试唱示范") } icon: { Tabler(name: "player-play", size: 17) }
        }
        .accessibilityIdentifier("welcome-demo")
    }

    private func workspace(_ song: Song) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            songHeader(song)
            if let notice = model.notice {
                HStack {
                    Text(notice).font(.callout).foregroundStyle(.secondary)
                    if model.pendingLyrics != nil && !model.isPracticeDemo { Button("配对") { model.pairPending() } }
                }
            }
            if let notice = model.lyricFileNotice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }
            if model.throatRestNotice { throatRestBanner }
            if let progress = model.batchProgress { batchProgressView(progress) }
            else if model.isLoading { ProgressView().controlSize(.small) }
            if let progress = model.alignmentProgress, model.firstPlayablePhrase != nil {
                HStack(spacing: 12) {
                    ProgressView(value: progress) { Text(model.alignmentStage).font(.callout) }
                    Button("取消") { model.cancelAlignment(); model.notice = "已取消分析。" }
                }
            }
            if song.phrases.isEmpty {
                missingLyrics(for: song)
            } else if model.viewMode == .calibrate, model.firstPlayablePhrase != nil, let phrase = calibratePhrase {
                calibrationWorkspace(phrase)
                    .disabled(model.batchProgress != nil)
            } else {
                practiceWorkspace
                    .disabled(model.batchProgress != nil)
            }
        }
        .padding(.horizontal, isNarrow ? 14 : 20)
        .padding(.vertical, isNarrow ? 12 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var practiceWorkspace: some View {
        HStack(alignment: .top, spacing: isNarrow ? 12 : 16) {
            lyricList
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !model.phrases.isEmpty {
                practiceConsole
                    .frame(width: PracticePanel.width)
            }
        }
    }

    private var throatRestBanner: some View {
        PracticeNoticeCard(tone: .review, accent: accent, review: reviewColor,
                           title: Text("先停下来歇一歇"),
                           message: Text("嗓子不舒服时继续唱容易加重负担。先休息，多喝温水；如果休息 24 小时仍觉得紧、痛或沙哑，建议去看医生。")) {
            Button("知道了") { model.dismissThroatRestNotice() }
                .buttonStyle(PracticeButtonStyle(compact: true, small: true))
                .accessibilityIdentifier("dismiss-throat-rest")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("throat-rest-notice")
    }

    private func missingLyrics(for song: Song) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        return VStack(spacing: 18) {
            VStack(spacing: 12) {
                Tabler(name: "file-text", size: 27)
                    .foregroundStyle(accent)
                    .frame(width: 56, height: 56)
                    .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 15))
                Text("为这首歌添加歌词")
                    .font(.system(size: 23, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }
            HStack(spacing: PhraseControl.spacing) {
                Button { onlineLyricsSong = song } label: {
                    Label { Text("在线搜索歌词") } icon: { Tabler(name: "search", size: PhraseControl.icon) }
                }
                .buttonStyle(PracticeButtonStyle(highlight: accent, prominent: true, solid: solidAccent))
                .accessibilityIdentifier("find-online-lyrics")
                Button { model.chooseFiles(lyricsOnly: true) } label: {
                    Label { Text("打开歌词…") } icon: { Tabler(name: "folder-open", size: PhraseControl.icon) }
                }
                .accessibilityIdentifier("open-local-lyrics")
            }
            .disabled(model.isLoading || model.batchProgress != nil || model.libraryAlignmentProgress != nil)
            listenBeforeAlignment()
                .buttonStyle(PracticeButtonStyle(quiet: true, small: true))
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(surface, in: shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.07)).allowsHitTesting(false) }
    }

    private func batchProgressView(_ progress: BatchImportProgress) -> some View {
        HStack(spacing: PhraseControl.spacing) {
            ProgressView(value: Double(progress.completed), total: Double(progress.total)) {
                Text("正在添加歌曲 \(progress.completed) / \(progress.total)").font(.callout)
            }
            Button("停止添加") { model.cancelBatchImport() }
        }
    }

    private func batchReport(_ result: BatchImportResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(result.cancelled ? "批量添加已停止" : "批量添加结果").font(.title2.weight(.semibold))
            HStack(spacing: 12) {
                Text("新增 \(result.added) 首")
                Text("配对 \(result.paired) 份歌词")
                Text("已有 \(result.existing) 首")
            }
            .font(.callout).monospacedDigit()
            if !result.unreadable.isEmpty || !result.missingLyrics.isEmpty ||
                !result.unmatched.isEmpty || !result.existingLyrics.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        batchFiles("无法导入", names: result.unreadable)
                        batchFiles("缺少歌词的歌曲", names: result.missingLyrics)
                        batchFiles("未配对的歌词", names: result.unmatched)
                        batchFiles("已保留曲库里的歌词", names: result.existingLyrics)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 235)
            }
            HStack {
                Spacer()
                Button("完成") { model.batchResult = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 480)
        .buttonStyle(PracticeButtonStyle())
    }

    @ViewBuilder private func batchFiles(_ title: LocalizedStringKey, names: [String]) -> some View {
        if !names.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.semibold))
                ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                    Text(name).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
        }
    }

    // MARK: - Top bar

    /// Header keeps one row and one rhythm: 21 pt title, 4 pt gap, 11 pt
    /// metadata on the left; the mode switch (练唱 | 校准), "更多" and 设置 on the
    /// right. Long titles truncate with the full name in the tooltip.
    private func songHeader(_ song: Song) -> some View {
        HStack(alignment: .center, spacing: 12) {
            songHeading(song)
            Spacer(minLength: 8)
            if model.firstPlayablePhrase != nil {
                PhraseSegmented(options: [PracticeModel.PracticeViewMode.practice, .calibrate],
                                selection: Binding(get: { model.viewMode }, set: { mode in
                                    model.setViewMode(mode)
                                    if mode == .practice { consoleFocused = true }
                                }),
                                label: { $0 == .practice ? "练唱" : "校准" },
                                accessibilityTitle: "工作模式",
                                width: 120)
                    .disabled(model.batchProgress != nil)
                    .accessibilityIdentifier("view-mode")
            }
            songActions(song)
                .disabled(model.batchProgress != nil)
        }
        .frame(height: 56)
    }

    private func songHeading(_ song: Song) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(song.title)
                .font(.system(size: 21, weight: .semibold))
                .tracking(-0.2)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(song.title)
                .accessibilityAddTraits(.isHeader)
            songMetadata(song)
        }
    }

    private func songActions(_ song: Song) -> some View {
        let items = moreItems(song)
        return HStack(spacing: 0) {
            if !items.isEmpty {
                PhraseMenu(title: "更多", accessibilityTitle: "歌曲工具", items: items, quiet: true)
                    .accessibilityIdentifier("song-more-menu")
            }
            Rectangle()
                .fill(.primary.opacity(0.12))
                .frame(width: 1, height: 20)
                .padding(.horizontal, 6)
                .accessibilityHidden(true)
            SettingsLink {
                Label { Text("设置") } icon: { Tabler(name: "adjustments-horizontal", size: PhraseControl.icon) }
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize()
            }
            .buttonStyle(PracticeButtonStyle(quiet: true))
        }
    }

    /// Everything that acts on the song rather than on the current line lives
    /// in one menu: alignment, lyric tools, timing offset and vocal reference.
    private func moreItems(_ song: Song) -> [PhraseMenuItem] {
        var items: [PhraseMenuItem] = []
        let alignmentBusy = !model.playable || model.alignmentProgress != nil || model.libraryAlignmentProgress != nil
        if model.missingAudio {
            items.append(.init("重新关联音频…") { model.chooseFiles(relink: true) })
        }
        if song.lyrics != nil {
            if !items.isEmpty { items.append(.separator) }
            items.append(.init("自动校准…", enabled: !alignmentBusy) { model.startAlignment() })
            items.append(.init("预览自动校准…", enabled: model.playable && model.phrases.contains { $0.span != nil } && model.alignmentProgress == nil && model.libraryAlignmentProgress == nil) {
                model.startAlignment(applyWhenReady: false)
            })
            items.append(.init("校准语言…", enabled: model.playable && !model.phrases.isEmpty && model.alignmentProgress == nil) {
                model.showCalibrationLanguage = true
            })
            if model.playable, let first = model.phrases.first {
                items.append(.init("对齐第一句…") { model.editPhrase(first.id, editText: false) })
            }
            items.append(.separator)
            items.append(.init("用独立人声辅助校准…", enabled: model.playable && !model.phrases.isEmpty && model.alignmentProgress == nil) {
                model.chooseVocalReference()
            })
            if song.vocalReferenceURL != nil {
                items.append(.init("移除人声参考") { model.clearVocalReference() })
            }
            items.append(.separator)
            items.append(.init("查看原歌词…") { model.showSource = true })
            items.append(.init("替换歌词…") { model.chooseFiles(lyricsOnly: true) })
            if model.phrases.contains(where: { $0.span != nil }) {
                items.append(.separator)
                items.append(.init("整体偏移…") { timingEdit = .offset(song) })
                if song.lyrics?.lines.contains(where: { $0.start != nil }) == true {
                    items.append(.init("恢复导入时间…") { timingEdit = .restore(song) })
                }
            }
        }
        return items
    }

    // MARK: - Lyric card

    private var lyricList: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                if !model.phrases.isEmpty {
                    lyricHeaderBar(in: scroll)
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 10)
                    Divider()
                }
                if model.phrases.isEmpty {
                    Text("这份歌词没有可练唱的唱词。")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    lyricScroll(in: scroll)
                    lyricProgressFooter
                }
            }
        }
        .frame(minHeight: 95, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { lyricCardWidth = $0 }
        .background(surface, in: RoundedRectangle(cornerRadius: PracticePanel.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: PracticePanel.cardRadius)
                .strokeBorder(.primary.opacity(0.08))
                .allowsHitTesting(false)
        }
    }

    /// Card header: identity + size/assist/locate on row one, the three counted
    /// filter chips and the jump menu on row two.
    private func lyricHeaderBar(in scroll: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("歌词")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                LyricSizeControls(sizes: $lyricSizes, compact: narrowLyricCard)
                lyricAssistMenu(iconOnly: compactLyricRows)
                lyricLocateButton(in: scroll)
            }
            .frame(height: 24)
            HStack(spacing: 8) {
                PhraseFilterChipBar(model: model, accent: accent, reviewColor: reviewColor)
                Spacer(minLength: 4)
                jumpMenu
            }
            .frame(height: 24)
        }
    }

    /// Jump menu: the three ways into a line without hunting for it. "下一句没过的"
    /// and "抽一句" used to be standalone buttons; they now share one menu with
    /// "从头再来" and the follow-playback switch.
    private var jumpMenu: some View {
        let canDraw = model.phrases.contains { $0.span?.bounded(by: model.song?.duration ?? 0) != nil }
        var items: [PhraseMenuItem] = []
        // "下一句没过的" only makes sense when opt-in pass tracking is on;
        // with it off the menu starts at "从头再来".
        if model.tracksPass {
            let nextUnpassed = model.nextUnpassedPhrase
            items.append(.init("下一句没过的", enabled: nextUnpassed != nil && model.playable) { model.playNextUnpassedPhrase() })
        }
        items.append(.init("从头再来", enabled: model.playable) {
            if let first = model.firstPlayablePhrase { model.playPhrase(first) }
        })
        items.append(.init("抽一句", enabled: canDraw && model.batchProgress == nil) { model.drawPhrase() })
        items.append(.separator)
        items.append(.init("跟随播放", checked: followsPlayback) { followsPlayback.toggle() })
        return PhraseMenu(title: "跳句", accessibilityTitle: "跳句", items: items,
                          quiet: true, titleTint: .primary.opacity(scheme == .dark ? 0.64 : 0.62))
            .accessibilityIdentifier("practice-jump-menu")
    }

    private func lyricAssistMenu(iconOnly: Bool) -> some View {
        let usesCantonese = model.usesCantonesePronunciation
        return PhraseMenu(title: "显示辅助", icon: iconOnly ? "language" : nil, items: [
            .init("显示粤拼", checked: usesCantonese) {
                model.lyricSpeech.stop()
                model.change { $0.cantonesePronunciation = !usesCantonese }
            },
            .init("显示日语假名", checked: model.showsFurigana) { model.showsFurigana.toggle() },
            .init("显示罗马字发音", checked: showsRomanization) { showsRomanization.toggle() },
            .init("显示译文", checked: model.showsTranslations) { model.showsTranslations.toggle() }
        ], quiet: true, titleTint: .primary.opacity(scheme == .dark ? 0.64 : 0.62))
    }

    private func lyricLocateButton(in scroll: ScrollViewProxy) -> some View {
        PhraseIconButton(title: "定位当前句", icon: "current-location") {
            centerCurrentLyric(in: scroll)
        }
        .disabled(model.lyricInView == nil)
    }

    /// 10-segment progress strip along the bottom of the card: passed lines are
    /// ink, the selected line is the one accent segment, and the counts sit on
    /// the right so "how many left" is readable without counting segments.
    private var lyricProgressFooter: some View {
        let total = model.phrases.count
        let passed = model.phrases.count { $0.practiceState == .passed }
        let review = model.phrases.count { $0.needsBoundaryReview }
        let selectedID = model.selected?.id ?? model.highlightedLyric?.id
        let current = selectedID.flatMap { id in model.phrases.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        // With pass tracking off the strip stays as a position cue and the
        // count reads "第 2 / 3 句" instead of "已过关 1 / 3".
        let summary = model.tracksPass
            ? LocalizedStringResource("已过关 \(passed) / \(total)").inLocale(locale)
            : LocalizedStringResource("第 \(current) / \(total) 句").inLocale(locale)
        return VStack(spacing: 0) {
            Rectangle().fill(hairline).frame(height: 1).accessibilityHidden(true)
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    ForEach(model.phrases) { phrase in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(segmentFill(phrase, selectedID: selectedID))
                            .frame(maxWidth: .infinity)
                            .frame(height: 6)
                    }
                }
                .accessibilityHidden(true)
                Text(verbatim: summary)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                if review > 0 {
                    Text(verbatim: LocalizedStringResource("待校准 \(review)").inLocale(locale))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(reviewColor)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .frame(height: 40)
            .padding(.horizontal, 12)
        }
    }

    private func segmentFill(_ phrase: Phrase, selectedID: UUID?) -> Color {
        if phrase.id == selectedID { return accent }
        if model.tracksPass, phrase.practiceState == .passed { return .primary.opacity(scheme == .dark ? 0.66 : 0.62) }
        return .primary.opacity(scheme == .dark ? 0.14 : 0.11)
    }

    private func lyricScroll(in scroll: ScrollViewProxy) -> some View {
        let overlapping = LyricTimeline.overlappingFollowers(in: model.phrases)
        let hasTimedRows = model.firstPlayablePhrase != nil
        let rows = model.visiblePhrases
        return ScrollView {
            if rows.isEmpty {
                Text(emptyFilterMessage)
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 24)
            } else {
                LazyVStack(spacing: 4) {
                    ForEach(rows) { phrase in
                        lyricRow(phrase, overlapsPrevious: overlapping.contains(phrase.id), hasTimedRows: hasTimedRows)
                            .id(phrase.id)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
            }
        }
        .onAppear { centerCurrentLyric(in: scroll) }
        .onChange(of: followsPlayback) { _, follows in
            if follows { centerCurrentLyric(in: scroll) }
        }
        .onChange(of: showsRomanization) {
            if followsPlayback || model.practiceMode { centerCurrentLyric(in: scroll) }
        }
        .onChange(of: model.usesCantonesePronunciation) {
            if followsPlayback || model.practiceMode { centerCurrentLyric(in: scroll) }
        }
        .onChange(of: lyricSizes) {
            if model.isPlaying, followsPlayback || model.practiceMode { centerCurrentLyric(in: scroll) }
        }
        .onChange(of: model.practiceMode) { _, practicing in
            if practicing || followsPlayback { centerCurrentLyric(in: scroll) }
        }
        .onChange(of: model.lyricInView) {
            if !isScrubbingPlayhead, followsPlayback || model.practiceMode || !model.isPlaying {
                centerCurrentLyric(in: scroll)
            }
        }
        .onChange(of: model.lyricNavigationRevision) {
            if !isScrubbingPlayhead { centerCurrentLyric(in: scroll) }
        }
        .onChange(of: isScrubbingPlayhead) { _, scrubbing in
            if !scrubbing { centerCurrentLyric(in: scroll) }
        }
        .onChange(of: model.practiceFilter) { _, _ in centerCurrentLyric(in: scroll) }
    }

    private var emptyFilterMessage: LocalizedStringKey {
        switch model.practiceFilter {
        case .all: return "这份歌词没有可练唱的唱词。"
        case .notPassed: return "未过关的句子都练完了。"
        case .needsReview: return "没有待校准的句子了。"
        case .hard: return "还没有标为难句的句子。"
        }
    }

    private func centerCurrentLyric(in scroll: ScrollViewProxy) {
        guard !model.hidesCurrentFromAutoScroll else { return }
        guard let id = model.lyricInView else { return }
        guard model.visiblePhrases.contains(where: { $0.id == id }) else { return }
        scroll.scrollTo(id, anchor: model.editingPhraseID == id ? .top : .center)
    }

    private func lyricRow(_ phrase: Phrase, overlapsPrevious: Bool, hasTimedRows: Bool) -> some View {
        let editing = phrase.id == model.editingPhraseID
        let selected = phrase.id == model.highlightedLyric?.id
        let needsReview = phrase.needsBoundaryReview || overlapsPrevious
        let hardTitle: LocalizedStringKey = phrase.hardMarkedAt == nil ? "标为难句" : "取消难句标记"
        return HStack(alignment: .top, spacing: 4) {
            if model.tracksPass {
                practiceStateButton(phrase)
                    // 24 pt hit centred on the first lyric line (y=20 in a 40 pt row):
                    // the row's 7 pt padding + half of the 26 pt line box = 20.
                    // In a compact row the lyric line starts at 7 + 18 + 2 = 27,
                    // so its hit sits at 27 + 13 - 12 = 28.
                    .padding(.top, compactLyricRows ? 28 : 8)
            }
            Button {
                model.select(phrase.id, play: phrase.span != nil || hasTimedRows)
            } label: {
                Group {
                    if compactLyricRows {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                lyricTimestamp(phrase)
                                Spacer(minLength: 0)
                                lyricTrailingCluster(phrase, overlapsPrevious: overlapsPrevious,
                                                     needsReview: needsReview, hasTimedRows: hasTimedRows)
                            }
                            .frame(height: 18)
                            lyricText(phrase, selected: selected)
                        }
                    } else {
                        // Fixed 52 pt clock column plus an 8 pt seam: the lyric
                        // column starts at card x=104 instead of drifting with
                        // the clock's intrinsic width.
                        HStack(alignment: .top, spacing: 8) {
                            lyricTimestamp(phrase)
                                .frame(width: 52, alignment: .leading)
                                .padding(.top, 5)
                            lyricText(phrase, selected: selected)
                            lyricTrailingCluster(phrase, overlapsPrevious: overlapsPrevious,
                                                 needsReview: needsReview, hasTimedRows: hasTimedRows)
                                .padding(.top, 3)
                        }
                    }
                }
                // 7 pt vertical padding: the 17 pt CJK line box measures 26 pt,
                // so 26 + 14 lands on the 40 pt row beat (44 with the 4 pt gap).
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenu {
                ForEach(LyricStructureAction.allCases, id: \.self) { action in
                    Button { editLyricStructure(action, for: phrase.id) } label: {
                        Text(verbatim: action.title.inLocale(locale))
                    }
                    .disabled(action.draft(for: phrase.id, in: model.phrases, playhead: model.position) == nil)
                }
                Menu("句子语言") {
                    ForEach(SongLanguage.allCases, id: \.self) { language in
                        Button {
                            model.change { song in
                                if let index = song.phrases.firstIndex(where: { $0.id == phrase.id }) {
                                    song.phrases[index].language = language == .auto ? nil : language
                                }
                            }
                        } label: { Text(language.title) }
                    }
                }
                Divider()
                Button(hardTitle) { model.toggleHardMark(for: phrase.id) }
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 4)
        .background(PhraseRowBackground(selected: selected || editing, radius: 8))
        .overlay(alignment: .leading) {
            if selected && !editing {
                // A rail, not a pill: it marks the row without reading as
                // progress. While editing, the blue frame takes over so the row
                // never carries a red rail and a blue border at once.
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(accent)
                    .frame(width: 3)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            if editing {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(playheadColor.opacity(scheme == .dark ? 0.62 : 0.66), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Three states, three shapes: empty ring (not started), ring with red core
    /// (practicing), solid ink disc with a white check (passed). Red stays for
    /// the selected rail and the hard-mark dot so a passed library does not
    /// turn into a wall of red.
    private func practiceStateButton(_ phrase: Phrase) -> some View {
        let state = phrase.practiceState ?? .notStarted
        let ink = Color.primary.opacity(scheme == .dark ? 0.64 : 0.62)
        let ring = Color.primary.opacity(scheme == .dark ? 0.38 : 0.34)
        let title: LocalizedStringResource
        switch state {
        case .notStarted: title = "未练 · 点击标为在练"
        case .practicing: title = "在练 · 点击标为已过关"
        case .passed: title = "已过关 · 点击清除标记"
        }
        var description = title.inLocale(locale)
        if phrase.hardMarkedAt != nil { description += " · " + LocalizedStringResource("难句").inLocale(locale) }
        return Button {
            model.cyclePracticeState(for: phrase.id)
        } label: {
            ZStack {
                switch state {
                case .notStarted:
                    Circle().strokeBorder(ring, lineWidth: 1.5).frame(width: 15, height: 15)
                case .practicing:
                    Circle().strokeBorder(ink, lineWidth: 1.5).frame(width: 15, height: 15)
                    Circle().fill(accent).frame(width: 7, height: 7)
                case .passed:
                    Circle().fill(ink).frame(width: 15, height: 15)
                    Tabler(name: "check", size: 10).foregroundStyle(.white)
                }
                if phrase.hardMarkedAt != nil {
                    ZStack {
                        Circle().fill(surface).frame(width: 8, height: 8)
                        Circle().fill(accent).frame(width: 5, height: 5)
                    }
                    .offset(x: 7, y: -6)
                }
            }
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(description)
        .accessibilityLabel(Text(verbatim: description))
        .accessibilityIdentifier("practice-state-\(phrase.id.uuidString)")
    }

    /// The hard mark now lives in the trailing cluster as a compact capsule, so
    /// it can no longer overrun the 52 pt clock column.
    @ViewBuilder private func hardMarkTag(_ phrase: Phrase) -> some View {
        if phrase.hardMarkedAt != nil {
            Text("难")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(accent)
                .frame(width: 20, height: 18)
                .background(accent.opacity(scheme == .dark ? 0.16 : 0.10), in: RoundedRectangle(cornerRadius: 6))
                .help("已标为难句")
                .accessibilityLabel("难句")
        }
    }

    @ViewBuilder private func lyricCueMarks(_ phrase: Phrase) -> some View {
        if let cues = phrase.breathCues, !cues.isEmpty {
            HStack(spacing: 2) {
                ForEach(Array(cues.enumerated()), id: \.offset) { _, _ in
                    Text(verbatim: "∨")
                        .font(.system(size: 10, weight: .bold))
                        .tracking(2)
                        .foregroundStyle(Color.primary.opacity(0.46))
                        .help("建议在这里吸气")
                        .accessibilityLabel("建议在这里吸气")
                }
            }
        }
    }

    /// Order [∨] [难] [badge], all one step below the lyric in weight.
    @ViewBuilder
    private func lyricTrailingCluster(_ phrase: Phrase, overlapsPrevious: Bool, needsReview: Bool, hasTimedRows: Bool) -> some View {
        HStack(spacing: 6) {
            lyricCueMarks(phrase)
            hardMarkTag(phrase)
            lyricBadge(phrase, overlapsPrevious: overlapsPrevious, needsReview: needsReview, hasTimedRows: hasTimedRows)
        }
    }

    private func editLyricStructure(_ action: LyricStructureAction, for id: UUID) {
        guard model.batchProgress == nil, model.phrases.contains(where: { $0.id == id }) else { return }
        model.pause()
        model.endLyricTyping()
        structureEdit = action.draft(for: id, in: model.phrases, playhead: model.position)
    }

    /// Time stays in the monospaced secondary ink: the row is marked as
    /// selected by its fill and leading bar, not by turning the clock red.
    private func lyricTimestamp(_ phrase: Phrase) -> some View {
        Text(phrase.span.map { clockLabel($0.start, precise: true) } ?? "—")
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(Color.primary.opacity(scheme == .dark ? 0.64 : 0.62))
            .lineLimit(1)
    }

    /// Badge capsule: 18 pt tall, 11 pt medium, single line. Calibration and
    /// overlap warnings take the review tint with a leading dot; everything
    /// else is a neutral capsule one tier above the surface.
    @ViewBuilder
    private func lyricBadge(_ phrase: Phrase, overlapsPrevious: Bool, needsReview: Bool, hasTimedRows: Bool) -> some View {
        let hasDetails = model.editingPhraseID != nil
        let isRoutineEstimate = !overlapsPrevious && phrase.source == .estimated && (phrase.issue == nil || phrase.issue == "句尾估算")
        if hasDetails || (hasTimedRows && !isRoutineEstimate),
           let badge = phrase.issue ?? (overlapsPrevious ? "与前一句时间重叠" : phrase.badge)
            ?? (needsReview ? "待校准" : nil) {
            let label = LocalizedStringKey(badge)
            let ink = needsReview ? reviewColor : Color.primary.opacity(scheme == .dark ? 0.64 : 0.62)
            // Capsule width caps at 120 pt; longer labels truncate at the tail
            // and the full text stays available via the tooltip.
            let textCap: CGFloat = needsReview ? 120 - 7 * 2 - 5 - 4 : 120 - 7 * 2
            HStack(spacing: 4) {
                if needsReview {
                    Circle().fill(reviewColor).frame(width: 5, height: 5)
                }
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: textCap, alignment: .leading)
            }
            .padding(.horizontal, 7)
            .frame(height: 18)
            .background(needsReview ? reviewColor.opacity(scheme == .dark ? 0.12 : 0.08)
                                    : Color.primary.opacity(scheme == .dark ? 0.08 : 0.05),
                        in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(needsReview ? reviewColor.opacity(scheme == .dark ? 0.30 : 0.28)
                                              : Color.primary.opacity(scheme == .dark ? 0.08 : 0.07),
                                  lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .help(label)
        }
    }

    /// Type ladder: lyric 17/ink1 → ruby 10/ink3 → romanization 13/ink2 →
    /// translation 12/ink3, all pinned to the lyric column; the 17 pt lyric
    /// line box measures 26 pt, so with the row's 7 pt padding single-line
    /// rows sit on the 40 pt beat (see `lyricRow`).
    @ViewBuilder
    private func lyricText(_ phrase: Phrase, selected: Bool) -> some View {
        let cantonese = usesCantonese(for: phrase)
        if model.drawnPhraseID == phrase.id, !model.drawnLyricsRevealed {
            Text("抽到的这一句先不显示歌词，听完再唱。")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            let readsRuby = model.showsFurigana && JapaneseReading.applies(to: phrase, trackLanguage: model.lyricLanguage)
            let readsRoman = cantonese || showsRomanization
            let translation = model.showsTranslations ? phrase.translation : nil
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if readsRuby {
                        RubyLyric(text: phrase.text, emphasized: selected, pointSize: lyricSizes.points(for: .lyrics),
                                  readingSize: lyricSizes.points(for: .ruby))
                            .id(model.dictionaryRevision)
                    } else {
                        Text(JapaneseReading.writtenForm(phrase.text))
                            .font(.system(size: lyricSizes.points(for: .lyrics), weight: selected ? .semibold : .regular))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(minHeight: 24, alignment: .leading)
                if readsRoman {
                    RomanizedLyric(text: phrase.text, language: phrase.language, trackLanguage: model.lyricLanguage,
                                   pointSize: lyricSizes.points(for: .romanization),
                                   cantonese: cantonese).equatable()
                        .id(model.dictionaryRevision)
                        .padding(.top, 2)
                }
                if let translation {
                    Text(translation)
                        .font(.system(size: lyricSizes.points(for: .translation)))
                        .foregroundStyle(Color.primary.opacity(0.46))
                        .lineSpacing(1)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, readsRoman ? 2 : 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// 11 pt tabular metadata, with the separators knocked back a tier so the
    /// tokens read as values instead of one long string.
    private func songMetadata(_ song: Song) -> some View {
        let items = [song.originalAudioURL.pathExtension.uppercased(), clockLabel(song.duration), song.lyrics?.format.uppercased()]
            .compactMap { $0 }
        let timed = song.phrases.filter { $0.span?.bounded(by: song.duration) != nil }.count
        let trailing: LocalizedStringKey? = song.lyrics.map { lyrics in
            if timed > 0 && (song.analysis != nil || !lyrics.lines.contains { $0.start != nil }) {
                return "已对齐 \(timed) / \(song.phrases.count) 句"
            }
            return timed > 0 ? "含时间码" : "无时间码"
        }
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    if index > 0 { metadataSeparator }
                    Text(item)
                }
            }
            .foregroundStyle(.secondary)
            if let trailing {
                metadataSeparator
                Text(trailing).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private var metadataSeparator: some View {
        Text(verbatim: "/").foregroundStyle(.tertiary).accessibilityHidden(true)
    }

    // MARK: - Practice console

    private var consolePhrase: Phrase? {
        if let editing = model.editingPhraseID {
            return model.phrases.first { $0.id == editing }
        }
        return model.highlightedLyric ?? model.selected ?? model.phrases.first
    }

    private func usesCantonese(for phrase: Phrase) -> Bool {
        model.usesCantonesePronunciation && CantonesePronunciation.applies(to: phrase)
    }

    private var practiceConsole: some View {
        ScrollViewReader { scroll in
            practiceConsole(scrolling: scroll)
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// One column, one job: practice the line that is currently selected.
    ///
    /// Fixed above the scroll area: identity + lyric excerpt + timing, the
    /// status line, the single red button, the pitch ruler and the action row
    /// (restart / pass / next). Everything slow — parameters, last record and
    /// the insight slot — scrolls underneath, and the key hints + voice-care
    /// row sit in the footer.
    private func practiceConsole(scrolling scroll: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let phrase = consolePhrase {
                if model.firstPlayablePhrase != nil {
                    consoleHeader(phrase)
                    consolePrimary(phrase)
                        .padding(.top, isNarrow ? 8 : 12)
                        .fixedSize(horizontal: false, vertical: true)
                    // The primary action always stays on screen; everything
                    // below it scrolls when the window is short, so the button
                    // is never squeezed below its 62 pt target.
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            if model.isPracticeDemo {
                                demoStatus
                                    .padding(.top, 10)
                            }
                            consoleActions(phrase)
                            consoleLyricActions(phrase)
                                .padding(.top, 12)
                            consolePitch(phrase)
                                .padding(.top, 14)
                            consoleDetails(phrase, scrolling: scroll)
                                .padding(.top, isNarrow ? 10 : 16)
                                .padding(.bottom, 16)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(minHeight: 48, maxHeight: .infinity, alignment: .top)
                    .scrollIndicators(.visible)
                    .overlay(alignment: .bottom) {
                        LinearGradient(stops: [
                            .init(color: surface.opacity(0), location: 0),
                            .init(color: surface.opacity(0.68), location: 0.4),
                            .init(color: surface, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                            .frame(height: 8)
                            .allowsHitTesting(false)
                    }
                    consoleFooter(phrase)
                        .padding(.top, 8)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: PhraseControl.spacing) {
                            preparationControls
                            if model.isPracticeDemo { demoStatus }
                            consoleDetails(phrase, scrolling: scroll)
                        }
                        .padding(.bottom, 20)
                    }
                }
            }
        }
        .padding(.top, PracticePanel.inset)
        .padding(.horizontal, PracticePanel.inset)
        .background(surface, in: RoundedRectangle(cornerRadius: PracticePanel.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: PracticePanel.cardRadius)
                .strokeBorder(.primary.opacity(0.10))
                .allowsHitTesting(false)
        }
        // Keyboard target for the practice loop: ⏎ = next line, ← / → = move the
        // selection without starting playback, L = loop the current line, E =
        // enter calibration for the current line. It sits behind the console as
        // a 1 pt sibling instead of focusing the whole card, so the buttons
        // never inherit `isFocused` and draw their blue focus stroke all at
        // once. Because the keys only fire while this hidden view owns focus,
        // they never steal characters from the lyric editor's text field.
        .background(alignment: .topLeading) {
            Color.clear
                .frame(width: 1, height: 1)
                .focusable()
                .focusEffectDisabled()
                .focused($consoleFocused)
                .onKeyPress(.return) {
                    guard model.viewMode == .practice, model.batchProgress == nil,
                          let phrase = consolePhrase,
                          let next = model.nextPlayablePhrase(after: phrase.id) else { return .ignored }
                    model.playPhrase(next)
                    return .handled
                }
                .onKeyPress(.leftArrow) {
                    stepSelection(-1)
                    return .handled
                }
                .onKeyPress(.rightArrow) {
                    stepSelection(1)
                    return .handled
                }
                .onKeyPress(characters: CharacterSet(charactersIn: "lLeE")) { press in
                    guard model.viewMode == .practice, model.batchProgress == nil else { return .ignored }
                    switch press.characters.lowercased() {
                    case "l":
                        guard model.song != nil else { return .ignored }
                        model.updateSettings({ $0.loop.toggle() }, reschedule: true)
                        return .handled
                    case "e":
                        guard model.playable, !model.phrases.isEmpty, model.alignmentProgress == nil else { return .ignored }
                        if let id = consolePhrase?.id ?? model.firstPlayablePhrase?.id { model.select(id, play: false) }
                        model.setViewMode(.calibrate)
                        return .handled
                    default:
                        return .ignored
                    }
                }
                .onAppear {
                    if model.viewMode == .practice, model.editingPhraseID == nil { consoleFocused = true }
                }
        }
    }

    /// ← / → move the selected line without starting playback, skipping lines
    /// that have no timing yet.
    private func stepSelection(_ delta: Int) {
        guard model.viewMode == .practice, model.batchProgress == nil, let phrase = consolePhrase else { return }
        let timed = model.phrases.filter { $0.span?.bounded(by: model.song?.duration ?? 0) != nil }
        guard let index = timed.firstIndex(where: { $0.id == phrase.id }) else { return }
        let target = index + delta
        guard timed.indices.contains(target) else { return }
        model.select(timed[target].id, play: false)
    }

    /// Names the phrase the panel is about and states where it sits in the
    /// song. The drawn-from-memory round hides the excerpt here so the
    /// blind-sing rule still holds.
    private func consoleHeader(_ phrase: Phrase) -> some View {
        let drawnHidden = model.drawnPhraseID == phrase.id && !model.drawnLyricsRevealed
        let index = (model.phrases.firstIndex { $0.id == phrase.id } ?? 0) + 1
        let total = model.phrases.count
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(verbatim: LocalizedStringResource("第 \(index) / \(total) 句").inLocale(locale))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("这一句开始时间")
                if model.tracksPass {
                    consoleStatePill(phrase.practiceState ?? .notStarted)
                }
                Spacer(minLength: 4)
                if model.isPracticeDemo {
                    // Same mono 11 as the timing row so both numbers end on the
                    // same right edge.
                    Text("试唱示范 \(model.demoProgress.done) / \(model.demoProgress.total)")
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .frame(height: 18)
            if !drawnHidden {
                Text(JapaneseReading.writtenForm(phrase.text))
                    .font(.system(size: 17, weight: .semibold))
                    .lineSpacing(3)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                    .accessibilityAddTraits(.isHeader)
            }
            timeAndCuesRow(phrase)
                .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func consoleStatePill(_ state: PhrasePracticeState) -> some View {
        let title: LocalizedStringKey
        let tint: Color?
        switch state {
        case .notStarted: title = "未练"; tint = nil
        case .practicing: title = "在练"; tint = accent
        case .passed: title = "已过关"; tint = nil
        }
        return Text(title)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(tint ?? ink2)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(tint?.opacity(scheme == .dark ? 0.16 : 0.10) ?? Color.primary.opacity(scheme == .dark ? 0.08 : 0.05),
                        in: RoundedRectangle(cornerRadius: 6))
    }

    /// `0:24.60 – 0:28.90 · 4.30 秒 · 3 个换气点` in one 11 pt mono line.
    private func timeAndCuesRow(_ phrase: Phrase) -> some View {
        var parts: [String] = []
        if let span = phrase.span?.bounded(by: model.song?.duration ?? 0) {
            parts.append("\(clockLabel(span.start, precise: true)) – \(clockLabel(span.end, precise: true))")
            let seconds = span.duration.formatted(.number.locale(locale).precision(.fractionLength(2)))
            parts.append(LocalizedStringResource("\(seconds) 秒").inLocale(locale))
            // The 880 pt window drops the breath-cue count first: it is the
            // only optional piece of the timing line.
            if !isNarrow, let cues = phrase.breathCues, !cues.isEmpty {
                parts.append(LocalizedStringResource("\(cues.count) 个换气点").inLocale(locale))
            }
        } else {
            parts.append("—")
        }
        return Text(verbatim: parts.joined(separator: " · "))
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.82)
    }

    /// Status line + the window's only solid red button. Space = 唱这句 / 暂停;
    /// the button carries the keycap so the shortcut is discoverable where the
    /// hand already is.
    private func consolePrimary(_ phrase: Phrase) -> some View {
        let phase = model.practicePlaybackPhase
        let turn = isSinging(phase) && model.settings.waitForFullPhrase == true
        let active = phase != .idle
        let passed = model.tracksPass && phrase.practiceState == .passed
        let canPlayPhrase = phrase.span?.bounded(by: model.song?.duration ?? 0) != nil
        let loops = model.practiceLoop.phraseID == phrase.id ? model.practiceLoop.loops : 0
        let total = model.settings.repeatCount
        let span = phrase.span?.bounded(by: model.song?.duration ?? 0)
        let buttonHeight: CGFloat = isNarrow ? 50 : 62
        let idleTitle: LocalizedStringKey = passed ? "再唱一遍" : "唱这句"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(active ? accent : Color.primary.opacity(passed ? (scheme == .dark ? 0.62 : 0.58) : (scheme == .dark ? 0.36 : 0.30)))
                    .frame(width: 6, height: 6)
                Text(statusTitle(phase, turn: turn, passed: passed))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(active ? accent : (passed ? ink2 : Color.secondary))
                    .lineLimit(1)
                Text(statusDetail(phase, turn: turn, passed: passed))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                if turn {
                    HStack(spacing: 3) {
                        ForEach(PracticeTurnStage.allCases, id: \.self) { stage in
                            Capsule().fill(stageFill(stage)).frame(width: 16, height: 3)
                        }
                    }
                }
                if model.isPlaying, model.settings.loop || loops > 0 {
                    Text(verbatim: loopOrdinal(loops: loops, total: total))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(ink2)
                        .fixedSize()
                }
            }
            .frame(height: 20)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(Self.playbackStatusID)

            Button {
                if model.isPlaying { model.pause() }
                else { model.playPhrase(phrase) }
            } label: {
                ZStack {
                    Rectangle().fill(Color.clear).frame(maxWidth: .infinity).frame(height: buttonHeight)
                    HStack(spacing: 7) {
                        Tabler(name: model.isPlaying ? "player-pause" : "player-play", size: 18)
                        Text(model.isPlaying ? "暂停" : idleTitle)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                        if !model.isPlaying { PhraseKeycap(text: "空格", style: .onSolid) }
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if model.isPlaying, let span, span.duration > 0.05 {
                        let progress = max(0, min(1, (model.position - span.start) / span.duration))
                        GeometryReader { proxy in
                            Rectangle().fill(Color.white.opacity(0.44))
                                .frame(width: proxy.size.width * progress, height: 3)
                        }
                        .frame(height: 3)
                    }
                }
            }
            .buttonStyle(PracticeButtonStyle(highlight: accent, prominent: true, solid: solidAccent, compact: true, pressScale: 0.985))
            .disabled(!model.playable || (!model.isPlaying && !canPlayPhrase))
            .accessibilityLabel(model.isPlaying ? "暂停" : idleTitle)
            .accessibilityIdentifier("play-practice-phrase")
        }
    }

    private func loopOrdinal(loops: Int, total: Int) -> String {
        let current = loops + 1
        if total > 0 {
            return LocalizedStringResource("第 \(current) / \(total) 遍").inLocale(locale)
        }
        return LocalizedStringResource("第 \(current) 遍").inLocale(locale)
    }

    private func statusTitle(_ phase: PracticeModel.PracticePlaybackPhase, turn: Bool, passed: Bool) -> LocalizedStringKey {
        switch phase {
        case .idle: return passed ? "这句已过关" : "还没开始"
        case .listening: return "听这一句"
        case .singing: return turn ? turnStageTitle : "等待重播"
        }
    }

    private func isSinging(_ phase: PracticeModel.PracticePlaybackPhase) -> Bool {
        if case .singing = phase { return true }
        return false
    }

    private var turnStageTitle: LocalizedStringKey {
        switch model.turnStage {
        case .inhale: return "吸气（鼻吸七分满）"
        case .sing: return "唱"
        case .release: return "收住尾音"
        }
    }

    private func statusDetail(_ phase: PracticeModel.PracticePlaybackPhase, turn: Bool, passed: Bool) -> LocalizedStringKey {
        switch phase {
        case .idle: return passed ? "想再唱就点「再唱一遍」" : "点「唱这句」开始"
        case .listening: return "听准了再开口"
        case .singing: return turn ? "轮到你唱" : "马上再放一遍"
        }
    }

    private func stageFill(_ stage: PracticeTurnStage) -> Color {
        let order = PracticeTurnStage.allCases
        guard let index = order.firstIndex(of: stage), let current = order.firstIndex(of: model.turnStage) else {
            return Color.primary.opacity(0.12)
        }
        if index < current { return accent.opacity(0.45) }
        return index == current ? accent : Color.primary.opacity(0.12)
    }

    /// Symmetric navigation actions; passing remains optional and separate.
    private func consoleActions(_ phrase: Phrase) -> some View {
        let previous = model.previousPlayablePhrase(before: phrase.id)
        let next = model.nextPlayablePhrase(after: phrase.id)
        let passed = model.tracksPass && phrase.practiceState == .passed
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button { if let previous { model.playPhrase(previous) } } label: {
                    HStack(spacing: 5) {
                        Tabler(name: "player-skip-back", size: 14)
                        Text("上一句")
                    }
                }
                .buttonStyle(ConsoleActionStyle(accent: accent))
                .disabled(previous == nil || !model.playable || model.batchProgress != nil)
                .accessibilityIdentifier("play-previous-phrase")

                Button { if let next { model.playPhrase(next) } } label: {
                    HStack(spacing: 5) {
                        Text("下一句")
                        Tabler(name: "player-skip-forward", size: 14)
                    }
                }
                .buttonStyle(ConsoleActionStyle(accent: accent))
                .disabled(next == nil || !model.playable || model.batchProgress != nil)
                .accessibilityIdentifier("play-next-phrase")
            }
            if model.tracksPass {
                Button { model.markPhrasePassed(phrase.id) } label: {
                    HStack(spacing: 5) {
                        Tabler(name: "check", size: 12)
                        Text(passed ? "已过关" : "过关")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(PracticeButtonStyle(highlight: passed ? Color.primary : nil, compact: true, small: true, outline: passed))
                .disabled(model.batchProgress != nil)
                .help(passed ? "点一下取消过关标记" : "标为已过关，焦点顺延到下一句")
                .accessibilityAddTraits(passed ? .isSelected : [])
                .accessibilityIdentifier("mark-phrase-passed")
            }

        }
        .padding(.top, 14)
    }

    /// One identifier for the single status cell, shared by all of its states.
    private static let playbackStatusID = "practice-playback-status"

    private func consoleLyricActions(_ phrase: Phrase) -> some View {
        let hidden = model.drawnPhraseID == phrase.id && !model.drawnLyricsRevealed
        let language = pronunciationLanguage(for: phrase, cantonese: usesCantonese(for: phrase))
        return HStack(spacing: 8) {
            if let language {
                Button { showsPronunciation = true } label: {
                    Text("跟读发音").frame(maxWidth: .infinity)
                }
                .buttonStyle(ConsoleActionStyle(accent: accent))
                .disabled(hidden)
                .accessibilityIdentifier("console-pronunciation")
                .popover(isPresented: $showsPronunciation, arrowEdge: .bottom) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            LyricPronunciationView(phrase: phrase, language: language, speech: model.lyricSpeech,
                                                   accent: accent, sizes: lyricSizes, pauseOriginal: model.pause)
                                .id(model.dictionaryRevision)
                            if language == .japanese { japaneseDictionarySetup }
                        }
                        .padding(14)
                    }
                    .frame(width: 316, height: 260)
                    .environment(\.locale, locale)
                }
            }
            Button {
                model.setViewMode(.calibrate)
                model.editPhrase(phrase.id, editText: true, preservePosition: true)
            } label: {
                Text("修改歌词").frame(maxWidth: .infinity)
            }
            .buttonStyle(ConsoleActionStyle(accent: accent))
            .disabled(hidden || model.batchProgress != nil)
            .accessibilityIdentifier("console-edit-lyric")
        }
    }

    /// The slow half: parameters, the last record and one insight card. The
    /// four cells replaced the 2×2 option grid; every label stays one tap away.
    @ViewBuilder
    private func consoleDetails(_ phrase: Phrase, scrolling scroll: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            consoleParams(phrase)
            if let record = phrase.practiceRecord {
                phraseRecordLine(record)
            }
            if model.firstPlayablePhrase != nil {
                insightSlot(phrase)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func consoleParams(_ phrase: Phrase) -> some View {
        let speed = model.settings.speed
        let repeats = model.settings.repeatCount
        let transpose = model.settings.effectiveTranspose
        let guideOn = model.isGuideTonePlaying
        let canGuide = model.canPlayGuideTone(for: phrase)
        let loopLabelText = !model.settings.loop ? LocalizedStringResource("关").inLocale(locale)
            : (repeats <= 0 ? LocalizedStringResource("持续").inLocale(locale) : LocalizedStringResource("\(repeats) 遍").inLocale(locale))
        let transposeLabelText = transpose == 0 ? LocalizedStringResource("原调").inLocale(locale)
            : LocalizedStringResource("降 \(abs(transpose)) 半音").inLocale(locale)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("参数")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button { showsMoreParams = true } label: {
                    Text("更多…")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("重复与留白")
                .accessibilityIdentifier("console-more-settings")
                .popover(isPresented: $showsMoreParams, arrowEdge: .bottom) {
                    moreSettings(phrase)
                }
            }
            .frame(height: 18)
            // Four equal cells that add up to the console content width; a
            // fixed width keeps each cell's intrinsic text size from pushing
            // the fourth cell past the card edge.
            let cellWidth = (PracticePanel.contentWidth - 6) / 2
            LazyVGrid(columns: [GridItem(.fixed(cellWidth), spacing: 6), GridItem(.fixed(cellWidth), spacing: 6)], spacing: 6) {
                ConsoleParamCell(title: "速度", value: speedLabel(speed), active: abs(speed - 1) > 0.001,
                                 compact: isNarrow, accent: accent, accessibilityTitle: "播放速度", options: speedOptions())
                    .frame(width: cellWidth)
                ConsoleParamCell(title: "循环", value: loopLabelText, active: !model.settings.loop || repeats > 0,
                                 compact: isNarrow, accent: accent, accessibilityTitle: "循环与重复遍数", options: loopOptions())
                    .frame(width: cellWidth)
                ConsoleParamCell(title: "换调", value: transposeLabelText, active: transpose != 0,
                                 compact: isNarrow, accent: accent, accessibilityTitle: "换调", options: transposeOptions())
                    .frame(width: cellWidth)
                ConsoleParamCell(title: "导音", value: guideOn ? LocalizedStringResource("开").inLocale(locale) : LocalizedStringResource("关").inLocale(locale),
                                 active: guideOn, compact: isNarrow, accent: accent, accessibilityTitle: "导音", options: guideOptions(canGuide: canGuide && model.batchProgress == nil))
                    .frame(width: cellWidth)
                    .disabled(!canGuide && !guideOn)
                    .help(canGuide ? "用「嗯」跟着参考音高先哼一遍，再开口唱" : "原唱参考音高不足。")
                    .accessibilityIdentifier("guide-tone")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func speedLabel(_ speed: Double) -> String {
        speed.formatted(.number.locale(locale).precision(.fractionLength(2))) + "×"
    }

    private func speedOptions() -> [ConsoleParamOption] {
        [0.5, 0.65, 0.8, 0.9, 1.0, 1.1, 1.25].map { speed in
            ConsoleParamOption(label: speedLabel(speed), selected: abs(model.settings.speed - speed) < 0.001) {
                model.updateSettings { $0.speed = speed }
            }
        }
    }

    private func loopOptions() -> [ConsoleParamOption] {
        var options: [ConsoleParamOption] = [
            ConsoleParamOption(label: LocalizedStringResource("关闭循环").inLocale(locale), selected: !model.settings.loop) {
                model.updateSettings({ $0.loop = false }, reschedule: true)
            }
        ]
        for count in [0, 1, 2, 3, 5, 10] {
            let label = count == 0 ? LocalizedStringResource("持续循环").inLocale(locale)
                : LocalizedStringResource("循环 \(count) 遍").inLocale(locale)
            options.append(ConsoleParamOption(label: label,
                                              selected: model.settings.loop && model.settings.repeatCount == count) {
                model.updateSettings({ $0.loop = true; $0.repeatCount = count }, reschedule: true)
            })
        }
        return options
    }

    private func transposeOptions() -> [ConsoleParamOption] {
        let current = model.settings.effectiveTranspose
        let values = Array(Set([0, -1, -2, -3, -4, current])).sorted(by: >)
        return values.map { value in
            let label = value == 0 ? LocalizedStringResource("原调").inLocale(locale)
                : LocalizedStringResource("降 \(abs(value)) 半音").inLocale(locale)
            return ConsoleParamOption(label: label, selected: current == value) {
                model.updateSettings({ $0.transpose = value == 0 ? nil : value }, reschedule: true)
            }
        }
    }

    private func guideOptions(canGuide: Bool) -> [ConsoleParamOption] {
        let on = model.isGuideTonePlaying
        return [
            ConsoleParamOption(label: LocalizedStringResource("关").inLocale(locale), selected: !on) {
                if model.isGuideTonePlaying { model.stopGuideTone() }
            },
            ConsoleParamOption(label: LocalizedStringResource("开").inLocale(locale), selected: on, enabled: canGuide) {
                if !model.isGuideTonePlaying { model.toggleGuideTone() }
            }
        ]
    }

    /// The pitch block: header + conclusion on one line, a µ-tones-free ruler
    /// (偏低 · 准 · 偏高) with the measured mark, and one sentence of advice.
    /// The switch owns the microphone; "详情" opens the curve + delay panel.
    private func consolePitch(_ phrase: Phrase) -> some View {
        let on = model.showFeedback || model.feedback.enabled
        let assessment = model.feedback.assessment
        let direction = assessment?.direction
        let conclusion: LocalizedStringKey? = {
            switch direction {
            case .low: return "偏低"
            case .high: return "偏高"
            case .matched: return "准"
            case .none: return nil
            }
        }()
        // Off-pitch leans on the review brown, never on the action red: red
        // means "this is happening / act now", brown means "needs attention".
        // A matched take stays in ink so "准" reads as done.
        let conclusionTint: Color = direction == .matched ? .primary : reviewColor
        let shape = RoundedRectangle(cornerRadius: 8)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("音准")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(ink2)
                if on, let conclusion {
                    Text(conclusion)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(direction == .matched ? Color.primary.opacity(0.92) : conclusionTint)
                        .accessibilityIdentifier("pitch-conclusion")
                }
                Spacer(minLength: 4)
                if on {
                    Button { showsPitchDetails = true } label: {
                        Text("详情")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("音高曲线与输入延迟")
                    .accessibilityIdentifier("pitch-details")
                    .popover(isPresented: $showsPitchDetails, arrowEdge: .bottom) {
                        FeedbackPanel(feedback: model.feedback, model: model, accent: accent, surface: surface)
                            .frame(width: 300)
                            .padding(10)
                            .environment(\.locale, locale)
                    }
                }
                Toggle("", isOn: Binding(get: { model.showFeedback }, set: { turnOn in
                    if turnOn {
                        model.showFeedback = true
                        model.editingPhraseID = nil
                        model.feedback.start(model: model)
                    } else {
                        model.showFeedback = false
                        model.feedback.stop()
                    }
                }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(solidAccent)
                .disabled(model.selected?.span == nil)
                .help("打开麦克风，唱的时候看自己偏低还是偏高")
                .accessibilityLabel("跟唱音准")
                .accessibilityIdentifier("pitch-feedback-toggle")
            }
            .frame(height: 20)
            if on {
                pitchRuler(assessment)
                Text(pitchAdvice(assessment))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pitch-advice")
            } else {
                Text("打开麦克风后，唱的时候会显示偏低还是偏高。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 7)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill1, in: shape)
        .overlay { shape.strokeBorder(hairline, lineWidth: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pitch-block")
    }

    /// Ruler spec (5.5): a 4 pt track at 70% ink, a 44–56% in-tune zone in
    /// accent-30, a 1.5 × 8 accent target line at the centre, 1 × 4 ink4
    /// ticks, a 2 × 12 ink1 pointer and 9.5 pt ink3 labels.
    private func pitchRuler(_ assessment: PitchAssessment?) -> some View {
        let cents = assessment?.cents ?? 0
        let clamped = max(-100, min(100, cents))
        let position = CGFloat(0.5 + clamped / 200)
        let ink4 = Color.primary.opacity(scheme == .dark ? 0.26 : 0.24)
        return VStack(spacing: 3) {
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let inset: CGFloat = 4
                let track = max(1, width - inset * 2)
                let pointerX = inset + track * position
                ZStack(alignment: .topLeading) {
                    Capsule()
                        .fill(Color.primary.opacity(scheme == .dark ? 0.13 : 0.10))
                        .frame(width: track, height: 4)
                        .offset(x: inset, y: 5)
                    ForEach([0.25, 0.5, 0.75], id: \.self) { fraction in
                        Rectangle()
                            .fill(ink4)
                            .frame(width: 1, height: 4)
                            .offset(x: inset + track * CGFloat(fraction), y: 5)
                    }
                    RoundedRectangle(cornerRadius: 2)
                        .fill(accent.opacity(0.30))
                        .frame(width: track * 0.12, height: 4)
                        .offset(x: inset + track * 0.44, y: 5)
                    RoundedRectangle(cornerRadius: 0.75)
                        .fill(accent.opacity(0.55))
                        .frame(width: 1.5, height: 8)
                        .offset(x: inset + track * 0.5 - 0.75, y: 3)
                    if assessment != nil {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.primary.opacity(scheme == .dark ? 0.90 : 0.86))
                            .frame(width: 2, height: 12)
                            .offset(x: max(0, min(width - 2, pointerX - 1)), y: 1)
                    }
                }
                .frame(width: width, height: 14, alignment: .topLeading)
            }
            .frame(height: 14)
            HStack(spacing: 0) {
                Text("偏低").frame(maxWidth: .infinity, alignment: .leading)
                Text("准").frame(maxWidth: .infinity, alignment: .center)
                Text("偏高").frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(.primary.opacity(0.46))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("音准表尺")
        .accessibilityValue(pitchAdviceText(assessment))
    }

    private func pitchAdviceText(_ assessment: PitchAssessment?) -> String {
        guard let assessment else {
            return LocalizedStringResource("还没有可比较的片段").inLocale(locale)
        }
        let direction: String
        switch assessment.direction {
        case .low: direction = LocalizedStringResource("偏低").inLocale(locale)
        case .high: direction = LocalizedStringResource("偏高").inLocale(locale)
        case .matched: direction = LocalizedStringResource("准").inLocale(locale)
        }
        return "\(direction) \(Int(assessment.cents.rounded()))"
    }

    private func pitchAdvice(_ assessment: PitchAssessment?) -> LocalizedStringKey {
        guard let assessment else {
            return model.feedback.measured.isEmpty
                ? "唱一遍，这里会显示偏低还是偏高。" as LocalizedStringKey
                : "可比较的片段太少，暂时无法判断。"
        }
        switch assessment.direction {
        case .low: return "重播先记住第一个字多高再进"
        case .high: return "开头起高了，像说话那样放下再找"
        case .matched: return "接近原唱，可试着关掉原唱"
        }
    }

    /// One insight card at a time so the console never stacks notices.
    /// Order: the stop-loss reminder, the key suggestion, the draw-from-memory
    /// tip, the plain "not aligned yet" fact, then the phrase's vocal range.
    @ViewBuilder private func insightSlot(_ phrase: Phrase) -> some View {
        if model.showsBreakHint && !loopHintDisabled {
            breakHintCard
        } else if let suggestion = model.transposeSuggestion(for: phrase.id),
                  model.settings.effectiveTranspose == suggestion.transpose {
            // Once the suggestion has been applied, keep the confirmation
            // ("已在降 2 半音") visible instead of asking again.
            transposeSuggestionCard(suggestion)
        } else if model.drawnPhraseID == phrase.id, !model.drawnLyricsRevealed {
            drawnHint
        } else if phrase.span?.bounded(by: model.song?.duration ?? 0) == nil {
            unalignedNotice(for: phrase)
        } else if let range = model.vocalRange(for: phrase.id) {
            vocalRangeCard(range, phrase: phrase)
        }
    }

    /// The idle insight: a compact "音域" card comparing the line's range with
    /// the user's comfortable top, with the transpose suggestion as a one-tap
    /// link on the footnote row.
    private func vocalRangeCard(_ range: PhraseVocalRange, phrase: Phrase) -> some View {
        let suggestion = model.transposeSuggestion(for: phrase.id)
        return VocalRangeCard(range: range,
                              comfortableHigh: model.feedback.comfortableHigh,
                              suggestion: suggestion?.transpose,
                              applied: suggestion.map { model.settings.effectiveTranspose == $0.transpose } ?? false,
                              accent: accent, review: reviewColor,
                              onApply: { transpose in
                                  model.updateSettings({ $0.transpose = transpose }, reschedule: true)
                              })
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("vocal-range-card")
    }

    /// Keyboard hints + the voice-care row pinned to the bottom of the console.
    private func consoleFooter(_ phrase: Phrase) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(hairline).frame(height: 1).padding(.bottom, 8).accessibilityHidden(true)
            HStack(spacing: 10) {
                PhraseKeyHint(keys: ["空格"], title: "唱这句")
                PhraseKeyHint(keys: ["⏎"], title: "下句")
                if model.tracksPass {
                    PhraseKeyHint(keys: ["⌘⏎"], title: "过关")
                }
                Spacer(minLength: 0)
            }
            .frame(height: 16)
            Button { showsVocalCare = true } label: {
                HStack(spacing: 6) {
                    Tabler(name: "heart", size: 14).foregroundStyle(ink2)
                    Text("嗓子")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ink2)
                    Spacer(minLength: 0)
                    if model.todayPracticeMinutes >= 1 {
                        Text(verbatim: LocalizedStringResource("今天已练 \(model.todayPracticeMinutes) 分钟").inLocale(locale))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Tabler(name: "chevron-right", size: 11).foregroundStyle(.secondary)
                }
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("照顾嗓子：气息自检、嗓子不舒服")
            .accessibilityIdentifier("vocal-care-row")
            .popover(isPresented: $showsVocalCare, arrowEdge: .top) {
                VocalCarePopover(model: model, phrase: phrase, accent: accent, reviewColor: reviewColor) {
                    showsVocalCare = false
                }
            }
        }
    }

    /// Additional repeat and padding settings.
    private func moreSettings(_ phrase: Phrase) -> some View {
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("重复与留白")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                practiceSettings
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 316, height: 400)
        .environment(\.locale, locale)
    }

    private var demoStatus: some View {
        Group {
            if model.demoFinished {
                PracticeNoticeCard(tone: .accent, accent: accent, review: reviewColor,
                                   title: Text("三句示范都试过了"),
                                   message: Text("现在可以添加一首自己的歌，挑一首想练的来逐句跟唱。")) {
                    PracticeNoticeAction("添加一首自己的歌", color: accent) { model.chooseFiles() }
                        .accessibilityIdentifier("demo-add-song")
                    PracticeNoticeAction("再试一次", color: accent) { model.restartDemo() }
                        .accessibilityIdentifier("demo-restart")
                }
            } else {
                PracticeNoticeCard(tone: .accent, accent: accent, review: reviewColor,
                                   message: Text("先听一遍，留足时间跟着唱，唱完点下面的按钮就换下一句。")) {
                    PracticeNoticeAction("唱完这句", trailingIcon: "check", color: accent) { model.confirmDemoPhrase() }
                        .disabled(model.selected?.span?.bounded(by: model.song?.duration ?? 0) == nil)
                        .accessibilityIdentifier("demo-confirm-phrase")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("demo-status")
    }

    private var drawnHint: some View {
        PracticeNoticeCard(tone: .accent, accent: accent, review: reviewColor,
                           message: Text("抽到一句：先听、凭记忆唱，忘词了再看歌词。")) {
            PracticeNoticeAction("看歌词", color: accent) { model.revealDrawnLyrics() }
                .accessibilityIdentifier("reveal-drawn-lyrics")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("drawn-phrase-hint")
    }

    private var breakHintCard: some View {
        let loops = model.practiceLoop.loops
        let title: Text = loops >= PracticeLoopTracker.loopThreshold
            ? Text(verbatim: String(format: LocalizedStringResource("这句已经循环到第 %lld 遍").inLocale(locale), loops))
            : Text("这句已经循环了不少遍")
        return PracticeNoticeCard(tone: .review, accent: accent, review: reviewColor,
                           title: title,
                           message: Text("累了动作容易变形，换个练法往往更有效。")) {
            PracticeNoticeAction("0.8× 再听一遍", color: reviewColor) { model.slowReplayForBreak() }
                .accessibilityIdentifier("break-slow-replay")
            PracticeNoticeAction("歇 1 分钟", color: reviewColor) { model.restForBreak() }
                .accessibilityIdentifier("break-rest")
            PracticeNoticeAction("换一句", color: reviewColor) { model.nextPhraseForBreak() }
                .accessibilityIdentifier("break-next-phrase")
            PracticeNoticeAction("不再提示", color: .secondary) { loopHintDisabled = true }
                .help("长期关闭这类提醒，可在「重复与留白」里重新打开")
                .accessibilityIdentifier("break-hint-disable-forever")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("practice-break-hint")
    }

    private func transposeSuggestionCard(_ suggestion: (range: PhraseVocalRange, comfortableHigh: Double, transpose: Int)) -> some View {
        let comfortableNote = VocalRangeAnalyzer.noteName(forFrequency: suggestion.comfortableHigh)
        let drop = abs(suggestion.transpose)
        let applied = model.settings.effectiveTranspose == suggestion.transpose
        let range = Text("这句音域 \(suggestion.range.lowNote)–\(suggestion.range.highNote)（\(suggestion.range.spanSemitones) 个半音）")
        return Group {
            if applied {
                PracticeNoticeCard(tone: .neutral, accent: accent, review: reviewColor,
                                   title: range,
                                   message: Text("你舒服到 \(comfortableNote)，这句要 \(suggestion.range.highNote)，已在降 \(drop) 半音。")) {
                    Text("已换调：降 \(drop) 半音")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6)
                        .frame(height: 24)
                        .accessibilityIdentifier("transpose-suggestion-applied")
                }
            } else {
                PracticeNoticeCard(tone: .neutral, accent: accent, review: reviewColor,
                                   title: range,
                                   message: Text("你舒服到 \(comfortableNote)，这句要 \(suggestion.range.highNote)，先试降 \(drop) 个半音。")) {
                    PracticeNoticeAction("设为换调（降 \(drop) 半音）", color: accent) {
                        model.updateSettings({ $0.transpose = suggestion.transpose }, reschedule: true)
                    }
                    .accessibilityIdentifier("apply-transpose-suggestion")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("transpose-suggestion")
    }

    private func unalignedNotice(for phrase: Phrase) -> some View {
        let message: LocalizedStringKey = model.nextPlayablePhrase(after: phrase.id) == nil
            ? "这句还没对齐。点一条带时间的歌词开始练唱。"
            : "这句还没对齐。可点「下句」继续练唱。"
        return PracticeNoticeCard(tone: .neutral, accent: accent, review: reviewColor,
                                  message: Text(message))
    }

    private func phraseRecordLine(_ record: PhrasePracticeRecord) -> some View {
        let direction: LocalizedStringResource
        switch record.lastDirection {
        case .low: direction = "上次偏低"
        case .high: direction = "上次偏高"
        case .matched: direction = "上次音准接近原唱"
        }
        let count = LocalizedStringResource("已记录 \(record.count) 次").inLocale(locale)
        let date = record.date.formatted(.dateTime.month().day().locale(locale))
        return Text(verbatim: [count, direction.inLocale(locale), date].joined(separator: " · "))
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineSpacing(2)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .help("只在有足够参考音高可比较时更新，不做打分或排行")
            .accessibilityIdentifier("phrase-practice-record")
    }

    private func pronunciationLanguage(for phrase: Phrase, cantonese: Bool) -> LyricSpeech.Language? {
        guard !model.isPracticeDemo else { return nil }
        if cantonese { return .cantonese }
        if KoreanRomanization.canGuide(phrase) { return .korean }
        if JapaneseRomanization.canGuide(phrase, trackLanguage: model.lyricLanguage) { return .japanese }
        if SpokenLyric.canGuide(phrase, language: .en, trackLanguage: model.lyricLanguage) { return .english }
        if SpokenLyric.canGuide(phrase, language: .zh, trackLanguage: model.lyricLanguage) { return .mandarin }
        return nil
    }

    private var preparationControls: some View {
        let preparing = model.preparationSongID == model.song?.id && model.downloadProgress != nil
        return VStack(alignment: .leading, spacing: PhraseControl.spacing) {
            if model.alignmentProgress == nil {
                Text("歌词还没有对齐").font(.subheadline.weight(.semibold))
                Button { model.preparePhrasePractice() } label: { panelLabel("准备逐句练唱") }
                    .buttonStyle(PracticeButtonStyle(highlight: accent, prominent: true, solid: solidAccent))
                    .disabled(!model.playable || model.downloadProgress != nil || model.libraryAlignmentProgress != nil)
                    .accessibilityIdentifier("prepare-phrase-practice")
                if model.needsPracticeModels && !preparing {
                    Text("首次需要下载所缺的组件，最多约 240 MB。安装后会自动对齐。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if preparing, let progress = model.downloadProgress {
                ProgressView(value: progress) { Text(model.downloadStage).font(.caption) }
                Button { model.cancelDownload() } label: { panelLabel("取消安装") }
            } else if let progress = model.alignmentProgress {
                ProgressView(value: progress) { Text(model.alignmentStage).font(.caption) }
                Button {
                    model.cancelAlignment()
                    model.notice = "已取消分析。"
                } label: { panelLabel("取消") }
            } else if model.preparationSongID == model.song?.id, let error = model.downloadError {
                Text(error.inLocale(locale)).font(.caption).foregroundStyle(reviewColor)
            }
            if model.playablePreparedOpening != nil {
                Button { model.playPreparedOpening() } label: { panelLabel("先练第一句") }
                    .buttonStyle(PracticeButtonStyle(highlight: accent, prominent: true, solid: solidAccent))
                    .accessibilityIdentifier("play-prepared-opening")
            }
            listenBeforeAlignment(fillsRow: true)
        }
    }

    private func listenBeforeAlignment(fillsRow: Bool = false) -> some View {
        Button {
            model.toggleWholeSong()
        } label: {
            let title: LocalizedStringKey = model.isPlaying ? "暂停" : "先听原曲"
            if fillsRow {
                panelLabel(title)
            } else {
                Label {
                    Text(title)
                } icon: {
                    Tabler(name: model.isPlaying ? "player-pause" : "player-play", size: 13)
                }
            }
        }
        .disabled(!model.playable)
        .accessibilityIdentifier("listen-before-alignment")
    }

    @ViewBuilder private var japaneseDictionarySetup: some View {
        if !model.hasJapaneseDictionary {
            // A row rather than a body-text link: 11 pt secondary ink, a book
            // glyph and a trailing chevron say "opens something".
            Button {
                requestedDictionary = true
                model.downloadJapaneseDictionary()
            } label: {
                HStack(spacing: 6) {
                    Tabler(name: "book", size: 13)
                    Text("安装日语词典").font(.system(size: 11, weight: .medium))
                    Spacer(minLength: 0)
                    Tabler(name: "chevron-right", size: 12)
                }
                .foregroundStyle(.secondary)
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.downloadProgress != nil)
            .accessibilityIdentifier("install-japanese-dictionary")
            if requestedDictionary && model.preparationSongID == nil {
                if let progress = model.downloadProgress {
                    ProgressView(value: progress) { Text(model.downloadStage).font(.caption) }
                    Button { model.cancelDownload() } label: { panelLabel("取消安装") }
                } else if let error = model.downloadError {
                    Text(error.inLocale(locale)).font(.caption).foregroundStyle(reviewColor)
                }
            }
        }
    }

    private func panelLabel(_ title: LocalizedStringKey, icon: String? = nil) -> some View {
        HStack(spacing: 5) {
            if let icon { Tabler(name: icon, size: 14) }
            Text(title).lineLimit(1).minimumScaleFactor(0.90)
        }
        .frame(maxWidth: .infinity)
    }

    private var practiceSettings: some View {
        let fieldWidth = PracticePanel.columns(2)
        return Grid(alignment: .leading, horizontalSpacing: PhraseControl.spacing, verticalSpacing: PhraseControl.spacing) {
            GridRow {
                settingLabel("每句重复")
                PhraseChoice(title: "每句重复", selection: Binding(get: { model.settings.repeatCount }, set: { count in
                    model.updateSettings({ $0.repeatCount = count }, reschedule: true)
                }), options: [0, 1, 2, 3, 5, 10], width: fieldWidth) { count in
                    (count == 0 ? LocalizedStringResource("持续") : "\(count) 次").inLocale(locale)
                }
            }
            GridRow {
                PracticeSettingToggle(title: "留足时间唱一句", isOn: Binding(get: { model.settings.waitForFullPhrase == true }, set: { value in
                    model.updateSettings({ $0.waitForFullPhrase = value }, reschedule: true)
                }), tint: solidAccent, identifier: "wait-to-sing-full-phrase")
                .gridCellColumns(2)
            }
            GridRow {
                PracticeSettingToggle(title: "循环较久时提醒歇一歇", isOn: Binding(get: { !loopHintDisabled }, set: { value in
                    loopHintDisabled = !value
                }), tint: solidAccent, identifier: "loop-break-hint-enabled")
                .gridCellColumns(2)
            }
            if model.settings.waitForFullPhrase != true {
                GridRow {
                    settingLabel("重复间隔")
                    timingPicker("重复间隔", selection: Binding(get: { model.settings.gap }, set: { value in
                        model.updateSettings({ $0.gap = value }, reschedule: true)
                    }), choices: [0, 1, 2, 3, 5, 8])
                }
            }
            GridRow {
                settingLabel("句前留白")
                PracticePaddingSlider(title: "句前留白", value: model.settings.effectiveLead) { value in
                    model.updateSettings({ $0.lead = value }, reschedule: true)
                }
                .frame(width: fieldWidth)
            }
            GridRow {
                settingLabel("句尾余量")
                PracticePaddingSlider(title: "句尾余量", value: model.settings.effectiveTailPadding) { value in
                    model.updateSettings({ $0.tailPadding = value }, reschedule: true)
                }
                .frame(width: fieldWidth)
            }
        }
        .font(PhraseControl.font)
    }

    private func settingLabel(_ title: LocalizedStringKey) -> some View {
        // Grid labels are 11 pt, two lines allowed and never scaled: the
        // 85 pt column gives 15 pt lines, 30 pt total, inside the 34 pt row.
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .lineSpacing(1)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: PracticePanel.columns(1), alignment: .leading)
            .accessibilityHidden(true)
    }

    private func timingPicker(_ title: LocalizedStringResource, selection: Binding<Double>, choices: [Double]) -> some View {
        let current = selection.wrappedValue
        let values = choices.contains(current) ? choices : (choices + [current]).sorted()
        return PhraseChoice(title: title, selection: selection, options: values, width: PracticePanel.columns(2)) { value in
            let number = value.formatted(.number.locale(locale).precision(.fractionLength(0)))
            return LocalizedStringResource("\(number) 秒").inLocale(locale)
        }
    }

    // MARK: - Calibration workspace

    private var calibratePhrase: Phrase? {
        consolePhrase ?? model.phrases.first
    }

    private func calibrationWorkspace(_ phrase: Phrase) -> some View {
        // The card wants ~520 pt to show the stretched waveform plus the
        // precise row and hint. In a short window (min 880×590) it scrolls
        // instead of pushing the top bar and transport off screen.
        GeometryReader { proxy in
            let cramped = proxy.size.height < 540
            HStack(alignment: .top, spacing: 16) {
                calibrationList
                    .frame(width: isNarrow ? 240 : 300)
                    .frame(maxHeight: .infinity)
                if cramped {
                    ScrollView(.vertical) {
                        calibrationCard(phrase)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.bottom, 8)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    calibrationCard(phrase)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    /// Left column of calibration mode: the whole lyric without timestamps,
    /// 15 pt, with the same state dot as the lyric card and a 待校准 pill.
    private var calibrationList: some View {
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("逐句校准")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 4)
                        PhraseIconButton(title: "定位当前句", icon: "current-location") {
                            centerCalibrationRow(in: scroll)
                        }
                        .disabled(model.selected == nil)
                    }
                    .frame(height: 28)
                    HStack(spacing: 8) {
                        PhraseFilterChipBar(model: model, accent: accent, reviewColor: reviewColor, identifierPrefix: "calibrate-filter")
                        Spacer(minLength: 0)
                    }
                    .frame(height: 26)
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 10)
                Divider()
                let rows = model.visiblePhrases
                if rows.isEmpty {
                    Text(emptyFilterMessage)
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, 24)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(rows) { phrase in
                                calibrationRow(phrase)
                                    .id(phrase.id)
                            }
                        }
                        .padding(8)
                    }
                }
                calibrationFooter
            }
            .onAppear { centerCalibrationRow(in: scroll) }
            .onChange(of: model.selected) { _, _ in centerCalibrationRow(in: scroll) }
            .onChange(of: model.practiceFilter) { _, _ in centerCalibrationRow(in: scroll) }
        }
        .frame(minHeight: 95, maxHeight: .infinity, alignment: .top)
        .background(surface, in: RoundedRectangle(cornerRadius: PracticePanel.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: PracticePanel.cardRadius)
                .strokeBorder(.primary.opacity(0.08))
                .allowsHitTesting(false)
        }
    }

    private func calibrationRow(_ phrase: Phrase) -> some View {
        let selected = phrase.id == model.selected?.id
        let editing = phrase.id == model.editingPhraseID
        let selectedInList = selected || editing
        return HStack(alignment: .top, spacing: 4) {
            if model.tracksPass {
                practiceStateButton(phrase)
                    .padding(.top, 4)
            }
            Button {
                selectForCalibration(phrase)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(JapaneseReading.writtenForm(phrase.text))
                        .font(.system(size: 15, weight: selectedInList ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineSpacing(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    reviewPill(phrase)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("calibrate-row-\(phrase.id.uuidString)")
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .background(PhraseRowBackground(selected: selectedInList, radius: 8))
        .overlay(alignment: .leading) {
            if selected && !editing {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(accent)
                    .frame(width: 3)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay {
            if editing {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(playheadColor.opacity(scheme == .dark ? 0.62 : 0.66), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .contextMenu {
            ForEach(LyricStructureAction.allCases, id: \.self) { action in
                Button { editLyricStructure(action, for: phrase.id) } label: {
                    Text(verbatim: action.title.inLocale(locale))
                }
                .disabled(action.draft(for: phrase.id, in: model.phrases, playhead: model.position) == nil)
            }
            Divider()
            Button(phrase.hardMarkedAt == nil ? "标为难句" : "取消难句标记") { model.toggleHardMark(for: phrase.id) }
        }
    }

    @ViewBuilder private func reviewPill(_ phrase: Phrase) -> some View {
        if phrase.needsBoundaryReview {
            HStack(spacing: 4) {
                Circle().fill(reviewColor).frame(width: 5, height: 5)
                Text("待校准")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(reviewColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(reviewColor.opacity(scheme == .dark ? 0.12 : 0.08), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(reviewColor.opacity(scheme == .dark ? 0.30 : 0.28), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }

    private func selectForCalibration(_ phrase: Phrase) {
        if model.editingPhraseID != nil { model.finishPhraseEdit() }
        model.select(phrase.id, play: false)
    }

    private func centerCalibrationRow(in scroll: ScrollViewProxy) {
        guard let id = model.selected?.id ?? model.highlightedLyric?.id else { return }
        guard model.visiblePhrases.contains(where: { $0.id == id }) else { return }
        scroll.scrollTo(id, anchor: .center)
    }

    private var calibrationFooter: some View {
        let total = model.phrases.count
        let timed = model.phrases.count { $0.span != nil }
        let review = model.phrases.count { $0.needsBoundaryReview }
        let left = timed == total
            ? LocalizedStringResource("\(total) 句 · 全部已对齐").inLocale(locale)
            : LocalizedStringResource("\(total) 句 · 已对齐 \(timed) 句").inLocale(locale)
        return VStack(spacing: 0) {
            Rectangle().fill(hairline).frame(height: 1).accessibilityHidden(true)
            HStack(spacing: 8) {
                Text(verbatim: left)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if review > 0 {
                    Text(verbatim: LocalizedStringResource("待校准 \(review)").inLocale(locale))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(reviewColor)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .frame(height: 40)
            .padding(.horizontal, 12)
        }
    }

    /// Right column of calibration mode: one large waveform card that takes the
    /// remaining height. The pencil edits the lyric in place; the structure
    /// links and the neighbour check live inside the card.
    private func calibrationCard(_ phrase: Phrase) -> some View {
        let index = (model.phrases.firstIndex { $0.id == phrase.id } ?? 0) + 1
        let editing = model.editingPhraseID == phrase.id && model.editsLyricText
        let cantonese = usesCantonese(for: phrase)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: LocalizedStringResource("第 \(index) 句 · 校准").inLocale(locale))
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                if !isNarrow {
                    Text("对着波形改句界和歌词")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                Spacer(minLength: 6)
                PhraseMenu(title: "句界工具", accessibilityTitle: "句界工具",
                           items: calibrationTools(phrase), quiet: true, titleTint: ink2)
                    .accessibilityIdentifier("calibration-tools-menu")
                Button {
                    model.finishPhraseEdit()
                    model.setViewMode(.practice)
                    consoleFocused = true
                } label: {
                    HStack(spacing: 5) {
                        Tabler(name: "check", size: 12)
                        Text("完成")
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        PhraseKeycap(text: "Esc")
                    }
                }
                .buttonStyle(PracticeButtonStyle(compact: true, small: true))
                .keyboardShortcut(.cancelAction)
                .help("回到练唱，不用保存")
                .accessibilityIdentifier("calibration-done")
            }
            .frame(height: 28)
            .padding(.bottom, 10)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(JapaneseReading.writtenForm(phrase.text))
                    .font(.system(size: 17, weight: .semibold))
                    .lineSpacing(3)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Button {
                    if model.editingPhraseID == phrase.id {
                        model.finishPhraseEdit()
                    } else {
                        model.editPhrase(phrase.id, editText: true, preservePosition: true)
                    }
                } label: {
                    Tabler(name: "pencil", size: 13)
                        .foregroundStyle(editing ? accent : .secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(editing ? "关闭歌词编辑" : "修改这一句的歌词")
                .accessibilityLabel(editing ? "关闭歌词编辑" : "修改歌词")
                .accessibilityAddTraits(editing ? .isSelected : [])
                .accessibilityIdentifier("calibration-edit-lyric")
            }
            .padding(.bottom, 8)

            CalibrationView(model: model, phrase: phrase, accent: accent, playheadColor: playheadColor,
                            showsRomanization: cantonese || showsRomanization,
                            editStructure: { editLyricStructure($0, for: phrase.id) },
                            lyricSizes: lyricSizes,
                            stretches: true, showsEditLink: false, showsNeighborCheck: true,
                            inlineStructureLinks: true, showsBoundaryMenu: false)
                .id(phrase.id)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(surface, in: RoundedRectangle(cornerRadius: PracticePanel.cardRadius))
        .overlay {
            RoundedRectangle(cornerRadius: PracticePanel.cardRadius)
                .strokeBorder(.primary.opacity(0.10))
                .allowsHitTesting(false)
        }
    }

    /// Overflow menu in the calibration card header. The inline link row keeps
    /// split / merge / restore visible; the menu is the grouped home for the
    /// same tools plus the first-line anchor, so the card stays usable when
    /// the link row is scrolled out of view.
    private func calibrationTools(_ phrase: Phrase) -> [PhraseMenuItem] {
        let canRestore = model.song?.analysis?.phrases.contains(where: { $0.id == phrase.id && $0.text == phrase.text }) == true
        var items: [PhraseMenuItem] = [
            .init("拆分这句…", enabled: LyricStructureAction.split.draft(for: phrase.id, in: model.phrases, playhead: model.position) != nil) {
                editLyricStructure(.split, for: phrase.id)
            },
            .init("与下一句合并…", enabled: LyricStructureAction.mergeNext.draft(for: phrase.id, in: model.phrases, playhead: model.position) != nil) {
                editLyricStructure(.mergeNext, for: phrase.id)
            },
            .init("恢复自动句界", enabled: canRestore) {
                if model.editingPhraseID != phrase.id { model.editPhrase(phrase.id, editText: false) }
                model.restoreAutomaticForSelected()
            }
        ]
        if model.canAnchorFirstLyric {
            items.insert(.init("设为首句锚点") { model.anchorFirstLyricAtPlayhead() }, at: 1)
        }
        return items
    }

    // MARK: - Sheets

    private var sourceSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Group {
                    if let filename = model.song?.lyrics?.filename { Text(verbatim: filename) }
                    else { Text("原歌词") }
                }.font(.headline)
                Spacer()
                Button("完成") { model.showSource = false }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                let original = model.song?.lyrics?.original ?? ""
                let usedIDs = Set(model.phrases.flatMap(\.sourceIDs))
                let normalized = original.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(normalized.components(separatedBy: "\n").enumerated()), id: \.offset) { index, text in
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 32, alignment: .trailing)
                            Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            if model.song?.lyrics?.lines.contains(where: { $0.number == index + 1 && usedIDs.contains($0.id) }) == false,
                               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button("加入歌词") { model.addSourceLine(text, number: index + 1) }
                                    .buttonStyle(.borderless)
                            }
                        }
                        .font(.system(.callout, design: .monospaced))
                    }
                }
            }
        }
        .padding(20).frame(width: 580, height: 480)
    }

    private var calibrationLanguageSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("校准语言").font(.title2.weight(.semibold))
            Text("通常使用自动识别。如果系统认错了演唱语言，可以指定后重新校准。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            PhraseFormRow("识别方式") {
                PhraseChoice(title: "识别方式", selection: $calibrationLanguage,
                             options: SongLanguage.allCases, width: PhraseControl.calibrationWidth) { language in
                    switch language {
                    case .auto: LocalizedStringResource("自动识别").inLocale(locale)
                    case .zh: "中文"
                    case .ja: "日本語"
                    case .en: "English"
                    case .ko: "한국어"
                    case .mixed: LocalizedStringResource("混唱（按片段识别）").inLocale(locale)
                    }
                }
            }
            .font(PhraseControl.font)
            HStack {
                Spacer()
                Button("取消") { model.showCalibrationLanguage = false }.keyboardShortcut(.cancelAction)
                Button("重新校准") {
                    model.showCalibrationLanguage = false
                    model.change { $0.language = calibrationLanguage }
                    model.startAlignment()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!model.playable || model.phrases.isEmpty || model.alignmentProgress != nil)
            }
        }
        .onAppear { calibrationLanguage = model.song?.language ?? .auto }
        .padding(24).frame(width: 425)
    }

    private var alignmentSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("对齐预览").font(.title2.weight(.semibold))
            ScrollView {
                LazyVStack(alignment: .leading) {
                    ForEach(model.alignmentPreview?.phrases ?? []) { row in
                        let existing = model.phrases.first { $0.id == row.id }
                        Toggle(isOn: Binding(get: { selectedUpdates.contains(row.id) }, set: { value in
                            if value { selectedUpdates.insert(row.id) }
                            else { selectedUpdates.remove(row.id) }
                        })) {
                            HStack {
                                Text(row.text).lineLimit(2)
                                Spacer()
                                if let span = row.span {
                                    Text("\(clockLabel(span.start, precise: true)) – \(clockLabel(span.end, precise: true))")
                                        .monospacedDigit()
                                } else {
                                    Text("待校准")
                                }
                                if existing?.source == .manual { Text("已校准") }
                                else if let badge = row.badge { Text(LocalizedStringKey(badge)).font(.caption) }
                            }
                        }
                        .disabled(existing?.source == .manual || existing?.text != row.text)
                    }
                }
            }
            HStack {
                Button("取消") { model.cancelAlignment() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("应用选中句") { model.applyAlignment(ids: selectedUpdates) }.disabled(selectedUpdates.isEmpty)
                Button("应用全部") { model.applyAlignment(ids: nil) }.keyboardShortcut(.defaultAction)
            }
        }
        .onAppear { selectedUpdates = [] }
        .padding(20).frame(width: 650, height: 430)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                let url = await withCheckedContinuation { (result: CheckedContinuation<URL?, Never>) in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                        result.resume(returning: data.flatMap { URL(dataRepresentation: $0, relativeTo: nil) })
                    }
                }
                if let url, url.isFileURL { urls.append(url) }
            }
            model.ingest(urls)
        }
        return true
    }
}

/// Voice-care popover opened from the console footer: today's minutes, the
/// throat-discomfort stop button, the practice-time hint and the breath check.
private struct VocalCarePopover: View {
    let model: PracticeModel
    let phrase: Phrase
    let accent: Color
    let reviewColor: Color
    let dismiss: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("嗓子")
                    .font(.system(size: 13, weight: .semibold))
                if model.todayPracticeMinutes >= 1 {
                    Text(verbatim: LocalizedStringResource("今天已练 \(model.todayPracticeMinutes) 分钟").inLocale(locale))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            Text("嗓子不舒服就别硬撑：先停下来，多喝温水。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                model.reportThroatDiscomfort()
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Tabler(name: "heart", size: 13)
                    Text("嗓子不舒服").font(.system(size: 12, weight: .medium))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PracticeButtonStyle(compact: true, small: true))
            .help("先停下来，让嗓子休息")
            .accessibilityIdentifier("throat-discomfort")
            if let hint = model.practiceTimeHint {
                PracticeNoticeCard(tone: .review, accent: accent, review: reviewColor,
                                   message: Text(verbatim: hint.inLocale(locale)))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("practice-time-hint")
            }
            Rectangle().fill(.primary.opacity(0.08)).frame(height: 1).accessibilityHidden(true)
            todayDetail
            Rectangle().fill(.primary.opacity(0.08)).frame(height: 1).accessibilityHidden(true)
            BreathSelfCheckCard(accent: accent, resetKey: "\(model.song?.id ?? "")-\(phrase.id.uuidString)")
        }
        .padding(14)
        .frame(width: 300)
        .environment(\.locale, locale)
    }

    /// Today's practice time at second precision plus a way to zero it, so the
    /// "今天已练 N 分钟" line on the console footer can be trusted and reset.
    private var todayDetail: some View {
        let seconds = model.todayPracticeSeconds
        let minutes = seconds / 60
        let rest = seconds % 60
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("今天已练明细")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if seconds > 0 {
                    Text(verbatim: String(format: LocalizedStringResource("%lld 分 %lld 秒").inLocale(locale), minutes, rest))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                } else {
                    Text("今天还没开始练")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .frame(height: 18)
            if seconds > 0 {
                Button {
                    model.resetTodayPractice()
                } label: {
                    Text("重置今日")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("把今天的练习计时清零")
                .accessibilityIdentifier("reset-today-practice")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PracticePaddingSlider: View {
    let title: LocalizedStringResource
    let value: Double
    let commit: (Double) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @State private var draft: Double?

    private var valueLabel: String {
        let seconds = (draft ?? value).formatted(.number.locale(locale).precision(.fractionLength(2)))
        return LocalizedStringResource("\(seconds) 秒").inLocale(locale)
    }

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: Binding(get: { draft ?? value }, set: { updated in
                let rounded = (updated * 100).rounded() / 100
                if draft == nil { commit(rounded) }
                else { draft = rounded }
            }), in: 0...1, onEditingChanged: { editing in
                if editing {
                    draft = value
                } else if let updated = draft {
                    draft = nil
                    if updated != value { commit(updated) }
                }
            }) { Text(title) }
            .labelsHidden()
            .controlSize(.small)
            .tint(.primary.opacity(scheme == .dark ? 0.34 : 0.30))
            .accessibilityValue(Text(valueLabel))
            // The readout keeps one fixed 48 pt mono column so the track never
            // breathes with the number and "0.00 秒" never wraps.
            Text(valueLabel)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 48, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .frame(minHeight: PhraseControl.height)
    }
}

/// Whole-row switch: label on the left, switch pinned to the right edge, the
/// row itself 34 pt tall with a faint hover plate. The native switch style
/// already routes its action through the whole row.
private struct PracticeSettingToggle: View {
    let title: LocalizedStringKey
    @Binding var isOn: Bool
    let tint: Color
    let identifier: String
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.92)
            Spacer(minLength: 0)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(tint)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
        }
        .frame(minHeight: PhraseControl.height)
        .background(.primary.opacity(hovered ? 0.03 : 0), in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovered = $0 }
    }
}

private struct BreathSelfCheckCard: View {
    let accent: Color
    /// Changes when the user switches phrase or song, which resets the timer.
    let resetKey: String
    @Environment(\.locale) private var locale
    @State private var active: BreathSelfCheckExercise?
    @State private var elapsed: Double = 0
    @State private var timer: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    label
                    controls
                }
                VStack(alignment: .leading, spacing: 6) {
                    label
                    controls
                }
            }
            if let active {
                let finished = elapsed >= Double(active.targetSeconds)
                let seconds = shownSeconds(for: active)
                Text("\(seconds) / \(active.targetSeconds) 秒")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(finished ? accent : .primary)
                    .accessibilityLabel(finished ? Text("时间到：\(active.targetSeconds) 秒")
                                             : Text("已计时 \(seconds) 秒，目标 \(active.targetSeconds) 秒"))
                    .accessibilityIdentifier("breath-check-elapsed")
            }
            Text(verbatim: rule(for: active).inLocale(locale))
                .font(.system(size: 10)).foregroundStyle(.secondary)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
            Text("不用麦克风，也不会保存记录，只看这一次能坚持几秒。")
                .font(.system(size: 10)).foregroundStyle(.tertiary)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("breath-self-check")
        .onChange(of: resetKey) { _, _ in stop() }
        .onDisappear { cancelTimer() }
    }

    private var label: some View {
        Text("气息自检")
            .font(.system(size: 12, weight: .medium))
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 5) {
            ForEach(BreathSelfCheckExercise.allCases, id: \.self) { item in
                Button(title(for: item)) { toggle(item) }
                    // Selected = accent label with an accent hairline border,
                    // the same "on" grammar as the loop switch above.
                    .buttonStyle(PracticeButtonStyle(highlight: active == item ? accent : nil,
                                                   compact: true, small: true, outline: true))
                    .accessibilityAddTraits(active == item ? .isSelected : [])
                    .accessibilityIdentifier(item == .hiss ? "breath-check-hiss" : "breath-check-vowel")
            }
            if active != nil {
                Button("停") { stop() }
                    .buttonStyle(PracticeButtonStyle(compact: true, quiet: true, small: true))
                    .accessibilityIdentifier("breath-check-stop")
            }
        }
    }

    private func title(for item: BreathSelfCheckExercise) -> LocalizedStringKey {
        switch item {
        case .hiss: return "嘶 25 秒"
        case .vowel: return "啊 30 秒"
        }
    }

    private func rule(for item: BreathSelfCheckExercise?) -> LocalizedStringResource {
        switch item {
        case .hiss:
            return "嘶声要细而匀，像慢慢放气；中途不憋气、不耸肩。做不到 25 秒就先缩短到 10 秒再试。"
        case .vowel:
            return "「啊」保持同一音高，音量轻而稳；声音发抖或发紧就停下来歇一歇。"
        case .none:
            return "选一个练一次：嘶声看气息长度，开口「啊」看气息支撑。只和自己上一次比。"
        }
    }

    /// Rounds up so the first second never reads as a stuck zero.
    private func shownSeconds(for item: BreathSelfCheckExercise) -> Int {
        if elapsed >= Double(item.targetSeconds) { return item.targetSeconds }
        return min(item.targetSeconds, max(1, Int(elapsed.rounded(.up))))
    }

    private func toggle(_ item: BreathSelfCheckExercise) {
        if active == item {
            stop()
            return
        }
        cancelTimer()
        active = item
        elapsed = 0
        let target = Double(item.targetSeconds)
        // Ticks four times a second and ends by itself at the target, so no
        // timeline keeps waking the app once the timer is done.
        timer = Task { @MainActor in
            let started = Date.now
            while !Task.isCancelled {
                let value = min(target, max(0, Date.now.timeIntervalSince(started)))
                elapsed = value
                if value >= target { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private func stop() {
        cancelTimer()
        active = nil
        elapsed = 0
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }
}
