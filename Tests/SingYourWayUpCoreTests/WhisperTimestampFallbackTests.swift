import AVFoundation
import CryptoKit
import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class WhisperTimestampFallbackTests: XCTestCase {
    func testOpeningRecoveryUsesTheLanguageOfTheLineInContext() {
        let kanji = Phrase(sourceIDs: [], text: "未来永遠", span: nil, source: .uncertain)
        XCTAssertEqual(LocalAnalysis.openingReviewLanguage(kanji, songLanguage: .auto, detectedLanguage: .ja), .ja)
        let korean = Phrase(sourceIDs: [], text: "한 소절씩 연습해요", span: nil, source: .uncertain)
        XCTAssertEqual(LocalAnalysis.openingReviewLanguage(korean, songLanguage: .mixed, detectedLanguage: .mixed), .ko)
        var override = kanji
        override.language = .zh
        XCTAssertEqual(LocalAnalysis.openingReviewLanguage(override, songLanguage: .auto, detectedLanguage: .ja), .zh)
    }

    func testMixedSongKanjiOnlyLineFollowsNeighbouringKana() {
        let japanese = [
            Phrase(sourceIDs: [], text: "ひとつずつ練習しよう", span: nil, source: .uncertain),
            Phrase(sourceIDs: [], text: "未来永遠", span: nil, source: .uncertain),
            Phrase(sourceIDs: [], text: "次の言葉を覚えよう", span: nil, source: .uncertain),
        ]
        XCTAssertEqual(LocalAnalysis.lineLanguage(japanese[1], songLanguage: .mixed, detectedLanguage: .mixed,
                                                 rows: japanese, index: 1), .ja)
        let chinese = [
            Phrase(sourceIDs: [], text: "清晨的微风", span: nil, source: .uncertain),
            Phrase(sourceIDs: [], text: "吹过安静街道", span: nil, source: .uncertain),
            Phrase(sourceIDs: [], text: "带来新的希望", span: nil, source: .uncertain),
        ]
        XCTAssertEqual(LocalAnalysis.lineLanguage(chinese[1], songLanguage: .mixed, detectedLanguage: .mixed,
                                                 rows: chinese, index: 1), .zh)
        // A song-level Japanese detection still wins over the ambiguous script.
        XCTAssertEqual(LocalAnalysis.lineLanguage(japanese[1], songLanguage: .auto, detectedLanguage: .ja,
                                                 rows: japanese, index: 1), .ja)
        // A foreign-script line keeps its own language in a mixed song.
        let korean = Phrase(sourceIDs: [], text: "한 소절씩 연습해요", span: nil, source: .uncertain)
        XCTAssertEqual(LocalAnalysis.lineLanguage(korean, songLanguage: .mixed, detectedLanguage: .mixed,
                                                 rows: [korean, japanese[1]], index: 0), .ko)
    }

    func testSplitLocalReviewAssignsEachLineOnce() {
        func phrase(_ text: String, _ span: Span?, _ source: BoundarySource) -> Phrase {
            Phrase(sourceIDs: [], text: text, span: span, source: source)
        }
        let mix = (0..<6).map { phrase("行\($0)", Span(Double($0) * 10, Double($0) * 10 + 5), .uncertain) }
        var vocal = mix
        vocal[4].span = Span(43, 48)  // material disagreement with the mix row
        let assigned = LocalAnalysis.splitLocalReview(mix, vocal, targets: nil)
        XCTAssertEqual(assigned.mix.union(assigned.vocal), Set(0..<6))
        XCTAssertTrue(assigned.mix.isDisjoint(with: assigned.vocal))
        XCTAssertTrue(assigned.mix.contains(2))  // periodic cross-check
        XCTAssertTrue(assigned.mix.contains(4))  // disagreement
        XCTAssertTrue(assigned.vocal.contains(0))
        // A periodic cross-check should not waste a review on a much weaker
        // match when both sources agree on the time (as in the real Japanese line).
        var weakMix = mix
        var strongerVocal = vocal
        weakMix[2].confidence = 0.0796
        strongerVocal[2].confidence = 0.3117
        weakMix[2].span = Span(79.15, 83.84)
        strongerVocal[2].span = Span(79.28, 83.98)
        let evidenceAssigned = LocalAnalysis.splitLocalReview(weakMix, strongerVocal, targets: [2])
        XCTAssertEqual(evidenceAssigned.vocal, [2])
        XCTAssertTrue(evidenceAssigned.mix.isEmpty)
        strongerVocal[2].span = Span(80.5, 84.4)
        XCTAssertEqual(LocalAnalysis.splitLocalReview(weakMix, strongerVocal, targets: [2]).mix, [2])
        let restricted = LocalAnalysis.splitLocalReview(mix, vocal, targets: [1])
        XCTAssertEqual(restricted.mix.union(restricted.vocal), [1])
        XCTAssertTrue(LocalAnalysis.splitLocalReview(mix, vocal, targets: []).mix.isEmpty)
        var aligned = mix
        aligned[2].source = .aligned
        var bothAligned = aligned
        bothAligned[2].source = .aligned
        vocal[2].source = .aligned
        XCTAssertFalse(LocalAnalysis.splitLocalReview(bothAligned, vocal, targets: nil).mix.contains(2))
    }

    func testPerRunEvidenceMemosReuseDecodedWindows() {
        let memo = LocalAnalysis.WindowEvidenceCache()
        let key = LocalAnalysis.WindowEvidenceCache.Key(path: "/fixture.wav", start: 3, end: 14)
        XCTAssertNil(memo.entry(for: key))
        memo.store(.init(digest: "digest", activity: [Span(4, 6)]), for: key)
        XCTAssertEqual(memo.entry(for: key)?.digest, "digest")
        XCTAssertEqual(memo.entry(for: key)?.activity, [Span(4, 6)])
        XCTAssertNil(memo.entry(for: LocalAnalysis.WindowEvidenceCache.Key(path: "/fixture.wav", start: 3, end: 15)))
    }

    func testOpeningRecoveryDoesNotDecodeOutsideScopedReviewWithoutCachedEvidence() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appending(path: "empty.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        _ = try AVAudioFile(forWriting: audio, settings: format.settings)
        let lyrics = try LyricImport.parse(Data("[00:04.00]ひとつずつ練習しよう\n[00:18.00]次の言葉を覚えよう".utf8), filename: "fixture.lrc")
        var song = Song(id: "scope", audioURL: audio, duration: 30)
        song.lyrics = lyrics
        song.detectedLanguage = .ja
        song.phrases = LyricImport.phrases(from: lyrics, duration: song.duration)
        XCTAssertEqual(song.phrases.count, 2)
        song.phrases[0].source = .uncertain
        song.phrases[0].span = Span(9, 15)
        song.phrases[1].source = .aligned
        let tools = WhisperTools(helper: root.appending(path: "missing-helper"), model: root.appending(path: "missing-model"))
        let result = try await LocalAnalysis.recoverTimedOpenings(song.phrases, song: song, tools: tools,
                                                                  temporary: root, reviewing: [song.phrases[1].id])
        XCTAssertEqual(result, song.phrases)
        // Even a requested line cannot use the two-endpoint matcher when it
        // is shorter than six tokens. It must not invoke the missing helper.
        song.phrases[0].text = "はい"
        let short = try await LocalAnalysis.recoverTimedOpenings(song.phrases, song: song, tools: tools,
                                                                 temporary: root, reviewing: [song.phrases[0].id])
        XCTAssertEqual(short, song.phrases)
    }

    func testLongQuietTailIsConservativelyShortenedForReview() throws {
        let row = Phrase(sourceIDs: [], text: "Sing this line", span: Span(4.5, 8.45), source: .aligned)
        let regions = [Span(4.48, 6.25)]
        let updated = try XCTUnwrap(LocalAnalysis.refineBoundaries([row], activity: regions, duration: 12).first)
        XCTAssertEqual(try XCTUnwrap(updated.span).end, 6.28, accuracy: 0.001)
        XCTAssertEqual(updated.source, .uncertain)
        XCTAssertEqual(updated.issue, "待校准 · 已缩短无声句尾")

        var manual = row
        manual.source = .manual
        XCTAssertEqual(LocalAnalysis.refineBoundaries([manual], activity: regions, duration: 12), [manual])
        XCTAssertEqual(LocalAnalysis.refineBoundaries([row], activity: regions + [Span(7, 7.3)], duration: 12), [row])
        XCTAssertEqual(LocalAnalysis.refineBoundaries([row], activity: [Span(5, 6.25)], duration: 12), [row])
    }

    func testSilentOpeningSnapsToTheVocalRegionThatCarriesTheLine() throws {
        let row = Phrase(sourceIDs: [], text: "바람을 따라 노래 불러요", span: Span(6.8, 11.98), source: .aligned)
        let regions = [Span(1.10, 3.06), Span(4.14, 6.02), Span(10.00, 11.68), Span(12.76, 14.44)]
        let updated = try XCTUnwrap(LocalAnalysis.refineBoundaries([row], activity: regions, duration: 16).first)
        XCTAssertEqual(try XCTUnwrap(updated.span).start, 9.98, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(updated.span).end, 11.71, accuracy: 0.001)
        XCTAssertEqual(updated.source, .aligned)

        // Activity inside the discarded prefix means the opening may be real.
        let blocked = regions + [Span(7.5, 8.2)]
        XCTAssertEqual(LocalAnalysis.refineBoundaries([row], activity: blocked, duration: 16), [row])
    }

    func testPhraseEndingInNextLinesVoiceIsTrimmedToItsOwnRegion() throws {
        let first = Phrase(sourceIDs: [], text: "하늘 위에 작은 별이 빛나요", span: Span(1.18, 6.0), source: .aligned)
        let second = Phrase(sourceIDs: [], text: "A silver lantern lights the shore", span: Span(4.24, 6.0), source: .aligned)
        let regions = [Span(1.10, 3.06), Span(4.14, 6.02)]
        let updated = LocalAnalysis.refineBoundaries([first, second], activity: regions, duration: 16)
        XCTAssertEqual(try XCTUnwrap(updated[0].span).start, 1.08, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(updated[0].span).end, 3.09, accuracy: 0.01)
        XCTAssertEqual(updated[0].source, .uncertain)
        XCTAssertEqual(updated[0].issue, "待校准 · 已缩短无声句尾")
        XCTAssertEqual(try XCTUnwrap(updated[1].span).end, 6.05, accuracy: 0.01)
        XCTAssertEqual(updated[1].source, .aligned)
    }

    func testReviewWindowClipsDistantNeighborLinesAndSilence() {
        let base = Span(2.96, 10.75)
        let regions = [Span(4.46, 6.34), Span(10.32, 12.14)]
        let narrowed = LocalAnalysis.reviewWindow(base, within: regions)
        XCTAssertEqual(narrowed.start, 3.96, accuracy: 0.001)
        XCTAssertEqual(narrowed.end, 6.84, accuracy: 0.001)
        XCTAssertEqual(LocalAnalysis.reviewWindow(base, within: []), base)
    }

    func testMandarinReviewProbeKeepsDetailedDecodeForMatchingLyrics() throws {
        let row = Phrase(sourceIDs: [], text: "一二三四五六七八", span: Span(2, 6), source: .uncertain)
        let matching = [SpeechAnchor("一二三四五六七八", Span(2, 6), probability: 0.92)]
        let unrelated = [SpeechAnchor("風起雲湧日月星辰", Span(2, 6), probability: 0.92)]
        XCTAssertTrue(try LocalAnalysis.needsDetailedMandarinReview(row, anchors: matching, duration: 12,
                                                                 opening: Span(1.5, 2.5), ending: Span(5.5, 6.5)))
        XCTAssertFalse(try LocalAnalysis.needsDetailedMandarinReview(row, anchors: unrelated, duration: 12,
                                                                  opening: Span(1.5, 2.5), ending: Span(5.5, 6.5)))
    }

    func testScopedReviewKeepsExistingTimingWhenWeakerEvidenceCutsAnEdge() {
        let saved = Phrase(sourceIDs: [], text: "Keep the last word", span: Span(1, 5), source: .uncertain,
                           issue: LocalAnalysis.recoveredEndingIssue)
        var song = Song(id: "saved", audioURL: URL(fileURLWithPath: "/saved.wav"), duration: 9)
        song.phrases = [saved]
        var shorter = saved
        shorter.span = Span(1, 4.7)
        shorter.issue = "待校准 · 低置信度"
        let ids: Set<UUID> = [saved.id]
        XCTAssertEqual(LocalAnalysis.preservingUnverifiedReviewTiming([shorter], song: song, targets: ids), [saved])
        shorter.source = .aligned
        shorter.issue = nil
        XCTAssertEqual(LocalAnalysis.preservingUnverifiedReviewTiming([shorter], song: song, targets: ids), [shorter])
    }

    func testKnownTimestampAssertionDropsDTWForOnlyThatWindow() async throws {
        let options = ["-l", "en", "-dtw", "small", "-nfa", "-t", "4"]
        let recovery = ["-l", "en", "-nfa", "-t", "4"]
        var attempts: [[String]] = []
        let result = try await LocalAnalysis.whisperWindow(options) { arguments in
            attempts.append(arguments)
            if arguments == options { throw LocalAnalysis.WhisperWindowError.dtwWindowTooShort }
            return [SpeechAnchor("sing", Span(0.3, 0.6), probability: 0.9)]
        }
        XCTAssertEqual(attempts, [options, recovery])
        XCTAssertTrue(result.estimated)
        XCTAssertEqual(result.anchors.first?.text, "sing")
    }

    func testOtherEngineFailureStillRetriesCPUWithFullTiming() async throws {
        let options = ["-l", "ja", "-dtw", "small", "-nfa"]
        var attempts: [[String]] = []
        let result = try await LocalAnalysis.whisperWindow(options) { arguments in
            attempts.append(arguments)
            if arguments == options { throw AlignmentError.inferenceFailed }
            return []
        }
        XCTAssertEqual(attempts, [options, options + ["-ng"]])
        XCTAssertFalse(result.estimated)
    }

    func testEstimatedTimingKeepsConfirmedAndManualBoundaries() throws {
        let trusted = Phrase(sourceIDs: [], text: "Opening", span: Span(1, 3), source: .aligned)
        let manual = Phrase(sourceIDs: [], text: "Middle", span: Span(4, 5), source: .manual)
        let pending = Phrase(sourceIDs: [], text: "Bridge", span: Span(7, 8), source: .uncertain)
        let untimed = Phrase(sourceIDs: [], text: "Final words", span: nil, source: .uncertain)
        var track = Song(id: "fixture", audioURL: URL(fileURLWithPath: "/fixture.wav"), duration: 25)
        track.phrases = [trusted, manual, pending, untimed]
        var candidates = track.phrases
        candidates[0].span = Span(1.5, 3.1)
        candidates[1].span = Span(4.1, 5.2)
        candidates[2].span = Span(6.5, 7.5)
        candidates[2].source = .aligned
        candidates[3].span = Span(18, 20)
        candidates[3].source = .aligned
        let input = AlignmentRecord(backend: "test", phrases: candidates)
        let result = try LocalAnalysis.markingEstimatedTimestamps(input, for: track, windows: [Span(0, 10)])
        XCTAssertEqual(result.phrases[0], trusted)
        XCTAssertEqual(result.phrases[1], manual)
        XCTAssertEqual(result.phrases[2].span, pending.span)
        XCTAssertEqual(result.phrases[2].source, .uncertain)
        XCTAssertEqual(result.phrases[2].issue, LocalAnalysis.estimatedTimestampIssue)
        XCTAssertEqual(result.phrases[3], candidates[3])
    }

    func testApproximateWindowAloneCannotEstablishReliableLyrics() {
        let input = AlignmentRecord(backend: "test", phrases: [
            Phrase(sourceIDs: [], text: "First", span: Span(1, 3), source: .aligned)
        ])
        let track = Song(id: "fixture", audioURL: URL(fileURLWithPath: "/fixture.wav"), duration: 25)
        XCTAssertThrowsError(try LocalAnalysis.markingEstimatedTimestamps(input, for: track, windows: [Span(0, 10)])) {
            XCTAssertEqual($0 as? AlignmentError, .noLyricMatch)
        }
    }

    @MainActor
    func testOptionalReadOnlyReplayOfKnownFailures() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let profile = environment["SINGYOURWAYUP_QA_FAILURE_PROFILE"],
              let titles = environment["SINGYOURWAYUP_QA_FAILURE_TITLES"] else {
            throw XCTSkip("Use the local read-only replay settings to exercise the real recordings.")
        }
        let url = URL(fileURLWithPath: profile, isDirectory: true)
        let library = try Library.load(from: url.appending(path: "Library.json"))
        var tools = WhisperTools.discover(in: url)
        tools.recognitionCacheDirectory = environment["SINGYOURWAYUP_QA_REPLAY_CACHE"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        let review = environment["SINGYOURWAYUP_QA_REVIEW"]
        let reportFolder = environment["SINGYOURWAYUP_QA_REPLAY_OUTPUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let appliedFolder = environment["SINGYOURWAYUP_QA_REPLAY_APPLIED_OUTPUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let savedFolder = environment["SINGYOURWAYUP_QA_REPLAY_INPUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let expectedFolder = environment["SINGYOURWAYUP_QA_REPLAY_EXPECTED"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        for title in titles.split(separator: "|") {
            let song = try XCTUnwrap(library.songs.first { $0.title.localizedStandardContains(String(title)) })
            let targets = PracticeModel.reviewIDs(song)
            let started = ContinuousClock.now
            do {
                let record: AlignmentRecord
                if let savedFolder {
                    let data = try Data(contentsOf: savedFolder.appending(path: song.id + ".json"))
                    record = AlignmentRecord(backend: "saved replay", phrases: try JSONDecoder().decode([Phrase].self, from: data))
                } else {
                    record = try await LocalAnalysis.run(song: song, tools: tools, reviewing: review == "targeted" ? targets : nil) { stage, fraction in
                        if environment["SINGYOURWAYUP_QA_REPLAY_TIMINGS"] != nil, fraction == 0.02 || fraction == 0.98 {
                            print("REPLAY STAGE", started.duration(to: .now), String(localized: stage))
                        }
                    }
                }
                let approximate = record.phrases.count { $0.issue == LocalAnalysis.estimatedTimestampIssue }
                let credible = record.phrases.count { $0.source == .aligned || $0.source == .manual }
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                let rows = review == nil ? record.phrases : PracticeModel.applyingAlignment(record, to: song, ids: targets).phrases
                let output = try encoder.encode(rows)
                let timingDigest = SHA256.hash(data: output)
                if let expectedFolder {
                    let expected = try Data(contentsOf: expectedFolder.appending(path: song.id + ".json"))
                    XCTAssertEqual(timingDigest, SHA256.hash(data: expected), "Calibration replay differs from its expected result: \(song.title)")
                }
                if let reportFolder {
                    try output.write(to: reportFolder.appending(path: song.id + ".json"), options: .atomic)
                }
                if let appliedFolder {
                    let applied = PracticeModel.applyingAlignment(record, to: song, ids: review == "targeted" ? targets : nil)
                    try encoder.encode(applied.phrases).write(to: appliedFolder.appending(path: song.id + ".json"), options: .atomic)
                }
                print("REPLAY", song.title, started.duration(to: .now), "timed", record.phrases.count { $0.span != nil },
                      "confirmed", credible, "timestamp review", approximate, timingDigest)
                XCTAssertGreaterThan(credible, 0)
            } catch AlignmentError.noLyricMatch {
                print("REPLAY", song.title, started.duration(to: .now), "no reliable lyrics")
            }
        }
    }
}
