import AVFoundation
import AppKit
import Foundation
import Observation
import SingYourWayUpCore

@MainActor
@Observable
final class PracticeModel {
    private static let lyricLayoutVersion = 7
    private static let playbackEndTolerance = 0.025
    private(set) var library = Library()
    private(set) var levels: [Float] = []
    private(set) var position: Double = 0
    private(set) var isPlaying = false
    private(set) var isWaiting = false
    private(set) var practicePlaybackPhase: PracticePlaybackPhase = .idle
    private(set) var turnStage: PracticeTurnStage = .inhale
    @ObservationIgnored private var singingStartedAt: Date?
    private(set) var isLoading = false
    private(set) var batchProgress: BatchImportProgress?
    var batchResult: BatchImportResult?
    @ObservationIgnored private var batchNeedsCancel = false
    private(set) var missingAudio = false
    private(set) var lyricNavigationRevision = UUID()
    var message: LocalizedStringResource?
    var notice: LocalizedStringResource?
    var lyricFileNotice: LocalizedStringResource?
    var pendingLyrics: URL?
    var coding: TextEncoding = .automatic
    var practiceMode = true
    var editingPhraseID: UUID?
    private(set) var editsLyricText = false
    var showsTranslations = true
    var showsFurigana = true
    @ObservationIgnored private var lastTextUndo: (UUID, Date)?
    var showFeedback = false
    let feedback = PitchFeedback()
    let lyricSpeech = LyricSpeech()
    var showSource = false

    var alignmentPreview: AlignmentRecord?
    var alignmentProgress: Double?
    var alignmentStage: LocalizedStringResource = ""
    var libraryAlignmentProgress: LibraryAlignmentProgress?
    var libraryAlignmentReport: LibraryAlignmentReport?
    var completedLibraryAlignment: LibraryAlignmentCompletion?
    var downloadProgress: Double?
    var downloadStage: LocalizedStringResource = ""
    var downloadError: LocalizedStringResource?
    var preparationSongID: String?
    var practiceOpening: Phrase?
    var dictionaryRevision = UUID()
    var checkingForUpdate = false
    var updateResult: ApplicationUpdates.Result?
    var showModels = false
    var showCalibrationLanguage = false
    var showAlignmentPreview = false
    @ObservationIgnored var analysisJob: Task<Void, Never>?
    @ObservationIgnored var openingPreparationJob: Task<Void, Never>?
    @ObservationIgnored var libraryAlignmentJob: Task<Void, Never>?
    @ObservationIgnored var libraryAlignmentID = UUID()
    @ObservationIgnored var downloadJob: Task<Void, Never>?
    @ObservationIgnored var analysisID = UUID()
    @ObservationIgnored var downloadID = UUID()
    @ObservationIgnored var downloadFractions: [Double] = []

    @ObservationIgnored let storeURL: URL
    @ObservationIgnored let audio = AudioTransport()
    @ObservationIgnored var loadJob: Task<Void, Never>?
    @ObservationIgnored var previewJob: Task<Void, Never>?
    @ObservationIgnored var saveProtected = false
    @ObservationIgnored var playbackSaveTime = Date.distantPast
    @ObservationIgnored var followingFullSong = false
    @ObservationIgnored private var practicePlaybackSource: PracticePlaybackSource?
    @ObservationIgnored private var pausedPlayback: PausedPlayback?
    @ObservationIgnored private let preferences: UserDefaults
    /// Opt-in "学习过关" tracking: per-line 在练 / 已过关 marks, the explicit
    /// Pass button, the 未过关 filter, the progress count and ⌘↩. Off by
    /// default — the singer can enable it in Settings, and stored marks are
    /// kept untouched while it is off so re-enabling restores them.
    private(set) var tracksPass: Bool

    // Practice-loop state. Everything here is transient or stored in UserDefaults;
    // only optional fields on Library / Phrase are persisted.
    private(set) var practiceLoop = PracticeLoopTracker()
    private(set) var breakHintDismissed = false
    private(set) var drawnPhraseID: UUID?
    var drawnLyricsRevealed = false
    var practiceFilter: PhrasePracticeFilter = .all
    var viewMode: PracticeViewMode = .practice
    private(set) var referencePitch: [PitchPoint] = []
    private(set) var referencePhraseID: UUID?
    private(set) var vocalRanges: [UUID: PhraseVocalRange] = [:]
    private(set) var guideTonePhraseID: UUID?
    private(set) var demoConfirmed: Set<UUID> = []
    private(set) var demoFinished = false
    var throatRestNotice = false
    @ObservationIgnored let guideTone = GuideTonePlayer()
    @ObservationIgnored var insightJob: Task<Void, Never>?
    @ObservationIgnored private var lastTickAt: Date?
    @ObservationIgnored private var wasWaiting = false
    @ObservationIgnored private var pendingPracticeSeconds = 0.0
    static let breakHintDisabledKey = "practiceLoopHintDisabled"
    static let tracksPassKey = "tracksPhrasePass"

    /// Turns opt-in pass tracking on or off. Turning it off leaves saved
    /// 在练/已过关 marks on disk (nothing is deleted) and drops the 未过关
    /// filter so the list does not stay silently filtered by a hidden chip.
    func setTracksPass(_ enabled: Bool) {
        guard tracksPass != enabled else { return }
        tracksPass = enabled
        preferences.set(enabled, forKey: Self.tracksPassKey)
        if !enabled, practiceFilter == .notPassed { practiceFilter = .all }
    }

    enum PracticePlaybackPhase: Equatable {
        case idle, listening, singing(waitUntil: Date)
    }

    enum PhrasePracticeFilter: Equatable {
        case all, notPassed, needsReview, hard
    }

    /// Top-level mode of the practice window: the segmented control in the
    /// toolbar swaps the whole work area rather than opening a panel.
    enum PracticeViewMode: Equatable {
        case practice, calibrate
    }

    struct PhrasePracticeStats: Equatable {
        let hard: Int
        let practicing: Int
        let notPassed: Int
    }

    private enum PracticePlaybackSource {
        case selected, prepared
    }

    private enum PausedPlayback {
        case prepared, wholeSong
    }
    struct Revision {
        enum Kind {
            case edit, merge
        }

        let kind: Kind
        let phrases: [Phrase]
        let lyrics: Lyrics?
        let analysis: AlignmentRecord?
        let selected: UUID?
    }
    var editHistory: [Revision] = []

    var currentIndex: Int? { library.songs.firstIndex { $0.id == library.current } }
    var song: Song? { currentIndex.map { library.songs[$0] } }
    var phrases: [Phrase] { song?.phrases ?? [] }
    var lyricLanguage: SongLanguage? {
        guard let song else { return nil }
        return song.language == .auto ? song.detectedLanguage : song.language
    }
    var usesCantonesePronunciation: Bool {
        guard let song else { return false }
        return song.cantonesePronunciation
            ?? CantonesePronunciation.likelyCantonese(title: song.title, lyrics: song.lyrics?.original ?? "")
    }
    var selected: Phrase? { phrases.first { $0.id == song?.selected } }
    var currentLyric: Phrase? { song.flatMap { LyricTimeline.at(position, in: $0.phrases) } }
    var highlightedLyric: Phrase? { practiceMode && !(isPlaying && followingFullSong) ? selected ?? currentLyric : currentLyric }
    var lyricInView: UUID? {
        editingPhraseID ?? highlightedLyric?.id ?? LyricTimeline.preceding(position, in: phrases)?.id ?? phrases.first?.id
    }
    var settings: Practice { song?.settings ?? Practice() }
    var playable: Bool { song != nil && !missingAudio && !isLoading }
    var shouldReschedulePhrase: Bool { isPlaying && practicePlaybackSource == .selected }
    var firstPlayablePhrase: Phrase? { nextPlayablePhrase(after: nil) }
    var playablePreparedOpening: Phrase? {
        guard let opening = practiceOpening, let first = phrases.first,
              opening.id == first.id, opening.text == first.text,
              opening.span?.bounded(by: song?.duration ?? 0) != nil else { return nil }
        return opening
    }
    var hasJapaneseDictionary: Bool {
        Dependencies.ready("JMdict-readings.sqlite", in: storeURL.deletingLastPathComponent())
    }

    // MARK: Practice progress, filters and wellbeing

    var practiceStats: PhrasePracticeStats {
        let rows = phrases
        return PhrasePracticeStats(
            hard: rows.count { $0.hardMarkedAt != nil },
            practicing: rows.count { $0.practiceState == .practicing },
            notPassed: rows.count { ($0.practiceState ?? .notStarted) != .passed }
        )
    }

    var visiblePhrases: [Phrase] {
        switch practiceFilter {
        case .all: return phrases
        case .notPassed: return tracksPass ? phrases.filter { ($0.practiceState ?? .notStarted) != .passed } : phrases
        case .needsReview: return phrases.filter { $0.needsBoundaryReview }
        case .hard: return phrases.filter { $0.hardMarkedAt != nil }
        }
    }

    /// Switches between the practice stage and the calibration stage. Leaving
    /// calibration commits an open lyric edit so no field is left half-typed.
    func setViewMode(_ mode: PracticeViewMode) {
        if mode == .practice, editingPhraseID != nil { finishPhraseEdit() }
        if mode == .calibrate { pause() }
        viewMode = mode
    }

    /// The bottom bar's whole-song transport: plays the song from start (or
    /// from wherever the playhead is) and follows the lyric timeline.
    var isWholeSongPlaying: Bool { isPlaying && followingFullSong }

    func toggleWholeSong() {
        guard playable else { return }
        if isWholeSongPlaying { pause() }
        else { resume(continueWholeSong: true) }
    }

    var showsBreakHint: Bool {
        practiceLoop.shouldSuggestBreak && !breakHintDismissed
    }

    var todayPracticeSeconds: Int {
        library.practiceLog?[PracticeDay.key()] ?? 0
    }

    var todayPracticeMinutes: Int { todayPracticeSeconds / 60 }

    var practiceTimeHint: LocalizedStringResource? {
        let seconds = todayPracticeSeconds
        if seconds >= 2400 { return "今天已经练了 40 分钟，可以收工让嗓子休息了。" }
        if seconds >= 1200 { return "已经练了 20 分钟，起来喝口水、活动一下再继续。" }
        return nil
    }

    func vocalRange(for id: UUID) -> PhraseVocalRange? {
        vocalRanges[id]
    }

    func transposeSuggestion(for id: UUID) -> (range: PhraseVocalRange, comfortableHigh: Double, transpose: Int)? {
        guard let range = vocalRanges[id], let high = feedback.comfortableHigh,
              let transpose = VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: high) else { return nil }
        return (range, high, transpose)
    }

    func canPlayGuideTone(for phrase: Phrase) -> Bool {
        guard let song, let span = phrase.span?.bounded(by: song.duration),
              span.duration <= GuideToneSynthesizer.maximumSpanDuration else { return false }
        return referencePhraseID == phrase.id && referencePitch.count >= 5
    }

    var isGuideTonePlaying: Bool {
        guideTone.active && guideTonePhraseID == practicePhrase?.id
    }

    /// The line the console acts on: the selected row, or the first singable row when the
    /// song has no selection yet. Insights and the guide tone always refer to this line.
    private var practicePhrase: Phrase? { selected ?? firstPlayablePhrase }

    var hidesCurrentFromAutoScroll: Bool {
        guard let drawnPhraseID, !drawnLyricsRevealed else { return false }
        return selected?.id == drawnPhraseID || highlightedLyric?.id == drawnPhraseID
    }

    var demoProgress: (done: Int, total: Int) {
        // Only the bundled practice demo has a "listen, sing, confirm" flow; a regular song
        // must never report demo steps.
        guard isPracticeDemo else { return (0, 0) }
        let playable = phrases.filter { $0.span?.bounded(by: song?.duration ?? 0) != nil }
        return (playable.count { demoConfirmed.contains($0.id) }, playable.count)
    }

    var nextUnpassedPhrase: Phrase? {
        guard tracksPass, let song else { return nil }
        let start = selected.flatMap { target in phrases.firstIndex { $0.id == target.id } } ?? -1
        let candidates = phrases.indices.filter { index in
            let phrase = phrases[index]
            return (phrase.practiceState ?? .notStarted) != .passed
                && phrase.span?.bounded(by: song.duration) != nil
        }
        guard !candidates.isEmpty else { return nil }
        return candidates.first { $0 > start }.map { phrases[$0] } ?? candidates.first.map { phrases[$0] }
    }

    func nextPlayablePhrase(after id: UUID?) -> Phrase? {
        guard let song else { return nil }
        let start = id.flatMap { id in song.phrases.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        return song.phrases[start...].first { $0.span?.bounded(by: song.duration) != nil }
    }

    func previousPlayablePhrase(before id: UUID) -> Phrase? {
        guard let song, let index = song.phrases.firstIndex(where: { $0.id == id }) else { return nil }
        return song.phrases[..<index].last { $0.span?.bounded(by: song.duration) != nil }
    }

    // MARK: Phrase marks (P0-4)

    func cyclePracticeState(for id: UUID) {
        guard tracksPass, let phrase = phrases.first(where: { $0.id == id }) else { return }
        let next = (phrase.practiceState ?? .notStarted).next
        change { song in
            guard let index = song.phrases.firstIndex(where: { $0.id == id }) else { return }
            song.phrases[index].practiceState = next == .notStarted ? nil : next
        }
    }

    /// Marks the line the console is acting on as passed and moves the focus
    /// to the next singable line without starting playback, so the practice
    /// loop is: sing → pass → press the red button again. A line that is
    /// already passed is cleared instead, which keeps the action reversible.
    func markPhrasePassed(_ id: UUID? = nil) {
        guard tracksPass, batchProgress == nil,
              let target = id.flatMap({ id in phrases.first { $0.id == id } }) ?? selected ?? firstPlayablePhrase else { return }
        if target.practiceState == .passed {
            cyclePracticeState(for: target.id)
            return
        }
        pause()
        change { song in
            guard let index = song.phrases.firstIndex(where: { $0.id == target.id }) else { return }
            song.phrases[index].practiceState = .passed
        }
        if let next = nextPlayablePhrase(after: target.id) {
            select(next.id, play: false)
        }
    }

    func toggleHardMark(for id: UUID) {
        guard let phrase = phrases.first(where: { $0.id == id }) else { return }
        let mark: Date? = phrase.hardMarkedAt == nil ? .now : nil
        change { song in
            guard let index = song.phrases.firstIndex(where: { $0.id == id }) else { return }
            song.phrases[index].hardMarkedAt = mark
        }
    }

    func playNextUnpassedPhrase() {
        if let phrase = nextUnpassedPhrase { playPhrase(phrase) }
    }

    // MARK: Draw one phrase (P1-6)

    func drawPhrase() {
        guard let song else { return }
        let playable = phrases.filter { $0.span?.bounded(by: song.duration) != nil }
        guard !playable.isEmpty else { return }
        let pool: [Phrase]
        if playable.count < 3 {
            // Fewer than three singable lines: fall back to sampling every line.
            pool = playable
        } else if tracksPass {
            let remaining = playable.filter { ($0.practiceState ?? .notStarted) != .passed }
            pool = remaining.isEmpty ? playable : remaining
        } else {
            pool = playable
        }
        let others = pool.filter { $0.id != selected?.id }
        guard let choice = (others.isEmpty ? pool : others).randomElement() else { return }
        drawnPhraseID = choice.id
        drawnLyricsRevealed = false
        pause()
        // Drawing is a phrase-practice action: leave whole-song mode so the drawn line, not
        // the whole song, is what starts playing below.
        if !practiceMode { setPracticeMode(true) }
        select(choice.id, play: true, reveal: false)
    }

    func revealDrawnLyrics() {
        guard drawnPhraseID != nil else { return }
        drawnLyricsRevealed = true
        lyricNavigationRevision = UUID()
    }

    // MARK: Guide tone (P1-3)

    func toggleGuideTone() {
        if isGuideTonePlaying {
            stopGuideTone()
        } else {
            playGuideTone()
        }
    }

    func playGuideTone() {
        guard let phrase = practicePhrase, let song, let span = phrase.span?.bounded(by: song.duration),
              span.duration <= GuideToneSynthesizer.maximumSpanDuration,
              referencePhraseID == phrase.id, referencePitch.count >= 5 else { return }
        let samples = GuideToneSynthesizer.samples(reference: referencePitch, span: span,
                                                   transpose: settings.effectiveTranspose)
        guard !samples.isEmpty else { return }
        pause()
        do {
            try guideTone.play(samples: samples, sampleRate: 44_100)
            guideTonePhraseID = phrase.id
        } catch {
            message = error.presentationText
        }
    }

    func stopGuideTone() {
        guideTone.stop()
        guideTonePhraseID = nil
    }

    // MARK: Vocal range and breath cues (P1-1, P1-2)

    func refreshPhraseInsights() {
        insightJob?.cancel()
        guard let song, let phrase = practicePhrase,
              let span = phrase.span?.bounded(by: song.duration) else {
            referencePitch = []
            referencePhraseID = nil
            return
        }
        let songID = song.id
        let phraseID = phrase.id
        let url = ReferencePitch.sourceURL(for: song)
        let vocalURL = song.vocalReferenceURL
        let words = wordTimes(for: phrase)
        insightJob = Task {
            let work = Task.detached(priority: .utility) { () -> (points: [PitchPoint], range: PhraseVocalRange?, cues: [Double]) in
                let points = (try? ReferencePitch.read(url, span: span)) ?? []
                let range = VocalRangeAnalyzer.summarize(points: points, span: span)
                var levels: [Float]?
                if let vocalURL, let edges = try? VocalEdges(url: vocalURL) { levels = edges.levels }
                let cues = BreathCueAnalyzer.cues(in: span, evidence: BreathCueEvidence(
                    wordTimes: words, vocalLevels: levels, vocalStep: 0.01, pitchPoints: points))
                return (points, range, cues)
            }
            let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, self.song?.id == songID, self.practicePhrase?.id == phraseID else { return }
            self.referencePitch = result.points
            self.referencePhraseID = phraseID
            self.vocalRanges[phraseID] = result.range
            let cues = result.cues.isEmpty ? nil : result.cues
            if let current = self.phrases.first(where: { $0.id == phraseID }), current.breathCues != cues {
                self.change { song in
                    guard let index = song.phrases.firstIndex(where: { $0.id == phraseID }) else { return }
                    song.phrases[index].breathCues = cues
                }
            }
        }
    }

    private func wordTimes(for phrase: Phrase) -> [Double] {
        guard let lines = song?.lyrics?.lines, let span = phrase.span else { return [] }
        let ids = Set(phrase.sourceIDs)
        return lines.filter { ids.contains($0.id) }.flatMap(\.words)
            .filter { $0 >= span.start - 0.05 && $0 <= span.end + 0.05 }
            .sorted()
    }

    // MARK: Per-phrase record (P2)

    func recordPitchResult(cents: Double, for id: UUID) {
        guard cents.isFinite, phrases.contains(where: { $0.id == id }) else { return }
        let date = Date.now
        change { song in
            guard let index = song.phrases.firstIndex(where: { $0.id == id }) else { return }
            var record = song.phrases[index].practiceRecord
                ?? PhrasePracticeRecord(count: 0, lastDirection: .matched, date: date)
            record.record(cents: cents, date: date)
            song.phrases[index].practiceRecord = record
        }
    }

    // MARK: Break hint and practice time (P0-4, P2)

    func recordPracticePlayback(seconds elapsed: Double) {
        guard elapsed.isFinite, elapsed > 0 else { return }
        recordPracticeTime(elapsed)
        if practicePlaybackSource == .selected, let id = selected?.id {
            updateLoop { $0.recordPlayback(phraseID: id, seconds: elapsed) }
        }
    }

    func recordPracticeLoop() {
        guard let id = selected?.id else { return }
        updateLoop { $0.recordLoop(phraseID: id) }
    }

    private func recordPracticeTime(_ elapsed: Double) {
        pendingPracticeSeconds += elapsed
        guard pendingPracticeSeconds >= 1 else { return }
        let whole = Int(pendingPracticeSeconds)
        pendingPracticeSeconds -= Double(whole)
        let key = PracticeDay.key(for: Date.now)
        let before = library.practiceLog?[key] ?? 0
        var log = library.practiceLog ?? [:]
        log[key, default: 0] += whole
        library.practiceLog = log
        // 分钟数变化时才落盘：既让「今天已练」跨重启保留，又不至于每秒写一次库。
        if (log[key] ?? 0) / 60 != before / 60 {
            _ = writeLibrary(library)
        }
    }

    /// Clears today's practice log so "今天已练" starts from zero again. Only
    /// the current day's entry is removed; earlier days stay for history.
    func resetTodayPractice() {
        let key = PracticeDay.key(for: Date.now)
        guard (library.practiceLog?[key] ?? 0) > 0 else { return }
        pendingPracticeSeconds = 0
        library.practiceLog?[key] = nil
        _ = writeLibrary(library)
    }

    private func updateLoop(_ update: (inout PracticeLoopTracker) -> Void) {
        var tracker = practiceLoop
        update(&tracker)
        practiceLoop = tracker
    }

    func slowReplayForBreak() {
        resetLoopTracking()
        updateSettings { $0.speed = 0.8 }
        if let phrase = selected { playPhrase(phrase) }
    }

    func nextPhraseForBreak() {
        resetLoopTracking()
        if let next = nextPlayablePhrase(after: selected?.id) ?? firstPlayablePhrase {
            playPhrase(next)
        }
    }

    func restForBreak() {
        pause()
    }

    private func resetLoopTracking() {
        practiceLoop = PracticeLoopTracker()
        // Acting on the hint already drops the loop counter to zero, so the hint stays hidden
        // until the phrase is played enough times again; no separate dismissal is needed here.
        breakHintDismissed = false
        wasWaiting = false
    }

    // MARK: Throat care (P2)

    func reportThroatDiscomfort() {
        pause()
        feedback.stop()
        stopGuideTone()
        throatRestNotice = true
    }

    func dismissThroatRestNotice() {
        throatRestNotice = false
    }

    // MARK: Demo flow (P1-5)

    func confirmDemoPhrase() {
        guard isPracticeDemo, let phrase = selected else { return }
        demoConfirmed.insert(phrase.id)
        if let next = phrases.first(where: { $0.span?.bounded(by: song?.duration ?? 0) != nil && !demoConfirmed.contains($0.id) }) {
            playPhrase(next)
        } else {
            pause()
            demoFinished = true
        }
    }

    func restartDemo() {
        guard isPracticeDemo else { return }
        demoConfirmed = []
        demoFinished = false
        if let first = firstPlayablePhrase { playPhrase(first) }
    }

    func playPhrase(_ phrase: Phrase) {
        guard playable, phrase.span?.bounded(by: song?.duration ?? 0) != nil else { return }
        if !practiceMode {
            pause()
            setPracticeMode(true)
        }
        select(phrase.id)
    }

    init(profile: URL? = nil, preferences: UserDefaults = .standard, decodedCacheLimitBytes: Int64? = nil) {
        self.preferences = preferences
        tracksPass = preferences.bool(forKey: Self.tracksPassKey)
        let root = profile ?? DependencyPaths.profile
        storeURL = root.appending(path: "Library.json")
        audio.finished = { [weak self] in self?.tick(); self?.save() }
        audio.failed = { [weak self] in self?.message = $0.presentationText; self?.tick() }
        audio.beforeRepeat = { [weak self] in self?.updatePreparedOpeningForRepeat() }
        audio.repeatPhaseChanged = { [weak self] in self?.tick() }
        guideTone.finished = { [weak self] in self?.guideTonePhraseID = nil }
        let hadLibrary = FileManager.default.fileExists(atPath: storeURL.path)
        let loaded = Library.loadRecovering(from: storeURL)
        library = loaded.library
        if let error = loaded.error {
            if let backup = loaded.backupURL {
                message = "练习记录读取失败。原记录已备份为 \(backup.lastPathComponent)，恢复 \(library.songs.count) 首歌曲，跳过 \(loaded.skippedSongs) 首无法读取的歌曲。"
            } else {
                saveProtected = true
                message = "练习记录读取失败。原记录已保留。\n\(error.presentationText)"
            }
        }
        for index in library.songs.indices {
            if library.songs[index].settings.gapDefaultVersion == nil {
                if library.songs[index].settings.gap == 0 {
                    library.songs[index].settings.gap = 1
                }
                library.songs[index].settings.gapDefaultVersion = 1
            }
            LyricImport.removeLegacyRichLRCMetadata(from: &library.songs[index])
        }
        let cache = decodedAudioCacheURL
        let missingLibraryWithCache = !hadLibrary && FileManager.default.fileExists(atPath: cache.path)
        // Also protect profiles repaired by earlier builds before this flag existed.
        let hasRecoveryBackup = (try? FileManager.default.contentsOfDirectory(atPath: root.path))?
            .contains { $0.hasPrefix("Library.corrupt-") && $0.hasSuffix(".json") } == true
        if loaded.error != nil || missingLibraryWithCache || hasRecoveryBackup {
            library.preserveUnreferencedDecodedAudio = true
        }
        if loaded.error == nil && !missingLibraryWithCache {
            evictDecodedAudio(in: cache, limitBytes: decodedCacheLimitBytes ?? DecodedAudioCache.configuredLimit())
        }
        restoreAudio()
        save()
    }

    private var decodedAudioCacheURL: URL {
        storeURL.deletingLastPathComponent().appending(path: "DecodedAudio", directoryHint: .isDirectory)
    }

    /// Use the actual cache entry referenced by each song. Check source fingerprints
    /// only for old entries that would otherwise need eviction.
    private func evictDecodedAudio(in cache: URL, limitBytes: Int64) {
        var references: [String: [Song]] = [:]
        var keeping = Set<String>()
        for song in library.songs {
            if let name = DecodedAudioCache.entryName(containing: song.audioURL, in: cache) {
                references[name, default: []].append(song)
                if song.id == library.current { keeping.insert(name) }
            }
            // A source or a separate vocal reference stored under the cache root is user data.
            for file in [song.sourceAudioURL, song.vocalReferenceURL].compactMap({ $0 }) {
                if let name = DecodedAudioCache.entryName(containing: file.resolvingSymlinksInPath(),
                                                         in: cache.resolvingSymlinksInPath()) {
                    keeping.insert(name)
                }
            }
        }
        let preserveOrphans = library.preserveUnreferencedDecodedAudio == true
        DecodedAudioCache.evict(in: cache, keeping: keeping, limitBytes: limitBytes) { name in
            guard let songs = references[name] else { return !preserveOrphans }
            return songs.allSatisfy { AudioImport.canRebuildDecodedCopy(of: $0, cache: cache) }
        }
    }

    func chooseFiles(lyricsOnly: Bool = false, relink: Bool = false) {
        guard batchProgress == nil, libraryAlignmentProgress == nil else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = !relink && !lyricsOnly
        panel.canChooseDirectories = false
        panel.allowedContentTypes = (lyricsOnly ? LyricImport.extensions : relink ? AudioImport.extensions : AudioImport.extensions + LyricImport.extensions)
            .compactMap { .init(filenameExtension: $0) }
        let locale = InterfaceLanguage.currentLocale
        let title: LocalizedStringResource = relink ? "重新关联音频" : lyricsOnly ? "打开歌词" : "添加歌曲"
        let prompt: LocalizedStringResource = relink || lyricsOnly ? "打开" : "添加"
        panel.title = title.inLocale(locale)
        panel.prompt = prompt.inLocale(locale)
        panel.message = LocalizedStringResource("本软件不提供音乐下载。请使用电脑中已有且有权使用的歌曲和歌词，仅用于个人学习练唱。")
            .inLocale(locale)
        if lyricsOnly {
            let picker = NSPopUpButton()
            picker.addItems(withTitles: TextEncoding.allCases.map { $0.title.inLocale(locale) })
            picker.selectItem(at: TextEncoding.allCases.firstIndex(of: coding) ?? 0)
            let label = LocalizedStringResource("歌词编码").inLocale(locale)
            let row = NSStackView(views: [NSTextField(labelWithString: label), picker])
            row.spacing = 9
            row.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
            panel.accessoryView = row
            panel.isAccessoryViewDisclosed = true
            guard panel.runModal() == .OK else { return }
            coding = TextEncoding.allCases[max(0, picker.indexOfSelectedItem)]
        } else {
            guard panel.runModal() == .OK else { return }
        }
        ingest(panel.urls, relink: relink, targetCurrentSong: lyricsOnly)
    }

    func ingest(_ urls: [URL], relink: Bool = false, targetCurrentSong: Bool = false) {
        guard !urls.isEmpty, batchProgress == nil, libraryAlignmentProgress == nil else { return }
        var seen = Set<URL>()
        let unique = urls.map(\.standardizedFileURL).filter { seen.insert($0).inserted }
        let tracks = unique.filter { AudioImport.extensions.contains($0.pathExtension.lowercased()) }
        let texts = unique.filter { LyricImport.extensions.contains($0.pathExtension.lowercased()) }
        if relink {
            guard tracks.count == 1, let track = tracks.first else {
                message = "请为当前曲目选择一份对应的音频。"
                return
            }
            openAudio(track, lyrics: nil, relink: true)
        } else if tracks.count > 1 || texts.count > 1 {
            importBatch(tracks: tracks, lyrics: texts)
        } else if let track = tracks.first {
            openAudio(track, lyrics: texts.first)
        } else if let lyrics = texts.first {
            if song != nil && !isLoading && (!isPracticeDemo || targetCurrentSong) { importLyrics(lyrics) }
            else { pendingLyrics = lyrics; notice = "已选择 \(lyrics.lastPathComponent)。请打开对应的音频。" }
        } else {
            message = "未选择支持的歌曲或歌词文件。"
        }
    }

    private func importBatch(tracks: [URL], lyrics: [URL]) {
        guard !saveProtected else {
            message = "当前曲库无法写入。请修复后再添加歌曲。"
            return
        }
        let tracksForMatching = tracks.isEmpty ? library.songs.map { $0.originalAudioURL.standardizedFileURL } : tracks
        let plan = BatchImportPlan(tracks: tracksForMatching, lyrics: lyrics)
        let work = tracks.isEmpty ? plan.items.filter { $0.lyrics != nil } : plan.items
        var report = BatchImportResult(unmatched: plan.unmatchedLyrics.map(\.lastPathComponent))
        guard !work.isEmpty else { batchResult = report; return }

        pause()
        feedback.stop()
        editingPhraseID = nil
        cancelAlignment()
        loadJob?.cancel()
        notice = nil
        isLoading = true
        batchNeedsCancel = false
        batchResult = nil
        batchProgress = BatchImportProgress(completed: 0, total: work.count)
        let cache = decodedAudioCacheURL
        loadJob = Task {
            var updated = library
            for (index, item) in work.enumerated() {
                if batchNeedsCancel || Task.isCancelled { break }
                do {
                    let existingID = tracks.isEmpty
                        ? updated.songs.first { $0.originalAudioURL.standardizedFileURL == item.track }?.id : nil
                    let id: String
                    if let existingID { id = existingID }
                    else { id = try await trackID(for: item.track) }
                    guard !batchNeedsCancel, !Task.isCancelled else { break }
                    if let current = updated.songs.firstIndex(where: { $0.id == id }) {
                        report.existing += 1
                        attachBatchLyrics(item: item, to: &updated.songs[current], report: &report)
                    } else {
                        let playableURL = try await AudioImport.prepare(item.track, fingerprint: id, cache: cache)
                        guard !batchNeedsCancel, !Task.isCancelled else { break }
                        let file = try AVAudioFile(forReading: playableURL)
                        guard file.length > 0, file.processingFormat.sampleRate > 0 else { throw AudioError.unreadable }
                        var record = Song(id: id, audioURL: playableURL,
                                          duration: Double(file.length) / file.processingFormat.sampleRate)
                        record.sourceAudioURL = playableURL == item.track ? nil : item.track
                        attachBatchLyrics(item: item, to: &record, report: &report)
                        updated.songs.append(record)
                        report.added += 1
                    }
                } catch is CancellationError {
                    break
                } catch {
                    report.unreadable.append(item.track.lastPathComponent)
                }
                batchProgress = BatchImportProgress(completed: index + 1, total: work.count)
            }
            report.cancelled = batchNeedsCancel || Task.isCancelled
            let initial = updated.current == nil
            if initial { updated.current = updated.songs.last?.id }
            isLoading = false
            batchProgress = nil
            if writeLibrary(updated) {
                let currentHadLyrics = !phrases.isEmpty
                library = updated
                if initial { restoreAudio(refreshLyrics: false) }
                showPendingLyricsNoticeIfNeeded()
                lyricNavigationRevision = UUID()
                batchResult = report
                if !report.cancelled, !currentHadLyrics, !phrases.isEmpty { startAlignmentIfNeeded() }
            }
        }
    }

    func cancelBatchImport() {
        if batchProgress != nil {
            batchNeedsCancel = true
            loadJob?.cancel()
        }
    }

    private func trackID(for url: URL) async throws -> String {
        let worker = Task.detached(priority: .userInitiated) { try AudioFeatures.fingerprint(url) }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    private func attachBatchLyrics(item: BatchImportPlan.Item, to song: inout Song, report: inout BatchImportResult) {
        let selection: LyricSelection?
        if let explicit = item.lyrics {
            guard song.phrases.isEmpty else {
                report.existingLyrics.append(explicit.lastPathComponent)
                return
            }
            selection = (explicit, Result { try prepareLyrics(explicit, for: song) })
        } else {
            selection = item.maySearchNearby ? discoverLyrics(near: item.track, for: song) : nil
        }
        if let selection {
            switch selection.contents {
            case .success(let prepared) where !prepared.phrases.isEmpty:
                let rows = prepared.phrases
                song.lyrics = prepared.document
                song.phrases = rows
                song.detectedLanguage = LyricAligner.suggestLanguage(for: rows.prefix(90).map(\.text).joined(separator: " "))
                song.lyricLayoutVersion = Self.lyricLayoutVersion
                song.selected = rows.first?.id
                report.paired += 1
            case .success:
                break
            case .failure:
                report.unreadable.append(selection.url.lastPathComponent)
            }
        }
        if song.phrases.isEmpty { report.missingLyrics.append(item.track.lastPathComponent) }
    }

    var canOpenDemo: Bool {
        !isLoading && batchProgress == nil && alignmentProgress == nil && libraryAlignmentProgress == nil && !saveProtected
    }

    private var demoDirectory: URL {
        storeURL.deletingLastPathComponent().appending(path: "PracticeDemo", directoryHint: .isDirectory)
    }

    var isPracticeDemo: Bool {
        song?.originalAudioURL.deletingLastPathComponent().standardizedFileURL.path == demoDirectory.standardizedFileURL.path
    }

    func openDemo(title: String, assets: URL? = Bundle.main.url(forResource: "PracticeDemo", withExtension: nil)) {
        guard canOpenDemo else { return }
        guard let assets else { message = "无法打开示范歌曲。"; return }
        let directory = demoDirectory
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let existing = library.songs.first {
                $0.originalAudioURL.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path
            }
            let audio = existing?.originalAudioURL ?? directory.appending(path: title + ".wav")
            let lyrics = audio.deletingPathExtension().appendingPathExtension("srt")
            for destination in [audio, lyrics] where !FileManager.default.fileExists(atPath: destination.path) {
                let source = assets.appending(path: "Demo." + destination.pathExtension)
                try FileManager.default.copyItem(at: source, to: destination)
            }
            openAudio(audio, lyrics: nil, asDemo: true)
        } catch {
            message = error.presentationText
        }
    }

    func openAudio(_ url: URL, lyrics: URL?, relink: Bool = false, asDemo: Bool = false) {
        guard !saveProtected else {
            message = "当前曲库无法写入。请修复后再添加歌曲。"
            return
        }
        pause()
        feedback.stop()
        stopGuideTone()
        editingPhraseID = nil
        drawnPhraseID = nil
        drawnLyricsRevealed = false
        demoConfirmed = []
        demoFinished = false
        practiceFilter = .all
        viewMode = .practice
        // A new track must not be paired with the previous track's pitch curve or ranges.
        insightJob?.cancel()
        referencePitch = []
        referencePhraseID = nil
        vocalRanges = [:]
        lyricFileNotice = nil
        cancelAlignment()
        loadJob?.cancel()
        let originalID = library.current
        let decodeCache = decodedAudioCacheURL
        isLoading = true
        loadJob = Task {
            do {
                let id = try await trackID(for: url)
                try Task.checkCancellation()
                if relink && originalID != id {
                    throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "此音频与已保存曲目的文件指纹不同。可以通过「添加歌曲」作为另一版本导入。"])
                }
                let audioURL = try await AudioImport.prepare(url, fingerprint: id, cache: decodeCache)
                let sourceURL = audioURL == url ? nil : url
                try Task.checkCancellation()
                let duration = try audio.load(audioURL)
                editHistory = []
                levels = []
                missingAudio = false
                if let index = library.songs.firstIndex(where: { $0.id == id }) {
                    let existing = library.songs[index]
                    if existing.originalAudioURL.standardizedFileURL != url.standardizedFileURL,
                       CalibratedLRC.hasPracticeTiming(existing) {
                        // A copy beside the relocated audio may predate edits in the library.
                        library.songs[index].pendingCalibrationWrite = .init(previousDigest: nil)
                    }
                    library.songs[index].audioURL = audioURL
                    library.songs[index].sourceAudioURL = sourceURL
                    library.songs[index].duration = duration
                } else {
                    var track = Song(id: id, audioURL: audioURL, duration: duration)
                    track.sourceAudioURL = sourceURL
                    if asDemo { track.settings.waitForFullPhrase = true }
                    library.songs.append(track)
                }
                library.current = id
                migrateLyrics()
                position = min(duration, song?.position ?? 0)
                audio.stop(at: position)
                audio.speed = settings.speed
                audio.transpose = settings.effectiveTranspose
                var pair = lyrics
                if pair == nil, !asDemo, !relink, let pendingLyrics,
                   BatchImportPlan.name(pendingLyrics) == BatchImportPlan.name(url) {
                    pair = pendingLyrics
                }
                notice = nil
                isLoading = false
                practiceMode = settings.wholeSong != true
                if let pair {
                    if importLyrics(pair), pair == pendingLyrics { pendingLyrics = nil }
                } else if let song { restoreLyrics(for: song) }
                showPendingLyricsNoticeIfNeeded()
                save()
                restoreMissingLyricFile()
                analyzeWaveform(audioURL, id: id)
                if asDemo {
                    if let selected, selected.span?.bounded(by: duration) != nil { playPhrase(selected) }
                    else if let firstPlayablePhrase { playPhrase(firstPlayablePhrase) }
                } else {
                    refreshPhraseInsights()
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                message = error.presentationText
            }
            isLoading = false
        }
    }

    func switchSong(_ id: String) {
        guard batchProgress == nil else { return }
        if id == library.current {
            if !isPlaying, !isLoading, editingPhraseID == nil, analysisJob == nil, libraryAlignmentProgress == nil,
               let song, CalibratedLRC.hasPracticeTiming(song) {
                _ = restoreAdjacentCalibration(for: song)
                restoreMissingLyricFile()
            }
            return
        }
        loadJob?.cancel()
        isLoading = false
        pause()
        feedback.stop()
        stopGuideTone()
        editingPhraseID = nil
        drawnPhraseID = nil
        drawnLyricsRevealed = false
        demoConfirmed = []
        demoFinished = false
        practiceFilter = .all
        viewMode = .practice
        cancelAlignment()
        library.current = id
        editHistory = []
        restoreAudio()
        showPendingLyricsNoticeIfNeeded()
        save()
    }

    func removeSong(_ id: String) {
        guard batchProgress == nil, libraryAlignmentProgress == nil,
              let index = library.songs.firstIndex(where: { $0.id == id }) else { return }
        let wasCurrent = library.current == id
        var updated = library
        if let currentIndex, !wasCurrent { updated.songs[currentIndex].position = position }
        updated.songs.remove(at: index)
        if wasCurrent {
            let neighbor = max(0, index - 1)
            updated.current = updated.songs.indices.contains(neighbor) ? updated.songs[neighbor].id : nil
        }
        guard writeLibrary(updated) else { return }
        DecodedAudioCache.removeEntry(named: id, in: decodedAudioCacheURL)
        library = updated
        guard wasCurrent else { return }

        loadJob?.cancel()
        isLoading = false
        cancelAlignment()
        lyricSpeech.stop()
        pausedPlayback = nil
        audio.unload()
        tick()
        feedback.stop()
        stopGuideTone()
        resetLoopTracking()
        drawnPhraseID = nil
        drawnLyricsRevealed = false
        demoConfirmed = []
        demoFinished = false
        practiceFilter = .all
        viewMode = .practice
        editingPhraseID = nil
        lastTextUndo = nil
        editHistory = []
        restoreAudio(refreshLyrics: false)
        lyricNavigationRevision = UUID()
    }

    private func restoreAudio(refreshLyrics: Bool = true) {
        previewJob?.cancel()
        insightJob?.cancel()
        referencePitch = []
        referencePhraseID = nil
        vocalRanges = [:]
        drawnPhraseID = nil
        drawnLyricsRevealed = false
        levels = []
        notice = nil
        lyricFileNotice = nil
        missingAudio = false
        migrateLyrics()
        guard let song else { return }
        practiceMode = song.settings.wholeSong != true
        do {
            _ = try audio.load(song.audioURL)
            DecodedAudioCache.markUsed(song.audioURL, in: decodedAudioCacheURL)
            position = song.position
            audio.stop(at: position)
            audio.speed = song.settings.speed
            audio.transpose = song.settings.effectiveTranspose
            analyzeWaveform(song.audioURL, id: song.id)
            guard refreshLyrics else { return }
            restoreLyrics(for: song)
            restoreMissingLyricFile()
            refreshPhraseInsights()
        } catch {
            audio.unload()
            position = song.position
            missingAudio = true
            notice = "音频已移动或无法读取。请重新关联音频。"
            if let source = song.sourceAudioURL, FileManager.default.isReadableFile(atPath: source.path) {
                openAudio(source, lyrics: nil, relink: true)
            }
        }
    }

    private func nearbyLyrics(for url: URL, accepting accepts: (URL) -> Bool = { _ in true }) -> URL? {
        let directory = url.deletingLastPathComponent()
        let extensions = LyricImport.extensions
        let exact = extensions.map { directory.appending(path: url.deletingPathExtension().lastPathComponent + "." + $0) }
        if let selected = exact.first(where: { FileManager.default.isReadableFile(atPath: $0.path) && accepts($0) }) {
            return selected
        }
        let neighbors = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                       options: [.skipsHiddenFiles])) ?? []
        let exactNames = Set(exact.map(\.lastPathComponent))
        let stem = BatchImportPlan.name(url)
        for ext in extensions {
            if let selected = neighbors.first(where: {
                !exactNames.contains($0.lastPathComponent) && $0.pathExtension.lowercased() == ext &&
                    BatchImportPlan.name($0) == stem && FileManager.default.isReadableFile(atPath: $0.path) && accepts($0)
            }) { return selected }
        }
        return nil
    }

    private struct PreparedLyrics {
        let document: Lyrics
        let data: Data
        let phrases: [Phrase]
    }
    private typealias LyricSelection = (url: URL, contents: Result<PreparedLyrics, Error>)

    private func discoverLyrics(near audio: URL, for song: Song) -> LyricSelection? {
        guard song.phrases.isEmpty else { return nil }
        var fallback: LyricSelection?
        var playable: LyricSelection?
        _ = nearbyLyrics(for: audio) { url in
            let candidate: LyricSelection = (url, Result { try prepareLyrics(url, for: song) })
            switch candidate.contents {
            case .success(let prepared):
                if !prepared.phrases.isEmpty {
                    playable = candidate
                    return true
                }
                if fallback == nil, song.lyrics == nil { fallback = candidate }
                return false
            case .failure(let error):
                // A file with no importable lyric lines (for example a rich LRC with
                // only credits) is not a candidate worth reporting on every open.
                if case LyricError.empty = error { return false }
                if fallback == nil, song.lyrics == nil { fallback = candidate }
                return false
            }
        }
        return playable ?? fallback
    }

    private func restoreLyrics(for song: Song) {
        guard !restoreAdjacentCalibration(for: song) else { return }
        if let nearby = discoverLyrics(near: song.originalAudioURL, for: song) { importLyrics(nearby, for: song) }
        else if song.analysis != nil { notice = "已恢复上次校准和练唱进度。" }
        else { startAlignmentIfNeeded() }
    }

    private func restoreAdjacentCalibration(for song: Song) -> Bool {
        guard !saveProtected, song.pendingCalibrationWrite == nil else { return false }
        let url = CalibratedLRC.destination(for: song)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8 * 1024 * 1024,
              let data = try? Data(contentsOf: url), CalibratedLRC.recordingMatches(data, songID: song.id) == true else { return false }
        if CalibratedLRC.hasPracticeTiming(song), !song.phrases.isEmpty {
            return applySidecarTiming(data, for: song)
        }
        if let lyrics = song.lyrics {
            let original = LyricImport.phrases(from: lyrics, duration: song.duration)
            guard original.map(\.text) == song.phrases.map(\.text),
                  original.map(\.translation) == song.phrases.map(\.translation) else { return false }
        }
        return importLyrics(url, restoringTiming: true)
    }

    private func applySidecarTiming(_ data: Data, for song: Song) -> Bool {
        guard !isPlaying, editingPhraseID == nil, analysisJob == nil, libraryAlignmentProgress == nil,
              let index = currentIndex, library.songs[index].id == song.id,
              let phrases = CalibratedLRC.updatingTimings(of: song, from: data) else { return false }
        var updated = library
        updated.songs[index].phrases = phrases
        updated.songs[index].position = position
        guard writeLibrary(updated) else { return false }
        library = updated
        lyricFileNotice = nil
        lyricNavigationRevision = UUID()
        notice = "已读取同名 LRC 的校准时间。"
        return true
    }

    func pairPending() {
        guard !isLoading, let pendingLyrics else { return }
        let previousNotice = notice
        notice = nil
        if importLyrics(pendingLyrics) {
            self.pendingLyrics = nil
        } else if notice == nil {
            notice = previousNotice
        }
    }

    private func showPendingLyricsNoticeIfNeeded() {
        if let pendingLyrics, notice == nil {
            notice = "已选择 \(pendingLyrics.lastPathComponent)。请打开对应的音频。"
        }
    }

    private func analyzeWaveform(_ url: URL, id: String) {
        previewJob?.cancel()
        previewJob = Task {
            let worker = Task.detached(priority: .utility) { try AudioFeatures.levels(url) }
            let result = await withTaskCancellationHandler { try? await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, song?.id == id, let result else { return }
            levels = result
            if !isPlaying, alignmentProgress == nil, song?.analysis == nil, let lyrics = song?.lyrics, let duration = song?.duration {
                let refined = LyricImport.phrases(from: lyrics, duration: duration, levels: result)
                guard refined.count == phrases.count else { return }
                change {
                    for index in refined.indices where $0.phrases[index].source == .estimated && $0.phrases[index].sourceIDs == refined[index].sourceIDs {
                        $0.phrases[index].span = refined[index].span
                    }
                }
            }
        }
    }

    private func prepareLyrics(_ url: URL, for song: Song, encoding: TextEncoding? = nil,
                               levels: [Float] = []) throws -> PreparedLyrics {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 8 * 1024 * 1024 else { throw AlignmentError.tooLarge }
        let data = try Data(contentsOf: url)
        guard CalibratedLRC.recordingMatches(data, songID: song.id) != false else { throw CalibratedLRCError.recordingMismatch }
        let lyrics = try LyricImport.parse(data, filename: url.lastPathComponent, encoding: encoding ?? coding)
        let rows = LyricImport.phrases(from: lyrics, duration: song.duration, levels: levels)
        return PreparedLyrics(document: lyrics, data: data, phrases: rows)
    }

    @discardableResult
    func importLyrics(_ url: URL, restoringTiming: Bool = false, encoding: TextEncoding? = nil) -> Bool {
        guard let song, !saveProtected else { return false }
        let selection: LyricSelection = (url, Result { try prepareLyrics(url, for: song, encoding: encoding, levels: levels) })
        return importLyrics(selection, for: song, restoringTiming: restoringTiming)
    }

    @discardableResult
    private func importLyrics(_ selection: LyricSelection, for song: Song, restoringTiming: Bool = false) -> Bool {
        guard !saveProtected, batchProgress == nil, let index = currentIndex, library.songs[index].id == song.id else { return false }
        do {
            let prepared = try selection.contents.get()
            let (url, lyrics, data) = (selection.url, prepared.document, prepared.data)
            let recordingMatch = CalibratedLRC.recordingMatches(data, songID: song.id)
            let savedSidecar = recordingMatch == true && CalibratedLRC.hasPracticeTiming(song) &&
                url.standardizedFileURL == CalibratedLRC.destination(for: song).standardizedFileURL
            if savedSidecar, applySidecarTiming(data, for: song) { return true }
            let currentExport = lyrics.isCalibratedLRC && !song.phrases.isEmpty && (savedSidecar || data == CalibratedLRC.data(for: song))
            let sameSource = song.lyrics.map { $0.format == lyrics.format && $0.original == lyrics.original } ?? false
            if sameSource || currentExport {
                if song.analysis != nil { notice = "已恢复上次校准和练唱进度。" }
                startAlignmentIfNeeded()
                return !song.phrases.isEmpty
            }
            let rows = prepared.phrases
            if rows.isEmpty, !song.phrases.isEmpty {
                notice = "这份歌词没有可练唱的唱词，已保留当前歌词。"
                return false
            }
            pause()
            let lyricPosition = restoringTiming ? position : rows.first?.span?.start ?? 0
            let current = restoringTiming ? LyricTimeline.at(lyricPosition, in: rows) ?? LyricTimeline.preceding(lyricPosition, in: rows) : nil
            var updated = library
            updated.songs[index].lyrics = lyrics
            updated.songs[index].lyricLayoutVersion = Self.lyricLayoutVersion
            updated.songs[index].detectedLanguage = LyricAligner.suggestLanguage(for: rows.prefix(90).map(\.text).joined(separator: " "))
            updated.songs[index].phrases = rows
            updated.songs[index].selected = current?.id ?? rows.first?.id
            updated.songs[index].analysis = nil
            updated.songs[index].position = lyricPosition
            let hasCalibratedCopy = lyrics.isCalibratedLRC && url.standardizedFileURL != CalibratedLRC.destination(for: song).standardizedFileURL
            updated.songs[index].pendingCalibrationWrite = hasCalibratedCopy ? CalibratedLRC.pendingWrite(for: song) : nil
            guard writeLibrary(updated) else { return false }
            library = updated
            cancelAlignment()
            lyricFileNotice = nil
            editHistory = []
            editingPhraseID = nil
            audio.stop(at: lyricPosition)
            tick()
            if hasCalibratedCopy {
                syncLyricFile(for: updated.songs[index])
            }
            lyricNavigationRevision = UUID()
            if rows.isEmpty {
                notice = "这份歌词没有可练唱的唱词。"
            } else if restoringTiming {
                notice = "已读取同名 LRC 的校准时间。"
            } else {
                notice = lyrics.firstInvalidSubtitleLine.map { "第 \($0) 行的字幕时间无效。" }
            }
            startAlignmentIfNeeded()
            return !rows.isEmpty
        } catch {
            message = error.presentationText
            return false
        }
    }

    func saveOnlineLyrics(_ result: OnlineLyric, for songID: String) throws {
        guard let song, song.id == songID, song.phrases.isEmpty, !saveProtected,
              !isLoading, batchProgress == nil, libraryAlignmentProgress == nil else {
            throw OnlineLyricsError.songChanged
        }
        let file = try result.download(for: song.duration, localTitle: song.title)
        let audio = song.originalAudioURL
        let destination = audio.deletingPathExtension().appendingPathExtension(file.suffix)
        let data = Data((file.text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").utf8)
        guard data.count <= 8 * 1024 * 1024,
              let lyrics = try? LyricImport.parse(data, filename: destination.lastPathComponent),
              !LyricImport.phrases(from: lyrics, duration: song.duration).isEmpty else {
            throw OnlineLyricsError.invalidLyrics
        }
        var backup: URL?
        if let existing = nearbyLyrics(for: audio) {
            let sameFile = existing.standardizedFileURL == destination.standardizedFileURL
            let previous = (try? existing.resourceValues(forKeys: [.fileSizeKey]).fileSize)
                .flatMap { $0 <= 8 * 1024 * 1024 ? try? Data(contentsOf: existing) : nil }
            if sameFile, previous == data {
                importLyrics(destination, encoding: .utf8)
                return
            }
            guard let saved = song.lyrics, saved.filename == existing.lastPathComponent,
                  let previous, CalibratedLRC.recordingMatches(previous, songID: song.id) != false,
                  let (decoded, _) = try? LyricImport.decode(previous, encoding: saved.encoding),
                  decoded == saved.original else {
                throw OnlineLyricsError.existingFile(existing.lastPathComponent)
            }
            if sameFile { backup = try CalibratedLRC.replaceSourceFile(at: destination, previous: previous, with: data) }
        }
        if backup == nil {
            let staging = destination.deletingLastPathComponent().appending(path: ".singyourwayup-\(UUID()).tmp")
            defer { try? FileManager.default.removeItem(at: staging) }
            try data.write(to: staging, options: .withoutOverwriting)
            do {
                try FileManager.default.moveItem(at: staging, to: destination)
            } catch CocoaError.fileWriteFileExists {
                throw OnlineLyricsError.existingFile(destination.lastPathComponent)
            }
        }
        importLyrics(destination, encoding: .utf8)
        if let backup { lyricFileNotice = "已保存同名歌词。原文件备份为 \(backup.lastPathComponent)。" }
    }

    func select(_ id: UUID, play: Bool = true) {
        select(id, play: play, reveal: true)
    }

    private func select(_ id: UUID, play: Bool, reveal: Bool) {
        guard batchProgress == nil, let song, let phrase = phrases.first(where: { $0.id == id }) else { return }
        pause()
        if reveal {
            drawnPhraseID = nil
            drawnLyricsRevealed = false
        }
        change { $0.selected = id }
        if let span = practiceMode ? practiceRange(for: phrase, song: song) : phrase.span?.bounded(by: song.duration) {
            if play, editingPhraseID != nil {
                endLyricTyping()
                editingPhraseID = nil
            }
            seek(span.start, updateSelection: false)
            if play { resume(fromSelection: true) }
        } else if play {
            editPhrase(phrase.id, editText: false)
        }
        if reveal { lyricNavigationRevision = UUID() }
        refreshPhraseInsights()
    }

    func step(_ delta: Int) {
        let index = (phrases.firstIndex { $0.id == song?.selected } ?? (delta > 0 ? -1 : phrases.count)) + delta
        guard phrases.indices.contains(index) else { return }
        if editingPhraseID != nil {
            editPhrase(phrases[index].id, editText: false)
            return
        }
        let next = delta > 0
            ? phrases[index...].first { $0.span != nil }
            : phrases[...index].last { $0.span != nil }
        if let next { select(next.id) }
    }

    func togglePlayback() {
        if isPlaying {
            let target: PausedPlayback?
            if followingFullSong { target = .wholeSong }
            else if practicePlaybackSource == .prepared { target = .prepared }
            else { target = nil }
            pause()
            pausedPlayback = target
        } else if pausedPlayback == .prepared, playablePreparedOpening != nil {
            playPreparedOpening(resuming: true)
        } else {
            resume(continueWholeSong: pausedPlayback == .wholeSong)
        }
    }

    func playPreparedOpening(resuming: Bool = false) {
        guard playable, batchProgress == nil, let opening = playablePreparedOpening,
              let span = opening.span?.bounded(by: song?.duration ?? 0) else { return }
        let playback = Span(max(0, span.start - 0.32), span.end)
        let start = resuming && position >= playback.start && position < playback.end - Self.playbackEndTolerance
            ? position : playback.start
        pausedPlayback = nil
        lyricSpeech.stop()
        stopGuideTone()
        resetLoopTracking()
        drawnPhraseID = nil
        drawnLyricsRevealed = false
        do {
            // Keep the repeat callback available so completed calibration can replace this span.
            try playAudio(playback, from: start, repeating: settings.loop ? span : nil, buffersLoop: false)
            followingFullSong = false
            practicePlaybackSource = .prepared
            practiceMode = true
            if editingPhraseID != nil { finishPhraseEdit() }
            tick()
            change {
                $0.selected = opening.id
                $0.settings.wholeSong = false
            }
            lyricNavigationRevision = UUID()
        } catch {
            tick()
            message = error.presentationText
        }
    }

    func clearPreparedOpening(continuingWithAlignedPhrase: Bool = false) {
        practiceOpening = nil
        if practicePlaybackSource == .prepared,
           !continuingWithAlignedPhrase || selected?.span?.bounded(by: song?.duration ?? 0) == nil {
            pause()
        }
    }

    private func updatePreparedOpeningForRepeat() -> (span: Span, gap: () -> Double, activated: () -> Void)? {
        guard practicePlaybackSource == .prepared, playablePreparedOpening == nil else { return nil }
        guard let song, let selected, let lyricSpan = selected.span?.bounded(by: song.duration),
              let playback = practiceRange(for: selected, song: song) else {
            pause()
            return nil
        }
        return (playback,
                { [weak self] in self?.settings.repeatGap(forPlayed: playback, lyric: lyricSpan) ?? 0 },
                { [weak self] in self?.practicePlaybackSource = .selected })
    }

    func pause() {
        pausedPlayback = nil
        lyricSpeech.stop()
        stopGuideTone()
        resetLoopTracking()
        if audio.active {
            audio.stop()
            tick()
            save()
        }
    }

    func resume(fromSelection: Bool = false, demo: Bool = false, continueWholeSong: Bool = false) {
        pausedPlayback = nil
        lyricSpeech.stop()
        stopGuideTone()
        guard playable, let song else { return }
        var phraseSpan: Span?
        if !continueWholeSong, practiceMode || demo, let selected {
            phraseSpan = practiceRange(for: selected, song: song)
            if phraseSpan == nil {
                if fromSelection || demo {
                    if editingPhraseID != selected.id { editPhrase(selected.id, editText: false) }
                    return
                }
                if let index = song.phrases.firstIndex(where: { $0.id == selected.id }) {
                    let next = song.phrases[(index + 1)...].first { $0.span?.bounded(by: song.duration) != nil }
                        ?? song.phrases[..<index].last { $0.span?.bounded(by: song.duration) != nil }
                    if let next {
                        if editingPhraseID == nil { select(next.id) }
                        return
                    }
                }
            }
        }
        // Keep the transport usable while lyrics have no playable timing.
        let span = phraseSpan ?? Span(0, song.duration)
        let restartPhrase = phraseSpan != nil && fromSelection
        let start = restartPhrase || position < span.start || position >= span.end - Self.playbackEndTolerance
            ? span.start : position
        let repeatSpan = !demo && song.settings.loop ? selected?.span?.bounded(by: song.duration) : nil
        do {
            followingFullSong = phraseSpan == nil && !demo
            if followingFullSong {
                // Whole-song playback follows the lyric timeline again, so a drawn line must
                // no longer be hidden from auto-scroll.
                drawnPhraseID = nil
                drawnLyricsRevealed = false
            }
            try playAudio(span, from: start, repeating: phraseSpan == nil ? nil : repeatSpan)
            practicePlaybackSource = phraseSpan != nil && !demo ? .selected : nil
            tick()
        } catch {
            tick()
            message = error.presentationText
        }
    }

    private func playAudio(_ span: Span, from start: Double? = nil, repeating phrase: Span?, buffersLoop: Bool = true) throws {
        let repeats: Int
        if phrase == nil {
            repeats = 1
        } else if isPracticeDemo {
            // The sample demonstration loops only a few times before handing control back;
            // "keep repeating" (0) and any corrupt negative value still stop after three.
            repeats = settings.repeatCount <= 0 ? 3 : min(settings.repeatCount, 3)
        } else {
            repeats = settings.repeatCount
        }
        try audio.play(span, from: start, repeats: repeats, buffersLoop: buffersLoop) { [weak self] in
            guard let self, let phrase else { return 0 }
            return settings.repeatGap(forPlayed: span, lyric: phrase)
        }
    }

    private func practiceRange(for phrase: Phrase, song: Song) -> Span? {
        guard let index = song.phrases.firstIndex(where: { $0.id == phrase.id }) else { return nil }
        return song.settings.playbackSpan(in: song.phrases, at: index, duration: song.duration)
    }

    func previewExactBounds(_ requested: Span) {
        guard playable, let span = requested.bounded(by: song?.duration ?? 0) else { return }
        pausedPlayback = nil
        lyricSpeech.stop()
        stopGuideTone()
        resetLoopTracking()
        do {
            followingFullSong = false
            try audio.play(span)
            practicePlaybackSource = nil
            tick()
        } catch {
            tick()
            message = error.presentationText
        }
    }

    func seek(_ time: Double) {
        seek(time, updateSelection: true)
        lyricNavigationRevision = UUID()
    }

    func seekForCalibration(_ time: Double, phraseID: UUID) {
        guard playable, batchProgress == nil else { return }
        pause()
        // Whole-song playback normally follows the lyric under the cursor. Keep this phrase open
        // when the user positions the playhead in the surrounding audio to adjust its boundary.
        if !practiceMode, editingPhraseID == nil, LyricTimeline.at(time, in: phrases)?.id != phraseID {
            editPhrase(phraseID, editText: false, preservePosition: true)
        }
        seek(time, updateSelection: false)
    }

    private func seek(_ time: Double, updateSelection: Bool) {
        guard let song else { return }
        pausedPlayback = nil
        lyricSpeech.stop()
        stopGuideTone()
        resetLoopTracking()
        let wasPlaying = isPlaying
        let wasFollowingFullSong = followingFullSong
        let target = max(0, min(song.duration, time))
        audio.stop(at: target)
        tick()
        if updateSelection, editingPhraseID == nil, let row = currentLyric, let index = currentIndex {
            library.songs[index].selected = row.id
        }
        if wasPlaying, (!wasFollowingFullSong && practiceMode) || target < song.duration - Self.playbackEndTolerance {
            if wasFollowingFullSong { resume(continueWholeSong: true) }
            else if !practiceMode || (editingPhraseID == nil && currentLyric != nil) { resume() }
            else if selected?.span.map({ $0.start <= target && $0.end > target }) == true { resume() }
        }
        save()
    }

    func setPracticeMode(_ on: Bool) {
        let playing = isPlaying
        pause()
        practiceMode = on
        change { $0.settings.wholeSong = !on }
        if playing { resume() }
    }

    func updateSettings(_ update: (inout Practice) -> Void, reschedule: Bool = false) {
        let restartPractice = reschedule && shouldReschedulePhrase
        let priorTranspose = settings.effectiveTranspose
        if restartPractice { pause() }
        change {
            update(&$0.settings)
            // "Original key" is the absence of transposition, so zero is stored as nil and
            // old and new library files stay comparable.
            if $0.settings.transpose == 0 { $0.settings.transpose = nil }
        }
        // A guide tone synthesised in the old key would mislead the ear once the key changed.
        if settings.effectiveTranspose != priorTranspose { stopGuideTone() }
        audio.speed = settings.speed
        audio.transpose = settings.effectiveTranspose
        feedback.transpose = settings.effectiveTranspose
        if restartPractice { resume() }
    }

    func editPhrase(_ id: UUID, editText: Bool = true, preservePosition: Bool = false) {
        guard batchProgress == nil, let row = phrases.first(where: { $0.id == id }) else { return }
        pause()
        endLyricTyping()
        showFeedback = false
        feedback.stop()
        change { $0.selected = id }
        editingPhraseID = id
        editsLyricText = editText
        if !preservePosition, let span = row.span?.bounded(by: song?.duration ?? 0),
           position < span.start || position > span.end {
            seek(span.start, updateSelection: false)
        }
        lyricNavigationRevision = UUID()
    }

    func updateLyric(id: UUID, text original: String, translation translated: String? = nil, typing: Bool = false) {
        guard let row = phrases.first(where: { $0.id == id }) else { return }
        let translation = translated == "" ? nil : (translated ?? row.translation)
        guard original != row.text || translation != row.translation else { return }
        if !typing || lastTextUndo?.0 != id || Date.now.timeIntervalSince(lastTextUndo?.1 ?? .distantPast) > 1.3 {
            rememberEdits()
        }
        if typing { lastTextUndo = (id, .now) }
        change(syncLyrics: true) {
            guard let index = $0.phrases.firstIndex(where: { $0.id == id }) else { return }
            $0.phrases[index].text = original
            $0.phrases[index].translation = translation
        }
    }

    private func migrateLyrics() {
        guard let index = currentIndex, let lyrics = library.songs[index].lyrics,
              library.songs[index].lyricLayoutVersion != Self.lyricLayoutVersion else { return }
        let old = library.songs[index]
        let recommended = LyricImport.phrases(from: lyrics, duration: old.duration)
        let mainIDs = Set(recommended.compactMap { $0.sourceIDs.first })
        let translationIDs = Set(recommended.filter { $0.translation != nil }.flatMap { $0.sourceIDs.dropFirst() })
        let rowsByPrimary = Dictionary(grouping: recommended) { $0.sourceIDs.first }
        let rawText = Dictionary(lyrics.lines.map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        var editedStandaloneTranslations: [UUID: String] = [:]
        for row in old.phrases where row.sourceIDs.count == 1 {
            if let id = row.sourceIDs.first, !mainIDs.contains(id), let original = rawText[id], original != row.text {
                editedStandaloneTranslations[id] = row.text
            }
        }
        let oldSource = old.phrases.first(where: { $0.id == old.selected })?.sourceIDs.first
        let retained = old.phrases.compactMap { prior -> Phrase? in
            guard let primary = prior.sourceIDs.first else { return prior }
            guard mainIDs.contains(primary) else {
                let edited = !translationIDs.contains(primary) && rawText[primary].map { $0 != prior.text } == true
                return prior.source == .manual || edited ? prior : nil
            }
            guard let options = rowsByPrimary[primary],
                  let row = options.first(where: { $0.text == prior.text }) ?? options.first else { return prior }
            var updated = prior
            if prior.sourceIDs.count == 1, prior.text == rawText[primary], options.count == 1 {
                updated.text = row.text
            }
            let editedTranslation = row.sourceIDs.dropFirst().compactMap { editedStandaloneTranslations[$0] }.first
            updated.translation = updated.translation ?? editedTranslation ?? row.translation
            updated.sourceIDs += row.sourceIDs.filter { !updated.sourceIDs.contains($0) }
            if prior.source == .estimated, prior.sourceIDs.count == 1, updated.text == row.text {
                updated.span = row.span
                updated.issue = row.issue
            }
            return updated
        }
        let revised = retained.isEmpty ? recommended : retained
        library.songs[index].phrases = revised
        library.songs[index].lyricLayoutVersion = Self.lyricLayoutVersion
        library.songs[index].detectedLanguage = LyricAligner.suggestLanguage(for: revised.prefix(90).map(\.text).joined(separator: " "))
        if !revised.contains(where: { $0.id == old.selected }) {
            library.songs[index].selected = revised.first(where: { row in oldSource.map(row.sourceIDs.contains) ?? false })?.id
                ?? LyricTimeline.at(old.position, in: revised)?.id ?? revised.first?.id
        }
    }

    @discardableResult
    func setBounds(_ span: Span) -> Bool {
        guard let song, let selected = phrases.first(where: { $0.id == (editingPhraseID ?? song.selected) }),
              let valid = span.bounded(by: song.duration) else {
            message = "请设置有效的起止时间，且句长至少为 0.04 秒。"
            return false
        }
        let wasPlaying = isPlaying
        pause()
        rememberEdits()
        change(syncLyrics: true) {
            guard let index = $0.phrases.firstIndex(where: { $0.id == selected.id }) else { return }
            $0.phrases[index].span = valid
            $0.phrases[index].source = .manual
            $0.phrases[index].timingShiftedAsGroup = nil
            $0.phrases[index].confidence = nil
            $0.phrases[index].issue = nil
        }
        audio.stop(at: min(valid.end, max(valid.start, position)))
        tick()
        save()
        if wasPlaying { resume(fromSelection: true) }
        return true
    }

    func endLyricTyping() { lastTextUndo = nil }

    func finishPhraseEdit() {
        endLyricTyping()
        editingPhraseID = nil
        editsLyricText = false
        lyricNavigationRevision = UUID()
    }

    func rememberEdits(kind: Revision.Kind = .edit) {
        endLyricTyping()
        guard let song else { return }
        editHistory.append(Revision(kind: kind, phrases: song.phrases, lyrics: song.lyrics,
                                    analysis: song.analysis, selected: song.selected))
        if editHistory.count > 40 { editHistory.removeFirst() }
    }

    var canUndoEdit: Bool { !editHistory.isEmpty }
    var canUndoMerge: Bool { editHistory.last?.kind == .merge }

    func undoEdit() {
        endLyricTyping()
        guard batchProgress == nil, let earlier = editHistory.popLast() else { return }
        let editText = editsLyricText
        cancelAlignment()
        notice = nil
        pause()
        change(syncLyrics: true) {
            $0.phrases = earlier.phrases
            $0.lyrics = earlier.lyrics
            $0.analysis = earlier.analysis
            $0.selected = earlier.selected
        }
        lyricNavigationRevision = UUID()
        guard editingPhraseID != nil else { return }
        if let id = earlier.selected, earlier.phrases.contains(where: { $0.id == id }) { editPhrase(id, editText: editText) }
        else { editingPhraseID = nil }
    }

    func tick() {
        let now = Date.now
        // Time is only credited between two consecutive ticks of playback that was already
        // running. The clock is cleared whenever the transport is idle, and a gap longer than
        // two seconds (pause, app suspension, stepped system clock) is never practice time.
        let wasRunning = isPlaying
        let gap = lastTickAt.map { now.timeIntervalSince($0) } ?? 0
        let elapsed = wasRunning && gap.isFinite && gap > 0 && gap <= 2 ? gap : 0
        position = audio.position
        isPlaying = audio.active
        isWaiting = audio.waiting
        lastTickAt = isPlaying ? now : nil
        if !isPlaying { practicePlaybackSource = nil }
        if isPlaying, elapsed > 0 {
            recordPracticeTime(elapsed)
            if practicePlaybackSource == .selected, let id = selected?.id {
                updateLoop { $0.recordPlayback(phraseID: id, seconds: elapsed) }
            }
        }
        if isWaiting && !wasWaiting, practicePlaybackSource == .selected, let id = selected?.id {
            updateLoop { $0.recordLoop(phraseID: id) }
        }
        wasWaiting = isWaiting
        let phase: PracticePlaybackPhase
        if practicePlaybackSource == nil { phase = .idle }
        else if let waitUntil = audio.waitingUntil { phase = .singing(waitUntil: waitUntil) }
        else { phase = .listening }
        if practicePlaybackPhase != phase { practicePlaybackPhase = phase }
        updateTurnStage(for: phase)
        if isPlaying, followingFullSong, editingPhraseID == nil, let index = currentIndex,
           let phrase = currentLyric, library.songs[index].selected != phrase.id {
            library.songs[index].selected = phrase.id
        }
        if isPlaying, Date.now.timeIntervalSince(playbackSaveTime) >= 3 {
            playbackSaveTime = .now
            save()
        }
    }

    private func updateTurnStage(for phase: PracticePlaybackPhase) {
        guard case .singing(let waitUntil) = phase else {
            singingStartedAt = nil
            if turnStage != .inhale { turnStage = .inhale }
            return
        }
        let began = singingStartedAt ?? .now
        if singingStartedAt == nil { singingStartedAt = began }
        let stage = settings.turnStage(at: .now, began: began, waitUntil: waitUntil)
        if stage != turnStage { turnStage = stage }
    }

    func change(syncLyrics: Bool = false, _ mutation: (inout Song) -> Void) {
        guard batchProgress == nil, let index = currentIndex else { return }
        let wasCalibrated = syncLyrics && CalibratedLRC.hasPracticeTiming(library.songs[index])
        mutation(&library.songs[index])
        save(syncLyrics: syncLyrics && (wasCalibrated || CalibratedLRC.hasPracticeTiming(library.songs[index])))
    }

    func save(syncLyrics: Bool = false) {
        guard !saveProtected else { return }
        if let index = currentIndex {
            library.songs[index].position = position
            if syncLyrics { library.songs[index].pendingCalibrationWrite = CalibratedLRC.pendingWrite(for: library.songs[index]) }
        }
        if writeLibrary(library), syncLyrics, let song { syncLyricFile(for: song) }
    }

    func saveCalibration(_ calibrated: Song) -> Bool {
        guard song?.id == calibrated.id else { return false }
        if case .failed = persistCalibration(calibrated) { return false }
        return true
    }

    func refreshAfterLibraryAlignment(previousSpan: Span?) {
        if missingAudio, !isLoading, let song, FileManager.default.isReadableFile(atPath: song.audioURL.path) {
            restoreAudio(refreshLyrics: false)
        } else if playable {
            refreshAfterAlignment(previousSpan: previousSpan)
        }
    }

    func persistCalibration(_ calibrated: Song) -> CalibrationPersistence {
        guard let index = library.songs.firstIndex(where: { $0.id == calibrated.id }) else { return .failed }
        let isCurrent = index == currentIndex
        var updated = library
        updated.songs[index] = calibrated
        updated.songs[index].pendingCalibrationWrite = CalibratedLRC.pendingWrite(for: calibrated)
        if isCurrent { updated.songs[index].position = position }
        guard writeLibrary(updated, reportError: libraryAlignmentProgress == nil) else { return .failed }
        if isCurrent { rememberEdits() }
        library = updated
        return syncLyricFile(for: updated.songs[index], showNotice: isCurrent)
    }

    @discardableResult
    private func syncLyricFile(for song: Song, showNotice: Bool = true, retrying: Bool = false) -> CalibrationPersistence {
        do {
            let backup = try retrying ? CalibratedLRC.retryPendingWrite(song) : CalibratedLRC.save(song)
            markSidecarSaved(for: song.id)
            if showNotice { lyricFileNotice = backup.map { "已保存同名 LRC。原歌词备份为 \($0.lastPathComponent)。" } }
            return .saved
        } catch {
            if showNotice {
                let name = CalibratedLRC.destination(for: song).lastPathComponent
                lyricFileNotice = "无法写入同名 LRC（\(name)）。\(error.presentationText)"
            }
            return .libraryOnly
        }
    }

    private func restoreMissingLyricFile() {
        guard !saveProtected, let song, CalibratedLRC.hasPracticeTiming(song) else { return }
        do {
            try CalibratedLRC.restoreMissingFile(for: song)
            guard song.pendingCalibrationWrite != nil else { return }
            let url = CalibratedLRC.destination(for: song)
            let expected = CalibratedLRC.data(for: song)
            if (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == expected.count,
               (try? Data(contentsOf: url)) == expected {
                markSidecarSaved(for: song.id)
            } else {
                syncLyricFile(for: song, retrying: true)
            }
        } catch {
            let name = CalibratedLRC.destination(for: song).lastPathComponent
            lyricFileNotice = "无法写入同名 LRC（\(name)）。\(error.presentationText)"
        }
    }

    private func markSidecarSaved(for id: String) {
        guard let index = library.songs.firstIndex(where: { $0.id == id }),
              library.songs[index].pendingCalibrationWrite != nil else { return }
        library.songs[index].pendingCalibrationWrite = nil
        _ = writeLibrary(library, reportError: false)
    }

    private func writeLibrary(_ snapshot: Library, reportError: Bool = true) -> Bool {
        guard !saveProtected else { return false }
        do {
            try snapshot.save(to: storeURL)
            return true
        } catch {
            if reportError { message = "无法保存练习进度。\n\(error.presentationText)" }
            return false
        }
    }

}

extension TextEncoding {
    var title: LocalizedStringResource {
        switch self {
        case .automatic: return "自动（UTF-8／带 BOM 的 UTF-16）"
        case .utf8: return "UTF-8"
        case .utf16: return "UTF-16"
        case .gb18030: return "简体中文 GB18030"
        case .shiftJIS: return "日本語 Shift JIS"
        case .korean: return "한국어 EUC-KR"
        case .windows1252: return "西欧 Windows-1252"
        }
    }
}
