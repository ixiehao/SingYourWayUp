import AVFoundation
import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class TightVocalJoinTests: XCTestCase {
    func testUntimedMandarinUsesASeparatedAttackWithoutMovingManualBounds() throws {
        var levels = Array(repeating: Float(0.001), count: 1_100)
        levels.replaceSubrange(130..<528, with: repeatElement(Float(0.12), count: 398))
        levels.replaceSubrange(570..<840, with: repeatElement(Float(0.17), count: 270))
        let vocals = VocalEdges(levels: levels, detail: levels)
        var before = Phrase(sourceIDs: [], text: "第一句", span: Span(1.30, 5), source: .uncertain)
        before.confidence = 0.89
        before.issue = TimedLyricCalibration.overlapIssue
        var after = Phrase(sourceIDs: [], text: "第二句", span: Span(5, 8.40), source: .uncertain)
        after.confidence = 0.72

        let adjusted = vocals.refineUntimedMandarin([before, after], locked: [])
        XCTAssertEqual(try XCTUnwrap(adjusted[0].span).end, 5.32, accuracy: 0.012)
        XCTAssertEqual(try XCTUnwrap(adjusted[1].span).start, 5.655, accuracy: 0.012)
        XCTAssertEqual(adjusted[0].source, .aligned)
        XCTAssertNil(adjusted[0].issue)
        XCTAssertEqual(adjusted[1].source, .uncertain)
        XCTAssertEqual(vocals.refineUntimedMandarin([before, after], locked: [after.id]).map(\.span), [before.span, after.span])
    }

    func testFinalReleaseNeedsVerifiedLastWordsBeforeASeparateAttack() throws {
        let lyric = "这是熟悉的远方"
        let words = ["熟", "悉", "的", "遠", "方"].enumerated().map { index, word in
            let time = 3 + Double(index) * 0.3
            return SpeechAnchor(word, Span(time, time + 0.21), probability: 0.91)
        }
        let matched = try XCTUnwrap(LocalAnalysis.matchingFinalWord(lyric, anchors: words, near: 4))
        XCTAssertEqual(matched, 4.2, accuracy: 0.001)
        XCTAssertNil(LocalAnalysis.matchingFinalWord("这是熟悉的家乡", anchors: words, near: 4))
        var levels = Array(repeating: Float(0.001), count: 1_000)
        levels.replaceSubrange(300..<541, with: repeatElement(Float(0.14), count: 241))
        levels.replaceSubrange(601..<775, with: repeatElement(Float(0.14), count: 174))
        let voices = VocalEdges(levels: levels, detail: levels)
        let release = try XCTUnwrap(voices.releaseAfterMatchedWord(matched, before: 7))
        XCTAssertTrue((5.41...5.56).contains(release))
    }

    func testPreviewOpeningRequiresTextAtBothEnds() throws {
        let lyric = "清晨的街道安静下来"
        let anchors = LyricAligner.tokens(lyric).enumerated().map { index, token in
            let start = 4.2 + Double(index) * 0.34
            return SpeechAnchor(token, Span(start, start + 0.25), probability: 0.96)
        }
        let phrase = Phrase(sourceIDs: [], text: lyric, span: nil, source: .uncertain)
        XCTAssertNotNil(try LocalAnalysis.previewOpening(phrase, observations: anchors, window: Span(0, 12), duration: 20))
        XCTAssertNil(try LocalAnalysis.previewOpening(phrase, observations: Array(anchors.dropLast(2)), window: Span(0, 12), duration: 20))
    }

    func testMissingMandarinLineNeedsBothPhoneticAndVocalEvidence() throws {
        let anchors = "胎 投 危 校 想 牽 扛".split(separator: " ").enumerated().map { index, word in
            let start = 10.4 + Double(index) * 0.5
            return SpeechAnchor(String(word), Span(start, start + 0.5), probability: 0.8)
        }
        let gap = Span(10, 14.6)
        let voiced = [Span(10.33, 11.9), Span(12.14, 14.18)]
        let matched = try XCTUnwrap(LocalAnalysis.mandarinGapTiming("抬头微笑向前看", in: gap, anchors: anchors, activity: voiced))
        XCTAssertEqual(matched.start, 10.29, accuracy: 0.001)
        XCTAssertEqual(matched.end, 14.26, accuracy: 0.001)
        var stretched = anchors
        stretched[stretched.count - 1] = SpeechAnchor("扛", Span(13.4, 14.6), probability: 0.8)
        XCTAssertEqual(LocalAnalysis.mandarinGapTiming("抬头微笑向前看", in: gap, anchors: stretched,
                                                      activity: voiced + [Span(14.47, 14.78)]), matched)
        XCTAssertNil(LocalAnalysis.mandarinGapTiming("抬头微笑向前看", in: gap, anchors: anchors, activity: []))
        XCTAssertNil(LocalAnalysis.mandarinGapTiming("难忘从前的时光", in: gap, anchors: anchors, activity: voiced))
        XCTAssertNil(LocalAnalysis.mandarinGapTiming("抬头微笑向前看", in: Span(10, 13.2), anchors: anchors, activity: voiced))
    }

    func testLongMandarinGapRescansOnlyAnIsolatedPassageAndRequiresAnIntactEnding() throws {
        let gap = Span(66.6, 77.1)
        let voice = Span(70.8, 75.2)
        let regions = [Span(66.4, 68.2), voice, Span(77.0, 77.5)]
        let windows = LocalAnalysis.mandarinGapRescanWindows(in: gap, activity: regions)
        XCTAssertEqual(windows.count, 2)
        let first = try XCTUnwrap(windows.first)
        let last = try XCTUnwrap(windows.last)
        XCTAssertEqual(first.start, 70.50, accuracy: 0.001)
        XCTAssertEqual(last.end, 75.75, accuracy: 0.001)
        XCTAssertTrue(LocalAnalysis.mandarinGapRescanWindows(in: gap, activity: regions + [Span(68.4, 69.2)]).isEmpty)

        let lyric = "你吃饱了直走看远处的光"
        let anchors = "你 只 饱 了 直 等 看 远 处 的 光".split(separator: " ").enumerated().map { index, word in
            let start = 70.9 + Double(index) * 0.31
            return SpeechAnchor(String(word), Span(start, start + 0.25), probability: 0.8)
        }
        XCTAssertNil(LocalAnalysis.mandarinGapTiming(lyric, in: gap, anchors: anchors, activity: [voice]))
        let matched = try XCTUnwrap(LocalAnalysis.mandarinGapTiming(lyric, in: gap, anchors: anchors, activity: [voice],
                                                                  allowApproximateOpening: true))
        XCTAssertEqual(matched.start, 70.76, accuracy: 0.001)
        XCTAssertEqual(matched.end, 75.28, accuracy: 0.001)
        XCTAssertNil(LocalAnalysis.mandarinGapTiming("你吃饱了直走看远处灯光", in: gap, anchors: anchors, activity: [voice],
                                                     allowApproximateOpening: true))
    }

    func testEarlierConsonantSetsBothSidesOfTheJoin() throws {
        var high = Array(repeating: Float(0.008), count: 200)
        high.replaceSubrange(91..<100, with: repeatElement(Float(0.046), count: 9))
        let edges = VocalEdges(levels: Array(repeating: 0.05, count: 200), detail: high)
        let phrases = [
            Phrase(sourceIDs: [], text: "First", span: Span(0.25, 1), source: .aligned),
            Phrase(sourceIDs: [], text: "Second", span: Span(1, 1.6), source: .aligned)
        ]
        let reviewed = edges.refineTightJoins(phrases)
        let end = try XCTUnwrap(reviewed[0].span?.end)
        let start = try XCTUnwrap(reviewed[1].span?.start)
        XCTAssertEqual(start, end, accuracy: 0.0001)
        XCTAssertGreaterThanOrEqual(start, 0.86)
        XCTAssertLessThanOrEqual(start, 0.92)
        XCTAssertEqual(reviewed[0].span?.start, 0.25)
        XCTAssertEqual(reviewed[1].span?.end, 1.6)
        XCTAssertEqual(edges.refineTightJoins(phrases, locked: [phrases[0].id]), phrases)

        var other = phrases
        other[0].span?.end = 0.77
        XCTAssertEqual(edges.refineTightJoins(other)[0].span?.end, 0.77)
        other[1].source = .uncertain
        other[1].confidence = 0.20
        XCTAssertEqual(edges.refineTightJoins(other), other)
    }

    func testIsolatedHighFrequencySpikeLeavesTheBoundaryAlone() {
        var high = Array(repeating: Float(0.008), count: 200)
        high[91] = 0.2
        let edges = VocalEdges(levels: Array(repeating: 0.05, count: 200), detail: high)
        XCTAssertNil(edges.tightOnset(near: 1))
    }

    func testLocalWordsMoveBothSidesWhenImportedStartCutsOffTheEnding() async throws {
        let original = """
        [00:05.000]<00:05.000>I watch the sunset glow<00:08.100>
        [00:08.000]<00:08.000>Then waves come rolling in<00:13.000>
        """
        let lyrics = try LyricImport.parse(Data(original.utf8), filename: "fixture.lrc", encoding: .utf8)
        var song = Song(id: "fixture", audioURL: URL(fileURLWithPath: "/unused.wav"), duration: 18)
        song.lyrics = lyrics
        song.phrases = LyricImport.phrases(from: lyrics, duration: song.duration)
        song.phrases[0].span = Span(5, 8.1)
        song.phrases[1].span = Span(8, 13)
        let anchors = [
            SpeechAnchor("the sunset glow", Span(7.6, 9.05), probability: 0.92),
            SpeechAnchor("then waves come", Span(9.08, 10.4), probability: 0.90),
        ]
        let work = FileManager.default.temporaryDirectory
        let reviewed = try await LocalAnalysis.recoverTimedJoins(song.phrases, song: song, observations: [anchors],
                                                                 tools: WhisperTools.discover(in: work), temporary: work)
        let end = try XCTUnwrap(reviewed[0].span?.end)
        let start = try XCTUnwrap(reviewed[1].span?.start)
        XCTAssertGreaterThan(end, 8.9)
        XCTAssertEqual(end, start, accuracy: 0.001)
        XCTAssertEqual(reviewed[0].span?.start, 5)
        XCTAssertEqual(reviewed[1].span?.end, 13)
        song.phrases[1].source = .manual
        let locked = try await LocalAnalysis.recoverTimedJoins(song.phrases, song: song, observations: [anchors],
                                                              tools: WhisperTools.discover(in: work), temporary: work)
        XCTAssertEqual(locked, song.phrases)
    }

    func testJoinRequiresUniqueOrderedWordsFromBothLines() {
        let window = Span(7, 12)
        let tail = SpeechAnchor("the sunset glow", Span(7.5, 8.6), probability: 0.92)
        let onset = SpeechAnchor("then waves come", Span(8.7, 9.7), probability: 0.91)
        let ending = "I watch the sunset glow"
        let opening = "Then waves come rolling in"
        XCTAssertNotNil(LyricAligner.matchedJoin(ending: ending, opening: opening, anchors: [tail, onset], near: window))
        XCTAssertNil(LyricAligner.matchedJoin(ending: ending, opening: opening, anchors: [tail], near: window))
        let repeatTail = SpeechAnchor(tail.text, Span(9.8, 10.8), probability: 0.94)
        let repeatOnset = SpeechAnchor(onset.text, Span(10.9, 11.8), probability: 0.93)
        XCTAssertNil(LyricAligner.matchedJoin(ending: ending, opening: opening,
                                            anchors: [tail, onset, repeatTail, repeatOnset], near: window))
    }

    func testMandarinEchoKeepsTheFirstOccurrenceInTheVerse() async throws {
        let lyrics = """
        [00:05.000]<00:05.000>穿过山谷听见风吹来<00:07.100>
        [00:09.900]<00:09.900>风吹来<00:12.000>
        """
        var song = Song(id: "echo", audioURL: URL(fileURLWithPath: "/unused.wav"), duration: 18)
        song.language = .zh
        song.lyrics = try LyricImport.parse(Data(lyrics.utf8), filename: "echo.lrc")
        song.phrases = LyricImport.phrases(from: song.lyrics!, duration: song.duration)
        song.phrases[0].source = .uncertain
        song.phrases[1].source = .uncertain
        let mix = [
            SpeechAnchor("穿过山谷听见", Span(6.4, 8.8), probability: 0.85),
            SpeechAnchor("风", Span(8.8, 9.15), probability: 0.11),
            SpeechAnchor("吹", Span(9.15, 9.60), probability: 0.92),
            SpeechAnchor("来", Span(9.60, 9.90), probability: 0.21),
            SpeechAnchor("风吹来", Span(10.10, 11.70), probability: 0.87),
        ]
        let vocal = [
            SpeechAnchor("穿过山谷听见", Span(6.42, 8.82), probability: 0.88),
            SpeechAnchor("丰吹来", Span(8.82, 9.95), probability: 0.90),
            SpeechAnchor("峰吹莱", Span(10.13, 11.68), probability: 0.88),
        ]
        let window = Span(7.5, 11.2)
        let verse = "穿过山谷听见风吹来"
        XCTAssertNil(LyricAligner.matchedMandarinTailRepeat(ending: verse, opening: "风吹来",
                                                           anchors: Array(mix.dropFirst()), near: window))
        XCTAssertNil(LyricAligner.matchedMandarinTailRepeat(ending: verse, opening: "风吹来",
                                                           anchors: Array(mix.dropLast()), near: window))
        let work = FileManager.default.temporaryDirectory
        let result = try await LocalAnalysis.recoverTimedJoins(song.phrases, song: song, observations: [mix, vocal],
                                                                tools: WhisperTools.discover(in: work), temporary: work)
        let previous = try XCTUnwrap(result[0].span)
        let response = try XCTUnwrap(result[1].span)
        XCTAssertEqual(previous.end, 9.950, accuracy: 0.001)
        XCTAssertEqual(response.start, 10.040, accuracy: 0.001)
        XCTAssertEqual(response.end, 12)
        XCTAssertLessThan(previous.end, response.start)
        song.phrases[0].source = .manual
        let locked = try await LocalAnalysis.recoverTimedJoins(song.phrases, song: song, observations: [mix, vocal],
                                                                tools: WhisperTools.discover(in: work), temporary: work)
        XCTAssertEqual(locked, song.phrases)
    }

    func testHalfSpeedEchoConfirmationUsesRecordingTime() async throws {
        guard AudioImport.ffmpeg != nil else { throw XCTSkip("FFmpeg is required for the optional half-speed check") }
        let work = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: work) }
        let audio = work.appending(path: "song.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 288_000))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData?.pointee)
        for index in 0..<Int(buffer.frameLength) { samples[index] = 0 }
        do {
            let file = try AVAudioFile(forWriting: audio, settings: format.settings)
            try file.write(from: buffer)
        }
        let helper = work.appending(path: "whisper-cli")
        let script = #"""
        #!/bin/sh
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -f) input="$2"; shift ;;
                -of) output="$2.json"; shift ;;
            esac
            shift
        done
        case "$input" in
            *half-speed.wav)
                cat > "$output" <<'JSON'
        {"transcription":[{"text":"穿过山谷听见丰吹来峰吹莱","offsets":{"from":3840,"to":14360},"tokens":[
            {"text":"穿过山谷听见","offsets":{"from":3840,"to":8640},"p":0.88},
            {"text":"丰吹来","offsets":{"from":8640,"to":10900},"p":0.88},
            {"text":"峰吹莱","offsets":{"from":11260,"to":14360},"p":0.88}
        ]}]}
        JSON
                ;;
            *) printf '{"transcription":[]}' > "$output" ;;
        esac
        """#
        try script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        var song = Song(id: "echo", audioURL: audio, duration: 18)
        song.language = .zh
        let lyrics = try LyricImport.parse(Data("""
        [00:05.000]<00:05.000>穿过山谷听见风吹来<00:07.100>
        [00:09.900]<00:09.900>风吹来<00:12.000>
        """.utf8), filename: "echo.lrc")
        song.lyrics = lyrics
        song.phrases = LyricImport.phrases(from: lyrics, duration: song.duration)
        song.phrases[0].source = .uncertain
        song.phrases[1].source = .uncertain
        let native = [
            SpeechAnchor("穿过山谷听见", Span(6.4, 8.8), probability: 0.85),
            SpeechAnchor("丰吹来", Span(8.8, 9.90), probability: 0.92),
            SpeechAnchor("峰吹莱", Span(10.10, 11.70), probability: 0.87),
        ]
        let tools = WhisperTools(helper: helper, model: work.appending(path: "unused-model"))
        let result = try await LocalAnalysis.recoverTimedJoins(song.phrases, song: song, observations: [native],
                                                                tools: tools, temporary: work)
        XCTAssertEqual(try XCTUnwrap(result[0].span).end, 9.950, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(result[1].span).start, 10.040, accuracy: 0.001)
    }

    func testLaterLyricDoesNotConfirmAnAttackInsideThePreviousLine() {
        let line = "The early birds will sing again"
        let heard = [SpeechAnchor("the early birds will sing", Span(158.94, 160.60), probability: 0.91)]
        XCTAssertFalse(LyricAligner.supportsOnset(line, anchors: heard, near: 157.04))
        XCTAssertTrue(LyricAligner.supportsOnset(line, anchors: heard, near: 158.80))
    }

    func testOpeningTimeCanRecoverMisrecognizedJapaneseKanaWithoutUsingOtherPhrases() throws {
        let heard = [SpeechAnchor("たしかにきぼうのおとがきこえた", Span(53.18, 56.70), probability: 0.91)]
        let phrase = "かすかにきぼうのおとがきこえた"
        let onset = try XCTUnwrap(LyricAligner.openingTime(phrase, anchors: heard, in: Span(52.8, 53.8),
                                                          japaneseReadings: true))
        XCTAssertEqual(onset, 53.18, accuracy: 0.02)
        XCTAssertNil(LyricAligner.openingTime(phrase, anchors: heard, in: Span(51, 52), japaneseReadings: true))
        XCTAssertNil(LyricAligner.openingTime("まったくちがうことば", anchors: heard, in: Span(52.8, 53.8),
                                            japaneseReadings: true))
    }

    func testWhisperKeepsGoodAnchorsWhenOneTokenHasTruncatedUTF8() throws {
        let json = """
        {"transcription":[{"text":"灯火",
          "offsets":{"from":0,"to":1000},
          "tokens":[
            {"text":"灯","offsets":{"from":100,"to":200},"t_dtw":10,"p":0.90},
            {"text":"BROKEN","offsets":{"from":200,"to":400},"t_dtw":20,"p":0.50},
            {"text":"火","offsets":{"from":400,"to":700},"t_dtw":40,"p":0.95}
          ]}]}
        """
        var data = Data(json.utf8)
        let token = try XCTUnwrap(data.range(of: Data("BROKEN".utf8)))
        data.replaceSubrange(token, with: [0xe3, 0x81])
        let anchors = try LocalAnalysis.parseWhisper(data)
        XCTAssertEqual(anchors.map(\.text), ["灯", "火"])
        XCTAssertEqual(anchors.map { $0.span.start }, [0.1, 0.4])
        XCTAssertThrowsError(try LocalAnalysis.parseWhisper(Data("{broken".utf8)))
    }

    func testWhisperRestoresOneCharacterSplitAcrossThreeTokens() throws {
        let json = """
        {"transcription":[{"text":"顔を見る","offsets":{"from":0,"to":1000},"tokens":[
        {"text":"ONE","offsets":{"from":100,"to":130},"t_dtw":10,"p":0.85},
        {"text":"TWO","offsets":{"from":130,"to":170},"t_dtw":13,"p":0.91},
        {"text":"THREE","offsets":{"from":170,"to":210},"t_dtw":17,"p":0.96},
        {"text":"を見る","offsets":{"from":210,"to":700},"t_dtw":21,"p":0.96}
        ]}]}
        """
        var data = Data(json.utf8)
        for (label, byte) in zip(["ONE", "TWO", "THREE"], "顔".utf8) {
            data.replaceSubrange(try XCTUnwrap(data.range(of: Data(label.utf8))), with: [byte])
        }
        let tokens = try LocalAnalysis.parseWhisper(data)
        XCTAssertEqual(tokens.map(\.text), ["顔", "を見る"])
        XCTAssertEqual(tokens[0].span, Span(0.10, 0.21))
        XCTAssertEqual(tokens[0].probability, 0.85)
    }

    func testTightJoinsInReferenceVocalStem() throws {
        guard let location = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_VOCAL_STEM"] else {
            throw XCTSkip("Set a local time-preserving vocal stem")
        }
        let edges = try VocalEdges(url: URL(fileURLWithPath: location))
        for (old, expected) in [(62.475, 62.405), (108.94, 108.845)] {
            let onset = try XCTUnwrap(edges.tightOnset(near: old))
            XCTAssertEqual(onset, expected, accuracy: 0.07)
            XCTAssertLessThan(onset, old - 0.015)
            print("Tight join \(old) → \(onset)")
        }
    }

    func testRecordedChineseIntroFindsTheFirstTwoWordsBeforeThePartialMatches() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let profile = env["SINGYOURWAYUP_QA_CHINESE_INTRO_PROFILE"] else {
            throw XCTSkip("Set the local recording profile for the Mandarin opening")
        }
        let library = try Library.load(from: URL(fileURLWithPath: profile))
        let song = try XCTUnwrap(library.songs.first)
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let tools = WhisperTools.discover(in: temporary)
        let reviewed = try await LocalAnalysis.recoverTimedOpenings(song.phrases, song: song, tools: tools,
                                                                  temporary: temporary, introOnly: true)
        let first = try XCTUnwrap(reviewed.first?.span)
        let second = try XCTUnwrap(reviewed.dropFirst().first?.span)
        print("Mandarin opening: \(first.start)–\(first.end), \(second.start)–\(second.end)")
        XCTAssertEqual(first.start, 25.17, accuracy: 0.32)
        XCTAssertEqual(second.start, 30.57, accuracy: 0.32)
        XCTAssertLessThan(first.end, second.start)
    }

    @MainActor
    func testTimedPairRunsTheProductionAlignment() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let audio = environment["SINGYOURWAYUP_QA_TIGHT_AUDIO"],
              let lyrics = environment["SINGYOURWAYUP_QA_TIGHT_LYRIC"],
              let profile = environment["SINGYOURWAYUP_DATA_DIR"] else {
            throw XCTSkip("Set a local timed lyric pair and an isolated profile")
        }
        let model = PracticeModel()
        XCTAssertEqual(model.storeURL.deletingLastPathComponent().path, profile)
        model.ingest([URL(fileURLWithPath: audio), URL(fileURLWithPath: lyrics)])
        await model.loadJob?.value
        XCTAssertTrue(model.playable, model.message.map { String(localized: $0) } ?? "")
        let original = model.phrases.map(\.text)
        if model.analysisJob == nil { model.startAlignment() }
        await model.analysisJob?.value
        let record = try XCTUnwrap(model.song?.analysis, model.notice.map { String(localized: $0) } ?? "")
        XCTAssertEqual(record.timingVersion, LocalAnalysis.timingVersion)
        XCTAssertEqual(model.phrases.map(\.text), original)
        let intervals = model.phrases.compactMap(\.span)
        XCTAssertFalse(intervals.isEmpty)
        let tight = zip(intervals, intervals.dropFirst()).filter { $1.start - $0.end <= Practice.tightJoinGap }
        let overlap = tight.filter { $0.end > $1.start + 0.01 }.count
        let review = model.phrases.filter { $0.source == .uncertain }.count
        print("PAIR rows=\(original.count) playable=\(intervals.count) tight=\(tight.count) overlap=\(overlap) needsReview=\(review) backend=\(record.backend)")
    }
}
