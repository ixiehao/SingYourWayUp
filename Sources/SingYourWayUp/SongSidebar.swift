import AppKit
import SingYourWayUpCore
import SwiftUI

struct SongSidebar: View {
    let model: PracticeModel
    let accent: Color
    let surface: Color
    let backdrop: Color
    let reviewColor: Color
    @Environment(\.locale) private var locale
    @AppStorage("librarySongOrder") private var order = SongLibraryOrder.name
    @State private var query = ""
    @State private var showsDifficultyGuide = false
    @State private var difficultyAssessments: [String: SidebarDifficultyAssessment] = [:]
    @FocusState private var searchFocused: Bool

    var body: some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let songs = model.library.songs.filter { search.isEmpty || $0.title.localizedStandardContains(search) }
        let difficultyInputs = order == .difficulty ? songs.map(SidebarDifficultyInput.init) : []
        let levels = difficultyInputs.reduce(into: [String: SongDifficulty.Level]()) { result, input in
            if let assessed = difficultyAssessments[input.song.id], assessed.input == input {
                result[input.song.id] = assessed.result?.level
            }
        }
        let groups = order.groups(for: songs, levels: levels, locale: locale)
        VStack(alignment: .leading, spacing: 10) {
            // Compact brand mark: the 38 pt icon plus 19 pt title made the brand
            // the loudest thing in a 206 pt column, competing with the song rows.
            HStack(spacing: 8) {
                brandMark
                Text(verbatim: AppBrand.name(in: locale))
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .tracking(-0.2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.leading, 1)
            .padding(.bottom, 4)
            HStack(spacing: 6) {
                Tabler(name: "search", size: 13).foregroundStyle(.secondary)
                TextField("查找曲目", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                    .onSubmit { searchFocused = false }
                    .onExitCommand { searchFocused = false }
                if !query.isEmpty {
                    Button { query = ""; searchFocused = true } label: { Tabler(name: "x", size: 13) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除搜索")
                }
            }
            .padding(.horizontal, 8)
            // 28 pt so the search field stops matching the "add song" button at
            // the bottom of the column; two identical white boxes read as two
            // inputs.
            .frame(height: PhraseControl.smallHeight)
            .background(surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(searchFocused ? accent : Color.primary.opacity(0.12))
                    .allowsHitTesting(false)
            }
            .disabled(model.library.songs.isEmpty)

            if !model.library.songs.isEmpty { sortLinks }
            if songs.isEmpty {
                Text(search.isEmpty ? "曲库还是空的" : "未找到曲目")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .padding(.top, 3)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(groups) { group in
                            if case .language(let language) = group.id {
                                languageHeader(language)
                            } else if case .difficulty(let level) = group.id {
                                difficultyHeader(level)
                            }
                            ForEach(group.songs) { song in
                                SongSidebarRow(song: song, model: model, accent: accent, reviewColor: reviewColor,
                                               sharedDifficulty: difficultyAssessments[song.id], assessesDifficulty: order != .difficulty)
                            }
                        }
                    }
                    .padding(1)
                }
                .id(order)
            }
            if !model.library.songs.isEmpty {
                libraryLinks
            }
            // 10 pt either side: the links above and the add-song button below
            // used to sit flush against the rule, so the column had no visible
            // seam between "library" and "tools".
            Rectangle()
                .fill(.primary.opacity(0.08))
                .frame(height: 1)
                .padding(.vertical, 10)
                .accessibilityHidden(true)
            if let progress = model.libraryAlignmentProgress {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: progress.value, total: Double(progress.total)) {
                        Text("已处理 \(progress.finished) / \(progress.total) 首")
                            .font(.caption.monospacedDigit())
                    }
                    if let title = progress.title {
                        Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(title)
                    }
                    Button { model.stopLibraryAlignment() } label: {
                        Label {
                            Text(progress.stopping ? "正在停止校准…" : "停止批量校准")
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        } icon: {
                            Tabler(name: "x", size: PhraseControl.icon)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(PracticeButtonStyle(highlight: progress.stopping ? nil : accent))
                    .accessibilityIdentifier("stop-library-calibration")
                    .disabled(progress.stopping)
                }
            }
            Button { model.chooseFiles() } label: {
                HStack(spacing: 6) {
                    Tabler(name: "folder-open", size: 16)
                    Text("添加歌曲").font(.system(size: 13, weight: .medium))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(model.isLoading || model.libraryAlignmentProgress != nil)

        }
        .padding(.horizontal, 11)
        .padding(.top, 34)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(backdrop)
        .onChange(of: model.library.current) { searchFocused = false }
        .onChange(of: model.library.songs.map(\.id)) { _, ids in
            let existing = Set(ids)
            difficultyAssessments = difficultyAssessments.filter { existing.contains($0.key) }
        }
        .task(id: difficultyInputs) { await updateDifficulty(difficultyInputs) }
    }

    /// App icon when the bundle ships it, otherwise a crown mark on the accent
    /// tint so the brand always has a graphic anchor.
    private var brandMark: some View {
        Group {
            if let url = Bundle.main.url(forResource: "SingYourWayUp", withExtension: "icns"),
               let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(accent.opacity(0.12))
                    .overlay { Tabler(name: "crown", size: 13).foregroundStyle(accent) }
            }
        }
        .frame(width: 22, height: 22)
        .accessibilityHidden(true)
    }

    /// The ordering switch shares the 28 pt segmented control with the
    /// phrase / full-song scope in the transport bar. As three text links the
    /// selected one had to be tinted red, which gave the accent a third meaning
    /// on top of selection and the primary action.
    private var sortLinks: some View {
        PhraseSegmented(options: SongLibraryOrder.allCases,
                        selection: $order,
                        label: { $0.title },
                        accessibilityTitle: "曲库排序",
                        identifier: { "song-library-order-\($0.rawValue)" })
    }

    /// Section-header grammar: label plus a hairline, no fill and no accent bar.
    /// The filled band borrowed the row-selection language one level up, so the
    /// selected song and its group both shouted.
    private func languageHeader(_ language: SongLibraryLanguage) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: language.title.inLocale(locale))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .fixedSize()
            Rectangle()
                .fill(.primary.opacity(0.08))
                .frame(height: 1)
                .accessibilityHidden(true)
        }
        .frame(height: 20)
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("song-language-group")
    }

    /// Difficulty subgroups are a quieter label than the language partitions:
    /// no rule, just the label on the same left edge as the song titles.
    private func difficultyHeader(_ level: SongDifficulty.Level?) -> some View {
        let title: LocalizedStringResource = level?.title ?? "难度未评估"
        return Text(verbatim: title.inLocale(locale))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 11)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func updateDifficulty(_ inputs: [SidebarDifficultyInput]) async {
        let pending = inputs.filter { difficultyAssessments[$0.song.id]?.input != $0 }
        guard !pending.isEmpty else { return }
        let work = Task.detached(priority: .utility) {
            pending.compactMap { input -> SidebarDifficultyAssessment? in
                guard !Task.isCancelled else { return nil }
                return SidebarDifficultyAssessment(input: input, result: SongDifficulty.assess(input.song))
            }
        }
        let results = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
        guard !Task.isCancelled else { return }
        for result in results {
            difficultyAssessments[result.input.song.id] = result
        }
    }

    private var libraryLinks: some View {
        HStack(spacing: 6) {
            PhraseTextLink(title: "难度级别说明", compact: true, dense: true) { showsDifficultyGuide = true }
                .accessibilityIdentifier("song-difficulty-guide")
                .popover(isPresented: $showsDifficultyGuide, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
                    SongDifficultyGuide().environment(\.locale, locale)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            if model.libraryAlignmentProgress == nil {
                if model.hasCompletedLibraryAlignment {
                    PhraseTextLink(title: "查看校准结果", compact: true, dense: true) { model.showCompletedLibraryAlignment() }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier("library-calibration-result")
                } else {
                    PhraseTextLink(title: "自动校准全部", compact: true, dense: true) { model.startLibraryAlignment() }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier("calibrate-library")
                        .help("保留与曲库一致的已保存校准结果")
                        .disabled(!model.canStartLibraryAlignment)
                }
            }
        }
    }
}

private struct SidebarDifficultyInput: Equatable, Sendable {
    let song: Song

    static func == (lhs: Self, rhs: Self) -> Bool {
        let first = lhs.song
        let second = rhs.song
        return first.id == second.id && first.duration == second.duration && first.language == second.language &&
            first.detectedLanguage == second.detectedLanguage && first.phrases == second.phrases
    }
}

private struct SidebarDifficultyAssessment: Sendable {
    let input: SidebarDifficultyInput
    let result: SongDifficulty?
}

private struct SongDifficultyGuide: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("歌曲跟唱难度").font(.headline).accessibilityAddTraits(.isHeader)
            Text("等级仅根据歌曲原速下的唱词速度、单句长度、句间停顿和歌词重复程度估算。")
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            tier(.beginner, detail: "唱词通常较慢，留给换气和记词的时间较多。")
            tier(.intermediate, detail: "部分唱词较快或较长，适合先分句练习。")
            tier(.advanced, detail: "唱词通常较密或衔接较紧，可以先降速练习。")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 308, alignment: .leading)
    }

    private func tier(_ level: SongDifficulty.Level, detail: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Tabler(name: level.icon, size: 16).foregroundStyle(level.iconColor(in: scheme))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: level.title.inLocale(locale)).font(.callout.weight(.semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SongSidebarRow: View {
    let song: Song
    let model: PracticeModel
    let accent: Color
    let reviewColor: Color
    let sharedDifficulty: SidebarDifficultyAssessment?
    let assessesDifficulty: Bool
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @State private var assessment: SidebarDifficultyAssessment?
    @State private var confirmsRemoval = false

    var body: some View {
        let selected = song.id == model.library.current
        let overlapping = LyricTimeline.overlappingFollowers(in: song.phrases)
        let reviewCount = song.phrases.count { $0.needsBoundaryReview || overlapping.contains($0.id) }
        let input = SidebarDifficultyInput(song: song)
        let cached = sharedDifficulty?.input == input ? sharedDifficulty : assessment
        let difficulty = cached?.input == input ? cached?.result : nil
        let difficultyDetails = difficulty.map { difficultyDescription($0) }
        return Button { model.switchSong(song.id) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.title).font(.callout.weight(.semibold)).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(clockLabel(song.duration)).font(.caption.monospacedDigit()).fixedSize()
                        if let difficulty { difficultyBadge(difficulty.level) }
                    }
                    .foregroundStyle(Color.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let progress = model.libraryAlignmentProgress, progress.songID == song.id {
                    ProgressView(value: progress.fraction)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                        .fixedSize()
                        .accessibilityLabel("自动校准")
                } else if selected, let progress = model.alignmentProgress {
                    ProgressView(value: progress)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                        .fixedSize()
                        .accessibilityLabel("自动校准")
                } else if reviewCount > 0 {
                    Text(reviewCount.formatted())
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(reviewColor)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(reviewColor.opacity(0.10), in: Capsule())
                        .help("\(reviewCount) 句待校准")
                        .accessibilityLabel("\(reviewCount) 句待校准")
                        .fixedSize()
                }
            }
            // 44 pt is the one row rhythm in the column: 5 + 17 + 2 + 15 + 5.
            .frame(height: 44)
            // Room on the left for the selection rail, which sits in the row's
            // gutter instead of pushing the title around.
            .padding(.leading, 11)
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            // The title stays in the normal ink; selection is carried by the
            // wash and the rail, the same grammar as the lyric rows. Painting
            // the whole row red made ten songs shout at once.
            .foregroundStyle(Color.primary)
            .background(PhraseRowBackground(selected: selected, radius: 8))
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(accent)
                    .frame(width: 3)
                    .padding(.vertical, 10)
                    .padding(.leading, 1)
                    .opacity(selected ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(model.batchProgress != nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(Text(verbatim: difficultyDetails ?? ""))
        .help([song.title, difficultyDetails].compactMap { $0 }.joined(separator: "\n"))
        .contextMenu {
            Button("从曲库移除", role: .destructive) { confirmsRemoval = true }
                .disabled(model.batchProgress != nil || model.libraryAlignmentProgress != nil)
        }
        .confirmationDialog("从曲库移除「\(song.title)」？", isPresented: $confirmsRemoval, titleVisibility: .visible) {
            Button("从曲库移除", role: .destructive) { model.removeSong(song.id) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("逐句练习记录、歌词修改和已解码的音频缓存将一并移除。")
        }
        .task(id: input) {
            guard assessesDifficulty, cached?.input != input else { return }
            let work = Task.detached(priority: .utility) { [song] in SongDifficulty.assess(song) }
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled else { return }
            assessment = SidebarDifficultyAssessment(input: input, result: result)
        }
    }

    /// Only the glyph keeps the level tint. A fully tinted capsule per row put
    /// three competing colours in a 184pt column next to the red selection
    /// marker, which read as decoration rather than information.
    private func difficultyBadge(_ level: SongDifficulty.Level) -> some View {
        HStack(spacing: 3) {
            Tabler(name: level.icon, size: 11)
                .foregroundStyle(level.iconColor(in: scheme))
            Text(verbatim: level.title.inLocale(locale))
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 5)
        .frame(height: 16)
        .background(Color.primary.opacity(scheme == .dark ? 0.07 : 0.05), in: Capsule())
    }

    private func difficultyDescription(_ difficulty: SongDifficulty) -> String {
        let level = difficulty.level.title.inLocale(locale)
        let headline = LocalizedStringResource("跟唱难度 · \(level)").inLocale(locale)
        let reasons = difficulty.reasons.map { $0.title.inLocale(locale) }
        return ([headline] + reasons).joined(separator: "\n")
    }
}

private extension SongDifficulty.Level {
    var title: LocalizedStringResource {
        switch self {
        case .beginner: "小白"
        case .intermediate: "达人"
        case .advanced: "歌王"
        }
    }

    var icon: String {
        switch self {
        case .beginner: "headphones"
        case .intermediate: "microphone-2"
        case .advanced: "crown"
        }
    }

    func iconColor(in scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.beginner, .dark): Color(red: 0.42, green: 0.78, blue: 0.67)
        case (.beginner, _): Color(red: 0.14, green: 0.43, blue: 0.35)
        case (.intermediate, .dark): Color(red: 0.73, green: 0.67, blue: 1.00)
        case (.intermediate, _): Color(red: 0.36, green: 0.29, blue: 0.67)
        case (.advanced, .dark): Color(red: 0.95, green: 0.73, blue: 0.37)
        case (.advanced, _): Color(red: 0.53, green: 0.35, blue: 0.10)
        }
    }
}

private extension SongDifficulty.Reason {
    var title: LocalizedStringResource {
        switch self {
        case .pace: "唱词较快"
        case .longLines: "单句唱词较长"
        case .tightPhrasing: "句与句接得紧"
        case .fewerRepeats: "歌词重复较少"
        case .repeats: "重复段落较多"
        case .steadyPace: "唱词节奏较舒缓"
        }
    }
}
