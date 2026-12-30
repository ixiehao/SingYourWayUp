import AVFoundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

/// Audit coverage for the 0.1.47 playback / transpose / pitch feedback / guide tone chain.
final class PitchFeedbackAuditTests: XCTestCase {
    // MARK: - AudioTransport transposition

    @MainActor
    func testTransposeIsClampedAndReappliedWithRate() throws {
        // The time-pitch unit's parameters only read back once the engine has rendered once,
        // so start a short phrase before inspecting them.
        let url = temporaryAudioURL("clamp")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeTone(to: url, seconds: 0.6, frequency: 440)
        let engine = AVAudioEngine()
        let audio = AudioTransport(engine: engine)
        _ = try audio.load(url)
        defer { audio.unload() }
        engine.mainMixerNode.outputVolume = 0
        let pitch = try XCTUnwrap(engine.attachedNodes.compactMap { $0 as? AVAudioUnitTimePitch }.first)
        try audio.play(Span(0, 0.3))
        XCTAssertEqual(pitch.rate, 1, accuracy: 0.0001)
        XCTAssertEqual(pitch.pitch, 0, accuracy: 0.01)
        audio.stop(at: 0)
        XCTAssertEqual(pitch.rate, 1, accuracy: 0.0001)
        XCTAssertEqual(pitch.pitch, 0, accuracy: 0.01)
        try audio.play(Span(0, 0.3))

        audio.transpose = -20
        XCTAssertEqual(audio.transpose, -12, "Stored value must be clamped, not just the unit write")
        XCTAssertEqual(pitch.pitch, -1200, accuracy: 0.01)
        audio.transpose = 40
        XCTAssertEqual(audio.transpose, 12)
        XCTAssertEqual(pitch.pitch, 1200, accuracy: 0.01)

        audio.speed = 0.5
        audio.transpose = -2
        XCTAssertEqual(pitch.rate, 0.5, accuracy: 0.0001)
        XCTAssertEqual(pitch.pitch, -200, accuracy: 0.01)

        // `stop(at:)` calls `pitch.reset()`, which restores the unit defaults.
        pitch.reset()
        pitch.rate = 1
        pitch.pitch = 0
        audio.stop(at: 0)
        XCTAssertEqual(pitch.rate, 0.5, accuracy: 0.0001, "Rate must survive the reset")
        XCTAssertEqual(pitch.pitch, -200, accuracy: 0.01, "Transpose must survive the reset")

        // Rate and pitch are independent parameters and never overwrite each other.
        audio.speed = 0.75
        XCTAssertEqual(pitch.rate, 0.75, accuracy: 0.0001)
        XCTAssertEqual(pitch.pitch, -200, accuracy: 0.01)
        audio.transpose = -3
        XCTAssertEqual(pitch.pitch, -300, accuracy: 0.01)
        XCTAssertEqual(pitch.rate, 0.75, accuracy: 0.0001)
    }

    @MainActor
    func testPlayAppliesTransposeAndRateBeforeStarting() throws {
        let url = temporaryAudioURL("play")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeTone(to: url, seconds: 0.6, frequency: 440)
        let engine = AVAudioEngine()
        let audio = AudioTransport(engine: engine)
        _ = try audio.load(url)
        defer { audio.unload() }
        engine.mainMixerNode.outputVolume = 0
        let pitch = try XCTUnwrap(engine.attachedNodes.compactMap { $0 as? AVAudioUnitTimePitch }.first)

        audio.speed = 0.5
        audio.transpose = -2
        try audio.play(Span(0, 0.3))
        XCTAssertTrue(audio.active)
        XCTAssertEqual(pitch.rate, 0.5, accuracy: 0.0001)
        XCTAssertEqual(pitch.pitch, -200, accuracy: 0.01)

        audio.speed = 0.75
        XCTAssertEqual(pitch.rate, 0.75, accuracy: 0.0001)
        XCTAssertEqual(pitch.pitch, -200, accuracy: 0.01)
        audio.transpose = -4
        XCTAssertEqual(pitch.pitch, -400, accuracy: 0.01)
        audio.stop(at: 0)
        XCTAssertEqual(pitch.rate, 0.75, accuracy: 0.0001)
        XCTAssertEqual(pitch.pitch, -400, accuracy: 0.01)
    }

    // MARK: - Reference shift and transposition state

    func testAnalyzeShiftsReferenceByTransposeAndClampsRange() throws {
        let reference = (0..<20).map { PitchPoint(time: Double($0) * 0.05, frequency: 440, confidence: 0.99) }
        let lowered = reference.map { PitchPoint(time: $0.time, frequency: 440 * pow(2, -2.0 / 12), confidence: 0.99) }

        XCTAssertEqual(try XCTUnwrap(PitchFeedback.compare(reference: reference, measured: lowered, transpose: -2)),
                       0, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(PitchFeedback.compare(reference: reference, measured: lowered, transpose: 0)),
                       -200, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(PitchFeedback.compare(reference: reference, measured: lowered, transpose: -3)),
                       100, accuracy: 0.01)

        // Out-of-range transposition is clamped to one octave, matching the instance helper.
        let octaveDown = reference.map { PitchPoint(time: $0.time, frequency: 220, confidence: 0.99) }
        XCTAssertEqual(try XCTUnwrap(PitchFeedback.compare(reference: reference, measured: octaveDown, transpose: -30)),
                       0, accuracy: 0.01)
    }

    @MainActor
    func testTransposeChangeClampsAndClearsPreviousKeySamples() throws {
        let feedback = PitchFeedback()
        XCTAssertEqual(feedback.referenceShift, 1, accuracy: 1e-9)
        feedback.transpose = 30
        XCTAssertEqual(feedback.transpose, 12)
        XCTAssertEqual(feedback.referenceShift, 2, accuracy: 1e-9)
        feedback.transpose = -30
        XCTAssertEqual(feedback.transpose, -12)
        XCTAssertEqual(feedback.referenceShift, 0.5, accuracy: 1e-9)
        feedback.transpose = 0
        feedback.deviceCorrection = 0

        for _ in 0..<10 { feedback.noteSungPitch(392) }
        XCTAssertEqual(try XCTUnwrap(feedback.comfortableHigh), 392, accuracy: 0.01)
        feedback.transpose = 0
        XCTAssertNotNil(feedback.comfortableHigh, "Re-assigning the same key must keep samples")

        // Samples captured in the old key must not leak into the new key's estimate.
        feedback.transpose = -2
        XCTAssertEqual(feedback.transpose, -2)
        XCTAssertNil(feedback.comfortableHigh)
        XCTAssertNil(feedback.assessment)

        // Values outside ±12 clamp the stored value to 12, then stay stable on the same key.
        feedback.transpose = 40
        XCTAssertEqual(feedback.transpose, 12)
        for _ in 0..<10 { feedback.noteSungPitch(250) }
        feedback.transpose = 12
        XCTAssertNotNil(feedback.comfortableHigh)
    }

    /// `comfortableHigh` stays in the played-back key on purpose. `suggestedTranspose` returns an
    /// absolute drop from the original phrase top, so singing in tune at -2 keeps the suggestion at
    /// -2; converting the pitch back to the original key before comparing would instead ask for
    /// only -1 (a raise) when the user still needs more lowering.
    func testComfortableHighInTransposedKeyDoesNotKeepLowering() throws {
        let range = PhraseVocalRange(lowFrequency: 220, highFrequency: 440, lowNote: "A3", highNote: "A4",
                                     spanSemitones: 12, frameCount: 40)
        let lowered = pow(2.0, -2.0 / 12.0)

        // Needs fewer than 8 samples: no estimate.
        XCTAssertNil(PitchFeedback.comfortableHigh(from: Array(repeating: 392, count: 7)))
        // At the original key the user only reaches G4, so dropping 2 semitones is the suggestion.
        let atKeyZero = PitchFeedback.comfortableHigh(from: Array(repeating: 440 * lowered, count: 12))
        XCTAssertEqual(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: atKeyZero), -2)

        // After applying -2 and singing the transposed top note in tune, the suggestion is -2
        // again (already applied) — not -4, and not -3 from floating-point noise in `ceil`.
        let atKeyMinusTwo = PitchFeedback.comfortableHigh(from: Array(repeating: 440 * lowered, count: 12))
        XCTAssertEqual(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: atKeyMinusTwo), -2)

        // At -2 the transposed top is G4 (392 Hz); reaching only F#4 (370 Hz) still needs one
        // more semitone, i.e. a total drop of 3.
        let short = PitchFeedback.comfortableHigh(from: Array(repeating: 370.0, count: 12))
        XCTAssertEqual(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: short), -3)

        // The rejected alternative (converting back to the original key first) would suggest -1
        // while -2 is already applied.
        XCTAssertEqual(VocalRangeAnalyzer.suggestedTranspose(range: range, comfortableHigh: 370 / lowered), -1)
    }

    // MARK: - Segmentation thresholds

    func testSustainedMatchSplitsIntoThreeOrderedSegments() throws {
        // 1.45 s of continuous singing (inside analyze's 1.5 s recent window).
        let times = (0..<30).map { 0.05 * Double($0 + 1) }
        let reference = times.map { PitchPoint(time: $0, frequency: 440, confidence: 0.99) }
        let measured = times.enumerated().map { index, time in
            let semitones = index < 10 ? -1.0 : (index < 20 ? 0.0 : 1.0)
            return PitchPoint(time: time, frequency: 440 * pow(2, semitones / 12), confidence: 0.99)
        }
        let assessment = try XCTUnwrap(PitchFeedback.analyze(reference: reference, measured: measured))
        XCTAssertEqual(assessment.segments.count, 3)
        XCTAssertEqual(assessment.direction, .matched)
        XCTAssertEqual(assessment.cents, 0, accuracy: 0.01)
        XCTAssertEqual(assessment.segments.map(\.direction), [.low, .matched, .high])
        XCTAssertEqual(assessment.segments[0].cents, -100, accuracy: 0.01)
        XCTAssertEqual(assessment.segments[1].cents, 0, accuracy: 0.01)
        XCTAssertEqual(assessment.segments[2].cents, 100, accuracy: 0.01)
        XCTAssertEqual(assessment.segments[0].start, 0.05, accuracy: 1e-9)
        XCTAssertEqual(assessment.segments[1].start, 0.55, accuracy: 1e-9)
        XCTAssertEqual(assessment.segments[2].start, 1.05, accuracy: 1e-9)
    }

    func testShortSustainedMatchSplitsIntoTwoSegments() throws {
        // 0.85 s of continuous singing: at or above 0.80 s, below 1.2 s.
        let times = (0..<18).map { 0.05 * Double($0 + 1) }
        let reference = times.map { PitchPoint(time: $0, frequency: 440, confidence: 0.99) }
        let measured = times.enumerated().map { index, time in
            PitchPoint(time: time, frequency: 440 * pow(2, (index < 9 ? -1.0 : 1.0) / 12), confidence: 0.99)
        }
        let assessment = try XCTUnwrap(PitchFeedback.analyze(reference: reference, measured: measured))
        XCTAssertEqual(assessment.segments.count, 2)
        XCTAssertEqual(assessment.segments.map(\.direction), [.low, .high])
        XCTAssertEqual(assessment.segments[0].cents, -100, accuracy: 0.01)
        XCTAssertEqual(assessment.segments[1].cents, 100, accuracy: 0.01)
        XCTAssertEqual(assessment.segments[0].start, 0.05, accuracy: 1e-9)
        XCTAssertEqual(assessment.segments[1].start, 0.5, accuracy: 1e-9)
    }

    func testMoreThanThreeClustersMergeClosestWithoutEmptySegments() throws {
        // Four 3-frame clusters with gaps of 0.31 s, 0.36 s and 0.34 s; newest at 1.45 s
        // (inside analyze's 1.5 s recent window).
        let times = [0.0, 0.055, 0.11, 0.42, 0.475, 0.53, 0.89, 0.945, 1.0, 1.34, 1.395, 1.45]
        let cents: [Double] = [-100, -100, -100, -90, -90, -90, 100, 100, 100, 120, 120, 120]
        let reference = times.map { PitchPoint(time: $0, frequency: 440, confidence: 0.99) }
        let measured = zip(times, cents).map {
            PitchPoint(time: $0, frequency: 440 * pow(2, $1 / 1200), confidence: 0.99)
        }
        let assessment = try XCTUnwrap(PitchFeedback.analyze(reference: reference, measured: measured))
        XCTAssertEqual(assessment.segments.count, 3)
        // The two earliest clusters are the closest pair (0.31 s) and merge; nothing empties
        // out or reorders.
        XCTAssertEqual(assessment.segments[0].start, 0, accuracy: 1e-9)
        XCTAssertEqual(assessment.segments[1].start, 0.89, accuracy: 1e-9)
        XCTAssertEqual(assessment.segments[2].start, 1.34, accuracy: 1e-9)
        XCTAssertEqual(assessment.segments[0].cents, -90, accuracy: 0.01)
        XCTAssertEqual(assessment.segments[1].cents, 100, accuracy: 0.01)
        XCTAssertEqual(assessment.segments[2].cents, 120, accuracy: 0.01)
        XCTAssertEqual(assessment.segments.map(\.direction), [.low, .high, .high])
    }

    func testMatchThresholdsCannotBeBypassed() throws {
        func spaced(_ count: Int, step: Double, confidence: Double = 0.99) -> [PitchPoint] {
            (0..<count).map { PitchPoint(time: Double($0) * step, frequency: 440, confidence: confidence) }
        }
        let reference = spaced(20, step: 0.055)
        let good = (0..<12).map { PitchPoint(time: Double($0) * 0.055, frequency: 440, confidence: 0.99) }
        XCTAssertNotNil(PitchFeedback.analyze(reference: reference, measured: good))

        // Fewer than 10 matched frames.
        XCTAssertNil(PitchFeedback.analyze(reference: reference, measured: Array(good.prefix(9))))
        // Span shorter than 0.40 s even with 12 matched frames.
        let short = spaced(12, step: 0.03)
        XCTAssertNil(PitchFeedback.analyze(reference: short, measured: short))
        // 15 matched frames spanning 0.44 s, but only 5 distinct reference times.
        let sparse = spaced(5, step: 0.11)
        let clustered = sparse.flatMap { point in
            [-0.02, 0.0, 0.02].map { PitchPoint(time: point.time + $0, frequency: 440, confidence: 0.99) }
        }
        XCTAssertNil(PitchFeedback.analyze(reference: sparse, measured: clustered))
        // User confidence below 0.86.
        let unsure = good.map { PitchPoint(time: $0.time, frequency: 440, confidence: 0.85) }
        XCTAssertNil(PitchFeedback.analyze(reference: reference, measured: unsure))
        // Reference confidence below 0.88.
        XCTAssertNil(PitchFeedback.analyze(reference: spaced(20, step: 0.055, confidence: 0.87), measured: good))
        // Match offset larger than 0.07 s (reference 0.2 s apart so the nearest is 0.1 s away).
        let farReference = spaced(8, step: 0.2)
        let far = farReference.map { PitchPoint(time: $0.time + 0.1, frequency: 440, confidence: 0.99) }
        XCTAssertNil(PitchFeedback.analyze(reference: farReference, measured: far))
        // Reference with fewer than 5 frames.
        XCTAssertNil(PitchFeedback.analyze(reference: Array(reference.prefix(4)), measured: good))
        // Clear out-of-tune singing still passes and yields a direction.
        let flat = good.map { PitchPoint(time: $0.time, frequency: 440 * pow(2, -1.0 / 12), confidence: 0.99) }
        let assessment = try XCTUnwrap(PitchFeedback.analyze(reference: reference, measured: flat))
        XCTAssertEqual(assessment.direction, .low)
        XCTAssertEqual(assessment.cents, -100, accuracy: 0.01)
    }

    // MARK: - Waiting turn coverage

    @MainActor
    func testCoverageStaysSilentWhenNoVoiceWasHeard() throws {
        // A fresh controller reports neither coverage nor a silent turn.
        XCTAssertNil(PitchFeedback().turnCoverage)
        XCTAssertFalse(PitchFeedback().turnSilent)
        // Silent turn: nil coverage, so the panel never prints "唱到约 0%".
        XCTAssertNil(PitchFeedback.coverage(window: (0, 1.5), lastVoiced: nil))
        XCTAssertNil(PitchFeedback.coverage(window: nil, lastVoiced: 1.0))
        // Window shorter than the 0.30 s minimum.
        XCTAssertNil(PitchFeedback.coverage(window: (0, 0.2), lastVoiced: 0.2))

        let partial = try XCTUnwrap(PitchFeedback.coverage(window: (10, 12), lastVoiced: 11.4))
        XCTAssertEqual(partial.voicedFraction, 0.7, accuracy: 0.0001)
        XCTAssertEqual(partial.trailingSilence, 0.6, accuracy: 0.0001)
        XCTAssertEqual(partial.percent, 70)
        XCTAssertTrue(partial.isIncomplete)

        let full = try XCTUnwrap(PitchFeedback.coverage(window: (10, 12), lastVoiced: 12.05))
        XCTAssertEqual(full.voicedFraction, 1, accuracy: 0.0001)
        XCTAssertEqual(full.trailingSilence, 0, accuracy: 0.0001)
        XCTAssertFalse(full.isIncomplete)

        let early = try XCTUnwrap(PitchFeedback.coverage(window: (10, 12), lastVoiced: 9.5))
        XCTAssertEqual(early.voicedFraction, 0, accuracy: 0.0001)
        XCTAssertEqual(early.trailingSilence, 2, accuracy: 0.0001)
        XCTAssertFalse(early.isIncomplete)
    }

    // MARK: - ReferencePitch

    func testReferencePitchReadsVocalCurveAtExpectedHop() throws {
        let url = temporaryAudioURL("reference")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeTone(to: url, seconds: 1.2, frequency: 440)
        let points = try ReferencePitch.read(url, span: Span(0, 1.2))
        XCTAssertGreaterThanOrEqual(points.count, 18)
        XCTAssertLessThanOrEqual(points.count, 23)
        XCTAssertTrue(points.allSatisfy { $0.confidence > ReferencePitch.minimumConfidence && $0.confidence >= 0.88 })
        XCTAssertTrue(points.allSatisfy { abs($0.frequency - 440) < 6 })
        XCTAssertEqual(points[0].time, ReferencePitch.windowSeconds / 2, accuracy: 0.002)
        for (previous, next) in zip(points, points.dropFirst()) {
            XCTAssertEqual(next.time - previous.time, VocalRangeAnalyzer.hop, accuracy: 0.002)
        }
    }

    func testReferencePitchTruncatesOutOfRangeSpans() throws {
        let url = temporaryAudioURL("span")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeTone(to: url, seconds: 1.0, frequency: 330)

        let clipped = try ReferencePitch.read(url, span: Span(0.6, 5.0))
        XCTAssertFalse(clipped.isEmpty)
        XCTAssertTrue(clipped.allSatisfy { $0.time >= 0.6 && $0.time <= 1.0 })
        XCTAssertEqual(try ReferencePitch.read(url, span: Span(10, 20)), [])
        XCTAssertEqual(try ReferencePitch.read(url, span: Span(0.5, 0.2)), [])
        XCTAssertEqual(try ReferencePitch.read(url, span: Span(.nan, 1)), [])
        XCTAssertEqual(try ReferencePitch.read(url, span: Span(0, .infinity)), [])
        XCTAssertEqual(try ReferencePitch.read(url, span: Span(1e12, 1e12 + 1)), [])
        let negative = try ReferencePitch.read(url, span: Span(-2, 0.4))
        XCTAssertFalse(negative.isEmpty)
        XCTAssertTrue(negative.allSatisfy { $0.time >= 0 && $0.time <= 0.4 })
    }

    func testReferencePitchFallsBackWhenStemIsMissing() throws {
        let audio = temporaryAudioURL("mix")
        let stem = temporaryAudioURL("stem")
        let missing = temporaryAudioURL("missing")
        defer {
            try? FileManager.default.removeItem(at: audio)
            try? FileManager.default.removeItem(at: stem)
        }
        try writeTone(to: audio, seconds: 0.8, frequency: 440)
        try writeTone(to: stem, seconds: 0.8, frequency: 330)

        var song = Song(id: "audit", audioURL: audio, duration: 0.8)
        XCTAssertEqual(ReferencePitch.sourceURL(for: song), audio)
        song.vocalReferenceURL = stem
        XCTAssertEqual(ReferencePitch.sourceURL(for: song), stem)
        song.vocalReferenceURL = missing
        XCTAssertEqual(ReferencePitch.sourceURL(for: song), audio, "A removed stem must fall back to the mixed recording")

        let fromStem = try ReferencePitch.read(stem, fallback: audio, span: Span(0, 0.8))
        XCTAssertEqual(try XCTUnwrap(fromStem.first).frequency, 330, accuracy: 6)
        let fallback = try ReferencePitch.read(missing, fallback: audio, span: Span(0, 0.8))
        XCTAssertEqual(try XCTUnwrap(fallback.first).frequency, 440, accuracy: 6)
        XCTAssertThrowsError(try ReferencePitch.read(missing, span: Span(0, 0.8)))
    }

    // MARK: - Guide tone

    @MainActor
    func testGuideToneRejectsEmptyInputAndIgnoresStaleCompletion() async throws {
        let player = GuideTonePlayer()
        XCTAssertThrowsError(try player.play(samples: [], sampleRate: 44_100))
        XCTAssertFalse(player.active)
        player.stop()
        player.stop()
        XCTAssertFalse(player.active)

        var finishes = 0
        let finishedOnce = expectation(description: "guide tone finished")
        player.finished = {
            finishes += 1
            if finishes == 1 { finishedOnce.fulfill() }
        }
        let tone = [Float](repeating: 0, count: 4_410)
        try player.play(samples: tone, sampleRate: 44_100)
        XCTAssertTrue(player.active)
        // Re-entrant start while playing restarts cleanly; the first buffer's completion is stale.
        try player.play(samples: tone, sampleRate: 44_100)
        XCTAssertTrue(player.active)
        await fulfillment(of: [finishedOnce], timeout: 3)
        XCTAssertFalse(player.active)
        XCTAssertEqual(finishes, 1)

        // Stopping before the buffer ends suppresses the finished callback.
        try player.play(samples: tone, sampleRate: 44_100)
        player.stop()
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(finishes, 1)
        XCTAssertFalse(player.active)
    }

    // MARK: - Helpers

    private func temporaryAudioURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "PitchAudit-\(name)-\(UUID().uuidString).wav")
    }

    private func writeTone(to url: URL, seconds: Double, frequency: Double, rate: Double = 44_100,
                           amplitude: Float = 0.3) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let frames = AVAudioFrameCount((seconds * rate).rounded())
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData?.pointee)
        for index in 0..<Int(frames) {
            samples[index] = amplitude * Float(sin(2 * Double.pi * frequency * Double(index) / rate))
        }
        let output = try AVAudioFile(forWriting: url, settings: format.settings)
        try output.write(from: buffer)
    }
}
