import AVFoundation
import Foundation
import os
import SingYourWayUpCore

struct WhisperTools: Sendable {
    // Existing installs may have the locally built 1.9.6 helper; new downloads
    // use OpenWhispr's 1.8.3 build. The model is identical for both versions.
    static let version = "whisper.cpp / small-q5_1"
    static let filename = "ggml-small-q5_1.bin"
    static let modelBytes = 190_085_487
    static let sha256 = "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb"
    static let source = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/f281eb45af861ab5e5297d23694b7d46e090c02c/ggml-small-q5_1.bin")!

    let helper: URL
    let model: URL
    var recognitionCacheDirectory: URL? = nil

    static func discover(in root: URL) -> WhisperTools {
        let env = ApplicationIdentity.environment
        let installed = DependencyPaths.installed(in: root).appending(path: "core/whisper-cli")
        let bundled = Bundle.main.bundleURL.appending(path: "Contents/Helpers/whisper-cli")
        let helper = env["SINGYOURWAYUP_WHISPER"].map { URL(fileURLWithPath: $0) }
            ?? (FileManager.default.isExecutableFile(atPath: installed.path) ? installed : bundled)
        let model = env["SINGYOURWAYUP_MODEL"].map { URL(fileURLWithPath: $0) }
            ?? root.appending(path: "Models/\(filename)")
        return WhisperTools(helper: helper, model: model,
                            recognitionCacheDirectory: root.appending(path: "RecognitionCache", directoryHint: .isDirectory))
    }

    var hasHelper: Bool { FileManager.default.isExecutableFile(atPath: helper.path) }
    var hasModel: Bool {
        let size = try? model.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return size == Self.modelBytes
    }

    static let mirrors = [
        ModelMirror(name: "Hugging Face", url: source),
        ModelMirror(name: "HF-Mirror", url: URL(string: "https://hf-mirror.com/ggerganov/whisper.cpp/resolve/f281eb45af861ab5e5297d23694b7d46e090c02c/ggml-small-q5_1.bin?download=true")!)
    ]

    func install(progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) async throws {
        if hasModel, try AudioFeatures.fingerprint(model) == Self.sha256 { return }
        let root = model.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let available = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        guard available.map({ $0 > Int64(Self.modelBytes) * 2 }) ?? true else { throw AlignmentError.insufficientSpace }
        let staging = root.appending(path: ".incoming-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        let download = ModelDownload(mirrors: Self.mirrors, size: Self.modelBytes, sha256: Self.sha256,
                                     sampleSHA256: "16c49f551e014117ea7108eaac35780a6df6b9a14544ff611f1622f48fe6a7bb")
        try await download.fetch(to: staging, progress: progress)
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: model.path) {
            _ = try FileManager.default.replaceItemAt(model, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: model)
        }
    }
}

enum LocalAnalysis {

    static let maxDuration = 30 * 60.0
    static let timingVersion = 29
    static let recoveredEndingIssue = "待校准 · 已找回句尾"
    static let estimatedTimestampIssue = "待校准 · 词级时间为估算"
    @TaskLocal private static var recognitionCache: WhisperRecognitionCache?
    @TaskLocal private static var estimatedWindows: OSAllocatedUnfairLock<[Span]>?
    @TaskLocal private static var review: ReviewScope?
    @TaskLocal private static var windowEvidence: WindowEvidenceCache?

    /// Per-run memo of decoded windows. Keyed by the source file and the exact
    /// window, so the same digest and vocal activity can be reused across the
    /// opening, ending, join and per-line review passes.
    final class WindowEvidenceCache: @unchecked Sendable {
        struct Key: Hashable, Sendable {
            let path: String
            let start: Double
            let end: Double
        }
        struct Entry: Sendable {
            let digest: String
            let activity: [Span]
        }
        private let lock = NSLock()
        private var entries: [Key: Entry] = [:]
        func entry(for key: Key) -> Entry? { lock.withLock { entries[key] } }
        func store(_ entry: Entry, for key: Key) { lock.withLock { entries[key] = entry } }
    }

    /// Splits one set of review candidates between the isolated vocal and the
    /// mix. Each line is recognized once; the mix keeps a periodic cross-check
    /// and every line on which the two sources materially disagree.
    static func splitLocalReview(_ mix: [Phrase], _ vocal: [Phrase], targets: Set<Int>?)
        -> (mix: Set<Int>, vocal: Set<Int>) {
        guard targets?.isEmpty != true else { return ([], []) }
        var mixTargets: Set<Int> = []
        var vocalTargets: Set<Int> = []
        for index in mix.indices where targets?.contains(index) ?? true {
            let before = mix[index]
            let after = vocal[index]
            guard before.source == .uncertain || before.language != nil
                    || after.source == .uncertain || after.language != nil else { continue }
            let disagreement: Double
            if let left = before.span, let right = after.span {
                disagreement = abs(left.start - right.start) + abs(left.end - right.end)
            } else {
                disagreement = 3.0
            }
            // A periodic mix check must not displace substantially stronger vocal
            // evidence when the two source timings already agree. Keep the mix
            // check for material disagreements and similarly supported lines.
            let strongerVocal = (after.confidence ?? 0) - (before.confidence ?? 0) >= 0.20
            if disagreement > 0.95 || (index % 3 == 2 && !strongerVocal) {
                mixTargets.insert(index)
            } else {
                vocalTargets.insert(index)
            }
        }
        return (mixTargets, vocalTargets)
    }

    private struct ReviewScope: Sendable {
        let targets: Set<UUID>
        let previouslyTimed: Set<UUID>
        let skippedWindow = OSAllocatedUnfairLock(initialState: false)
    }

    private struct SourceProgress: Sendable {
        var mix = 0.0
        var separation = 0.0
        var vocal = 0.0
        var fraction: Double { 0.03 + 0.27 * mix + 0.29 * separation + 0.37 * vocal }
    }

    private typealias SourceResult = (record: AlignmentRecord, anchors: [SpeechAnchor],
                                      activity: [Span], importedTimes: [Phrase]?, reviewTargets: Set<Int>?,
                                      pendingReview: [Phrase]?)

    static func run(song: Song, tools: WhisperTools, reviewing: Set<UUID>? = nil,
                    opening: @escaping @Sendable (Phrase) -> Void = { _ in },
                    progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) async throws -> AlignmentRecord {
        guard tools.hasHelper else { throw AlignmentError.helperMissing }
        guard tools.hasModel else { throw AlignmentError.modelMissing }
        guard song.duration <= maxDuration, song.phrases.count <= 3000 else { throw AlignmentError.tooLarge }
        progress("校验本机模型", 0.02)
        guard try AudioFeatures.fingerprint(tools.model) == WhisperTools.sha256 else { throw AlignmentError.modelDamaged }
        let cache: WhisperRecognitionCache?
        if let directory = tools.recognitionCacheDirectory, let helperDigest = try? AudioFeatures.fingerprint(tools.helper) {
            cache = WhisperRecognitionCache(directory: directory, helperDigest: helperDigest, modelDigest: WhisperTools.sha256)
        } else {
            cache = nil
        }
        try Task.checkCancellation()
        let windows = OSAllocatedUnfairLock(initialState: [Span]())
        let scope = reviewing.map { targets in
            let previouslyTimed = song.phrases.filter { row in
                targets.contains(row.id) && row.span?.bounded(by: song.duration) != nil
            }.map(\.id)
            return ReviewScope(targets: targets, previouslyTimed: Set(previouslyTimed))
        }
        let evidence = cache.map { _ in WindowEvidenceCache() }
        let record = try await $recognitionCache.withValue(cache) {
            try await $windowEvidence.withValue(evidence) {
                try await $estimatedWindows.withValue(windows) {
                    try await $review.withValue(scope) {
                        try await runVerified(song: song, tools: tools, opening: opening, progress: progress)
                    }
                }
            }
        }
        var result = try markingEstimatedTimestamps(record, for: song, windows: windows.withLock { $0 })
        if let scope, scope.skippedWindow.withLock({ $0 }) {
            result.phrases = preservingUnverifiedReviewTiming(result.phrases, song: song, targets: scope.targets)
        }
        return result
    }

    static func preservingUnverifiedReviewTiming(_ rows: [Phrase], song: Song, targets: Set<UUID>) -> [Phrase] {
        let existing = Dictionary(uniqueKeysWithValues: song.phrases.map { ($0.id, $0) })
        return rows.map { row in
            guard targets.contains(row.id), row.source == .uncertain,
                  let old = existing[row.id], let oldSpan = old.span?.bounded(by: song.duration),
                  let span = row.span?.bounded(by: song.duration) else { return row }
            let lostOpening = span.start - oldSpan.start > 0.045 && row.issue != TimedLyricCalibration.recoveredOpeningIssue
            let lostEnding = oldSpan.end - span.end > 0.045 && row.issue != recoveredEndingIssue
            return lostOpening || lostEnding ? old : row
        }
    }

    private static func runVerified(song: Song, tools: WhisperTools, opening: @escaping @Sendable (Phrase) -> Void,
                                    progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) async throws -> AlignmentRecord {
        let temporary = URL.temporaryDirectory.appending(path: "SingYourWayUp-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        var original = song
        original.vocalReferenceURL = nil
        let mix = original
        let mixWorkspace = temporary.appending(path: "mix", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mixWorkspace, withIntermediateDirectories: false)

        let reviewLanguage = song.language == .auto
            ? song.detectedLanguage ?? LyricAligner.suggestLanguage(for: song.phrases.map(\.text).joined(separator: " "))
            : song.language
        func finishMix(_ analysis: SourceResult) async throws -> AlignmentRecord {
            var record = analysis.record
            if let pending = analysis.pendingReview {
                // Separation failed after global mix matching. Complete the same
                // local review we would have run if there were no vocal model.
                progress("逐句复核尚未确认的时间", 0.87)
                let input = try AVAudioFile(forReading: mix.audioURL)
                let recovered = try await recoverLocalPhrases(pending, input: input, duration: mix.duration, song: mix,
                                                               languageHint: reviewLanguage, importedTimes: analysis.importedTimes,
                                                               activity: analysis.activity, tools: tools, temporary: mixWorkspace,
                                                               restrictTo: analysis.reviewTargets, progress: progress)
                record.phrases = preserveManualConstraints(refineBoundaries(recovered, activity: analysis.activity,
                                                                            duration: mix.duration), song: mix)
                record.unmatchedAudio = unmatchedRegions(anchors: analysis.anchors, aligned: record.phrases)
            }
            progress("复查人声起点与尾音", 0.98)
            let openings = try await recoverTimedOpenings(record.phrases, song: mix, tools: tools, temporary: temporary, introOnly: true,
                                                         reviewing: Self.review?.targets)
            let endings = try await recoverTimedEndings(openings, song: mix, tools: tools, temporary: temporary)
            let joins = try await recoverTimedJoins(endings, song: mix, observations: [analysis.anchors],
                                                    tools: tools, temporary: temporary)
            record.phrases = preserveManualConstraints(joins, song: mix)
            return try finalizeCalibration(record, for: song)
        }
        let model = AutomaticVocals.modelURL
        guard song.vocalReferenceURL != nil || model != nil else {
            return try await finishMix(analyzeSource(mix, tools: tools, temporary: mixWorkspace, opening: opening, progress: progress))
        }

        let sourceProgress = OSAllocatedUnfairLock(initialState: SourceProgress(separation: song.vocalReferenceURL == nil ? 0 : 1))
        async let mixedAnalysis = analyzeSource(mix, tools: tools, temporary: mixWorkspace, opening: opening,
                                                localReview: false) { stage, value in
            let fraction = sourceProgress.withLock { state in
                state.mix = max(state.mix, value)
                return state.fraction
            }
            progress("原曲 · \(stage)", fraction)
        }
        var vocalSong = song
        let automatic = song.vocalReferenceURL == nil
        if automatic, let model {
            do {
                progress("正在从原曲分离人声", 0.03)
                vocalSong.vocalReferenceURL = try await AutomaticVocals.separate(song.audioURL, modelURL: model, in: temporary) {
                    let value = $0
                    let fraction = sourceProgress.withLock { state in
                        state.separation = max(state.separation, value)
                        return state.fraction
                    }
                    progress("正在从原曲分离人声", fraction)
                }
            } catch {
                try Task.checkCancellation()
                let suffix: String
                if case AlignmentError.modelDamaged = error {
                    VocalModelDownload.forgetVerification()
                    suffix = " / vocal model damaged"
                } else {
                    suffix = " / vocal separation failed"
                }
                let record = try await finishMix(mixedAnalysis)
                return AlignmentRecord(backend: record.backend + suffix, phrases: record.phrases,
                                       unmatchedAudio: record.unmatchedAudio, timingVersion: timingVersion)
            }
        }
        guard let vocalReference = vocalSong.vocalReferenceURL else { throw AlignmentError.noAudio }
        let separatedSong = vocalSong
        async let vocalAnalysis = analyzeSource(separatedSong, tools: tools, temporary: temporary,
                                                localReview: false) { stage, value in
            let fraction = sourceProgress.withLock { state in
                state.vocal = max(state.vocal, value)
                return state.fraction
            }
            progress("人声 · \(stage)", fraction)
        }
        let (mixed, isolated) = try await (mixedAnalysis, vocalAnalysis)
        // One review scheduler for both sources: each candidate line is decoded
        // exactly once. The isolated vocal is the primary source, while a
        // periodic mix cross-check and lines where the two sources disagree keep
        // mix-only evidence (masked words, instrumental bleed) available.
        var mixRows = mixed.record.phrases
        var vocalRows = isolated.record.phrases
        let assigned = splitLocalReview(mixRows, vocalRows, targets: mixed.reviewTargets)
        if !assigned.vocal.isEmpty || !assigned.mix.isEmpty {
            if !assigned.vocal.isEmpty {
                let input = try AVAudioFile(forReading: vocalReference)
                vocalRows = try await recoverLocalPhrases(vocalRows, input: input, duration: song.duration, song: song,
                                                          languageHint: reviewLanguage, importedTimes: isolated.importedTimes,
                                                          activity: isolated.activity, tools: tools, temporary: temporary,
                                                          restrictTo: assigned.vocal, progress: { _, _ in })
                vocalRows = refineBoundaries(vocalRows, activity: isolated.activity, duration: song.duration)
                vocalRows = preserveManualConstraints(vocalRows, song: song)
            }
            if !assigned.mix.isEmpty {
                let input = try AVAudioFile(forReading: song.audioURL)
                mixRows = try await recoverLocalPhrases(mixRows, input: input, duration: song.duration, song: song,
                                                        languageHint: reviewLanguage, importedTimes: mixed.importedTimes,
                                                        activity: mixed.activity, tools: tools, temporary: temporary,
                                                        restrictTo: assigned.mix, progress: { _, _ in })
                mixRows = refineBoundaries(mixRows, activity: mixed.activity, duration: song.duration)
                mixRows = preserveManualConstraints(mixRows, song: song)
            }
        }
        progress("复查人声起点与尾音", 0.98)
        let voices = try VocalEdges(url: vocalReference)
        let unified = voices.refine(TimedLyricCalibration.combine(mix: mixRows, vocal: vocalRows),
                                    duration: song.duration)
        let ordered = preserveManualConstraints(unified, song: song)
        let openings = try await recoverTimedOpenings(ordered, song: song, tools: tools, temporary: temporary,
                                                      reviewing: Self.review?.targets)
        let endings = try await recoverTimedEndings(openings, song: song, vocalReference: vocalReference,
                                                   tools: tools, temporary: temporary)
        let locked = Set(song.phrases.filter { $0.source == .manual }.map(\.id))
        let tightened = voices.trimSilentTails(endings, preserving: locked)
        var playable = preserveManualConstraints(tightened, song: song)
        if zip(ordered.prefix(2), playable.prefix(2)).contains(where: { before, after in
            after.issue == TimedLyricCalibration.restoredOrderIssue && before.span != after.span
        }) {
            let recovered = try await recoverTimedOpenings(playable, song: song, tools: tools, temporary: temporary, introOnly: true,
                                                          reviewing: Self.review?.targets)
            playable = TimedLyricCalibration.clipAutomaticOverlaps(recovered)
        }
        let review = try await recoverTimedJoins(voices.refineTightJoins(playable, locked: locked), song: song,
                                                observations: [mixed.anchors, isolated.anchors], voices: voices,
                                                vocalReference: vocalReference, tools: tools, temporary: temporary)
        let sustained = voices.extendContinuingTails(review, locked: locked)
        let calls = try await recoverChantedTails(sustained, song: song, anchors: [mixed.anchors, isolated.anchors],
                                                  voices: voices, tools: tools, temporary: temporary)
        var completed = try voices.recoverRepeatedPassages(calls, imported: song.phrases, locked: locked)
        let language = song.language == .auto ? song.detectedLanguage : song.language
        if language == .zh, song.lyrics?.lines.allSatisfy({ $0.start == nil }) == true {
            // Trim confirmed neighboring phrases before using their boundaries to search for missed lyrics.
            completed = voices.refineUntimedMandarin(completed, locked: locked)
            completed = try await recoverUntimedMandarin(completed, song: song, reference: vocalReference,
                                                        tools: tools, temporary: temporary)
            completed = try await recoverUntimedMandarinFinalRelease(completed, song: song, reference: vocalReference,
                                                                     voices: voices, tools: tools, temporary: temporary)
            completed = flagQuietVocalizations(completed, voices: voices)
        }
        let backend = WhisperTools.version + (automatic ? " / mix + Spleeter 2stems" : " / mix + vocal")
        let record = AlignmentRecord(backend: backend, phrases: completed,
                                     unmatchedAudio: isolated.record.unmatchedAudio, timingVersion: timingVersion)
        return try finalizeCalibration(record, for: song)
    }

    static func finalizeCalibration(_ record: AlignmentRecord, for song: Song) throws -> AlignmentRecord {
        // A plain lyric needs a recognized line before guessed timings can become a practice session.
        if !song.phrases.contains(where: { $0.span?.bounded(by: song.duration) != nil }),
           !record.phrases.contains(where: { row in
               row.span?.bounded(by: song.duration) != nil &&
               (row.source == .aligned || (row.confidence ?? 0) >= 0.55)
           }) {
            throw AlignmentError.noLyricMatch
        }
        var result = record
        result.phrases = (try? AudioFeatures.trimmingTerminalSilence(record.phrases, song: song)) ?? record.phrases
        try Task.checkCancellation()
        return result
    }

    static func markingEstimatedTimestamps(_ record: AlignmentRecord, for song: Song, windows: [Span]) throws -> AlignmentRecord {
        guard !windows.isEmpty else { return record }
        let existing = Dictionary(uniqueKeysWithValues: song.phrases.map { ($0.id, $0) })
        var reviewed = record
        reviewed.phrases = record.phrases.map { row in
            let previous = existing[row.id]
            if let previous, previous.source == .manual { return previous }
            guard row.source != .manual, let span = row.span,
                  windows.contains(where: { min($0.end, span.end) - max($0.start, span.start) > 0.03 })
            else { return row }
            if let previous, let boundary = previous.span, boundary.bounded(by: song.duration) != nil,
               previous.source == .aligned, previous.issue == nil {
                return previous
            }
            var estimate = row
            estimate.span = previous?.span?.bounded(by: song.duration) ?? span
            estimate.source = .uncertain
            estimate.confidence = nil
            estimate.issue = estimatedTimestampIssue
            return estimate
        }
        guard reviewed.phrases.contains(where: {
            ($0.source == .aligned || $0.source == .manual) && $0.span?.bounded(by: song.duration) != nil
        }) else { throw AlignmentError.noLyricMatch }
        return reviewed
    }

    private static func analyzeSource(_ song: Song, tools: WhisperTools, temporary: URL,
                                      opening: (@Sendable (Phrase) -> Void)? = nil,
                                      localReview: Bool = true,
                                      progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) async throws
        -> SourceResult {
        let language = song.language == .auto
            ? song.detectedLanguage ?? LyricAligner.suggestLanguage(for: song.phrases.map(\.text).joined(separator: " "))
            : song.language
        let input = try AVAudioFile(forReading: song.vocalReferenceURL ?? song.audioURL)
        if song.vocalReferenceURL != nil {
            let length = Double(input.length) / input.processingFormat.sampleRate
            guard abs(length - song.duration) <= 0.35 else { throw AlignmentError.referenceDuration }
        }
        let stride = 50.0
        let overlap = 4.0
        let sections = max(1, Int(ceil(song.duration / stride)))
        var anchors: [SpeechAnchor] = []
        var activity: [Span] = []
        for section in 0..<sections {
            try Task.checkCancellation()
            progress("分析人声 \(section + 1) / \(sections)", 0.07 + 0.72 * Double(section) / Double(sections))
            let start = Double(section) * stride
            let innerEnd = min(start + stride, song.duration)
            let window = Span(max(0, start - overlap), min(innerEnd + overlap, song.duration))
            let observed = try await recognize(input: input, window: window, language: language, tools: tools, temporary: temporary)
            anchors += observed.anchors.filter { event in
                let middle = (event.span.start + event.span.end) / 2
                return middle >= start && (middle < innerEnd || section == sections - 1)
            }
            if let opening, song.phrases.allSatisfy({ $0.span == nil }),
               let first = song.phrases.first, window.start < 70,
               let verified = try previewOpening(first, observations: observed.anchors, window: window, duration: song.duration) {
                opening(verified)
            }
            activity += observed.activity.compactMap { region in
                let clipped = Span(max(start, region.start), min(innerEnd, region.end))
                return clipped.duration > 0.16 ? clipped : nil
            }
        }
        progress("匹配原歌词与演唱位置", 0.81)
        var result = try matchLyrics(song.phrases, anchors: anchors, duration: song.duration, language: language)
        if language == .en, let first = result.first, first.span == nil, song.phrases.first?.span == nil,
           let opening = try await recoverUntimedOpening(first, before: result.dropFirst().compactMap(\.span).first?.start,
                                                         input: input, duration: song.duration, tools: tools, temporary: temporary) {
            result[0] = opening
        }
        result = refineBoundaries(result, activity: activity, duration: song.duration)
        let importedTimes: [Phrase]?
        if let lyrics = song.lyrics, lyrics.lines.contains(where: { $0.start != nil }) {
            let original = LyricImport.phrases(from: lyrics, duration: song.duration)
            let bySource = Dictionary(grouping: original) { $0.sourceIDs.first }
            importedTimes = song.phrases.map { phrase -> Phrase in
                guard let source = phrase.sourceIDs.first,
                      let rawRows = bySource[source], rawRows.count == 1, let raw = rawRows.first else { return phrase }
                var hint = phrase
                hint.span = raw.span
                return hint
            }
        } else {
            importedTimes = nil
        }
        if let importedTimes {
            result = TimedLyricCalibration.applying(imported: importedTimes, observed: result, duration: song.duration)
            result = TimedLyricCalibration.restoreReversedTimedRows(result, imported: importedTimes, duration: song.duration)
        }
        let foreign = foreignReviewTargets(in: song, language: language)
        let reviewsEveryLine = language == .mixed || language == .ja || importedTimes != nil
            || song.phrases.contains(where: { $0.language != nil })
        let reviewTargets: Set<Int>? = reviewsEveryLine || !foreign.isEmpty
            ? (reviewsEveryLine ? nil : foreign)
            : Set()
        let pendingReview = !localReview && reviewTargets != Set() ? result : nil
        if localReview, reviewTargets != Set() {
            progress("逐句复核尚未确认的时间", 0.87)
            // A monolingual song may still carry lines in another language.
            // Only those lines need the extra pass; reviewing every uncertain
            // line here would multiply decodes on long songs.
            result = try await recoverLocalPhrases(result, input: input, duration: song.duration, song: song,
                                                  languageHint: language,
                                                  importedTimes: importedTimes, activity: activity, tools: tools,
                                                  temporary: temporary,
                                                  restrictTo: reviewsEveryLine ? nil : foreign, progress: progress)
        }
        result = refineBoundaries(result, activity: activity, duration: song.duration)
        result = preserveManualConstraints(result, song: song)
        let possibleExtraVocals = unmatchedRegions(anchors: anchors, aligned: result)
        return (AlignmentRecord(backend: WhisperTools.version, phrases: result,
                                unmatchedAudio: possibleExtraVocals, timingVersion: timingVersion),
                anchors, activity, importedTimes, reviewTargets, pendingReview)
    }

    static func previewOpening(_ first: Phrase, observations: [SpeechAnchor], window: Span, duration: Double) throws -> Phrase? {
        let expected = LyricAligner.tokens(first.text)
        let firstLanguage = LyricAligner.suggestLanguage(for: first.text)
        guard expected.count >= 5, let candidate = try LyricAligner.align(phrases: [first], anchors: observations, duration: duration,
                                                                          homophones: firstLanguage == .zh || firstLanguage == .mixed).first,
              candidate.source == .aligned, (candidate.confidence ?? 0) >= 0.82, let span = candidate.span,
              span.start >= window.start + 0.25, span.end < window.end - 0.8,
              (0.6...14).contains(span.duration) else { return nil }
        let heard = observations.filter { $0.span.start >= span.start - 0.22 && $0.span.start <= span.end + 0.12 }
            .flatMap { LyricAligner.tokens($0.text) }
        guard heard.count >= expected.count - 1, heard.count <= expected.count + 3 else { return nil }
        let head = expected.prefix(5)
        let tail = Array(expected.suffix(2))
        let starts = (0...min(2, heard.count - 4)).contains { skip in
            let body = heard.dropFirst(skip)
            return body.starts(with: head.prefix(2)) && zip(body.prefix(5), head).filter { $0 == $1 }.count >= 4
        }
        let endings = Array(heard.suffix(4))
        guard starts, (0...(endings.count - 2)).contains(where: { Array(endings[$0..<($0 + 2)]) == tail }) else { return nil }
        return candidate
    }

    static func prepareOpeningOnMix(_ song: Song, tools: WhisperTools) async throws -> Phrase? {
        guard tools.hasHelper, tools.hasModel, song.phrases.allSatisfy({ $0.span == nil }),
              let first = song.phrases.first, LyricAligner.tokens(first.text).count >= 5 else { return nil }
        guard try AudioFeatures.fingerprint(tools.model) == WhisperTools.sha256 else { throw AlignmentError.modelDamaged }
        let directory = URL.temporaryDirectory.appending(path: "SingYourWayUp-Opening-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = try AVAudioFile(forReading: song.audioURL)
        let language = song.language == .auto ? song.detectedLanguage ?? LyricAligner.suggestLanguage(for: first.text) : song.language
        for start in [0.0, 46.0] where start + 4 < song.duration {
            try Task.checkCancellation()
            let window = Span(start, min(start + 54, song.duration))
            let observed = try await recognize(input: input, window: window, language: language, tools: tools, temporary: directory)
            if let verified = try previewOpening(first, observations: observed.anchors, window: window, duration: song.duration) {
                return verified
            }
        }
        return nil
    }

    static func flagQuietVocalizations(_ rows: [Phrase], voices: VocalEdges) -> [Phrase] {
        let vocalizations = Set("啊呀依啦哦嗨哎嘿呜喔伊")
        return rows.enumerated().map { index, row in
            guard row.source == .uncertain, row.span == nil else { return row }
            let syllables = LyricAligner.tokens(row.text).joined()
            guard (1...4).contains(syllables.count), syllables.allSatisfy(vocalizations.contains),
                  let before = rows[..<index].last(where: { $0.span != nil })?.span,
                  let after = rows.dropFirst(index + 1).first(where: { $0.span != nil })?.span,
                  voices.isQuietVocalGap(Span(before.end, after.start)) else { return row }
            var result = row
            result.issue = "待校准 · 未检测到独立人声"
            return result
        }
    }

    private static func recoverUntimedMandarinFinalRelease(_ rows: [Phrase], song: Song, reference: URL,
                                                            voices: VocalEdges, tools: WhisperTools,
                                                            temporary: URL) async throws -> [Phrase] {
        guard let row = rows.last, row.source == .uncertain, let current = row.span,
              LyricAligner.tokens(row.text).count >= 6 else { return rows }
        let window = Span(current.start - 4, min(song.duration, current.end + 6))
        guard window.start >= 0, window.duration <= 19 else { return rows }
        let input = try AVAudioFile(forReading: reference)
        let observed = try await recognize(input: input, window: window, language: .zh, tools: tools, temporary: temporary)
        guard let time = matchingFinalWord(row.text, anchors: observed.anchors, near: current.end),
              let release = voices.releaseAfterMatchedWord(time, before: window.end),
              (0.25...3.4).contains(release - current.end) else { return rows }
        var result = rows
        result[result.count - 1].span = Span(current.start, release)
        result[result.count - 1].issue = recoveredEndingIssue
        return result
    }

    static func matchingFinalWord(_ text: String, anchors: [SpeechAnchor], near end: Double) -> Double? {
        let suffix = Array(LyricAligner.tokens(text).suffix(4))
        guard suffix.count == 4, Set(suffix).count >= 3 else { return nil }
        let tokens = anchors.flatMap { anchor in
            LyricAligner.tokens(anchor.text).map { ($0, anchor.span.start, anchor.probability) }
        }.filter { (end - 3.4...end + 2).contains($0.1) }
        guard tokens.count >= 4 else { return nil }
        let matches = (0...tokens.count - 4).compactMap { index -> Double? in
            let group = tokens[index..<(index + 4)]
            guard group.map({ $0.0 }) == suffix, let first = group.first, let last = group.last,
                  abs(last.1 - end) <= 1.65, (0.15...3.1).contains(last.1 - first.1),
                  group.reduce(0, { $0 + $1.2 }) / 4 >= 0.68 else { return nil }
            return last.1
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func matchLyrics(_ phrases: [Phrase], anchors: [SpeechAnchor], duration: Double,
                            language: SongLanguage) throws -> [Phrase] {
        var result = try LyricAligner.align(phrases: phrases, anchors: anchors, duration: duration,
                                            homophones: language == .zh || language == .mixed)
        guard language == .ja || language == .mixed else { return result }
        let explicit = phrases.map { phrase in
            (phrase.language == nil || phrase.language == .ja || phrase.language == .mixed)
                && JapaneseReading.hasExplicitReading(phrase.text)
        }
        guard language == .ja || explicit.contains(true) else { return result }
        let phonetic = try LyricAligner.align(phrases: phrases, anchors: anchors, duration: duration, japaneseReadings: true)
        for index in result.indices {
            guard phrases[index].source != .manual,
                  explicit[index] || (language == .ja && result[index].source != .aligned) else { continue }
            let proposed = phonetic[index]
            let previous = result[..<index].last(where: { $0.source == .aligned })?.span?.end ?? 0
            let next = result.dropFirst(index + 1).first(where: { $0.source == .aligned })?.span?.start ?? duration
            let hintedTime = explicit[index] && phrases[index].source == .aligned ? nil : phrases[index].span
            if proposed.source == .aligned, (proposed.confidence ?? 0) >= 0.80,
               let span = proposed.span, span.start >= previous - 0.32, span.end <= next + 0.32,
               hintedTime.map({ abs(span.start - $0.start) <= 1.65 }) ?? true {
                result[index] = proposed
            }
        }
        return result
    }

    private static func recoverUntimedOpening(_ phrase: Phrase, before nextStart: Double?, input: AVAudioFile,
                                               duration: Double, tools: WhisperTools, temporary: URL) async throws -> Phrase? {
        // An instrumental lead-in can make Whisper label the entire first window as music.
        let window = Span(4, min(30, duration, nextStart ?? duration))
        guard window.duration >= 8, LyricAligner.tokens(phrase.text).count >= 4 else { return nil }
        let observed = try? await recognize(input: input, window: window, language: .en, tools: tools, temporary: temporary)
        try Task.checkCancellation()
        guard let observed,
              let candidate = try LyricAligner.align(phrases: [phrase], anchors: observed.anchors, duration: duration).first,
              candidate.source == .aligned, (candidate.confidence ?? 0) >= 0.80,
              let span = candidate.span, span.start >= window.start + 0.35, span.end <= window.end else { return nil }
        return candidate
    }

    private static func recoverUntimedMandarin(_ rows: [Phrase], song: Song, reference: URL,
                                               tools: WhisperTools, temporary: URL) async throws -> [Phrase] {
        let windows = rows.indices.dropFirst().dropLast().compactMap { index -> (Int, Span)? in
            guard rows[index].span == nil, rows[index].source == .uncertain,
                  let previous = rows[index - 1].span, let next = rows[index + 1].span else { return nil }
            let gap = Span(previous.end, next.start)
            return (1.8...12.0).contains(gap.duration) ? (index, gap) : nil
        }
        guard !windows.isEmpty else { return rows }
        let input = try AVAudioFile(forReading: reference)
        var result = rows
        for (index, gap) in windows.prefix(12) {
            try Task.checkCancellation()
            let window = Span(max(0, gap.start - 0.45), min(song.duration, gap.end + 0.45))
            let evidence = try? await recognize(input: input, window: window, language: .zh, tools: tools, temporary: temporary)
            try Task.checkCancellation()
            guard let evidence else { continue }
            let lyric = rows[index].text
            var recovered = mandarinGapTiming(lyric, in: gap, anchors: evidence.anchors, activity: evidence.activity)
            // A small change in context can change the transcription around a sung attack.
            if recovered == nil {
                for narrower in mandarinGapRescanWindows(in: gap, activity: evidence.activity) {
                    let rescanned = try? await recognize(input: input, window: narrower, language: .zh, tools: tools, temporary: temporary)
                    try Task.checkCancellation()
                    guard let rescanned,
                          let span = mandarinGapTiming(lyric, in: gap, anchors: rescanned.anchors, activity: evidence.activity,
                                                       allowApproximateOpening: true) else { continue }
                    recovered = span
                    break
                }
            }
            if let span = recovered {
                result[index].span = span
                result[index].confidence = 0.60
                result[index].issue = "待校准 · 低置信度"
            }
        }
        return result
    }

    static func mandarinGapRescanWindows(in gap: Span, activity: [Span]) -> [Span] {
        guard (8.0...12.0).contains(gap.duration) else { return [] }
        let interior = activity.filter { $0.start >= gap.start + 0.25 && $0.end <= gap.end - 0.25 }
        guard interior.count == 1, let voice = interior.first, (1.8...7.0).contains(voice.duration) else { return [] }
        return [0.30, 0.55].map { context in
            Span(max(gap.start, voice.start - context), min(gap.end, voice.end + context))
        }
    }

    static func mandarinGapTiming(_ lyric: String, in gap: Span, anchors: [SpeechAnchor], activity: [Span],
                                  allowApproximateOpening: Bool = false) -> Span? {
        func syllable(_ character: String) -> String? {
            guard character.wholeMatch(of: #/\p{Script=Han}/#) != nil else { return nil }
            return character.applyingTransform(.mandarinToLatin, reverse: false)?
                .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }
        let words = LyricAligner.tokens(lyric)
        let expected = words.compactMap(syllable)
        guard expected.count == words.count, expected.count >= 7 else { return nil }
        let heard = anchors.filter { $0.span.start >= gap.start - 0.12 && $0.span.start <= gap.end - 0.15 }
            .flatMap { anchor in
                let syllables = LyricAligner.tokens(anchor.text).compactMap(syllable)
                let width = anchor.span.duration / Double(max(1, syllables.count))
                return syllables.enumerated().map { index, key in
                    let start = anchor.span.start + Double(index) * width
                    return SpeechAnchor(key, Span(start, start + width), probability: anchor.probability)
                }
            }
        guard heard.count >= expected.count else { return nil }
        let matches = (0...(heard.count - expected.count)).compactMap { index -> Span? in
            let group = heard[index..<(index + expected.count)]
            guard let first = group.first, let last = group.last,
                  first.text == expected[0],
                  group.reduce(0.0, { $0 + $1.probability }) / Double(group.count) >= 0.52,
                  last.span.start - first.span.start >= 1,
                  zip(group, group.dropFirst()).allSatisfy({ $1.span.start - $0.span.start <= 1.45 }) else { return nil }
            let sameSyllables = zip(group, expected).filter { $0.text == $1 }.count
            let second = group[index + 1].text
            let exactOpening = second == expected[1] && sameSyllables >= expected.count - 1
            // A close second syllable needs a longer phrase and an intact ending in this isolated pass.
            let closeOpening = allowApproximateOpening && expected.count >= 9 && sameSyllables >= expected.count - 2 &&
                group.suffix(3).map(\.text).elementsEqual(expected.suffix(3)) && nearMandarinSyllable(second, expected[1])
            guard exactOpening || closeOpening else { return nil }
            // Whisper may stretch the last token across the pause up to the next lyric.
            let body = activity.filter { $0.end >= first.span.start - 0.10 && $0.start <= last.span.start + 0.22 &&
                $0.end > gap.start && $0.start < gap.end }
            guard let attack = body.first, let release = body.last,
                  abs(attack.start - first.span.start) <= 0.60,
                  (0.11...1.80).contains(release.end - last.span.start),
                  zip(body, body.dropFirst()).allSatisfy({ $1.start - $0.end <= 0.72 }) else { return nil }
            return Span(max(gap.start, attack.start - 0.04), min(gap.end, release.end + 0.08))
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func nearMandarinSyllable(_ heard: String, _ expected: String) -> Bool {
        let pairs = [("zh", "ch"), ("z", "c"), ("j", "q"), ("d", "t"), ("b", "p"), ("g", "k")]
        return pairs.contains { unaspirated, aspirated in
            (heard.hasPrefix(unaspirated) && expected.hasPrefix(aspirated) &&
                heard.dropFirst(unaspirated.count) == expected.dropFirst(aspirated.count)) ||
            (heard.hasPrefix(aspirated) && expected.hasPrefix(unaspirated) &&
                heard.dropFirst(aspirated.count) == expected.dropFirst(unaspirated.count))
        }
    }

    private static func preserveManualConstraints(_ result: [Phrase], song: Song) -> [Phrase] {
        var withManualTimes = result
        for index in result.indices where song.phrases[index].source == .manual {
            withManualTimes[index] = song.phrases[index]
        }
        let imported = song.lyrics.map { LyricImport.phrases(from: $0, duration: song.duration) } ?? []
        let ordered = TimedLyricCalibration.restoreReversedTimedRows(withManualTimes, imported: imported, duration: song.duration)
        let repeated = TimedLyricCalibration.separateCollapsedRepeats(ordered, imported: imported, duration: song.duration)
        return TimedLyricCalibration.clipAutomaticOverlaps(repeated)
    }

    private static func unmatchedRegions(anchors: [SpeechAnchor], aligned: [Phrase]) -> [Span] {
        let confirmed = aligned.compactMap(\.span)
        var extras: [Span] = []
        for anchor in anchors where anchor.probability >= 0.58 && !LyricAligner.tokens(anchor.text).isEmpty {
            let span = anchor.span
            let overlaps = confirmed.contains { $0.start < span.end + 0.25 && $0.end > span.start - 0.25 }
            guard !overlaps else { continue }
            if let tail = extras.indices.last, extras[tail].end + 0.45 >= span.start {
                extras[tail].end = max(extras[tail].end, span.end)
            } else { extras.append(span) }
        }
        return extras.filter { $0.duration >= 1.25 }
    }

    enum WhisperWindowError: Error {
        case dtwWindowTooShort, cacheMiss, insufficientReviewEvidence
    }

    static func whisperWindow(
        _ options: [String], transcribe: ([String]) async throws -> [SpeechAnchor]
    ) async throws -> (anchors: [SpeechAnchor], estimated: Bool) {
        func tryEngine(_ options: [String]) async throws -> (anchors: [SpeechAnchor], estimated: Bool) {
            do {
                return (try await transcribe(options), false)
            } catch WhisperWindowError.dtwWindowTooShort {
                try Task.checkCancellation()
                guard let dtw = options.firstIndex(of: "-dtw"), dtw + 1 < options.endIndex
                else { throw AlignmentError.inferenceFailed }
                var fallback = options
                fallback.removeSubrange(dtw...dtw + 1)
                return (try await transcribe(fallback), true)
            }
        }
        do { return try await tryEngine(options) }
        catch {
            try Task.checkCancellation()
            guard !options.contains("-ng") else { throw error }
            return try await tryEngine(options + ["-ng"])
        }
    }

    private static func recognize(input: AVAudioFile, window: Span, language: SongLanguage, tools: WhisperTools,
                                  temporary: URL, focused: Bool = false, cacheOnly: Bool = false,
                                  slowingWith ffmpeg: URL? = nil,
                                  reviewProbe: (([SpeechAnchor]) throws -> Bool)? = nil) async throws
        -> (anchors: [SpeechAnchor], activity: [Span]) {
        let cache = recognitionCache
        func cacheMiss() -> WhisperWindowError {
            review?.skippedWindow.withLock { $0 = true }
            return .cacheMiss
        }
        if cacheOnly, cache == nil { throw cacheMiss() }
        let original = temporary.appending(path: "input.wav")
        // Reuse the digest and vocal activity of an identical window when this
        // run has decoded it before. A recognition cache hit then needs no
        // decode, WAV write or fingerprint read; the wave is materialized only
        // when the helper really has to run.
        let evidence = ffmpeg == nil ? windowEvidence : nil
        let key = WindowEvidenceCache.Key(path: input.url.path, start: window.start, end: window.end)
        let known = ffmpeg == nil ? evidence?.entry(for: key) : nil
        var activity = known?.activity ?? []
        var waveReady = false
        func decodeWindow() throws {
            guard !waveReady else { return }
            let observed = try writeWave(input, range: window, url: original)
            waveReady = true
            activity = observed
        }
        let inputURL: URL
        if let ffmpeg {
            try decodeWindow()
            inputURL = temporary.appending(path: "input-half-speed.wav")
            try await LocalProcess().run(executable: ffmpeg, args: [
                "-y", "-nostdin", "-v", "error", "-i", original.path, "-af", "atempo=0.5",
                "-c:a", "pcm_s16le", inputURL.path,
            ], timeout: 120)
        } else {
            inputURL = original
        }
        let prefix = temporary.appending(path: "result")
        let outputURL = prefix.appendingPathExtension("json")
        let files = ["-m", tools.model.path, "-f", inputURL.path, "-ojf", "-of", prefix.path]
        let languageArguments = ["-l", [.mixed, .auto].contains(language) ? "auto" : language.rawValue]
        var arguments = languageArguments + ["-dtw", "small", "-nfa", "-np", "-t", "4"]
        if focused { arguments += ["-bs", "2", "-bo", "1", "-nf"] }
        if ApplicationIdentity.environment["SINGYOURWAYUP_WHISPER_CPU"] == "1" { arguments.append("-ng") }
        let audioDigest: String?
        if let known {
            audioDigest = known.digest
        } else {
            try decodeWindow()
            let digest = cache.flatMap { _ in try? AudioFeatures.fingerprint(inputURL) }
            if let digest, let evidence {
                evidence.store(WindowEvidenceCache.Entry(digest: digest, activity: activity), for: key)
            }
            audioDigest = digest
        }
        let errorURL = temporary.appending(path: "whisper.stderr")
        let fallbackCacheKey = arguments + ["phrase-sing-dtw-window-too-short"]
        func transcribe(_ options: [String]) async throws -> [SpeechAnchor] {
            try Task.checkCancellation()
            if let cache, let audioDigest, let hit = await cache.load(audioDigest: audioDigest, options: options) { return hit }
            if FileManager.default.fileExists(atPath: outputURL.path) { try FileManager.default.removeItem(at: outputURL) }
            try Data().write(to: errorURL)
            let diagnostics = try FileHandle(forUpdating: errorURL)
            defer { try? diagnostics.close() }
            do {
                // The CLI's quiet flag disables assertion diagnostics as well as progress.
                // Keep it in the cache identity to reuse existing recognition results.
                try await LocalProcess().run(executable: tools.helper, args: files + options.filter { $0 != "-np" },
                                             standardError: diagnostics, timeout: 300)
            } catch {
                try Task.checkCancellation()
                if options.contains("-dtw"), let end = try? diagnostics.seekToEnd() {
                    try? diagnostics.seek(toOffset: end > 8192 ? end - 8192 : 0)
                    if let tail = try? diagnostics.read(upToCount: 8192),
                       String(decoding: tail, as: UTF8.self).contains("filter_width < a->ne[2]") {
                        throw WhisperWindowError.dtwWindowTooShort
                    }
                }
                throw error
            }
            guard FileManager.default.fileExists(atPath: outputURL.path) else { throw AlignmentError.inferenceFailed }
            let anchors = try parseWhisper(Data(contentsOf: outputURL))
            if let cache, let audioDigest { await cache.save(anchors, audioDigest: audioDigest, options: options) }
            return anchors
        }
        let result: (anchors: [SpeechAnchor], estimated: Bool)
        if let cache, let audioDigest, let cached = await cache.load(audioDigest: audioDigest, options: fallbackCacheKey) {
            result = (cached, true)
        } else if let cache, let audioDigest, let cached = await cache.load(audioDigest: audioDigest, options: arguments) {
            result = (cached, false)
        } else {
            if cacheOnly { throw cacheMiss() }
            try decodeWindow()
            if let reviewProbe {
                // A cached detailed decode takes precedence. The probe only decides whether
                // to run another decode, so its estimated timestamps never become lyric timings.
                let context = min(1500, Int(ceil((window.duration + 3) * 50 / 32)) * 32)
                let probeOptions = languageArguments + ["-fa", "-np", "-t", "4", "-bs", "1", "-bo", "1", "-nf",
                                                        "-ac", String(context)]
                    + (arguments.contains("-ng") ? ["-ng"] : [])
                let probe = try? await transcribe(probeOptions)
                try Task.checkCancellation()
                if let probe, try !reviewProbe(shiftedAnchors(probe, by: window.start)) {
                    review?.skippedWindow.withLock { $0 = true }
                    throw WhisperWindowError.insufficientReviewEvidence
                }
            }
            result = try await whisperWindow(arguments, transcribe: transcribe)
            if result.estimated, let cache, let audioDigest {
                await cache.save(result.anchors, audioDigest: audioDigest, options: fallbackCacheKey)
            }
        }
        if ffmpeg == nil, result.estimated, !result.anchors.isEmpty {
            estimatedWindows?.withLock { $0.append(window) }
        }
        let scale = ffmpeg == nil ? 1.0 : 0.5
        let anchors = ffmpeg != nil && result.estimated ? [] : result.anchors
        return (shiftedAnchors(anchors, by: window.start, scale: scale), activity)
    }

    private static func shiftedAnchors(_ anchors: [SpeechAnchor], by offset: Double, scale: Double = 1) -> [SpeechAnchor] {
        anchors.map { point in
            SpeechAnchor(point.text, Span(point.span.start * scale + offset, point.span.end * scale + offset),
                         probability: point.probability)
        }
    }

    static func needsDetailedMandarinReview(_ phrase: Phrase, anchors: [SpeechAnchor], duration: Double,
                                           opening: Span, ending: Span) throws -> Bool {
        let words = LyricAligner.tokens(JapaneseReading.writtenForm(phrase.text))
        guard words.count >= 6 else { return true }
        let match = try LyricAligner.align(phrases: [phrase], anchors: anchors, duration: duration, homophones: true).first
        if (match?.confidence ?? 0) >= 0.50 { return true }
        return LyricAligner.matchedOnset(phrase.text, anchors: anchors, startingIn: opening, endingIn: ending,
                                         homophones: true) != nil
    }

    /// Lines whose own script differs from the song's recognition language.
    /// One decode per song language turns them into unrelated words, so each
    /// needs a pass in its own language. Japanese songs already read kanji-only
    /// lines as Japanese, so that direction is not a language switch.
    static func foreignReviewTargets(in song: Song, language: SongLanguage) -> Set<Int> {
        let supported: Set<SongLanguage> = [.zh, .ja, .ko, .en]
        guard supported.contains(language) else { return [] }
        return Set(song.phrases.indices.filter { index in
            let phrase = song.phrases[index]
            guard phrase.language == nil else { return false }
            let detected = lineLanguage(phrase, songLanguage: song.language, detectedLanguage: song.detectedLanguage,
                                        rows: song.phrases, index: index)
            return supported.contains(detected) && detected != language
                && !(language == .ja && detected == .zh)
        })
    }

    static func reviewWindow(_ base: Span, within activity: [Span]) -> Span {
        let inner = activity.filter { region in
            let overlap = min(region.end, base.end) - max(region.start, base.start)
            return overlap >= max(0.50, 0.50 * region.duration)
        }
        guard let first = inner.first, let last = inner.last else { return base }
        let snapped = Span(max(base.start, first.start - 0.50), min(base.end, last.end + 0.50))
        return snapped.duration >= 0.60 ? snapped : base
    }

    private static func recoverLocalPhrases(_ candidates: [Phrase], input: AVAudioFile, duration: Double, song: Song,
                                            languageHint: SongLanguage,
                                            importedTimes: [Phrase]?, activity: [Span], tools: WhisperTools, temporary: URL,
                                            restrictTo: Set<Int>? = nil,
                                            progress: @escaping @Sendable (LocalizedStringResource, Double) -> Void) async throws -> [Phrase] {
        var result = candidates
        let targets = review?.targets
        let needsReview = Array(candidates.indices.filter { index in
            guard restrictTo?.contains(index) ?? true else { return false }
            return candidates[index].source == .uncertain || candidates[index].language != nil
        }.prefix(60))
        for (offset, index) in needsReview.enumerated() {
            try Task.checkCancellation()
            progress("复核第 \(index + 1) 句的首尾", 0.82 + 0.15 * Double(offset) / Double(needsReview.count))
            let phrase = result[index]
            let language = lineLanguage(phrase, songLanguage: song.language, detectedLanguage: song.detectedLanguage,
                                        rows: result, index: index)
            guard [.zh, .ja, .ko, .en].contains(language) else { continue }
            let hasReading = language == .ja && JapaneseReading.hasExplicitReading(phrase.text)
            let lower = result[..<index].last(where: { $0.source == .aligned }).flatMap { previous -> Double? in
                guard let span = previous.span else { return nil }
                // A stretched closing word can carry the previous phrase far past
                // its own vocal region; bound the search by the region instead.
                if let region = activity.first(where: { $0.start - 0.35 <= span.start && span.start <= $0.end + 0.05 }),
                   region.end < span.end - 0.05 {
                    return region.end + 0.03
                }
                return span.end
            } ?? 0
            let upper = result.dropFirst(index + 1).first(where: { $0.source == .aligned })?.span?.start ?? duration
            let imported = importedTimes?[index].span
            let focus = phrase.span ?? imported ?? Span(lower, upper)
            let canSearchBeforePartialMatch = phrase.source == .uncertain && imported != nil
            let lookBack = canSearchBeforePartialMatch ? 5.0 : 1.8
            var window = Span(max(lower - 0.45, focus.start - lookBack, 0), min(upper + 0.45, focus.end + 3.5, duration))
            // Whisper stretches its last word across long silences and reads
            // neighboring lines that bleed into the window. Keep small margins
            // around the vocal regions between the two lines.
            window = reviewWindow(window, within: activity)
            guard (0.60...(canSearchBeforePartialMatch ? 22.0 : 16.0)).contains(window.duration) else { continue }
            let probe: (([SpeechAnchor]) throws -> Bool)?
            if language == .zh, languageHint == .zh, phrase.source == .uncertain,
               review?.previouslyTimed.contains(phrase.id) == true, let hint = imported, let partial = phrase.span {
                let opening = Span(max(lower, hint.start - 5), min(partial.start - 1.2, hint.start + 1.8))
                let ending = Span(partial.end - 2.0, min(upper, partial.end + 1.0))
                probe = { try needsDetailedMandarinReview(phrase, anchors: $0, duration: duration, opening: opening, ending: ending) }
            } else {
                probe = nil
            }
            let heard: (anchors: [SpeechAnchor], activity: [Span])
            do {
                heard = try await recognize(input: input, window: window, language: language, tools: tools,
                                            temporary: temporary, cacheOnly: targets?.contains(phrase.id) == false,
                                            reviewProbe: probe)
            } catch WhisperWindowError.cacheMiss, WhisperWindowError.insufficientReviewEvidence {
                continue
            }
            let direct = try LyricAligner.align(phrases: [phrase], anchors: heard.anchors, duration: duration,
                                                homophones: language == .zh || language == .mixed).first
            let reading = language == .ja
                ? try LyricAligner.align(phrases: [phrase], anchors: heard.anchors, duration: duration, japaneseReadings: true).first
                : nil
            let plausible = [direct, reading].compactMap { $0 }.filter { row in
                guard let span = row.span, span.end <= upper + 0.32, span.start >= lower - 0.32 else { return false }
                if (phrase.span != nil || imported != nil) && abs(span.start - focus.start) > 1.8 {
                    guard let imported, canSearchBeforePartialMatch, span.start < focus.start,
                          abs(span.start - imported.start) <= 5, (row.confidence ?? 0) >= 0.82 else { return false }
                }
                return span.start > window.start + 0.06 || window.start == 0
            }
            let preferredReading = reading.flatMap { row -> Phrase? in
                guard hasReading, row.source == .aligned, (row.confidence ?? 0) >= 0.80, plausible.contains(row) else {
                    return nil
                }
                return row
            }
            let best = preferredReading ?? plausible.max(by: { ($0.confidence ?? 0) < ($1.confidence ?? 0) })
            if let match = best, match.source == .aligned,
               preferredReading != nil || (match.confidence ?? 0) >= (phrase.confidence ?? 0) {
                result[index] = match
            } else if let imported, let partial = phrase.span, canSearchBeforePartialMatch {
                // Retain the end of a partial match when a unique earlier opening and the same ending are both heard.
                let start = Span(max(lower, imported.start - 5), min(partial.start - 1.2, imported.start + 1.8))
                let end = Span(partial.end - 2.0, min(upper, partial.end + 1.0))
                if let earlier = LyricAligner.matchedOnset(phrase.text, anchors: heard.anchors, startingIn: start, endingIn: end,
                                                           japaneseReadings: hasReading,
                                                           homophones: language == .zh || language == .mixed) {
                    result[index].span = Span(max(lower, earlier - 0.06), partial.end)
                    result[index].issue = TimedLyricCalibration.recoveredOpeningIssue
                }
            }
        }
        return result
    }

    /// Recognition language for one line. A kanji-only line has no script of
    /// its own: in a mixed song its neighbours decide whether it was sung in
    /// Japanese or Mandarin. Reading it as Chinese makes Whisper produce
    /// unrelated characters and destroys the lyric match. All review stages
    /// share this decision so the same line never gets two languages.
    static func lineLanguage(_ phrase: Phrase, songLanguage: SongLanguage, detectedLanguage: SongLanguage?,
                             rows: [Phrase]? = nil, index: Int? = nil) -> SongLanguage {
        if let override = phrase.language { return override }
        let detected = LyricAligner.suggestLanguage(for: phrase.text)
        let hint = songLanguage == .auto ? (detectedLanguage ?? .auto) : songLanguage
        guard detected == .zh else {
            if rows != nil { return detected }
            if songLanguage != .auto && songLanguage != .mixed { return songLanguage }
            return detected
        }
        if hint == .ja { return .ja }
        if JapaneseReading.hasExplicitReading(phrase.text) { return .ja }
        if songLanguage != .auto && songLanguage != .mixed { return songLanguage }
        guard hint == .mixed, let rows, let index else { return .zh }
        func votes(_ lower: Int, _ upper: Int) -> (japanese: Double, others: Double) {
            var japanese = 0.0
            var others = 0.0
            for nearby in max(rows.startIndex, lower)..<min(rows.endIndex, upper) where nearby != index {
                let text = JapaneseReading.writtenForm(rows[nearby].text)
                let language = rows[nearby].language ?? LyricAligner.suggestLanguage(for: text)
                let distance = 1.0 / Double(abs(nearby - index))
                if language == .ja { japanese += distance }
                else if [.zh, .ko, .en].contains(language) { others += distance }
            }
            return (japanese, others)
        }
        let local = votes(index - 4, index + 5)
        if local.japanese > local.others + 0.25 { return .ja }
        if local.others > local.japanese + 0.25 { return .zh }
        let overall = votes(rows.startIndex, rows.endIndex)
        return overall.japanese > overall.others * 1.5 + 0.5 ? .ja : .zh
    }

    static func openingReviewLanguage(_ phrase: Phrase, songLanguage: SongLanguage, detectedLanguage: SongLanguage?) -> SongLanguage {
        lineLanguage(phrase, songLanguage: songLanguage, detectedLanguage: detectedLanguage)
    }

    static func recoverTimedOpenings(_ rows: [Phrase], song: Song, tools: WhisperTools, temporary: URL,
                                    introOnly: Bool = false, reviewing: Set<UUID>? = nil) async throws -> [Phrase] {
        let chinese = (song.language == .auto ? song.detectedLanguage : song.language) == .zh
        guard !introOnly || chinese, let lyrics = song.lyrics,
              lyrics.lines.contains(where: { $0.start != nil }) else { return rows }
        let originals = Dictionary(grouping: LyricImport.phrases(from: lyrics, duration: song.duration)) { $0.sourceIDs.first }
        let input = try AVAudioFile(forReading: song.audioURL)
        var revised = rows
        if chinese {
            let cacheOnly = reviewing.map { ids in !rows.prefix(2).contains { ids.contains($0.id) } } ?? false
            do {
                let intro = try await recoverChineseIntro(rows, originals: originals, input: input, duration: song.duration,
                                                          tools: tools, temporary: temporary, cacheOnly: cacheOnly)
                revised.replaceSubrange(intro.indices, with: intro)
            } catch WhisperWindowError.cacheMiss {
                // The two-line introductory check is outside this review's targets.
            }
        }
        if introOnly { return revised }
        var attempted = 0
        let candidates = revised.indices.filter {
            revised[$0].source == .uncertain && revised[$0].issue != TimedLyricCalibration.recoveredOpeningIssue
        }
        // Give the limited decode budget to the requested lines first. The
        // remaining candidates can still use existing recognition evidence.
        let ordered = reviewing.map { ids in
            candidates.filter { ids.contains(revised[$0].id) } + candidates.filter { !ids.contains(revised[$0].id) }
        } ?? candidates
        for index in ordered {
            try Task.checkCancellation()
            if attempted == 24 { break }
            let phrase = revised[index]
            guard let span = phrase.span, let originals = originals[phrase.sourceIDs.first], originals.count == 1,
                  let original = originals[0].span, span.start > original.start + 0.65 else { continue }
            let prior = rows[..<index].last(where: { $0.source == .aligned || $0.source == .manual })?.span?.end ?? 0
            let next = rows.dropFirst(index + 1).first(where: { $0.source == .aligned || $0.source == .manual })?.span?.start ?? song.duration
            let search = Span(max(prior, original.start - 5), span.start - 1.2)
            let tail = Span(span.end - 2.0, min(next, span.end + 1.0))
            guard search.duration > 0, tail.duration > 0, tail.start > search.end else { continue }
            let language = lineLanguage(phrase, songLanguage: song.language, detectedLanguage: song.detectedLanguage,
                                        rows: revised, index: index)
            guard [.zh, .ja, .ko, .en].contains(language) else { continue }
            let hasReading = language == .ja && JapaneseReading.hasExplicitReading(phrase.text)
            // matchedOnset requires at least six tokens. Do not launch an
            // inference that cannot supply an eligible opening match.
            guard LyricAligner.canMatchOnset(phrase.text, japaneseReadings: hasReading) else { continue }
            attempted += 1
            let start = max(0, (original.start - 10).rounded(.down))
            let context = Span(start, min(song.duration, start + 28))
            let heard: (anchors: [SpeechAnchor], activity: [Span])
            do {
                heard = try await recognize(input: input, window: context, language: language, tools: tools,
                                            temporary: temporary, cacheOnly: reviewing?.contains(phrase.id) == false)
            } catch WhisperWindowError.cacheMiss {
                continue
            }
            guard let earlier = LyricAligner.matchedOnset(phrase.text, anchors: heard.anchors, startingIn: search, endingIn: tail,
                                                          japaneseReadings: hasReading,
                                                          homophones: language == .zh || language == .mixed) else { continue }
            revised[index].span = Span(max(prior, earlier - 0.06), span.end)
            revised[index].issue = TimedLyricCalibration.recoveredOpeningIssue
        }
        return revised
    }

    private static func recoverChineseIntro(_ rows: [Phrase], originals: [UUID?: [Phrase]], input: AVAudioFile,
                                            duration: Double, tools: WhisperTools, temporary: URL,
                                            cacheOnly: Bool = false) async throws -> [Phrase] {
        var intro = Array(rows.prefix(2))
        let hints = intro.map { originals[$0.sourceIDs.first]?.first?.span }
        guard let opening = hints.first ?? nil,
              zip(intro, hints).contains(where: { phrase, hint in
                  phrase.source == .uncertain && hint.map { (phrase.span?.start ?? .infinity) > $0.start + 0.65 } == true
              }) else { return intro }
        // A long lead-in can mask the first syllables. Shift the start of the
        // short window and require both decodes to support the same opening.
        let earlyStart = max(0, (opening.start - 1.10).rounded(.down))
        let lateStart = max(0, opening.start.rounded(.down))
        let early = Span(earlyStart, min(duration, earlyStart + 16))
        let late = Span(lateStart, min(duration, lateStart + 16))
        guard early.start < late.start, late.duration >= 5 else { return intro }
        let first = try await recognize(input: input, window: early, language: .zh, tools: tools, temporary: temporary, cacheOnly: cacheOnly)
        let second = try await recognize(input: input, window: late, language: .zh, tools: tools, temporary: temporary, cacheOnly: cacheOnly)
        let a = try LyricAligner.align(phrases: intro, anchors: first.anchors, duration: duration, homophones: true)
        let b = try LyricAligner.align(phrases: intro, anchors: second.anchors, duration: duration, homophones: true)
        func beginsWith(_ tokens: [String], in anchors: [SpeechAnchor], at time: Double) -> Bool {
            let opening = anchors.lazy.filter { (time - 0.10...time + 1.5).contains($0.span.start) }
                .flatMap { LyricAligner.tokens($0.text).map(LyricAligner.syllableKey) }.prefix(tokens.count)
            return opening.elementsEqual(tokens)
        }
        for index in intro.indices where intro[index].source == .uncertain {
            let following = rows.dropFirst(index + 1).first { $0.source == .aligned || $0.source == .manual }
            let complete = (a[index].confidence ?? 0) >= (b[index].confidence ?? 0) ? a[index] : b[index]
            let prefix = Array(LyricAligner.tokens(intro[index].text).prefix(2)).map(LyricAligner.syllableKey)
            guard complete.source == .aligned, let full = complete.span,
                  let firstSpan = a[index].span, let secondSpan = b[index].span, let hint = hints[index],
                  abs(firstSpan.start - secondSpan.start) <= 0.23, abs(full.start - hint.start) <= 2.4,
                  full.end <= (following?.span?.start ?? late.end) + 0.05, prefix.count == 2,
                  beginsWith(prefix, in: first.anchors, at: firstSpan.start),
                  beginsWith(prefix, in: second.anchors, at: secondSpan.start)
            else { continue }
            intro[index].span = Span(max(0, min(firstSpan.start, secondSpan.start) - 0.06), full.end)
            intro[index].issue = TimedLyricCalibration.recoveredOpeningIssue
        }
        return intro
    }

    static func recoverTimedEndings(_ rows: [Phrase], song: Song, vocalReference: URL? = nil,
                                    tools: WhisperTools, temporary: URL) async throws -> [Phrase] {
        guard rows.count == song.phrases.count, let lyrics = song.lyrics else { return rows }
        let originalStarts = Dictionary(lyrics.lines.compactMap { line in
            line.start.map { (line.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        let targets = review?.targets
        let candidates = rows.indices.compactMap { index -> (Int, Span, SongLanguage)? in
            let row = rows[index]
            guard row.source == .uncertain, song.phrases[index].source != .manual,
                  let initial = row.span, let source = row.sourceIDs.first,
                  let originalStart = originalStarts[source], abs(initial.start - originalStart) < 4.5 else { return nil }
            let upper = rows.indices.dropFirst(index + 1).lazy.compactMap { following in
                (song.phrases[following].source == .manual ? song.phrases[following] : rows[following]).span?.start
            }.first ?? song.duration
            // Keep nearby recalibrations on a stable recognition window.
            let start = max(0, ((initial.start - 2.2) * 2).rounded() / 2)
            let end = (min(upper, initial.end + 8, start + 20, song.duration) * 50).rounded(.down) / 50
            let window = Span(max(0, start), end)
            guard end - initial.end >= 1.0, window.duration <= 20,
                  LyricAligner.tokens(row.text).count >= 6 else { return nil }
            let language = lineLanguage(row, songLanguage: song.language, detectedLanguage: song.detectedLanguage,
                                        rows: rows, index: index)
            guard [.zh, .ja, .ko, .en].contains(language) else { return nil }
            return (index, window, language)
        }
        guard !candidates.isEmpty else { return rows }

        let sources = [vocalReference, song.audioURL].compactMap { $0 }
        let inputs = try sources.map { try AVAudioFile(forReading: $0) }
        var revised = rows
        for (index, window, language) in candidates.prefix(16) {
            try Task.checkCancellation()
            let row = rows[index]
            guard let initial = row.span else { continue }
            let following = rows.dropFirst(index + 1).first { $0.span != nil }
            let followingText = following?.text
            var attempts = inputs.map { ($0, window) }
            // One shifted mix window gives the recognizer another chance to
            // segment masked words without weakening the lyric match.
            if let mixInput = inputs.last {
                attempts.append((mixInput, Span(window.start + 0.25, window.end)))
            }
            for (input, context) in attempts {
                let heard: (anchors: [SpeechAnchor], activity: [Span])
                do {
                    heard = try await recognize(input: input, window: context, language: language, tools: tools,
                                                temporary: temporary, cacheOnly: targets?.contains(row.id) == false)
                } catch WhisperWindowError.cacheMiss {
                    continue
                }
                let explicit = language == .ja && JapaneseReading.hasExplicitReading(row.text)
                let activity = vocalReference != nil && input === inputs.first ? heard.activity : []
                let direct = explicit ? nil : LyricAligner.matchedEnding(row.text, anchors: heard.anchors,
                                                                         current: initial, before: window.end,
                                                                         followingText: followingText, vocalActivity: activity,
                                                                         homophones: language == .zh || language == .mixed)
                let ending = direct ?? (language == .ja
                    ? LyricAligner.matchedEnding(row.text, anchors: heard.anchors, current: initial,
                                               before: window.end, japaneseReadings: true,
                                               followingText: followingText,
                                               vocalActivity: activity) : nil)
                guard let ending else { continue }
                revised[index].span = Span(initial.start, min(window.end, ending + 0.06))
                revised[index].issue = recoveredEndingIssue
                break
            }
        }
        return revised
    }

    static func recoverTimedJoins(_ rows: [Phrase], song: Song, observations: [[SpeechAnchor]],
                                  voices: VocalEdges? = nil, vocalReference: URL? = nil, tools: WhisperTools,
                                  temporary: URL) async throws -> [Phrase] {
        guard rows.count == song.phrases.count, song.lyrics?.lines.contains(where: { $0.start != nil }) == true else { return rows }
        let language = song.language == .auto
            ? song.detectedLanguage ?? LyricAligner.suggestLanguage(for: rows.map(\.text).joined(separator: " "))
            : song.language
        var output = rows
        var pending: [(index: Int, window: Span, priority: Double, cacheOnly: Bool)] = []
        let targets = review?.targets

        func applyRepeatedTail(_ observations: [[SpeechAnchor]], to index: Int, in window: Span) -> Bool {
            let left = output[index - 1]
            let right = output[index]
            guard let previous = left.span, let next = right.span else { return false }
            let matches = observations.compactMap {
                LyricAligner.matchedMandarinTailRepeat(ending: left.text, opening: right.text, anchors: $0, near: window)
            }
            guard matches.count >= 2,
                  let earliest = matches.map(\.onset).min(), let latest = matches.map(\.onset).max(),
                  let firstTail = matches.map({ $0.tail.end }).min(), let lastTail = matches.map({ $0.tail.end }).max(),
                  latest - earliest <= 0.23, lastTail - firstTail <= 0.28 else { return false }
            let start = (earliest + latest) / 2 - 0.075
            let end = min(start, (firstTail + lastTail) / 2 + 0.025)
            guard end >= previous.start + 0.24, start <= next.end - 0.24,
                  abs(start - next.start) <= (right.source == .aligned ? 0.24 : 1.25),
                  (left.source == .uncertain || end >= previous.end - 0.10),
                  abs(end - previous.end) <= 5.5,
                  end - previous.end >= 0.18 || abs(start - next.start) >= 0.18 else { return false }
            output[index - 1].span = Span(previous.start, end)
            if left.source == .uncertain { output[index - 1].issue = recoveredEndingIssue }
            output[index].span = Span(start, next.end)
            if right.source == .uncertain { output[index].issue = TimedLyricCalibration.recoveredOpeningIssue }
            return true
        }

        func apply(_ observations: [[SpeechAnchor]], to index: Int, in window: Span) -> Bool {
            let left = output[index - 1]
            let right = output[index]
            guard let original = left.span ?? song.phrases[index - 1].span,
                  let next = right.span ?? song.phrases[index].span else { return false }
            // A repeated closing line is already located with tone-less syllables
            // by matchedMandarinTailRepeat; leaving it on the literal path keeps
            // its half-speed echo confirmation intact.
            let repeatedTail = language == .zh && LyricAligner.repeatsMandarinTail(left.text, right.text)
            let matches = observations.compactMap { anchors in
                let written = LyricAligner.matchedJoin(ending: left.text, opening: right.text, anchors: anchors, near: window,
                                                       homophones: (language == .zh || language == .mixed) && !repeatedTail)
                return written ?? (language == .ja || language == .mixed
                    ? LyricAligner.matchedJoin(ending: left.text, opening: right.text, anchors: anchors,
                                              near: window, japaneseReadings: true) : nil)
            }
            guard let match = matches.first,
                  matches.dropFirst().allSatisfy({ abs($0.onset - match.onset) <= 0.55 }) else { return false }
            let defaultStart = max(match.tail.start + 0.04, match.onset - 0.10)
            let measured = voices?.split(near: match.onset, tail: match.tail)
                ?? (end: min(defaultStart, match.tail.end + 0.04), start: defaultStart)
            let earlierAttack = right.source == .aligned && measured.start - next.start > 0.20 &&
                voices?.candidateOnsets(in: Span(next.start - 0.08, next.start + 0.17)).isEmpty == false
            let nextStart = earlierAttack ? next.start : measured.start
            var ending = min(measured.end, nextStart)
            if left.source == .uncertain, ending - original.end >= 0.20,
               let heardEnd = voices?.continuingEnd(from: original.end, before: nextStart), heardEnd < ending - 0.14 {
                ending = heardEnd
            }
            let endingLimit = left.source == .aligned ? 2.8 : 5.5
            guard ending >= original.start + 0.24, nextStart <= next.end - 0.24,
                  abs(ending - original.end) <= endingLimit, abs(nextStart - next.start) <= 2.4 else { return false }
            // A weak fallback start can be too early. Keep both ranges together so moving the next start
            // also gives the preceding line enough room for the last matched syllable.
            let shouldMove = left.span == nil || right.span == nil || next.start < original.end ||
                ending >= original.end + 0.18 ||
                (original.end - next.start >= -0.6 && abs(nextStart - next.start) >= 0.16)
            if shouldMove {
                output[index - 1].span = Span(original.start, ending)
                output[index].span = Span(nextStart, next.end)
            }
            return true
        }

        func applyVocalOnset(_ observations: [[SpeechAnchor]], to index: Int, in window: Span) -> Bool {
            let right = output[index]
            let left = output[index - 1]
            guard right.source != .aligned, let voices,
                  let original = left.span ?? song.phrases[index - 1].span,
                  let next = right.span ?? song.phrases[index].span else { return false }
            let importedStart = song.phrases[index].span?.start ?? next.start
            let estimate = min(next.start, importedStart)
            let detached = next.start - original.end > 2.8
            // A dip inside the preceding, confidently matched line can be a syllable transition.
            // Only matching both lines can justify removing more of a confirmed tail.
            let protectedEnd = left.source == .aligned ? original.end - 0.07 : original.start + 0.24
            let region = Span(max(protectedEnd, estimate - 1.65, next.start - 2.45),
                              min(window.end, next.start + 0.22))
            guard region.duration >= 0.1 else { return false }
            let attacks = voices.candidateOnsets(in: region)
            func corroborates(_ anchors: [SpeechAnchor], at onset: Double, sustained: Bool = false) -> Bool {
                LyricAligner.supportsOnset(right.text, anchors: anchors, near: onset, sustainedOpening: sustained,
                                           homophones: language == .zh || language == .mixed) ||
                    ((language == .ja || language == .mixed) &&
                     LyricAligner.supportsOnset(right.text, anchors: anchors, near: onset, japaneseReadings: true,
                                               sustainedOpening: sustained))
            }
            let confirmed = attacks.first { onset in
                if detached, abs(onset - importedStart) > 0.48 { return false }
                let votes = observations.filter { corroborates($0, at: onset) }
                return votes.count >= (detached ? 2 : 1)
            }
            // A held opening vowel can precede the recognizable words by several beats. Only use
            // this weaker textual match after a distinct attack near the imported time, separated
            // from the preceding phrase and with no other confirmed attack.
            let held = confirmed == nil ? attacks.filter { onset in
                (0.02...1.25).contains(onset - original.end) && abs(onset - importedStart) <= 1.1 &&
                    observations.contains { corroborates($0, at: onset, sustained: true) }
            } : []
            guard let attack = confirmed ?? (held.count == 1 ? held.first : nil) else { return false }
            let start = attack - 0.09
            let end = start - original.end > 2.8 ? original.end : voices.endBefore(onset: start)
            guard end >= original.start + 0.24, start <= next.end - 0.24, abs(end - original.end) <= 5.5,
                  left.source != .aligned || end >= original.end - 0.16,
                  right.span == nil || abs(start - next.start) >= 0.23 else { return false }
            output[index - 1].span = Span(original.start, end)
            output[index].span = Span(start, next.end)
            return true
        }

        func applyOpeningConsensus(_ observations: [[SpeechAnchor]], to index: Int) -> Bool {
            let left = output[index - 1]
            let right = output[index]
            guard right.source == .uncertain, let next = right.span, let original = song.phrases[index].span,
                  let previous = left.span, let voices,
                  abs(next.start - original.start) >= 0.30 else { return false }
            let search = Span(max(0, previous.start + 0.25, original.start - 0.75),
                              min(next.end - 0.24, original.start + 0.94))
            let candidates = observations.compactMap { anchors in
                LyricAligner.openingTime(right.text, anchors: anchors, in: search,
                                          homophones: language == .zh || language == .mixed)
                    ?? (language == .ja || language == .mixed
                        ? LyricAligner.openingTime(right.text, anchors: anchors, in: search, japaneseReadings: true) : nil)
            }
            guard candidates.count >= 2, let first = candidates.min(), let last = candidates.max(),
                  last - first <= 0.30 else { return false }
            let word = (first + last) / 2
            let onset = voices.candidateOnsets(in: Span(word - 0.23, word + 0.14))
                .min(by: { abs($0 - word) < abs($1 - word) })
            let start = (onset ?? word) - (onset == nil ? 0.10 : 0.045)
            guard start >= previous.start + 0.24, start < next.end - 0.24, abs(start - next.start) <= 2.45,
                  abs(start - next.start) >= 0.24,
                  left.source != .aligned || start >= previous.end - 0.035 else { return false }
            if previous.end > start {
                output[index - 1].span = Span(previous.start, start)
            } else if left.source == .uncertain, next.start - previous.end <= 0.30, start > next.start,
                      start - previous.end <= 2.6 {
                output[index - 1].span = Span(previous.start, max(previous.end, voices.endBefore(onset: start)))
            }
            output[index].span = Span(start, next.end)
            output[index].issue = TimedLyricCalibration.recoveredOpeningIssue
            return true
        }

        for index in rows.indices.dropFirst() {
            let left = output[index - 1]
            let right = output[index]
            guard song.phrases[index - 1].source != .manual, song.phrases[index].source != .manual,
                  let inputLeft = song.phrases[index - 1].span, let inputRight = song.phrases[index].span else { continue }
            let current = left.span ?? inputLeft
            let next = right.span ?? inputRight
            let drift = abs(next.start - inputRight.start)
            let displacedOpening = right.source == .uncertain &&
                (drift >= 0.53 || (next.start - current.end > 2.8 && drift >= 0.37))
            guard (min(next.start - current.end, inputRight.start - inputLeft.end) <= 0.60 ||
                   left.source != .aligned && next.start - current.end <= 5.6 ||
                   right.source != .aligned && next.start - current.end <= 2.1 || displacedOpening),
                  current.start < next.start, current.end <= next.end else { continue }
            let window = Span(max(current.start + 0.24, min(current.end - 1.4, next.start - 1.2), next.start - 2.4),
                              min(next.end - 0.24, max(current.end + 1.1, next.start + 2.0), next.start + 2.45))
            guard window.duration > 0.28 else { continue }
            let repeatedTail = language == .zh && LyricAligner.repeatsMandarinTail(left.text, right.text)
            if repeatedTail {
                if applyRepeatedTail(observations, to: index, in: window) ||
                    apply(observations, to: index, in: window) { continue }
            } else if applyOpeningConsensus(observations, to: index) ||
                        applyVocalOnset(observations, to: index, in: window) ||
                        apply(observations, to: index, in: window) { continue }
            // Nearby joins can affect a boundary even when one of their rows is already confirmed.
            let cacheOnly = targets.map { ids in
                let neighborhood = rows[max(rows.startIndex, index - 2)..<min(rows.endIndex, index + 2)]
                return !neighborhood.contains(where: { ids.contains($0.id) })
            } ?? false
            let priority = (left.source == .uncertain || right.source == .uncertain ? 1.0 : 0.0)
                + min(1.5, abs(next.start - inputRight.start)) + max(0, current.end - next.start)
                + (left.span == nil || right.span == nil ? 2.0 : 0) + (displacedOpening ? 0.30 : 0)
            pending.append((index, window, priority, cacheOnly))
        }
        guard !pending.isEmpty else { return output }
        let input = try AVAudioFile(forReading: song.audioURL)
        var windows: [(context: Span, anchors: [SpeechAnchor])] = []
        var slowChecks = 0
        for item in pending.sorted(by: { $0.priority > $1.priority }).prefix(10) {
            try Task.checkCancellation()
            let startHint = min(item.window.start, song.phrases[item.index].span?.start ?? item.window.start)
            let start = max(0, floor((startHint - 3.0) / 2) * 2)
            let end = min(song.duration, ceil((item.window.end + 3.0) / 2) * 2)
            let context = Span(start, end)
            let anchors: [SpeechAnchor]
            if let existing = windows.first(where: { $0.context == context }) {
                anchors = existing.anchors
            } else {
                do {
                    anchors = try await recognize(input: input, window: context, language: language,
                                                  tools: tools, temporary: temporary, cacheOnly: item.cacheOnly).anchors
                } catch WhisperWindowError.cacheMiss {
                    continue
                }
                windows.append((context, anchors))
            }
            let nearby = observations + [anchors]
            if language == .zh && LyricAligner.repeatsMandarinTail(output[item.index - 1].text, output[item.index].text) {
                if applyRepeatedTail(nearby, to: item.index, in: item.window) { continue }
                let left = output[item.index - 1]
                let right = output[item.index]
                if slowChecks < 2, !item.cacheOnly, let ffmpeg = AudioImport.ffmpeg,
                   let before = left.span, let after = right.span, after.start - before.end >= 0.65,
                   nearby.contains(where: {
                       LyricAligner.matchedMandarinTailRepeat(ending: left.text, opening: right.text,
                                                            anchors: $0, near: item.window) != nil
                   }) {
                    // A slower pass can confirm a second attack or separate a held final syllable.
                    // Keep this local to an already identified repeat and reuse the original clock.
                    let focus = Span(max(context.start, after.start - 5.4), min(context.end, after.start + 3.1))
                    slowChecks += 1
                    do {
                        let slowInput = try vocalReference.map { try AVAudioFile(forReading: $0) } ?? input
                        let slow = try await recognize(input: slowInput, window: focus, language: language,
                                                       tools: tools, temporary: temporary, slowingWith: ffmpeg)
                        if applyRepeatedTail(nearby + [slow.anchors], to: item.index, in: item.window) { continue }
                    } catch {
                        try Task.checkCancellation()
                    }
                }
                _ = apply([anchors], to: item.index, in: item.window)
                continue
            }
            if !applyOpeningConsensus(nearby, to: item.index), !applyVocalOnset(nearby, to: item.index, in: item.window) {
                _ = apply([anchors], to: item.index, in: item.window)
            }
        }
        return output
    }

    private static func recoverChantedTails(_ rows: [Phrase], song: Song, anchors: [[SpeechAnchor]], voices: VocalEdges,
                                           tools: WhisperTools, temporary: URL) async throws -> [Phrase] {
        let targets = review?.targets
        let candidates = rows.indices.filter {
            rows[$0].source == .uncertain && rows[$0].span != nil &&
                song.phrases[$0].source != .manual && LyricAligner.hasRepeatedCall(rows[$0].text)
        }
        guard !candidates.isEmpty else { return rows }
        let input = try AVAudioFile(forReading: song.audioURL)
        let language = song.language == .auto ? song.detectedLanguage ?? .auto : song.language
        var output = rows
        for index in candidates.prefix(6) {
            try Task.checkCancellation()
            let row = rows[index]
            guard let current = row.span else { continue }
            let next = rows.dropFirst(index + 1).first(where: { $0.span != nil })?.span?.start ?? song.duration
            let window = Span(max(0, current.start - 0.82), min(next, current.end + 6.8, current.start + 12))
            guard window.end >= current.end + 0.7 else { continue }
            func release(_ observations: [SpeechAnchor], allowingOpeningSubstitution: Bool = false) -> Double? {
                let matched = LyricAligner.chantedTail(row.text, anchors: observations, in: window,
                                                       homophones: language == .zh || language == .mixed)
                    ?? (language == .ja || language == .mixed
                        ? LyricAligner.chantedTail(row.text, anchors: observations, in: window, japaneseReadings: true,
                                                  allowingOpeningSubstitution: allowingOpeningSubstitution) : nil)
                guard let matched, matched.start >= current.end - 0.18,
                      let tail = voices.vocalRelease(after: matched, before: window.end),
                      tail >= current.end + 0.35 else { return nil }
                return tail
            }
            if let tail = anchors.lazy.compactMap({ release($0) }).first {
                output[index].span = Span(current.start, tail)
                output[index].issue = recoveredEndingIssue
                continue
            }
            var unconfirmed: Double?
            for (offset, length) in [(0.04, 10.4), (0.37, 10.8), (0.05, 10.8), (0.52, 10.5)] {
                let start = window.start + offset
                let context = Span(start, min(window.end, start + length))
                let heard: [SpeechAnchor]
                do {
                    heard = try await recognize(input: input, window: context, language: language, tools: tools,
                                                temporary: temporary, focused: true, cacheOnly: targets?.contains(row.id) == false).anchors
                } catch WhisperWindowError.cacheMiss {
                    continue
                }
                let exact = release(heard)
                let phonetic = exact == nil ? release(heard, allowingOpeningSubstitution: true) : nil
                let agreed = phonetic.flatMap { tail in
                    unconfirmed.flatMap { abs($0 - tail) <= 0.23 ? ($0 + tail) / 2 : nil }
                }
                if let phonetic { unconfirmed = phonetic }
                guard let tail = exact ?? agreed else { continue }
                output[index].span = Span(current.start, tail)
                output[index].issue = recoveredEndingIssue
                break
            }
        }
        return output
    }

    static func refineBoundaries(_ phrases: [Phrase], activity: [Span], duration: Double) -> [Phrase] {
        phrases.enumerated().map { index, phrase in
            guard phrase.source != .manual, let span = phrase.span else { return phrase }
            let nearby = activity.filter { region in
                let overlap = min(span.end, region.end) - max(span.start, region.start)
                return overlap >= 0.38 * span.duration && overlap >= 0.60 * region.duration
            }
            let previousEnd = index > 0 ? phrases[index - 1].span?.end : nil
            let nextStart = index + 1 < phrases.count ? phrases[index + 1].span?.start : nil
            // When the reported onset sits inside a long silence and the line's
            // tail coincides with a later vocal region, the opening words were
            // attributed to an earlier sound — for example when a foreign line
            // was transcribed as a repetition of the next lyric.
            if nearby.isEmpty {
                let tailRegions = activity.filter { region in
                    let overlap = min(span.end, region.end) - max(span.start, region.start)
                    return region.start - span.start >= 1.55 && region.duration >= 0.8
                        && overlap >= max(0.8, 0.28 * span.duration)
                        && abs(span.end - region.end) <= 0.8
                }
                guard tailRegions.count == 1, let region = tailRegions.first else { return phrase }
                let blocked = activity.contains { other in
                    other.duration > 0.35 && other.start > span.start + 0.1 && other.start < region.start - 0.15
                }
                guard !blocked else { return phrase }
                let start = previousEnd.map { min(span.start, $0) } ?? 0
                let end = nextStart.map { max(span.end, $0) } ?? duration
                let onset = max(start, region.start - 0.02)
                guard let refined = Span(onset, min(end, region.end + 0.03)).bounded(by: duration),
                      refined.duration > 0 else { return phrase }
                var result = phrase
                result.span = refined
                return result
            }
            let onsetRegions = nearby.filter { $0.start - 0.35 <= span.start && span.start <= $0.end + 0.05 }
            let region: Span
            if nearby.count == 1 { region = nearby[0] }
            else if onsetRegions.count == 1 { region = onsetRegions[0] }
            else { return phrase }
            guard abs(region.start - span.start) <= 1.55 else { return phrase }
            let endDifference = span.end - region.end
            // A phrase can overlap the next line's activity when its last word was
            // stretched across the pause. Only the part before the next phrase counts.
            let tailLimit = min(span.end, nextStart.map { $0 + 0.05 } ?? span.end)
            let otherActivity = activity.contains { other in
                other.start > region.start && other.start < tailLimit && other.end > region.end + 0.10
                    && min(other.end, tailLimit) - max(other.start, region.end) > 0.20
            }
            // A recognized last word may stretch far into a genuine pause.
            // Only shorten a larger discrepancy if the onset agrees closely,
            // the matched activity is contained in the phrase, and no other
            // activity is present in the discarded tail. Keep it for review:
            // low-energy singing and accompaniment can still be ambiguous.
            let quietTail = endDifference > 1.55 && endDifference <= 3.0
                && abs(region.start - span.start) <= 0.35 && !otherActivity
            guard abs(endDifference) <= 1.55 || quietTail else { return phrase }
            let start = previousEnd.map { min(span.start, $0) } ?? 0
            let end = nextStart.map { max(span.end, $0) } ?? duration
            let onset = max(start, region.start - 0.02)
            let preserveOnset = phrase.issue == TimedLyricCalibration.recoveredOpeningIssue
            guard let refined = Span(preserveOnset ? min(span.start, onset) : onset, min(end, region.end + 0.03)).bounded(by: duration) else { return phrase }
            var result = phrase
            result.span = refined
            if quietTail {
                result.source = .uncertain
                result.issue = "待校准 · 已缩短无声句尾"
            }
            return result
        }
    }

    private static func writeWave(_ source: AVAudioFile, range: Span, url: URL) throws -> [Span] {
        let inputFormat = source.processingFormat
        let from = AVAudioFramePosition((range.start * inputFormat.sampleRate).rounded())
        let to = min(source.length, AVAudioFramePosition((range.end * inputFormat.sampleRate).rounded()))
        guard to > from,
              let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(to - from)),
              let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: inputFormat, to: targetFormat),
              let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: AVAudioFrameCount(ceil(range.duration * 16_000)) + 128)
        else { throw AlignmentError.noAudio }
        source.framePosition = from
        try source.read(into: input)
        var fed = false
        var error: NSError?
        converter.primeMethod = .none
        let status = converter.convert(to: output, error: &error) { _, flag in
            guard !fed else { flag.pointee = .endOfStream; return nil }
            fed = true
            flag.pointee = .haveData
            return input
        }
        guard status != .error, output.frameLength > 0 else { throw error ?? AlignmentError.noAudio as NSError }
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        let writer = try AVAudioFile(forWriting: url, settings: targetFormat.settings, commonFormat: .pcmFormatInt16, interleaved: true)
        try writer.write(from: output)
        return estimateActivity(output, base: range.start)
    }

    private static func estimateActivity(_ buffer: AVAudioPCMBuffer, base: Double) -> [Span] {
        guard let samples = buffer.int16ChannelData?[0] else { return [] }
        let block = 320
        let length = Int(buffer.frameLength)
        guard length > block else { return [] }
        var levels: [Double] = []
        for bin in 0..<(length / block) {
            var energy = 0.0
            let first = bin * block
            for index in (first + 1)..<(first + block) {
                let current = Double(samples[index])
                let preEmphasis = current - 0.94 * Double(samples[index - 1])
                energy += preEmphasis * preEmphasis
            }
            levels.append(sqrt(energy / Double(block)))
        }
        let sorted = levels.sorted()
        let floor = sorted[sorted.count / 5]
        let active = sorted[sorted.count * 9 / 10]
        guard active > max(18, floor * 3.4) else { return [] }
        let threshold = max(10, floor * 1.85, active * 0.047)
        let step = 0.02
        var regions: [Span] = []
        var first: Int?
        var last = 0
        for (index, level) in levels.enumerated() where level >= threshold {
            if let start = first, index - last > 16 {
                if last - start >= 9 { regions.append(Span(base + Double(start) * step, base + Double(last + 1) * step)) }
                first = index
            } else if first == nil { first = index }
            last = index
        }
        if let first, last - first >= 9 { regions.append(Span(base + Double(first) * step, base + Double(last + 1) * step)) }
        return regions
    }

    private struct Transcript: Decodable {
        struct Offsets: Decodable {
            var from: Double
            var to: Double
            var span: Span { Span(from / 1000, to / 1000) }
        }

        struct Token: Decodable {
            var text: String
            var offsets: Offsets?
            var p: Double
            var t_dtw: Double?
        }

        struct Segment: Decodable {
            var text: String
            var offsets: Offsets
            var tokens: [Token]?
        }

        var transcription: [Segment]
    }

    static func parseWhisper(_ data: Data) throws -> [SpeechAnchor] {
        let decoder = JSONDecoder()
        let transcript: Transcript
        let fragmented: Bool
        do {
            transcript = try decoder.decode(Transcript.self, from: data)
            fragmented = false
        } catch {
            guard String(data: data, encoding: .utf8) == nil else { throw error }
            // A Whisper token can end in the middle of a UTF-8 character. Decode the JSON without
            // losing those bytes so the adjacent observations can restore the original character.
            transcript = try decoder.decode(Transcript.self, from: preserveFragmentBytes(data))
            fragmented = true
        }
        var anchors: [SpeechAnchor] = []
        for segment in transcript.transcription {
            let segmentTime = segment.offsets.span
            let raw = segment.tokens ?? []
            let tokens = (fragmented ? reassembleTokens(raw) : raw)
                .filter { !$0.text.hasPrefix("[_") && !$0.text.hasPrefix("<|") && !$0.text.isEmpty }
            for index in tokens.indices {
                let token = tokens[index]
                let text = token.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.contains("\u{FFFD}"), !LyricAligner.tokens(text).isEmpty else { continue }
                let next = index + 1 < tokens.count ? tokens[index + 1] : nil
                let native = token.offsets?.span
                let dtw = token.t_dtw.map { $0 / 100 }.flatMap {
                    $0 >= max(0, segmentTime.start - 2.0) && $0 < segmentTime.end + 2.0 ? $0 : nil
                }
                let nextDTW = next?.t_dtw.map { $0 / 100 }.flatMap {
                    $0 >= max(0, segmentTime.start - 2.0) && $0 < segmentTime.end + 2.0 ? $0 : nil
                }
                let start = dtw ?? max(segmentTime.start, native.flatMap { $0.duration > 0.02 ? $0.start : nil } ??
                    segmentTime.start + segmentTime.duration * Double(index) / Double(tokens.count))
                let roughEnd = segmentTime.start + segmentTime.duration * Double(index + 1) / Double(tokens.count)
                let dtwEnd = nextDTW.flatMap { $0 > start ? $0 : nil }
                let endHint = dtwEnd ?? native.flatMap { $0.end > start + 0.02 ? $0.end : nil } ?? max(roughEnd, start + 0.18)
                let end = dtw == nil ? min(segmentTime.end, endHint) : endHint
                guard end > start else { continue }
                let firstLetter = (text.hasPrefix("'") || text.hasPrefix("’")) ? text.dropFirst().first : text.first
                let latinStart = firstLetter?.isASCII == true && firstLetter?.isLetter == true
                let continues = index > 0 && token.text.first?.isWhitespace == false && latinStart &&
                    tokens[index - 1].text.last?.isASCII == true && tokens[index - 1].text.last?.isLetter == true
                if continues, let last = anchors.indices.last, start - anchors[last].span.end < 0.42 {
                    anchors[last].text += text
                    anchors[last].span.end = max(anchors[last].span.end, end)
                    anchors[last].probability = min(anchors[last].probability, token.p)
                } else {
                    anchors.append(SpeechAnchor(text, Span(start, end), probability: token.p))
                }
            }
        }
        return anchors
    }

    private static func preserveFragmentBytes(_ data: Data) -> Data {
        let bytes = Array(data)
        var result = Data()
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            let width: Int
            switch byte {
            case 0...127: width = 1
            case 0xc2...0xdf: width = 2
            case 0xe0...0xef: width = 3
            case 0xf0...0xf4: width = 4
            default: width = 0
            }
            if width == 1 {
                result.append(byte)
                index += 1
            } else if width > 0, index + width <= bytes.count,
                      String(bytes: bytes[index..<(index + width)], encoding: .utf8) != nil {
                result.append(contentsOf: bytes[index..<(index + width)])
                index += width
            } else {
                result.append(contentsOf: String(format: "\\u%04x", 0xe000 + Int(byte)).utf8)
                index += 1
            }
        }
        return result
    }

    private static func reassembleTokens(_ tokens: [Transcript.Token]) -> [Transcript.Token] {
        func fragment(_ token: Transcript.Token) -> Bool {
            token.text.unicodeScalars.contains { (0xe080...0xe0ff).contains($0.value) }
        }
        func bytes(_ text: String) -> [UInt8] {
            text.unicodeScalars.flatMap { scalar -> [UInt8] in
                (0xe080...0xe0ff).contains(scalar.value) ? [UInt8(scalar.value - 0xe000)] : Array(String(scalar).utf8)
            }
        }
        var joined: [Transcript.Token] = []
        var index = 0
        while index < tokens.count {
            var token = tokens[index]
            index += 1
            if fragment(token) {
                var combined = bytes(token.text)
                var recovered = false
                for following in index..<min(tokens.count, index + 3) {
                    let next = tokens[following]
                    guard fragment(next) else { break }
                    combined += bytes(next.text)
                    guard let text = String(bytes: combined, encoding: .utf8) else { continue }
                    token.text = text
                    token.p = tokens[(index - 1)...following].map(\.p).min() ?? token.p
                    if let end = next.offsets?.to { token.offsets?.to = end }
                    index = following + 1
                    recovered = true
                    break
                }
                if !recovered { token.text = "\u{FFFD}" }
            }
            joined.append(token)
        }
        return joined
    }
}

enum LocalProcessError: LocalizedFailure {
    case timedOut

    var presentationText: LocalizedStringResource { "外部工具运行超时，请稍后重试。" }
}

final class LocalProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var running: Process?
    private var continuation: CheckedContinuation<Void, Error>?
    private var cancelled = false
    private var timedOut = false
    private static let killGrace: TimeInterval = 2

    func run(executable: URL, args: [String], standardError: FileHandle = .nullDevice,
             timeout: TimeInterval = 300) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let task = Process()
                task.executableURL = executable
                task.arguments = args
                task.standardInput = FileHandle.nullDevice
                task.standardOutput = FileHandle.nullDevice
                task.standardError = standardError
                task.terminationHandler = { [weak self] process in
                    self?.finish(status: process.terminationStatus)
                }
                lock.lock()
                guard !cancelled else {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                do {
                    try task.run()
                    running = task
                } catch {
                    self.continuation = nil
                    lock.unlock()
                    continuation.resume(throwing: error)
                    return
                }
                lock.unlock()
                if timeout > 0 {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self, weak task] in
                        guard let self, let task else { return }
                        self.lock.lock()
                        let active = self.running === task && task.isRunning
                        if active { self.timedOut = true }
                        self.lock.unlock()
                        guard active else { return }
                        task.terminate()
                        self.escalateKill(task)
                    }
                }
            }
            try Task.checkCancellation()
        } onCancel: {
            lock.lock()
            cancelled = true
            let process = running
            lock.unlock()
            guard let process, process.isRunning else { return }
            process.terminate()
            escalateKill(process)
        }
    }

    private func finish(status: Int32) {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        running = nil
        let wasCancelled = cancelled
        let timedOut = timedOut
        lock.unlock()
        guard let continuation else { return }
        if wasCancelled { continuation.resume(throwing: CancellationError()) }
        else if timedOut { continuation.resume(throwing: LocalProcessError.timedOut) }
        else if status != 0 { continuation.resume(throwing: AlignmentError.inferenceFailed) }
        else { continuation.resume() }
    }

    /// A process that ignores SIGTERM (or traps it) must not keep the task alive forever.
    private func escalateKill(_ process: Process) {
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.killGrace) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let alive = self.running === process && process.isRunning
            self.lock.unlock()
            if alive { kill(process.processIdentifier, SIGKILL) }
        }
    }
}
