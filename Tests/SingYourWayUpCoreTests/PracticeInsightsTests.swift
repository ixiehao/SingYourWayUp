import AVFoundation
import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class PracticeInsightsTests: XCTestCase {
    // MARK: - P0-1 wait room

    func testRepeatGapForPlayedUsesActualPlaybackWindow() {
        var settings = Practice()
        let lyric = Span(1, 3)
        let played = Span(0.15, 3.0)
        settings.waitForFullPhrase = true
        settings.gap = 0.25

        settings.speed = 1
        XCTAssertEqual(settings.repeatGap(forPlayed: played, lyric: lyric), 2.85, accuracy: 0.0001)
        settings.speed = 0.5
        let half = settings.repeatGap(forPlayed: played, lyric: lyric)
        XCTAssertEqual(half, 5.7, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(half, played.duration / settings.speed)
        XCTAssertGreaterThanOrEqual(half, lyric.duration)
        settings.speed = 1.25
        XCTAssertEqual(settings.repeatGap(forPlayed: played, lyric: lyric), 2.28, accuracy: 0.0001)
        // A fast, short playback window never shrinks the wait below the lyric length.
        XCTAssertEqual(settings.repeatGap(forPlayed: Span(0, 1), lyric: lyric), 2, accuracy: 0.0001)

        settings.waitForFullPhrase = false
        XCTAssertEqual(settings.repeatGap(forPlayed: played, lyric: lyric), 0.25, accuracy: 0.0001)
        settings.waitForFullPhrase = nil
        XCTAssertEqual(settings.repeatGap(forPlayed: played, lyric: lyric), 0.25, accuracy: 0.0001)
    }

    func testTurnStageMovesFromInhaleToSingToRelease() {
        let settings = Practice()
        let began = Date(timeIntervalSince1970: 100)
        let waitUntil = began.addingTimeInterval(10)
        XCTAssertEqual(settings.turnStage(at: began.addingTimeInterval(0.5), began: began, waitUntil: waitUntil), .inhale)
        XCTAssertEqual(settings.turnStage(at: began.addingTimeInterval(3.4), began: began, waitUntil: waitUntil), .inhale)
        XCTAssertEqual(settings.turnStage(at: began.addingTimeInterval(3.6), began: began, waitUntil: waitUntil), .sing)
        XCTAssertEqual(settings.turnStage(at: began.addingTimeInterval(7.9), began: began, waitUntil: waitUntil), .sing)
        XCTAssertEqual(settings.turnStage(at: began.addingTimeInterval(8.1), began: began, waitUntil: waitUntil), .release)
        XCTAssertEqual(settings.turnStage(at: waitUntil, began: began, waitUntil: waitUntil), .release)
        XCTAssertEqual(settings.turnStage(at: began, began: began, waitUntil: began.addingTimeInterval(0.02)), .sing)
        // A fixed gap is not a staged breathing turn.
        var fixed = Practice()
        fixed.speed = 1
        fixed.gap = 2
        XCTAssertEqual(fixed.repeatGap(forPlayed: Span(0, 4), lyric: Span(0, 4)), 2)
    }

    // MARK: - P0-2 / P0-3 pitch reference

    func testPracticeTransposeIsOptionalAndClamped() throws {
        var settings = Practice()
        XCTAssertNil(settings.transpose)
        XCTAssertEqual(settings.effectiveTranspose, 0)
        let saved = try JSONEncoder().encode(settings)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("transpose"))
        var lowered = settings
        lowered.transpose = -2
        let restored = try JSONDecoder().decode(Practice.self, from: JSONEncoder().encode(lowered))
        XCTAssertEqual(restored.transpose, -2)
        XCTAssertEqual(restored.effectiveTranspose, -2)
        lowered.transpose = -30
        XCTAssertEqual(lowered.effectiveTranspose, -12)
        lowered.transpose = 30
        XCTAssertEqual(lowered.effectiveTranspose, 12)
    }

    func testPitchAnalysisShiftsReferenceWithTranspose() throws {
        let reference = (0..<30).map { index in
            PitchPoint(time: Double(index) * 0.05, frequency: 440, confidence: 0.99)
        }
        let lowered = reference.map {
            PitchPoint(time: $0.time, frequency: 440 * pow(2, -2.0 / 12), confidence: 0.99)
        }
        let plain = try XCTUnwrap(PitchFeedback.compare(reference: reference, measured: lowered))
        XCTAssertEqual(plain, -200, accuracy: 1)
        let transposed = try XCTUnwrap(PitchFeedback.compare(reference: reference, measured: lowered, transpose: -2))
        XCTAssertEqual(transposed, 0, accuracy: 1)
        let assessment = try XCTUnwrap(PitchFeedback.analyze(reference: reference, measured: lowered, transpose: -2))
        XCTAssertEqual(assessment.direction, .matched)
    }

    func testPitchAnalysisRejectsSparseShortOrUnconfidentInputs() {
        let reference = (0..<40).map { index in
            PitchPoint(time: Double(index) * 0.025, frequency: 440, confidence: 0.99)
        }
        // Fewer than five reference points.
        let fewReference = Array(reference.prefix(4))
        let steady = (0..<12).map { PitchPoint(time: Double($0) * 0.05, frequency: 440, confidence: 0.99) }
        XCTAssertNil(PitchFeedback.analyze(reference: fewReference, measured: steady))
        // Fewer than ten matched frames.
        let nine = (0..<9).map { PitchPoint(time: Double($0) * 0.05, frequency: 440, confidence: 0.99) }
        XCTAssertNil(PitchFeedback.analyze(reference: reference, measured: nine))
        // Ten frames squeezed into a span shorter than 0.40 s.
        let cramped = (0..<10).map { PitchPoint(time: Double($0) * 0.02, frequency: 440, confidence: 0.99) }
        XCTAssertNil(PitchFeedback.analyze(reference: reference, measured: cramped))
        // Low-confidence frames do not count as matches.
        let unsure = steady.map { PitchPoint(time: $0.time, frequency: 440, confidence: 0.5) }
        XCTAssertNil(PitchFeedback.analyze(reference: reference, measured: unsure))
        // Ten frames across 0.45 s are accepted.
        XCTAssertNotNil(PitchFeedback.analyze(reference: reference, measured: steady))
    }

    func testPitchAnalysisSplitsLongMatchesIntoAtMostThreeSegments() throws {
        let reference = (0..<60).map { index in
            PitchPoint(time: Double(index) * 0.025, frequency: 440, confidence: 0.99)
        }
        let measured = reference.map { point -> PitchPoint in
            let cents: Double = point.time < 0.72 ? -80 : 80
            return PitchPoint(time: point.time, frequency: 440 * pow(2, cents / 1200), confidence: 0.99)
        }
        let long = try XCTUnwrap(PitchFeedback.analyze(reference: reference, measured: measured))
        XCTAssertLessThanOrEqual(long.segments.count, 3)
        XCTAssertTrue(long.segments.contains { $0.direction == .low })
        XCTAssertTrue(long.segments.contains { $0.direction == .high })

        // Five disconnected clusters are merged down to at most three segments.
        var scattered: [PitchPoint] = []
        for cluster in 0..<5 {
            let base = Double(cluster) * 0.30
            let cents: Double = cluster % 2 == 0 ? -80 : 80
            for offset in 0..<2 {
                let time = base + Double(offset) * 0.05
                scattered.append(PitchPoint(time: time, frequency: 440 * pow(2, cents / 1200), confidence: 0.99))
            }
        }
        let grouped = try XCTUnwrap(PitchFeedback.analyze(reference: reference, measured: scattered))
        XCTAssertLessThanOrEqual(grouped.segments.count, 3)
        XCTAssertGreaterThanOrEqual(grouped.segments.count, 1)
    }

    // MARK: - P1-1 breath cues

    func testBreathCueNeedsAgreeingEvidence() throws {
        let span = Span(0, 4)
        XCTAssertEqual(BreathCueAnalyzer.cues(in: span, evidence: BreathCueEvidence()), [])
        // A word gap alone scores 1 and is not shown.
        XCTAssertEqual(BreathCueAnalyzer.cues(in: span, evidence: BreathCueEvidence(wordTimes: [1.85, 2.15])), [])
        // Too short to look for an in-phrase breath.
        XCTAssertEqual(BreathCueAnalyzer.cues(in: Span(0, 1.0),
                                               evidence: BreathCueEvidence(wordTimes: [0.3, 0.75])), [])

        var levels = [Float](repeating: 0.02, count: 401)
        for index in 192..<210 { levels[index] = 0.001 }
        // The quiet vocal band alone is strong enough evidence.
        let fromLevels = BreathCueAnalyzer.cues(in: span, evidence: BreathCueEvidence(wordTimes: [], vocalLevels: levels))
        XCTAssertEqual(fromLevels.count, 1)
        XCTAssertEqual(try XCTUnwrap(fromLevels.first), 2.01, accuracy: 0.08)

        // The word gap plus the quiet band merge into one cue near the same spot.
        let merged = BreathCueAnalyzer.cues(in: span, evidence: BreathCueEvidence(
            wordTimes: [1.85, 2.15], vocalLevels: levels))
        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(try XCTUnwrap(merged.first), 2.0, accuracy: 0.08)

        // A gap right at the phrase edge is ignored.
        let edge = BreathCueAnalyzer.cues(in: span, evidence: BreathCueEvidence(
            wordTimes: [0.05, 0.35], vocalLevels: nil,
            pitchPoints: (0..<10).map { PitchPoint(time: Double($0) * 0.05 + 0.5, frequency: 220, confidence: 0.9) }))
        XCTAssertEqual(edge, [])
    }

    // MARK: - P1-2 vocal range

    func testVocalRangeRequiresCoverageAndSuggestsTranspose() throws {
        let span = Span(0, 4)
        let frequencies = [Double](repeating: 220, count: 3) + [Double](repeating: 330, count: 3)
            + [Double](repeating: 440, count: 24)
        let enough = frequencies.enumerated().map { index, frequency in
            PitchPoint(time: Double(index) * 0.1, frequency: frequency, confidence: 0.99)
        }
        let range = try XCTUnwrap(VocalRangeAnalyzer.summarize(points: enough, span: span))
        XCTAssertEqual(range.lowNote, "A3")
        XCTAssertEqual(range.highNote, "A4")
        XCTAssertEqual(range.spanSemitones, 12)
        XCTAssertEqual(range.frameCount, 30)
        // Less than 40% of the phrase length has reference frames.
        XCTAssertNil(VocalRangeAnalyzer.summarize(points: Array(enough.prefix(29)), span: span))
        XCTAssertEqual(VocalRangeAnalyzer.noteName(forFrequency: 440), "A4")
        XCTAssertEqual(VocalRangeAnalyzer.noteName(forFrequency: 261.63), "C4")
        XCTAssertEqual(VocalRangeAnalyzer.noteName(forFrequency: 0), "—")

        XCTAssertNil(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: nil))
        XCTAssertNil(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: 440))
        XCTAssertNil(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: 523.25))
        let threeDown = 440 * pow(2, -3.0 / 12)
        XCTAssertEqual(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: threeDown), -3)
        let wayLow = 440 * pow(2, -9.0 / 12)
        XCTAssertEqual(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: wayLow), -4)
        XCTAssertEqual(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: wayLow, maxDrop: 6), -6)
        XCTAssertNil(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: wayLow, maxDrop: 0))
    }

    // MARK: - P1-3 guide tone

    func testGuideToneSynthesizerFollowsTransposeAndSlowRate() throws {
        let span = Span(0, 1)
        let reference = (0..<21).map { index in
            PitchPoint(time: Double(index) * 0.05, frequency: 440, confidence: 0.99)
        }
        let plain = GuideToneSynthesizer.samples(reference: reference, span: span, transpose: 0, sampleRate: 44_100)
        XCTAssertEqual(plain.count, Int((1.0 / 0.75 * 44_100).rounded()))
        XCTAssertEqual(plain.first, 0)
        XCTAssertEqual(plain.last, 0)
        let peak = Double(plain.map { abs($0) }.max() ?? 0)
        XCTAssertLessThanOrEqual(peak, GuideToneSynthesizer.amplitude + 0.001)
        XCTAssertGreaterThan(peak, GuideToneSynthesizer.amplitude * 0.9)
        let octaveDown = GuideToneSynthesizer.samples(reference: reference, span: span, transpose: -12, sampleRate: 44_100)
        XCTAssertEqual(octaveDown.count, plain.count)

        func crossings(_ samples: [Float]) -> Int {
            samples.indices.dropFirst().count { (samples[$0 - 1] < 0) != (samples[$0] < 0) }
        }
        XCTAssertEqual(Double(crossings(plain)), 2 * 440 / 0.75, accuracy: 6)
        XCTAssertEqual(Double(crossings(octaveDown)), 2 * 220 / 0.75, accuracy: 6)
        XCTAssertTrue(GuideToneSynthesizer.samples(reference: Array(reference.prefix(4)), span: span).isEmpty)
        XCTAssertTrue(GuideToneSynthesizer.samples(reference: reference, span: Span(0, 0.05)).isEmpty)
    }

    // MARK: - P0-4 / P2 pure values

    func testLoopTrackerSuggestsBreakAtThresholdsAndResetsOnPhraseChange() {
        var tracker = PracticeLoopTracker()
        let a = UUID()
        let b = UUID()
        XCTAssertFalse(tracker.shouldSuggestBreak)
        for _ in 0..<(PracticeLoopTracker.loopThreshold - 1) { tracker.recordLoop(phraseID: a) }
        XCTAssertFalse(tracker.shouldSuggestBreak)
        tracker.recordLoop(phraseID: a)
        XCTAssertTrue(tracker.shouldSuggestBreak)
        tracker.recordLoop(phraseID: b)
        XCTAssertFalse(tracker.shouldSuggestBreak)
        XCTAssertEqual(tracker.loops, 1)
        XCTAssertEqual(tracker.seconds, 0)

        var timer = PracticeLoopTracker()
        for _ in 0..<90 { timer.recordPlayback(phraseID: a, seconds: 2) }
        XCTAssertEqual(timer.seconds, PracticeLoopTracker.durationThreshold, accuracy: 0.001)
        XCTAssertTrue(timer.shouldSuggestBreak)
        timer.reset()
        XCTAssertFalse(timer.shouldSuggestBreak)
        XCTAssertNil(timer.phraseID)

        var capped = PracticeLoopTracker()
        capped.recordPlayback(phraseID: a, seconds: 10)
        XCTAssertEqual(capped.seconds, 2)
        capped.recordPlayback(phraseID: nil, seconds: 1)
        capped.recordPlayback(phraseID: a, seconds: -1)
        capped.recordPlayback(phraseID: a, seconds: .nan)
        XCTAssertEqual(capped.seconds, 2)
    }

    func testTurnCoverageIsIncompleteOnlyWhenVoiceStopsEarly() {
        let partial = TurnCoverage(voicedFraction: 0.78, trailingSilence: 0.6)
        XCTAssertTrue(partial.isIncomplete)
        XCTAssertEqual(partial.percent, 78)
        XCTAssertFalse(TurnCoverage(voicedFraction: 0.78, trailingSilence: 0.2).isIncomplete)
        XCTAssertFalse(TurnCoverage(voicedFraction: 0, trailingSilence: 1).isIncomplete)
        XCTAssertFalse(TurnCoverage(voicedFraction: 1, trailingSilence: 1).isIncomplete)
        XCTAssertFalse(TurnCoverage(voicedFraction: 0.96, trailingSilence: 0.6).isIncomplete)
        XCTAssertFalse(TurnCoverage(voicedFraction: 0.5, trailingSilence: 0.34).isIncomplete)
        XCTAssertEqual(TurnCoverage(voicedFraction: 1.4, trailingSilence: -2).voicedFraction, 1)
        XCTAssertEqual(TurnCoverage(voicedFraction: 1.4, trailingSilence: -2).trailingSilence, 0)
    }

    func testPhrasePracticeRecordCountsDirectionAndDate() {
        let start = Date(timeIntervalSince1970: 100)
        var record = PhrasePracticeRecord(lastDirection: .matched, date: start)
        XCTAssertEqual(record.count, 1)
        let later = Date(timeIntervalSince1970: 200)
        record.record(cents: -40, date: later)
        XCTAssertEqual(record.count, 2)
        XCTAssertEqual(record.lastDirection, .low)
        XCTAssertEqual(record.date, later)
        record.record(cents: 26)
        XCTAssertEqual(record.lastDirection, .high)
        record.record(cents: 25)
        XCTAssertEqual(record.lastDirection, .matched)
        record.record(cents: -25)
        XCTAssertEqual(record.lastDirection, .matched)
        XCTAssertEqual(PitchDeviationDirection.classify(cents: -25.1), .low)
        XCTAssertEqual(PitchDeviationDirection.classify(cents: 25.1), .high)
        XCTAssertEqual(PitchDeviationDirection.thresholdCents, 25)
    }

    func testPracticeDayKeyAndBreathSelfCheckTargets() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        XCTAssertEqual(PracticeDay.key(for: Date(timeIntervalSince1970: 0), calendar: calendar), "1970-01-01")
        XCTAssertEqual(PracticeDay.key(for: Date(timeIntervalSince1970: 86_400 * 365), calendar: calendar), "1971-01-01")
        XCTAssertEqual(BreathSelfCheckExercise.allCases.map(\.targetSeconds), [25, 30])
        XCTAssertEqual(BreathSelfCheckExercise.hiss.targetSeconds, 25)
        XCTAssertEqual(BreathSelfCheckExercise.vowel.targetSeconds, 30)
        // The key follows the caller's calendar, not the machine time zone.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let evening = Date(timeIntervalSince1970: 20 * 3600)
        XCTAssertEqual(PracticeDay.key(for: evening, calendar: utc), "1970-01-01")
        XCTAssertEqual(PracticeDay.key(for: evening, calendar: calendar), "1970-01-02")
    }

    // MARK: - Audit hardening (0.1.47 logic review)

    func testSuggestedTransposeNeverOvershootsExactSemitones() {
        for high in [392.0, 523.25, 440.0, 220.0, 261.63] {
            let range = PhraseVocalRange(lowFrequency: 200, highFrequency: high, lowNote: "G3",
                                         highNote: "G4", spanSemitones: 7, frameCount: 40)
            for drop in 1...4 {
                let comfortable = high * pow(2, -Double(drop) / 12)
                XCTAssertEqual(
                    VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: comfortable), -drop,
                    "a \(drop)-semitone gap at \(high) Hz must not round up")
            }
            // A 1.4-semitone gap still needs two semitones.
            let between = high * pow(2, -1.4 / 12)
            XCTAssertEqual(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: between), -2)
            // Barely above the comfortable note is still a one-semitone drop.
            XCTAssertEqual(VocalRangeAnalyzer.suggestedTranspose(
                range: range, comfortableHigh: high - 0.5), -1)
        }
        let wide = PhraseVocalRange(lowFrequency: 55, highFrequency: 440, lowNote: "A1",
                                    highNote: "A4", spanSemitones: 36, frameCount: 60)
        // Three octaves of headroom is still clamped to one octave of transposition.
        XCTAssertEqual(VocalRangeAnalyzer.suggestedTranspose(range: wide, comfortableHigh: 55, maxDrop: 40), -12)
    }

    func testSuggestedTransposeRejectsHostileInputs() {
        let range = PhraseVocalRange(lowFrequency: 220, highFrequency: 440, lowNote: "A3",
                                     highNote: "A4", spanSemitones: 12, frameCount: 40)
        XCTAssertNil(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: .nan))
        XCTAssertNil(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: 0))
        XCTAssertNil(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: -440))
        XCTAssertNil(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: .infinity))
        XCTAssertNil(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: 300, maxDrop: -2))
        let broken = PhraseVocalRange(lowFrequency: 220, highFrequency: .infinity, lowNote: "—",
                                      highNote: "—", spanSemitones: 0, frameCount: 40)
        XCTAssertNil(VocalRangeAnalyzer.suggestedTranspose(range: broken, comfortableHigh: 300))
        let unknown = PhraseVocalRange(lowFrequency: 220, highFrequency: .nan, lowNote: "—",
                                       highNote: "—", spanSemitones: 0, frameCount: 40)
        XCTAssertNil(VocalRangeAnalyzer.suggestedTranspose(range: unknown, comfortableHigh: 300))
    }

    func testRepeatGapIgnoresBrokenSpansAndSpeeds() {
        var settings = Practice()
        settings.waitForFullPhrase = true
        settings.gap = 0.4
        // A broken span must not produce NaN or an infinite wait.
        XCTAssertEqual(settings.repeatGap(forPlayed: Span(.nan, 3), lyric: Span(1, 3)), 2, accuracy: 0.0001)
        XCTAssertEqual(settings.repeatGap(forPlayed: Span(0, 3), lyric: Span(1, .infinity)), 3, accuracy: 0.0001)
        XCTAssertEqual(settings.repeatGap(forPlayed: Span(3, 0), lyric: Span(3, 1)), 1, accuracy: 0.0001)
        XCTAssertEqual(settings.repeatGap(forPlayed: Span(0, 0), lyric: Span(2, 2)), 1, accuracy: 0.0001)
        for speed in [0, -1, .nan, .infinity] {
            settings.speed = speed
            XCTAssertEqual(settings.repeatGap(forPlayed: Span(0, 4), lyric: Span(1, 3)), 0.4, accuracy: 0.0001)
        }
        settings.speed = 1e300
        XCTAssertEqual(settings.repeatGap(forPlayed: Span(0, 4), lyric: Span(1, 3)), 2, accuracy: 0.0001)
        settings.speed = 1
        XCTAssertEqual(settings.repeatGap(forPlayed: Span(0, 4), lyric: Span(0, 3)), 4, accuracy: 0.0001)
    }

    func testTurnStageSurvivesDegenerateWindows() {
        let settings = Practice()
        let began = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual(settings.turnStage(at: began, began: began, waitUntil: began), .sing)
        XCTAssertEqual(settings.turnStage(at: began, began: began, waitUntil: began.addingTimeInterval(0.05)), .sing)
        XCTAssertEqual(settings.turnStage(at: began, began: began.addingTimeInterval(1), waitUntil: began), .sing)
        let end = began.addingTimeInterval(4)
        XCTAssertEqual(settings.turnStage(at: began.addingTimeInterval(-60), began: began, waitUntil: end), .inhale)
        XCTAssertEqual(settings.turnStage(at: began.addingTimeInterval(600), began: began, waitUntil: end), .release)
        // A NaN timestamp is clamped instead of trapping.
        XCTAssertEqual(settings.turnStage(at: Date(timeIntervalSince1970: .nan), began: began, waitUntil: end), .inhale)
    }

    func testLoopTrackerBoundariesAndNonFiniteDurations() {
        let id = UUID()
        var tracker = PracticeLoopTracker()
        XCTAssertFalse(tracker.shouldSuggestBreak)
        tracker.recordPlayback(phraseID: nil, seconds: 500)
        XCTAssertEqual(tracker.seconds, 0)
        XCTAssertFalse(tracker.shouldSuggestBreak)

        for _ in 0..<89 { tracker.recordPlayback(phraseID: id, seconds: 2) }
        XCTAssertEqual(tracker.seconds, 178, accuracy: 0.001)
        tracker.recordPlayback(phraseID: id, seconds: 1.999)
        XCTAssertFalse(tracker.shouldSuggestBreak)
        tracker.recordPlayback(phraseID: id, seconds: 0.001)
        XCTAssertEqual(tracker.seconds, 180, accuracy: 0.001)
        XCTAssertTrue(tracker.shouldSuggestBreak)

        for value in [Double.nan, .infinity, -.infinity, -1, 0] {
            tracker.recordPlayback(phraseID: id, seconds: value)
        }
        XCTAssertEqual(tracker.seconds, 180, accuracy: 0.001)

        var capped = PracticeLoopTracker()
        capped.recordPlayback(phraseID: id, seconds: 600)
        XCTAssertEqual(capped.seconds, 2)

        var loops = PracticeLoopTracker()
        for _ in 0..<4 { loops.recordLoop(phraseID: id) }
        XCTAssertFalse(loops.shouldSuggestBreak)
        loops.recordLoop(phraseID: id)
        XCTAssertEqual(loops.loops, 5)
        XCTAssertTrue(loops.shouldSuggestBreak)

        var switching = PracticeLoopTracker()
        switching.recordLoop(phraseID: id)
        switching.recordPlayback(phraseID: id, seconds: 2)
        switching.recordLoop(phraseID: UUID())
        XCTAssertEqual(switching.loops, 1)
        XCTAssertEqual(switching.seconds, 0)
        XCTAssertFalse(switching.shouldSuggestBreak)
    }

    func testPhrasePracticeRecordIgnoresNonFiniteCentsAndSaturatesCount() {
        let start = Date(timeIntervalSince1970: 500)
        var record = PhrasePracticeRecord(lastDirection: .high, date: start)
        for cents in [Double.nan, .infinity, -.infinity] {
            record.record(cents: cents, date: Date(timeIntervalSince1970: 900))
        }
        XCTAssertEqual(record.count, 1)
        XCTAssertEqual(record.lastDirection, .high, "A non-finite result must not read as matched")
        XCTAssertEqual(record.date, start)

        var saturated = PhrasePracticeRecord(count: Int.max, lastDirection: .low, date: start)
        saturated.record(cents: 100, date: Date(timeIntervalSince1970: 600))
        XCTAssertEqual(saturated.count, Int.max)
        XCTAssertEqual(saturated.lastDirection, .high)
        XCTAssertEqual(saturated.date, Date(timeIntervalSince1970: 600))
    }

    func testTurnCoverageSanitisesNonFiniteInput() {
        let broken = TurnCoverage(voicedFraction: .nan, trailingSilence: .nan)
        XCTAssertEqual(broken.voicedFraction, 0)
        XCTAssertEqual(broken.trailingSilence, 0)
        XCTAssertEqual(broken.percent, 0)
        XCTAssertFalse(broken.isIncomplete)
        let loud = TurnCoverage(voicedFraction: .infinity, trailingSilence: 0.5)
        XCTAssertEqual(loud.voicedFraction, 1)
        XCTAssertEqual(loud.percent, 100)
        XCTAssertFalse(loud.isIncomplete)
        XCTAssertEqual(TurnCoverage(voicedFraction: 0, trailingSilence: .infinity).trailingSilence, .infinity)
    }

    func testVocalRangeSummarizeHandlesSparseJunkAndUnorderedInput() throws {
        let span = Span(0, 4)
        XCTAssertNil(VocalRangeAnalyzer.summarize(points: [], span: span))
        let junk = (0..<40).map { index in
            PitchPoint(time: Double(index) * 0.1, frequency: [0.0, .nan, -220][index % 3], confidence: 0.9)
        }
        XCTAssertNil(VocalRangeAnalyzer.summarize(points: junk, span: span))
        XCTAssertNil(VocalRangeAnalyzer.summarize(points: junk, span: Span(.nan, .nan)))

        // One frame in a very short span survives the percentile index math.
        let single = try XCTUnwrap(VocalRangeAnalyzer.summarize(
            points: [PitchPoint(time: 1, frequency: 440, confidence: 0.9)], span: Span(1, 1.09)))
        XCTAssertEqual(single.lowFrequency, 440)
        XCTAssertEqual(single.highFrequency, 440)
        XCTAssertEqual(single.spanSemitones, 0)
        XCTAssertEqual(single.frameCount, 1)

        // Descending times with mixed frequencies still sort before percentiles.
        let descending = (0..<30).map { index in
            PitchPoint(time: 4 - Double(index) * 0.1, frequency: index < 3 ? 220 : 440, confidence: 0.9)
        }
        let range = try XCTUnwrap(VocalRangeAnalyzer.summarize(points: descending, span: span))
        XCTAssertEqual(range.lowFrequency, 220)
        XCTAssertEqual(range.highFrequency, 440)
        XCTAssertEqual(range.spanSemitones, 12)
        XCTAssertEqual(range.frameCount, 30)
    }

    func testBreathCuesIgnoreMalformedEvidence() {
        let span = Span(0, 4)
        // A levels buffer shorter than the timeline must not index out of range.
        XCTAssertEqual(BreathCueAnalyzer.cues(in: span, evidence: BreathCueEvidence(
            vocalLevels: [Float](repeating: 0.001, count: 30))), [])
        // A span with non-finite bounds has no cues at all.
        XCTAssertEqual(BreathCueAnalyzer.cues(in: Span(.nan, 4), evidence: BreathCueEvidence(wordTimes: [1, 2])), [])
        XCTAssertEqual(BreathCueAnalyzer.cues(in: Span(0, .infinity), evidence: BreathCueEvidence(wordTimes: [1, 2])), [])

        let levels = (0..<401).map { $0 >= 200 && $0 < 220 ? Float(0.0005) : Float(0.02) }
        for step in [0, -0.01, .nan, .infinity, 1e-9] {
            let cues = BreathCueAnalyzer.cues(in: span, evidence: BreathCueEvidence(
                wordTimes: [1.85, 2.15], vocalLevels: levels, vocalStep: step))
            XCTAssertTrue(cues.allSatisfy { $0 > 0 && $0 < 4 }, "step \(step) produced \(cues)")
        }

        // Unordered, duplicated, non-finite word times plus a span that starts before 0 s.
        let offset = BreathCueAnalyzer.cues(in: Span(-1, 3), evidence: BreathCueEvidence(
            wordTimes: [9, 0.5, 0.8, 0.8, .nan, -.infinity],
            vocalLevels: (0..<401).map { $0 >= 210 && $0 < 230 ? Float(0.0005) : Float(0.02) }))
        XCTAssertEqual(offset.count, 1)
        XCTAssertEqual(try XCTUnwrap(offset.first), 2.2, accuracy: 0.08)
        XCTAssertTrue(offset.allSatisfy { $0 > -1 && $0 < 3 })
    }

    func testGuideToneRejectsHostileParametersAndHugeSpans() {
        let reference = (0..<21).map { PitchPoint(time: Double($0) * 0.05, frequency: 440, confidence: 0.99) }
        let span = Span(0, 1)
        let plain = GuideToneSynthesizer.samples(reference: reference, span: span)
        XCTAssertEqual(plain.count, Int((1 / 0.75 * 44_100).rounded()))

        for rate in [0, -1, Double.nan, .infinity] {
            XCTAssertTrue(GuideToneSynthesizer.samples(reference: reference, span: span, sampleRate: rate).isEmpty)
        }
        for slow in [0, -0.75, Double.nan, 1e-9] {
            XCTAssertTrue(GuideToneSynthesizer.samples(reference: reference, span: span, slowRate: slow).isEmpty)
        }
        XCTAssertTrue(GuideToneSynthesizer.samples(reference: reference, span: Span(0, .nan)).isEmpty)
        XCTAssertTrue(GuideToneSynthesizer.samples(reference: reference, span: Span(.nan, 2)).isEmpty)
        // An absurdly long phrase is refused instead of allocating tens of megabytes.
        XCTAssertTrue(GuideToneSynthesizer.samples(
            reference: reference, span: Span(0, GuideToneSynthesizer.maximumSpanDuration + 1)).isEmpty)

        // Reference points outside the span, and zero-frequency neighbours, are dropped.
        let outside = (0..<10).map { PitchPoint(time: Double($0) * 0.05 + 5, frequency: 440, confidence: 1) }
        XCTAssertTrue(GuideToneSynthesizer.samples(reference: outside, span: span).isEmpty)
        var withZero = reference
        withZero[10] = PitchPoint(time: 0.5, frequency: 0, confidence: 1)
        XCTAssertEqual(GuideToneSynthesizer.samples(reference: withZero, span: span).count, plain.count)
        XCTAssertEqual(GuideToneSynthesizer.samples(reference: reference, span: span, transpose: 99).count,
                       GuideToneSynthesizer.samples(reference: reference, span: span, transpose: 12).count)
    }

    func testUnknownPracticeStateAndDirectionDoNotBreakLibraryDecoding() throws {
        var library = Library()
        var song = Song(id: "song", audioURL: URL(fileURLWithPath: "/tmp/song.wav"), duration: 10)
        var phrase = Phrase(sourceIDs: [], text: "Line", span: Span(1, 2), source: .aligned)
        phrase.practiceState = .practicing
        phrase.practiceRecord = PhrasePracticeRecord(count: 2, lastDirection: .low,
                                                     date: Date(timeIntervalSince1970: 0))
        song.phrases = [phrase]
        library.songs = [song]
        library.current = song.id
        library.practiceLog = ["2026-12-22": 120]

        var text = String(decoding: try JSONEncoder().encode(library), as: UTF8.self)
        XCTAssertTrue(text.contains("\"practiceState\":\"practicing\""))
        XCTAssertTrue(text.contains("\"lastDirection\":\"low\""))
        // A newer build writes a mark this build has never heard of.
        text = text.replacingOccurrences(of: "\"practiceState\":\"practicing\"",
                                         with: "\"practiceState\":\"needsWork\"")
        text = text.replacingOccurrences(of: "\"lastDirection\":\"low\"",
                                         with: "\"lastDirection\":\"sideways\"")

        let decoded = try JSONDecoder().decode(Library.self, from: Data(text.utf8))
        let restored = try XCTUnwrap(decoded.songs.first?.phrases.first)
        XCTAssertEqual(restored.text, "Line")
        XCTAssertEqual(restored.practiceState, .notStarted)
        XCTAssertEqual(restored.practiceRecord?.count, 2)
        XCTAssertEqual(restored.practiceRecord?.lastDirection, .matched)
        XCTAssertEqual(decoded.practiceLog?["2026-12-22"], 120)
        XCTAssertEqual(decoded.current, "song")

        // A wrong JSON type is harmless too.
        XCTAssertEqual(try JSONDecoder().decode(PhrasePracticeState.self, from: Data("42".utf8)), .notStarted)
        XCTAssertEqual(try JSONDecoder().decode(PitchDeviationDirection.self, from: Data("\"nope\"".utf8)), .matched)
    }

    // MARK: - App model

    @MainActor
    func testOldLibraryJSONWithoutPracticeFieldsStillDecodes() throws {
        let phrase = Phrase(sourceIDs: [], text: "First line", span: Span(1, 2), source: .aligned)
        var library = Library()
        var song = Song(id: "song", audioURL: URL(fileURLWithPath: "/tmp/song.wav"), duration: 10)
        song.phrases = [phrase]
        library.songs = [song]
        library.current = song.id
        let encoded = try JSONEncoder().encode(library)
        let text = String(decoding: encoded, as: UTF8.self)
        // Optional practice fields are omitted when empty, matching a 0.1.46 file.
        for key in ["practiceState", "hardMarkedAt", "breathCues", "practiceRecord", "practiceLog", "transpose"] {
            XCTAssertFalse(text.contains(key), "\(key) should stay optional")
        }
        let decoded = try JSONDecoder().decode(Library.self, from: encoded)
        XCTAssertNil(decoded.practiceLog)
        XCTAssertNil(decoded.songs.first?.phrases.first?.practiceState)
        XCTAssertNil(decoded.songs.first?.settings.transpose)
        // A minimal old file with no new keys decodes too.
        let minimal = try JSONDecoder().decode(Library.self, from: Data("{\"songs\":[]}".utf8))
        XCTAssertTrue(minimal.songs.isEmpty)
        XCTAssertNil(minimal.practiceLog)
        // Explicit old-format phrase JSON without the new keys.
        let oldPhrase = Data("""
        {"id":"\(phrase.id.uuidString)","sourceIDs":[],"text":"First line","span":{"start":1,"end":2},"source":"aligned"}
        """.utf8)
        let decodedPhrase = try JSONDecoder().decode(Phrase.self, from: oldPhrase)
        XCTAssertEqual(decodedPhrase.text, "First line")
        XCTAssertNil(decodedPhrase.practiceState)
        XCTAssertNil(decodedPhrase.practiceRecord)
        XCTAssertNil(decodedPhrase.breathCues)
    }

    @MainActor
    func testPracticeMarksPersistFilterAndRespectSaveProtection() async throws {
        try await withModel(tracksPass: true) { model, folder in
            let ids = model.phrases.map(\.id)
            XCTAssertEqual(ids.count, 3)
            let firstSpan = model.phrases[0].span
            XCTAssertEqual(model.practiceStats, PracticeModel.PhrasePracticeStats(hard: 0, practicing: 0, notPassed: 3))

            model.cyclePracticeState(for: ids[0])
            XCTAssertEqual(model.phrases[0].practiceState, .practicing)
            XCTAssertEqual(model.practiceStats.practicing, 1)
            model.cyclePracticeState(for: ids[0])
            XCTAssertEqual(model.phrases[0].practiceState, .passed)
            XCTAssertEqual(model.practiceStats.notPassed, 2)
            model.cyclePracticeState(for: ids[0])
            XCTAssertNil(model.phrases.first { $0.id == ids[0] }?.practiceState)
            model.cyclePracticeState(for: ids[0])
            model.cyclePracticeState(for: ids[0])
            XCTAssertEqual(model.phrases.first { $0.id == ids[0] }?.practiceState, .passed)
            model.toggleHardMark(for: ids[1])
            XCTAssertNotNil(model.phrases.first { $0.id == ids[1] }?.hardMarkedAt)
            XCTAssertEqual(model.practiceStats.hard, 1)

            // Filtering hides passed rows from the list only; phrase boundaries and playback stay intact.
            model.practiceFilter = .notPassed
            XCTAssertEqual(model.visiblePhrases.map(\.id), [ids[1], ids[2]])
            XCTAssertEqual(model.phrases.count, 3)
            XCTAssertEqual(model.phrases[0].span, firstSpan)

            let reloaded = PracticeModel(profile: folder,
                                         preferences: UserDefaults(suiteName: "SingYourWayUpTests-\(UUID().uuidString)")!)
            reloaded.setTracksPass(true)
            if reloaded.isPlaying { reloaded.pause() }
            XCTAssertEqual(reloaded.phrases.first { $0.id == ids[0] }?.practiceState, .passed)
            XCTAssertNotNil(reloaded.phrases.first { $0.id == ids[1] }?.hardMarkedAt)
            reloaded.pause()

            // Save-protected sessions keep changes in memory but never write Library.json.
            let before = try Data(contentsOf: reloaded.storeURL)
            reloaded.saveProtected = true
            reloaded.cyclePracticeState(for: ids[2])
            XCTAssertEqual(reloaded.phrases.first { $0.id == ids[2] }?.practiceState, .practicing)
            let after = try Data(contentsOf: reloaded.storeURL)
            XCTAssertEqual(before, after)
            reloaded.toggleHardMark(for: ids[2])
            XCTAssertNotNil(reloaded.phrases.first { $0.id == ids[2] }?.hardMarkedAt)
            XCTAssertEqual(try Data(contentsOf: reloaded.storeURL), before)
            reloaded.saveProtected = false
            reloaded.pause()
            reloaded.audio.unload()
        }
    }

    @MainActor
    func testPlayNextUnpassedSkipsPassedRows() async throws {
        try await withModel(tracksPass: true) { model, _ in
            let ids = model.phrases.map(\.id)
            model.cyclePracticeState(for: ids[0])
            model.cyclePracticeState(for: ids[0])
            XCTAssertEqual(model.phrases.first { $0.id == ids[0] }?.practiceState, .passed)
            model.cyclePracticeState(for: ids[1])
            model.cyclePracticeState(for: ids[1])
            model.select(ids[0], play: false)
            XCTAssertNotEqual(model.nextUnpassedPhrase?.id, ids[0])
            XCTAssertEqual(model.nextUnpassedPhrase?.id, ids[2])
            model.playNextUnpassedPhrase()
            XCTAssertEqual(model.selected?.id, ids[2])
            model.cyclePracticeState(for: ids[2])
            model.cyclePracticeState(for: ids[2])
            model.select(ids[0], play: false)
            XCTAssertNil(model.nextUnpassedPhrase)
        }
    }

    @MainActor
    func testTransposeUpdatesAudioFeedbackAndPersists() async throws {
        try await withModel { model, folder in
            let id = model.phrases[0].id
            model.select(id, play: false)
            model.updateSettings { $0.transpose = -2 }
            XCTAssertEqual(model.settings.effectiveTranspose, -2)
            XCTAssertEqual(model.audio.transpose, -2)
            XCTAssertEqual(model.feedback.transpose, -2)
            model.updateSettings { $0.speed = 0.5 }
            XCTAssertEqual(model.audio.speed, 0.5)
            XCTAssertEqual(model.audio.transpose, -2)
            XCTAssertEqual(model.feedback.transpose, -2)

            let reloaded = PracticeModel(profile: folder)
            if reloaded.isPlaying { reloaded.pause() }
            XCTAssertEqual(reloaded.settings.effectiveTranspose, -2)
            XCTAssertEqual(reloaded.audio.transpose, -2)
            reloaded.audio.unload()

            model.playPhrase(model.phrases[0])
            XCTAssertTrue(model.isPlaying)
            model.updateSettings({ $0.transpose = -3 }, reschedule: true)
            XCTAssertEqual(model.settings.effectiveTranspose, -3)
            XCTAssertEqual(model.audio.transpose, -3)
            XCTAssertEqual(model.feedback.transpose, -3)
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.selected?.id, id)
            model.pause()
            let saved = try Library.load(from: model.storeURL)
            XCTAssertEqual(saved.songs.first?.settings.transpose, -3)
        }
    }

    @MainActor
    func testBreakHintFollowsLoopsAndClearsWhenPausingOrResting() async throws {
        try await withModel { model, _ in
            let phrase = model.phrases[0]
            model.select(phrase.id, play: false)
            XCTAssertFalse(model.showsBreakHint)
            for _ in 0..<PracticeLoopTracker.loopThreshold { model.recordPracticeLoop() }
            XCTAssertTrue(model.showsBreakHint)

            model.restForBreak()
            XCTAssertFalse(model.isPlaying)
            XCTAssertFalse(model.showsBreakHint)

            for _ in 0..<PracticeLoopTracker.loopThreshold { model.recordPracticeLoop() }
            XCTAssertTrue(model.showsBreakHint)
            model.slowReplayForBreak()
            XCTAssertEqual(model.settings.speed, 0.8)
            XCTAssertTrue(model.isPlaying)
            XCTAssertFalse(model.showsBreakHint)
            model.pause()

            model.playPhrase(model.phrases[0])
            for _ in 0..<90 { model.recordPracticePlayback(seconds: 2) }
            XCTAssertTrue(model.showsBreakHint, "Three minutes on one line should also suggest a break")
            model.pause()
            XCTAssertFalse(model.showsBreakHint)
        }
    }

    @MainActor
    func testDrawPhraseHidesLyricsUntilRevealedAndSkipsPassedLines() async throws {
        try await withModel(tracksPass: true) { model, _ in
            let ids = model.phrases.map(\.id)
            model.select(ids[1], play: false)
            model.cyclePracticeState(for: ids[1])
            model.cyclePracticeState(for: ids[1])
            XCTAssertEqual(model.phrases.first { $0.id == ids[1] }?.practiceState, .passed)

            var previous = ids[1]
            for _ in 0..<4 {
                model.drawPhrase()
                let drawn = try XCTUnwrap(model.drawnPhraseID)
                XCTAssertEqual(model.selected?.id, drawn)
                XCTAssertNotEqual(drawn, previous)
                XCTAssertNotEqual(drawn, ids[1], "Passed lines should not be drawn")
                XCTAssertFalse(model.drawnLyricsRevealed)
                XCTAssertTrue(model.hidesCurrentFromAutoScroll)
                XCTAssertTrue(model.isPlaying)
                model.revealDrawnLyrics()
                XCTAssertTrue(model.drawnLyricsRevealed)
                XCTAssertFalse(model.hidesCurrentFromAutoScroll)
                previous = drawn
            }
            // Choosing a line normally clears the drawn state.
            model.select(ids[0], play: false)
            XCTAssertNil(model.drawnPhraseID)
            XCTAssertFalse(model.drawnLyricsRevealed)
        }
    }

    @MainActor
    func testDrawPhraseFallsBackToAllLinesWhenFewerThanThreeAreSingable() async throws {
        try await withModel(lyrics: "[00:01.00]One\n[00:04.00]Two\n", expected: 2, tracksPass: true) { model, _ in
            let ids = model.phrases.map(\.id)
            model.select(ids[1], play: false)
            model.cyclePracticeState(for: ids[0])
            model.cyclePracticeState(for: ids[0])
            XCTAssertEqual(model.phrases.first { $0.id == ids[0] }?.practiceState, .passed)
            model.drawPhrase()
            XCTAssertEqual(model.drawnPhraseID, ids[0])
            XCTAssertEqual(model.selected?.id, ids[0])
        }
    }

    @MainActor
    func testPracticeTimeLogTracksTodayAndHintsAtThresholds() async throws {
        try await withModel { model, _ in
            XCTAssertEqual(model.todayPracticeSeconds, 0)
            XCTAssertEqual(model.todayPracticeMinutes, 0)
            XCTAssertNil(model.practiceTimeHint)

            model.recordPracticePlayback(seconds: 61)
            XCTAssertEqual(model.todayPracticeSeconds, 61)
            XCTAssertEqual(model.todayPracticeMinutes, 1)
            XCTAssertNil(model.practiceTimeHint)

            model.recordPracticePlayback(seconds: 1139)
            XCTAssertEqual(model.todayPracticeSeconds, 1200)
            XCTAssertEqual(model.todayPracticeMinutes, 20)
            XCTAssertEqual(model.practiceTimeHint?.inLocale(Locale(identifier: "zh-Hans")),
                           "已经练了 20 分钟，起来喝口水、活动一下再继续。")

            model.recordPracticePlayback(seconds: 1200)
            XCTAssertEqual(model.todayPracticeSeconds, 2400)
            XCTAssertEqual(model.practiceTimeHint?.inLocale(Locale(identifier: "zh-Hans")),
                           "今天已经练了 40 分钟，可以收工让嗓子休息了。")
            let saved = try Library.load(from: model.storeURL)
            XCTAssertEqual(saved.practiceLog?[PracticeDay.key()], 2400)
        }
    }

    @MainActor
    func testThroatDiscomfortStopsPlaybackAndShowsRestNotice() async throws {
        try await withModel { model, _ in
            model.select(model.phrases[0].id)
            XCTAssertTrue(model.isPlaying)
            model.reportThroatDiscomfort()
            XCTAssertFalse(model.isPlaying)
            XCTAssertTrue(model.throatRestNotice)
            model.dismissThroatRestNotice()
            XCTAssertFalse(model.throatRestNotice)
        }
    }

    @MainActor
    func testSilentFixtureProducesNoRangeOrGuideTone() async throws {
        try await withModel { model, _ in
            let phrase = model.phrases[0]
            model.select(phrase.id, play: false)
            await model.insightJob?.value
            XCTAssertEqual(model.referencePhraseID, phrase.id)
            XCTAssertTrue(model.referencePitch.isEmpty)
            XCTAssertNil(model.vocalRange(for: phrase.id))
            XCTAssertNil(model.transposeSuggestion(for: phrase.id))
            XCTAssertFalse(model.canPlayGuideTone(for: phrase))
            XCTAssertNil(model.phrases.first { $0.id == phrase.id }?.breathCues)
            model.toggleGuideTone()
            XCTAssertFalse(model.isGuideTonePlaying)
        }
    }

    @MainActor
    func testDemoConfirmsEachLineThenOffersOwnSong() async throws {
        let profile = URL.temporaryDirectory.appending(path: "SingYourWayUp-DemoFlow-\(UUID())", directoryHint: .isDirectory)
        let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Resources/PracticeDemo")
        let model = PracticeModel(profile: profile)
        defer {
            model.pause()
            model.previewJob?.cancel()
            model.audio.unload()
            try? FileManager.default.removeItem(at: profile)
        }
        model.openDemo(title: "Demo Flow", assets: assets)
        await model.loadJob?.value
        let phrases = model.phrases
        XCTAssertEqual(phrases.map(\.text), ["慢慢唱", "轻声唱稳", "收住尾巴"])
        XCTAssertEqual(model.demoProgress.done, 0)
        XCTAssertEqual(model.demoProgress.total, 3)
        XCTAssertEqual(model.selected?.id, phrases[0].id)

        model.confirmDemoPhrase()
        XCTAssertEqual(model.demoProgress.done, 1)
        XCTAssertEqual(model.selected?.id, phrases[1].id)
        XCTAssertTrue(model.isPlaying)
        model.confirmDemoPhrase()
        XCTAssertEqual(model.demoProgress.done, 2)
        XCTAssertEqual(model.selected?.id, phrases[2].id)
        model.confirmDemoPhrase()
        XCTAssertEqual(model.demoProgress.done, 3)
        XCTAssertTrue(model.demoFinished)
        XCTAssertFalse(model.isPlaying)

        model.restartDemo()
        XCTAssertFalse(model.demoFinished)
        XCTAssertEqual(model.demoProgress.done, 0)
        XCTAssertEqual(model.selected?.id, phrases[0].id)
        XCTAssertTrue(model.isPlaying)
        // The demo loops only a limited number of times; its source keeps using the same optional settings.
        XCTAssertEqual(model.settings.waitForFullPhrase, true)
    }

    @MainActor
    func testPitchResultsRecordCountDirectionAndDateAcrossReload() async throws {
        try await withModel { model, folder in
            let id = model.phrases[0].id
            model.recordPitchResult(cents: -40, for: id)
            var record = try XCTUnwrap(model.phrases[0].practiceRecord)
            XCTAssertEqual(record.count, 1)
            XCTAssertEqual(record.lastDirection, .low)

            model.recordPitchResult(cents: 60, for: id)
            record = try XCTUnwrap(model.phrases[0].practiceRecord)
            XCTAssertEqual(record.count, 2)
            XCTAssertEqual(record.lastDirection, .high)
            XCTAssertEqual(record.date.timeIntervalSinceNow, 0, accuracy: 5)
            XCTAssertNil(model.phrases[1].practiceRecord)

            // A non-finite result never becomes a record.
            model.recordPitchResult(cents: .nan, for: id)
            XCTAssertEqual(model.phrases[0].practiceRecord?.count, 2)

            let reloaded = PracticeModel(profile: folder)
            defer {
                reloaded.pause()
                reloaded.audio.unload()
            }
            XCTAssertEqual(reloaded.phrases[0].practiceRecord?.count, 2)
            XCTAssertEqual(reloaded.phrases[0].practiceRecord?.lastDirection, .high)
        }
    }

    // MARK: - Fixture

    @MainActor
    private func withModel(
        lyrics content: String = "[00:01.00]First line\n[00:03.00]Second line\n[00:05.00]Third line\n",
        expected: Int = 3,
        tracksPass: Bool = false,
        _ run: (PracticeModel, URL) async throws -> Void
    ) async throws {
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-Insights-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = folder.appending(path: "fixture.wav")
        let lyrics = folder.appending(path: "fixture.lrc")
        try writeSilentAudio(to: audio, seconds: 8)
        try content.write(to: lyrics, atomically: true, encoding: .utf8)

        let preferences = UserDefaults(suiteName: "SingYourWayUpTests-\(UUID().uuidString)")!
        let model = PracticeModel(profile: folder, preferences: preferences)
        if tracksPass { model.setTracksPass(true) }
        defer {
            model.pause()
            model.previewJob?.cancel()
            model.cancelAlignment()
            model.audio.unload()
        }
        model.ingest([audio, lyrics])
        await model.loadJob?.value
        guard model.phrases.count == expected else {
            XCTFail("The fixture did not import \(expected) phrases: \(model.message?.inLocale(Locale(identifier: "zh-Hans")) ?? "")")
            return
        }
        try await run(model, folder)
    }

    private func writeSilentAudio(to url: URL, seconds: Int = 7) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
        let samples = try XCTUnwrap(buffer.floatChannelData)
        buffer.frameLength = buffer.frameCapacity
        samples[0].initialize(repeating: 0, count: Int(buffer.frameLength))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        for _ in 0..<seconds {
            try file.write(from: buffer)
        }
    }
}
