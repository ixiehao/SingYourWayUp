import AVFoundation
import XCTest
@testable import SingYourWayUpCore
@testable import SingYourWayUp

final class TailRecoveryTests: XCTestCase {
    private let phrase = "The morning shines across the still blue sea"
    private let span = Span(1, 5)
    private let prefix = SpeechAnchor("the morning", Span(1.2, 2.8), probability: 0.85)
    private let ending = SpeechAnchor("shines across the still blue sea", Span(5.4, 7.2), probability: 0.91)

    func testEndingRecoveryRequiresBeginningAndAUniqueContiguousEnding() throws {
        let recovered = try XCTUnwrap(LyricAligner.matchedEnding(phrase, anchors: [prefix, ending],
                                                                current: span, before: 8))
        XCTAssertEqual(recovered, ending.span.end, accuracy: 0.0001)
        XCTAssertNil(LyricAligner.matchedEnding(phrase, anchors: [ending], current: span, before: 8))
        XCTAssertNil(LyricAligner.matchedEnding(phrase, anchors: [prefix, ending], current: span, before: 7))
        let repeated = SpeechAnchor(ending.text, Span(8.2, 9.8), probability: 0.94)
        XCTAssertNil(LyricAligner.matchedEnding(phrase, anchors: [prefix, ending, repeated], current: span, before: 10))
        let disjoint = [SpeechAnchor("shines across the still", Span(5.2, 5.9)), SpeechAnchor("blue sea", Span(7.1, 7.8))]
        XCTAssertNil(LyricAligner.matchedEnding(phrase, anchors: [prefix] + disjoint, current: span, before: 8))
        let unrelated = SpeechAnchor("shines across the still green sea", Span(5.4, 7.2), probability: 0.91)
        XCTAssertNil(LyricAligner.matchedEnding(phrase, anchors: [prefix, unrelated], current: span, before: 8))
    }

    func testEndingRecoveryRequiresReliableEvidenceAndRespectsExplicitJapaneseReadings() throws {
        let weak = SpeechAnchor(ending.text, ending.span, probability: 0.32)
        XCTAssertNil(LyricAligner.matchedEnding(phrase, anchors: [prefix, weak], current: span, before: 8))
        let displayed = "月《つき》がのぼり 朝《ひかり》がくる"
        let anchors = [
            SpeechAnchor("つきがのぼり", Span(1.2, 3.8)),
            SpeechAnchor("ひかりがくる", Span(5.1, 7.5)),
        ]
        XCTAssertNil(LyricAligner.matchedEnding(displayed, anchors: anchors, current: span, before: 8))
        let ending = try XCTUnwrap(LyricAligner.matchedEnding(displayed, anchors: anchors, current: span,
                                                             before: 8, japaneseReadings: true))
        XCTAssertEqual(ending, 7.5, accuracy: 0.0001)
    }

    func testOptionalTailRecoveryFromOriginalRecording() async throws {
        guard let path = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_TAIL_PROFILE"] else {
            throw XCTSkip("Set the isolated profile for the recording-specific tail check")
        }
        let profile = URL(fileURLWithPath: path)
        let library = try Library.load(from: profile.appending(path: "Library.json"))
        var song = try XCTUnwrap(library.songs.first { $0.id == library.current })
        song.phrases = Array(song.phrases.dropFirst(41).prefix(2))
        guard song.phrases.count == 2 else {
            XCTFail("The isolated profile must contain the expected adjacent lyrics")
            return
        }
        let index = 0
        let original = try XCTUnwrap(song.phrases[index].span)
        let next = try XCTUnwrap(song.phrases[index + 1].span)
        let rows = try await LocalAnalysis.recoverTimedEndings(song.phrases, song: song,
                                                               tools: WhisperTools.discover(in: profile), temporary: profile)
        let repaired = rows[index]
        let result = try XCTUnwrap(repaired.span)
        print("Original mix tail recovery: \(original.start)–\(original.end) → \(result.start)–\(result.end)")
        XCTAssertEqual(result.start, original.start)
        XCTAssertTrue((174.95...175.70).contains(result.end))
        XCTAssertLessThanOrEqual(result.end, next.start)
        XCTAssertEqual(repaired.source, .uncertain)
        XCTAssertEqual(repaired.issue, LocalAnalysis.recoveredEndingIssue)
        song.phrases[index].source = .manual
        let manual = try await LocalAnalysis.recoverTimedEndings(song.phrases, song: song,
                                                                 tools: WhisperTools.discover(in: profile), temporary: profile)
        XCTAssertEqual(manual[index], song.phrases[index])
    }

    func testTrimmingVocalSilencePreservesQuietHeldNotesAndManualTimes() throws {
        var levels = Array(repeating: Float(0.001), count: 550)
        levels.replaceSubrange(70..<170, with: repeatElement(Float(0.060), count: 100))
        levels.replaceSubrange(170..<210, with: repeatElement(Float(0.009), count: 40))
        levels[355] = 0.12
        let row = Phrase(sourceIDs: [], text: "A quiet held note", span: Span(0.65, 4.7), source: .uncertain)
        let edges = VocalEdges(levels: levels, detail: levels)
        let result = try XCTUnwrap(edges.trimSilentTails([row], preserving: []).first)
        XCTAssertEqual(result.span?.start, row.span?.start)
        XCTAssertEqual(try XCTUnwrap(result.span).end, 2.24, accuracy: 0.03)
        XCTAssertEqual(edges.trimSilentTails([row], preserving: [row.id]), [row])

        var recovered = row
        recovered.issue = LocalAnalysis.recoveredEndingIssue
        XCTAssertEqual(edges.trimSilentTails([recovered], preserving: []), [recovered])
        recovered.issue = TimedLyricCalibration.recoveredOpeningIssue
        XCTAssertEqual(edges.trimSilentTails([recovered], preserving: []), [recovered])
        levels.replaceSubrange(420..<466, with: repeatElement(Float(0.016), count: 46))
        let withLateVoice = VocalEdges(levels: levels, detail: levels)
        XCTAssertEqual(withLateVoice.trimSilentTails([row], preserving: []), [row])
    }

    func testTrimmingTerminalDigitalSilenceKeepsTheLastSamplesAndManualTimes() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = folder.appending(path: "stereo.wav")
        try writeTerminalSilenceRecording(audio)
        var song = Song(id: "stereo", audioURL: audio, duration: 8)
        let first = Phrase(sourceIDs: [], text: "First", span: Span(1, 3), source: .supplied)
        let last = Phrase(sourceIDs: [], text: "Second", span: Span(3.5, 7.7), source: .supplied)
        let rows = [first, last]
        song.phrases = rows
        let revised = try AudioFeatures.trimmingTerminalSilence(rows, song: song)
        XCTAssertEqual(revised[0], first)
        XCTAssertEqual(revised[1].span?.start, last.span?.start)
        XCTAssertEqual(try XCTUnwrap(revised[1].span?.end), 5.58, accuracy: 0.0001)
        XCTAssertEqual(revised[1].source, last.source)

        song.phrases[1].source = .manual
        XCTAssertEqual(try AudioFeatures.trimmingTerminalSilence(rows, song: song), rows)
        song.phrases = rows
        var review = rows
        review[1].source = .uncertain
        XCTAssertEqual(try AudioFeatures.trimmingTerminalSilence(review, song: song), review)
        review[1].source = .aligned
        review[1].issue = "Check the last line"
        XCTAssertEqual(try AudioFeatures.trimmingTerminalSilence(review, song: song), review)
    }

    func testTrimmingTerminalDigitalSilenceKeepsQuietStereoAndEntirelySilentTails() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let quiet = folder.appending(path: "quiet.wav")
        let silent = folder.appending(path: "silent.wav")
        try writeTerminalSilenceRecording(quiet, rightChannelTail: true)
        try writeTerminalSilenceRecording(silent, signalEnd: 1.5)
        let row = Phrase(sourceIDs: [], text: "Last", span: Span(3.5, 7.7), source: .aligned)
        for audio in [quiet, silent] {
            let song = Song(id: "terminal", audioURL: audio, duration: 8)
            XCTAssertEqual(try AudioFeatures.trimmingTerminalSilence([row], song: song), [row])
        }
    }

    private func writeTerminalSilenceRecording(_ url: URL, signalEnd: Double = 5.5, rightChannelTail: Bool = false) throws {
        let sampleRate = 16_000.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        let frames = AVAudioFrameCount(sampleRate * 8)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channels = try XCTUnwrap(buffer.floatChannelData)
        for frame in 0..<Int(frames) {
            channels[0][frame] = frame < Int(signalEnd * sampleRate) ? 0.05 : 0
            channels[1][frame] = 0
        }
        if rightChannelTail { channels[1][Int(7.68 * sampleRate) - 1] = 0.000_001 }
        var waveSettings = format.settings
        waveSettings[AVLinearPCMIsNonInterleaved] = false
        try AVAudioFile(forWriting: url, settings: waveSettings).write(from: buffer)
    }

    func testRecoverHeldTailOnlyWhileVoiceContinuesBeforeVerifiedNextLine() throws {
        var levels = Array(repeating: Float(0.001), count: 720)
        levels.replaceSubrange(180..<355, with: repeatElement(Float(0.09), count: 175))
        levels.replaceSubrange(355..<407, with: repeatElement(Float(0.024), count: 52))
        levels.replaceSubrange(490..<530, with: repeatElement(Float(0.12), count: 40))
        let phrases = [
            Phrase(sourceIDs: [], text: "First", span: Span(1.8, 3.4), source: .uncertain),
            Phrase(sourceIDs: [], text: "Second", span: Span(5.3, 7), source: .aligned),
        ]
        let edges = VocalEdges(levels: levels, detail: levels)
        let result = edges.extendContinuingTails(phrases, locked: [])
        XCTAssertEqual(try XCTUnwrap(result[0].span).end, 4.32, accuracy: 0.04)
        XCTAssertEqual(result[1], phrases[1])
        XCTAssertEqual(edges.extendContinuingTails(phrases, locked: [phrases[0].id]), phrases)
        var uncertain = phrases
        uncertain[1].source = .uncertain
        XCTAssertEqual(edges.extendContinuingTails(uncertain, locked: []), uncertain)
    }

    func testRepeatedLeadCallsRetainTheLaterEndingWhenResponsesAreMasked() throws {
        let phrase = "Shine now (come on) shine now (come on)"
        let early = SpeechAnchor("shine now", Span(5.2, 6.0), probability: 0.85)
        let late = SpeechAnchor("shine now", Span(8.0, 9.4), probability: 0.90)
        let window = Span(4.8, 10)
        XCTAssertTrue(LyricAligner.hasRepeatedCall(phrase))
        XCTAssertEqual(try XCTUnwrap(LyricAligner.chantedTail(phrase, anchors: [early, late], in: window)).end,
                       9.4, accuracy: 0.001)
        XCTAssertNil(LyricAligner.chantedTail(phrase, anchors: [early], in: window))
        XCTAssertNil(LyricAligner.chantedTail(phrase, anchors: [early, late], in: Span(4.8, 7.9)))
        XCTAssertFalse(LyricAligner.hasRepeatedCall("Shine now (come on) stay here (come on)"))
    }

    func testSustainedReleaseEndsBeforeLaterAccompanimentLeakage() throws {
        var levels = Array(repeating: Float(0.028), count: 1100)
        levels.replaceSubrange(816..<912, with: repeatElement(Float(0.16), count: 96))
        levels.replaceSubrange(940..<957, with: repeatElement(Float(0.10), count: 17))
        let edges = VocalEdges(levels: levels, detail: levels)
        let release = try XCTUnwrap(edges.vocalRelease(after: Span(8.52, 8.91), before: 10.45))
        XCTAssertEqual(release, 9.20, accuracy: 0.06)
        XCTAssertNil(edges.vocalRelease(after: Span(8.52, 8.91), before: 9.2))
    }

    func testKeepsTheFinalSyllableAfterAShortBreakBeforeTheNextLine() throws {
        var levels = Array(repeating: Float(0.003), count: 750)
        levels.replaceSubrange(320..<359, with: repeatElement(Float(0.095), count: 39))
        levels.replaceSubrange(397..<453, with: repeatElement(Float(0.135), count: 56))
        let rows = [
            Phrase(sourceIDs: [], text: "This ending has two parts", span: Span(1.8, 3.38), source: .uncertain),
            Phrase(sourceIDs: [], text: "The following line", span: Span(5.05, 7.10), source: .aligned)
        ]
        let edges = VocalEdges(levels: levels, detail: levels)
        let revised = edges.extendContinuingTails(rows, locked: [])
        XCTAssertEqual(try XCTUnwrap(revised[0].span).end, 4.61, accuracy: 0.06)
        XCTAssertEqual(revised[1], rows[1])
    }

    func testRepeatedJapaneseCallCanRetainItsEndingDespiteAConsonantError() throws {
        let phrase = "光れ (今) 光れ (今)"
        var anchors: [SpeechAnchor] = []
        for time in [5.2, 8.3] {
            anchors.append(SpeechAnchor("き", Span(time, time + 0.40), probability: 0.76))
            anchors.append(SpeechAnchor("か", Span(time + 0.40, time + 0.80), probability: 0.94))
            anchors.append(SpeechAnchor("れ", Span(time + 0.80, time + 1.30), probability: 0.92))
        }
        let window = Span(4.8, 10.4)
        XCTAssertNil(LyricAligner.chantedTail(phrase, anchors: anchors, in: window, japaneseReadings: true))
        let tail = LyricAligner.chantedTail(phrase, anchors: anchors, in: window, japaneseReadings: true,
                                           allowingOpeningSubstitution: true)
        XCTAssertEqual(try XCTUnwrap(tail).end, 9.60, accuracy: 0.001)
        XCTAssertNil(LyricAligner.chantedTail(phrase, anchors: Array(anchors.prefix(3)), in: window,
                                              japaneseReadings: true, allowingOpeningSubstitution: true))
    }
}
