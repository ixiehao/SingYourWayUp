import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class AlignmentSafetyTests: XCTestCase {
    func testRecognitionCacheRequiresSameAudioEngineAndOptions() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = WhisperRecognitionCache(directory: directory, helperDigest: "helper", modelDigest: "model")
        let options = ["-l", "ja", "-dtw", "small"]
        let anchor = SpeechAnchor("夜空", Span(1.125, 2.875), probability: 0.85)
        await cache.save([anchor], audioDigest: "audio", options: options)

        let reused = await cache.load(audioDigest: "audio", options: options)
        XCTAssertEqual(reused?.first?.text, anchor.text)
        XCTAssertEqual(reused?.first?.span, anchor.span)
        XCTAssertEqual(reused?.first?.probability, anchor.probability)

        let changedAudio = await cache.load(audioDigest: "different recording", options: options)
        let changedOptions = await cache.load(audioDigest: "audio", options: options + ["-ng"])
        let otherHelper = WhisperRecognitionCache(directory: directory, helperDigest: "other", modelDigest: "model")
        let otherModel = WhisperRecognitionCache(directory: directory, helperDigest: "helper", modelDigest: "other")
        let changedHelper = await otherHelper.load(audioDigest: "audio", options: options)
        let changedModel = await otherModel.load(audioDigest: "audio", options: options)
        XCTAssertNil(changedAudio)
        XCTAssertNil(changedOptions)
        XCTAssertNil(changedHelper)
        XCTAssertNil(changedModel)

        let bucket = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let old = bucket.appending(path: "old.json")
        try Data(repeating: 0, count: 512 * 1024).write(to: old)
        await cache.save([anchor], audioDigest: "audio", options: options)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        let savedAfterEviction = await cache.load(audioDigest: "audio", options: options)
        XCTAssertEqual(savedAfterEviction?.first?.span, anchor.span)
    }

    func testBridgedOpeningKeepsTheContinuousRendition() throws {
        let row = Phrase(sourceIDs: [], text: "바람을 따라 노래 불러요", span: nil, source: .uncertain)
        // A syllable is first heard with an unrelated earlier phrase. The line
        // itself follows after a gap, and its real first syllable is still
        // right in front of that continuous run.
        let recovered = try LyricAligner.align(phrases: [row], anchors: [
            SpeechAnchor("바", Span(2.0, 2.4), probability: 0.90),
            SpeechAnchor("바", Span(5.88, 6.10), probability: 0.95),
            SpeechAnchor("람을 따라 노래 불러요", Span(6.10, 9.90), probability: 0.95)
        ], duration: 12)
        XCTAssertEqual(recovered[0].span?.start ?? -1, 5.88, accuracy: 0.06)
        XCTAssertEqual(recovered[0].span?.end ?? -1, 9.90, accuracy: 0.06)
        XCTAssertEqual(recovered[0].source, .aligned)

        // Without a rendition in front of the continuous run the line keeps the
        // later onset and asks for review instead of reaching back 3.6 s.
        let bridged = try LyricAligner.align(phrases: [row], anchors: [
            SpeechAnchor("바", Span(2.0, 2.4), probability: 0.90),
            SpeechAnchor("람을 따라 노래 불러요", Span(6.0, 9.9), probability: 0.95)
        ], duration: 12)
        XCTAssertEqual(bridged[0].span?.start ?? -1, 6.0, accuracy: 0.05)
        XCTAssertEqual(bridged[0].span?.end ?? -1, 9.9, accuracy: 0.05)
        XCTAssertEqual(bridged[0].source, .uncertain)

        // A normal short gap inside the line is kept, including its onset.
        let continuous = try LyricAligner.align(phrases: [row], anchors: [
            SpeechAnchor("바", Span(2.0, 2.4), probability: 0.90),
            SpeechAnchor("람을 따라 노래 불러요", Span(2.6, 6.5), probability: 0.95)
        ], duration: 12)
        XCTAssertEqual(continuous[0].span?.start ?? -1, 2.0, accuracy: 0.05)
    }

    func testOmittedFirstWordHeardAsNearHomophoneKeepsLineOpening() throws {
        let row = Phrase(sourceIDs: [], text: "A silver lantern lights the shore", span: nil, source: .uncertain)
        let anchors = [
            SpeechAnchor("The", Span(4.24, 4.54), probability: 0.24),
            SpeechAnchor("silver", Span(4.54, 4.86), probability: 0.38),
            SpeechAnchor("lantern", Span(4.86, 5.40), probability: 0.94),
            SpeechAnchor("lights", Span(5.40, 5.62), probability: 0.96),
            SpeechAnchor("the", Span(5.62, 5.90), probability: 0.99),
            SpeechAnchor("shore", Span(5.90, 6.02), probability: 0.97)
        ]
        // "A" is heard as "The"; the rest of the line is intact. The unused
        // token in front of the run still supplies the opening time.
        let recovered = try LyricAligner.align(phrases: [row], anchors: anchors, duration: 12)
        XCTAssertEqual(recovered[0].span?.start ?? -1, 4.24, accuracy: 0.02)
        XCTAssertEqual(recovered[0].span?.end ?? -1, 6.02, accuracy: 0.02)
        XCTAssertEqual(recovered[0].source, .aligned)
        XCTAssertGreaterThanOrEqual(recovered[0].confidence ?? 0, 0.72)

        // A stray token seconds earlier is not part of the opening.
        let stray = try LyricAligner.align(phrases: [row], anchors: [
            SpeechAnchor("The", Span(1.0, 1.2), probability: 0.90)
        ] + Array(anchors.dropFirst()), duration: 12)
        XCTAssertEqual(stray[0].span?.start ?? -1, 4.54, accuracy: 0.02)
        XCTAssertEqual(stray[0].source, .uncertain)
    }

    func testTonelessMandarinHomophonesConfirmTheLine() throws {
        let row = Phrase(sourceIDs: [], text: "雨滴滴落屋檐", span: nil, source: .uncertain)
        // The recognizer writes "低" for "滴" and "盐" for "檐".
        let anchors = [
            SpeechAnchor("雨", Span(5.0, 5.4)),
            SpeechAnchor("低", Span(5.4, 5.9)),
            SpeechAnchor("落", Span(5.9, 6.2)),
            SpeechAnchor("屋", Span(6.2, 6.7)),
            SpeechAnchor("盐", Span(6.7, 7.2))
        ]
        let matched = try LyricAligner.align(phrases: [row], anchors: anchors, duration: 12, homophones: true)
        XCTAssertEqual(matched[0].source, .aligned)
        XCTAssertEqual(matched[0].span?.start ?? -1, 5.0, accuracy: 0.06)
        XCTAssertEqual(matched[0].span?.end ?? -1, 7.2, accuracy: 0.06)
        XCTAssertGreaterThanOrEqual(matched[0].confidence ?? 0, 0.72)

        // Without Mandarin homophones the same evidence stays unconfirmed.
        let exact = try LyricAligner.align(phrases: [row], anchors: anchors, duration: 12)
        XCTAssertEqual(exact[0].source, .uncertain)
    }

    func testHomophoneKeysStayScopedToMandarinCharacters() throws {
        let row = Phrase(sourceIDs: [], text: "I walk alone", span: nil, source: .uncertain)
        let anchors = [
            SpeechAnchor("I", Span(1.0, 1.3)),
            SpeechAnchor("woke", Span(1.3, 1.8)),
            SpeechAnchor("alone", Span(1.8, 2.4))
        ]
        let heard = try LyricAligner.align(phrases: [row], anchors: anchors, duration: 6, homophones: true)
        XCTAssertEqual(heard[0].source, .uncertain)
    }

    func testUntimedFourLanguageTextMatchesOriginalInOrder() throws {
        let lyrics = ["夜空に光る", "星光照亮前方", "sing another song", "별빛이 빛나요"]
        let rows = lyrics.map { Phrase(sourceIDs: [], text: $0, span: nil, source: .uncertain) }
        let anchors = [
            SpeechAnchor(lyrics[0], Span(1, 2.8)),
            SpeechAnchor(lyrics[1], Span(4, 5.9)),
            SpeechAnchor(lyrics[2], Span(8, 9.5)),
            SpeechAnchor(lyrics[3], Span(12, 14))
        ]
        let aligned = try LyricAligner.align(phrases: rows, anchors: anchors, duration: 16)
        XCTAssertEqual(aligned.map(\.id), rows.map(\.id))
        XCTAssertEqual(aligned.map(\.text), lyrics)
        XCTAssertEqual(aligned.map(\.span), anchors.map { Optional($0.span) })
        XCTAssertEqual(aligned.map(\.source), Array(repeating: .aligned, count: 4))
    }

    func testMissingEvidenceAndInvalidAnchorsCannotInventTimes() throws {
        let rows = ["한글", "missing line", "もう一度"].map {
            Phrase(sourceIDs: [], text: $0, span: nil, source: .uncertain)
        }
        let anchors = [
            SpeechAnchor("한글", Span(1, 2)),
            SpeechAnchor("missing line", Span(.nan, 4)),
            SpeechAnchor("もう一度", Span(6, 7), probability: 0.01)
        ]
        let aligned = try LyricAligner.align(phrases: rows, anchors: anchors, duration: 10)
        XCTAssertEqual(aligned[0].span, Span(1, 2))
        XCTAssertNil(aligned[1].span)
        XCTAssertNil(aligned[2].span)
        XCTAssertEqual(aligned[1].source, .uncertain)
        XCTAssertEqual(aligned[2].source, .uncertain)
    }

    func testUntimedLyricsWithoutAReliableMatchCannotBecomeACalibration() throws {
        var song = Song(id: "instrumental", audioURL: URL(fileURLWithPath: "/fixtures/Instrumental.wav"), duration: 20)
        let lyrics = try LyricImport.parse(Data("Flowers by the roadside\nSunlight touches the hillside".utf8), filename: "Unrelated.txt")
        song.phrases = LyricImport.phrases(from: lyrics, duration: song.duration)
        var proposed = song.phrases
        proposed[0].span = Span(3, 5)
        proposed[0].confidence = 0.20
        var record = AlignmentRecord(backend: "fixture", phrases: proposed)
        XCTAssertThrowsError(try LocalAnalysis.finalizeCalibration(record, for: song)) { error in
            guard case AlignmentError.noLyricMatch = error else { return XCTFail("\(error)") }
        }

        record.phrases[1].span = Span(8, 12)
        record.phrases[1].source = .aligned
        let partial = try LocalAnalysis.finalizeCalibration(record, for: song)
        XCTAssertEqual(partial.phrases[1].span, Span(8, 12))

        song.phrases[0].span = Span(3, 5)
        XCTAssertNoThrow(try LocalAnalysis.finalizeCalibration(AlignmentRecord(backend: "fixture", phrases: proposed), for: song))
    }

    func testMixedAudioDisagreementAndManualOverlapRequireReview() {
        let original = Phrase(sourceIDs: [], text: "a", span: Span(1, 2), source: .aligned)
        var conflicting = original
        conflicting.span = Span(2.2, 3.5)
        let combined = TimedLyricCalibration.combine(mix: [original], vocal: [conflicting])
        XCTAssertEqual(combined[0].source, .uncertain)
        XCTAssertNotNil(combined[0].issue)
        let manual = Phrase(sourceIDs: [], text: "fixed", span: Span(3, 5), source: .manual)
        let overlap = Phrase(sourceIDs: [], text: "next", span: Span(4, 6), source: .aligned)
        let result = TimedLyricCalibration.clipAutomaticOverlaps([manual, overlap])
        XCTAssertEqual(result[0], manual)
        XCTAssertEqual(result[1].source, .uncertain)
        XCTAssertNotNil(result[1].issue)
    }

    func testClipsKnownOverlapsAcrossAnUntimedLyricWithoutChangingManualBounds() {
        var first = Phrase(sourceIDs: [], text: "青空へ", span: Span(1, 3.40), source: .aligned)
        let withoutTiming = Phrase(sourceIDs: [], text: "ああ", span: nil, source: .uncertain, issue: "待自动对齐")
        let next = Phrase(sourceIDs: [], text: "つづく道", span: Span(3.05, 4), source: .aligned)
        let clipped = TimedLyricCalibration.clipAutomaticOverlaps([first, withoutTiming, next])
        XCTAssertEqual(clipped[0].span, Span(1, 3.05))
        XCTAssertEqual(clipped[1], withoutTiming)
        XCTAssertEqual(clipped[2], next)

        first.source = .manual
        let preserved = TimedLyricCalibration.clipAutomaticOverlaps([first, withoutTiming, next])
        XCTAssertEqual(preserved[0], first)
        XCTAssertEqual(preserved[1], withoutTiming)
        XCTAssertEqual(preserved[2].span, next.span)
        XCTAssertEqual(preserved[2].source, .uncertain)
        XCTAssertNotNil(preserved[2].issue)
    }

    func testOlderPracticeRecordDecodesWithoutNewOptionalSettings() throws {
        let old = #"{"speed":0.8,"loop":true,"repeatCount":2,"lead":0.3,"gap":1}"#
        let settings = try JSONDecoder().decode(Practice.self, from: Data(old.utf8))
        XCTAssertEqual(settings.speed, 0.8)
        XCTAssertEqual(settings.repeatCount, 2)
        XCTAssertNil(settings.tailPadding)
        XCTAssertNil(settings.gapDefaultVersion)
    }

    @MainActor
    func testFullCalibrationRestoresExistingTimingWhenAdjacentStartsCollapse() {
        let original = [
            Phrase(sourceIDs: [], text: "Previous", span: Span(166.88, 173.16), source: .estimated),
            Phrase(sourceIDs: [], text: "First", span: Span(174.25, 180.53), source: .estimated),
            Phrase(sourceIDs: [], text: "Second", span: Span(182.16, 185.72), source: .estimated),
            Phrase(sourceIDs: [], text: "Third", span: Span(189.499, 193.059), source: .estimated),
        ]
        var song = Song(id: "collapsed-starts", audioURL: URL(fileURLWithPath: "/tmp/collapsed.wav"), duration: 202)
        song.phrases = original
        let candidates = zip(original, [Span(167.26, 173.78), Span(174.77, 181.05),
                                        Span(174.90, 182.20), Span(182.20, 191.94)]).map { row, span in
            var candidate = row
            candidate.span = span
            candidate.source = .uncertain
            candidate.confidence = 0.4
            return candidate
        }
        let record = AlignmentRecord(backend: "fixture", phrases: candidates)
        let result = PracticeModel.applyingAlignment(record, to: song)

        XCTAssertEqual(result.phrases[0], candidates[0])
        XCTAssertEqual(result.phrases.dropFirst().map(\.span), original.dropFirst().map(\.span))
        XCTAssertEqual(result.analysis?.phrases.map(\.span), result.phrases.map(\.span))
        XCTAssertTrue(result.phrases.dropFirst().allSatisfy { row in
            row.source == .uncertain && row.issue == TimedLyricCalibration.retainedTimingIssue && row.confidence == nil
        })

        // A fresh Korean replay reversed the two starts by 340 ms and placed
        // the following line on the second line's earlier occurrence.
        var reversed = candidates
        reversed[1].span = Span(175.24, 182.08)
        let reversedRecord = AlignmentRecord(backend: "fixture", phrases: reversed)
        let recovered = PracticeModel.applyingAlignment(reversedRecord, to: song)
        XCTAssertEqual(recovered.phrases.dropFirst().map(\.span), original.dropFirst().map(\.span))
        XCTAssertEqual(recovered.analysis?.phrases.map(\.span), recovered.phrases.map(\.span))
    }

    func testWholeSongKeptTimingWithoutConfirmationSuggestsAVersionMismatch() {
        func row(_ source: BoundarySource, _ issue: String?) -> Phrase {
            var row = Phrase(sourceIDs: [], text: "line", span: Span(1, 2), source: source)
            row.issue = issue
            return row
        }
        let retained = { row(.uncertain, TimedLyricCalibration.retainedTimingIssue) }
        var kept = (0..<20).map { _ in retained() }
        XCTAssertTrue(TimedLyricCalibration.suggestsVersionMismatch(kept))

        // One line confirmed by the recording is enough evidence the pairing fits.
        kept[3] = row(.aligned, nil)
        XCTAssertFalse(TimedLyricCalibration.suggestsVersionMismatch(kept))

        // Lines estimated from neighbors are not "kept timing"; a bare majority is required.
        var mixed = (0..<5).map { _ in retained() }
        mixed += (0..<5).map { _ in row(.uncertain, "待校准 · 按相邻句估算") }
        XCTAssertFalse(TimedLyricCalibration.suggestsVersionMismatch(mixed))
        mixed += (0..<2).map { _ in retained() }
        XCTAssertTrue(TimedLyricCalibration.suggestsVersionMismatch(mixed))

        // Hand-calibrated rows do not hide a mismatch among the automatic lines.
        let manual = (0..<14).map { _ in row(.manual, nil) }
        let automatic = (0..<23).map { _ in retained() } + (0..<8).map { _ in row(.uncertain, "待校准 · 未找到可靠匹配") }
        XCTAssertTrue(TimedLyricCalibration.suggestsVersionMismatch(manual + automatic))
    }

    @MainActor
    func testSelectiveAlignmentFitsBetweenUnselectedNeighbors() {
        let before = Phrase(sourceIDs: [], text: "Before", span: Span(1, 3), source: .manual)
        let selected = Phrase(sourceIDs: [], text: "Selected", span: Span(3.1, 4.8), source: .estimated)
        let after = Phrase(sourceIDs: [], text: "After", span: Span(5, 6), source: .aligned)
        var song = Song(id: "selective", audioURL: URL(fileURLWithPath: "/tmp/selective.wav"), duration: 8)
        song.phrases = [before, selected, after]

        var candidate = selected
        candidate.span = Span(2.8, 5.2)
        candidate.source = .aligned
        candidate.confidence = 0.95
        let fitted = PracticeModel.applyingAlignment(AlignmentRecord(backend: "fixture", phrases: [candidate]),
                                                      to: song, ids: [selected.id]).phrases
        XCTAssertEqual(fitted[0], before)
        XCTAssertEqual(fitted[1].span, Span(3, 5))
        XCTAssertEqual(fitted[1].source, .uncertain)
        XCTAssertNil(fitted[1].confidence)
        XCTAssertEqual(fitted[2], after)

        candidate.span = Span(2, 2.5)
        let rejected = PracticeModel.applyingAlignment(AlignmentRecord(backend: "fixture", phrases: [candidate]),
                                                        to: song, ids: [selected.id]).phrases
        XCTAssertEqual(rejected[0], before)
        XCTAssertEqual(rejected[1].span, selected.span)
        XCTAssertEqual(rejected[1].source, .uncertain)
        XCTAssertEqual(rejected[2], after)

        var movedAfter = after
        movedAfter.span = Span(4.5, 4.7)
        candidate.span = Span(3.1, 5.4)
        let rejectedGroup = PracticeModel.applyingAlignment(AlignmentRecord(backend: "fixture", phrases: [candidate, movedAfter]),
                                                             to: song, ids: [selected.id, after.id]).phrases
        XCTAssertEqual(rejectedGroup.map(\.span), song.phrases.map(\.span))
        XCTAssertEqual(rejectedGroup.dropFirst().map(\.source), [.uncertain, .uncertain])
    }

    @MainActor
    func testApplyingStaleAnalysisPreservesUserChangesAndManualBounds() throws {
        guard ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_MODEL"] == "1" else {
            throw XCTSkip("Set SINGYOURWAYUP_QA_MODEL=1 in a desktop session with audio access")
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "SingYourWayUp-qa-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let priorRoot = getenv("SINGYOURWAYUP_DATA_DIR").map { String(cString: $0) }
        setenv("SINGYOURWAYUP_DATA_DIR", folder.path, 1)
        defer {
            if let priorRoot { setenv("SINGYOURWAYUP_DATA_DIR", priorRoot, 1) }
            else { unsetenv("SINGYOURWAYUP_DATA_DIR") }
        }

        var changed = Phrase(sourceIDs: [], text: "edited lyric", span: Span(1, 2), source: .aligned)
        changed.translation = "new translation"
        changed.language = .ja
        let manual = Phrase(sourceIDs: [], text: "manual lyric", span: Span(4, 5), source: .manual)
        let other = Phrase(sourceIDs: [], text: "other", span: Span(7, 8), source: .aligned)
        var song = Song(id: "qa-only", audioURL: folder.appending(path: "missing.mp3"), duration: 10)
        song.phrases = [changed, manual, other]
        song.selected = changed.id
        var library = Library()
        library.current = song.id
        library.songs = [song]
        try library.save(to: folder.appending(path: "Library.json"))
        let model = PracticeModel()

        var stale = changed
        stale.text = "old lyric"
        stale.span = Span(1.5, 2.5)
        var alteredManual = manual
        alteredManual.span = Span(4.5, 5.5)
        alteredManual.source = .aligned
        var empty = other
        empty.span = nil
        empty.source = .uncertain
        model.alignmentPreview = AlignmentRecord(backend: "test", phrases: [stale, alteredManual, empty])
        model.applyAlignment(ids: nil)
        XCTAssertEqual(model.phrases[0], changed)
        XCTAssertEqual(model.phrases[1], manual)
        XCTAssertEqual(model.phrases[2].span, other.span)
        XCTAssertEqual(model.phrases[2].source, .uncertain)
        XCTAssertNotNil(model.phrases[2].issue)

        var currentTextWithOldMetadata = changed
        currentTextWithOldMetadata.translation = "stale translation"
        currentTextWithOldMetadata.language = .en
        currentTextWithOldMetadata.span = Span(1.4, 2.4)
        model.alignmentPreview = AlignmentRecord(backend: "test", phrases: [currentTextWithOldMetadata, alteredManual])
        model.applyAlignment(ids: [changed.id])
        XCTAssertEqual(model.phrases[0].span, Span(1.4, 2.4))
        XCTAssertEqual(model.phrases[0].translation, "new translation")
        XCTAssertEqual(model.phrases[0].language, .ja)
        XCTAssertEqual(model.phrases[1], manual)
        XCTAssertEqual(model.phrases[2].span, other.span)

        model.alignmentPreview = AlignmentRecord(backend: "test", phrases: [stale])
        model.alignmentProgress = 0.5
        let ticket = model.analysisID
        model.cancelAlignment()
        XCTAssertNotEqual(model.analysisID, ticket)
        XCTAssertNil(model.alignmentPreview)
        XCTAssertNil(model.alignmentProgress)
        let reopened = try Library.load(from: folder.appending(path: "Library.json"))
        XCTAssertEqual(reopened.songs.first?.phrases, model.phrases)
    }

    func testHomophoneFallbackRecoversMandarinAuxiliaryBoundaries() throws {
        // Recognizer outputs real Mandarin homophones for every syllable.
        let lyric = "清晨的微风把树叶吹向远方去"
        let heard = "轻臣得危封靶数夜炊象元芳趣"
        let anchors = Array(heard).enumerated().map { index, character in
            SpeechAnchor(String(character), Span(10.0 + Double(index) * 0.4, 10.35 + Double(index) * 0.4))
        }
        let onsetStart = Span(9.5, 10.5)
        let onsetEnd = Span(14.2, 15.3)
        XCTAssertNil(LyricAligner.matchedOnset(lyric, anchors: anchors, startingIn: onsetStart, endingIn: onsetEnd))
        XCTAssertEqual(LyricAligner.matchedOnset(lyric, anchors: anchors, startingIn: onsetStart, endingIn: onsetEnd,
                                                  homophones: true) ?? -1, 10.0, accuracy: 0.001)

        let short = "清晨的微风把树叶吹"
        let shortAnchors = Array(heard.prefix(short.count)).enumerated().map { index, character in
            SpeechAnchor(String(character), Span(9.0 + Double(index) * 0.34, 9.30 + Double(index) * 0.34))
        }
        let current = Span(9.0, 10.2)
        XCTAssertNil(LyricAligner.matchedEnding(short, anchors: shortAnchors, current: current, before: 12.5))
        XCTAssertEqual(LyricAligner.matchedEnding(short, anchors: shortAnchors, current: current, before: 12.5,
                                                  homophones: true) ?? -1, 12.02, accuracy: 0.001)

        XCTAssertTrue(LyricAligner.supportsOnset(lyric, anchors: anchors, near: 10.0, homophones: true))
        XCTAssertEqual(LyricAligner.openingTime(lyric, anchors: anchors, in: Span(9.5, 10.5),
                                                homophones: true) ?? -1, 10.0, accuracy: 0.001)
    }

    func testHomophoneFallbackLocatesTheJoinBetweenTwoMandarinLines() throws {
        let ending = "清晨的微风把"
        let opening = "叶吹向远方去"
        let tail = "臣得危封靶".enumerated().map { index, character in
            SpeechAnchor(String(character), Span(10.0 + Double(index) * 0.3, 10.3 + Double(index) * 0.3))
        }
        let head = "夜炊象元芳".enumerated().map { index, character in
            SpeechAnchor(String(character), Span(11.55 + Double(index) * 0.3, 11.85 + Double(index) * 0.3))
        }
        let anchors = tail + head
        let window = Span(9.8, 12.0)
        XCTAssertNil(LyricAligner.matchedJoin(ending: ending, opening: opening, anchors: anchors, near: window))
        let join = try XCTUnwrap(LyricAligner.matchedJoin(ending: ending, opening: opening, anchors: anchors,
                                                          near: window, homophones: true))
        XCTAssertEqual(join.onset, 11.55, accuracy: 0.001)
        XCTAssertEqual(join.tail.end, 11.5, accuracy: 0.001)
    }
}
