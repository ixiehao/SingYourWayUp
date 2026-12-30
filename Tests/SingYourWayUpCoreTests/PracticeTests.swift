import AVFoundation
import Foundation
import CryptoKit
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class PracticeTests: XCTestCase {
    func testLRCWordMarkersOffsetsAndRepeats() throws {
        let input = """
        [offset:+100]
        [ar:测试]
        [00:02.01][00:07.010]<00:02.01>再一次<00:03.10>
        [00:04.00]
        [00:12.99]越界
        """
        let data = try XCTUnwrap(input.data(using: .utf16))
        let lyrics = try LyricImport.parse(data, filename: "练习.lrc")
        XCTAssertEqual(lyrics.encoding, .utf16)
        XCTAssertEqual(lyrics.lines.map(\.text), ["再一次", "再一次", "越界"])
        XCTAssertEqual(lyrics.lines[0].start ?? 0, 2.11, accuracy: .ulpOfOne * 8)
        XCTAssertEqual(lyrics.lines[1].words.last ?? 0, 8.20, accuracy: 0.001)
        let rows = LyricImport.phrases(from: lyrics, duration: 12)
        XCTAssertEqual(rows[0].span?.end ?? 0, 3.2, accuracy: 0.001)
        XCTAssertEqual(rows[1].source, .supplied)
        XCTAssertNil(rows[2].span)
    }

    func testUTF16WithoutBOMExplicitDecodingValidatesByteOrder() throws {
        let source = "[00:01.00]灯が見える\n[00:05.00]もう一度歌う\n"
        let little = try XCTUnwrap(source.data(using: .utf16LittleEndian))
        let big = try XCTUnwrap(source.data(using: .utf16BigEndian))
        for data in [little, big] {
            let lyrics = try LyricImport.parse(data, filename: "u16.lrc", encoding: .utf16)
            XCTAssertEqual(lyrics.encoding, .utf16)
            XCTAssertEqual(lyrics.lines.map(\.text), ["灯が見える", "もう一度歌う"])
            XCTAssertEqual(lyrics.lines.compactMap(\.start), [1, 5])
        }
        XCTAssertThrowsError(try LyricImport.parse(little, filename: "u16.lrc", encoding: .automatic))
        XCTAssertThrowsError(try LyricImport.parse(Data([0x00, 0x01, 0x02, 0x03, 0x04]), filename: "bad.lrc", encoding: .utf16))
        XCTAssertThrowsError(try LyricImport.parse(Data([0x00, 0x01, 0x00, 0x02]), filename: "bad.lrc", encoding: .utf16))
        let midBOM = "[00:01.00]灯が見える\n\u{feff}[00:05.00]もう一度歌う\n"
        let bomLyrics = try LyricImport.parse(Data(midBOM.utf8), filename: "bom.lrc")
        XCTAssertEqual(bomLyrics.lines.map(\.text), ["灯が見える", "もう一度歌う"])
        XCTAssertEqual(bomLyrics.lines.compactMap(\.start), [1, 5])
    }

    func testLocalProcessTimeoutAndCancellationKillSignalIgnoringChild() async throws {
        let start = Date()
        do {
            try await LocalProcess().run(executable: URL(fileURLWithPath: "/bin/sh"),
                                         args: ["-c", "trap '' TERM; sleep 30"], timeout: 0.3)
            XCTFail("Expected the helper to time out")
        } catch LocalProcessError.timedOut {
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)

        let cancelledAt = Date()
        let task = Task {
            try await LocalProcess().run(executable: URL(fileURLWithPath: "/bin/sh"),
                                         args: ["-c", "trap '' TERM; sleep 30"], timeout: 60)
        }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected cancellation error: \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(cancelledAt), 8)
    }

    func testMarkdownPreservesSourceAndPlainOrder() throws {
        let input = "---\r\ntitle: Song\r\n---\r\n# Song\r\n[Chorus]\r\n**光**\r\n星\r\n~~~js\r\ncode\r\n~~~\r\n\r\n천천히\r\n"
        for suffix in ["md", "markdown"] {
            let lyrics = try LyricImport.parse(Data(input.utf8), filename: "歌词.\(suffix)")
            XCTAssertEqual(lyrics.original, input)
            XCTAssertEqual(lyrics.lines.map(\.text), ["光", "星", "천천히"])
            XCTAssertEqual(lyrics.lines.map(\.number), [6, 7, 12])
            XCTAssertNil(LyricImport.phrases(from: lyrics, duration: 50)[0].span)
        }
    }

    func testVTTNotesAndOverlappingSRT() throws {
        let vtt = """
        WEBVTT

        NOTE example
        Text here is a comment.

        demo-1
        00:01.250 --> 00:03.000 line:80%
        <v 某人>星光 &amp; 远方

        next
        00:02.000 --> 00:04.001
        <c>もう一度</c>
        次へ
        """
        let lyrics = try LyricImport.parse(Data(vtt.utf8), filename: "demo.vtt")
        XCTAssertEqual(lyrics.lines.map(\.text), ["星光 & 远方", "もう一度\n次へ"])
        let rows = LyricImport.phrases(from: lyrics, duration: 6)
        XCTAssertEqual(rows[1].span, Span(2, 4.001))
        XCTAssertEqual(rows[1].issue, "与前一句时间重叠")
        let srt = "1\n00:00:01,100 --> 00:00:02,090\nwe sing\n\n2\ninvalid\nthis won't import"
        let parsed = try LyricImport.parse(Data(srt.utf8), filename: "demo.srt")
        XCTAssertEqual(parsed.lines.first?.end, 2.09)
        XCTAssertEqual(parsed.warnings.count, 1)
    }

    func testAlignmentPreservesOriginalAccommodatesGapAndMismatchedRow() throws {
        let lines = ["星光 lights the shore", "もう一度", "THIS ENTIRE LINE IS MISSING", "작은 별", "星光 lights the shore"]
        let phrases = lines.map { Phrase(sourceIDs: [], text: $0, span: nil, source: .uncertain) }
        let anchors = [
            SpeechAnchor("星光 lights the shore", Span(2.0, 3.6)),
            SpeechAnchor("もう一度", Span(4.5, 6.0)),
            SpeechAnchor("작은 별", Span(14.0, 15.9)),
            SpeechAnchor("星光 lights the shore", Span(17.0, 19.0))
        ]
        let result = try LyricAligner.align(phrases: phrases, anchors: anchors, duration: 20)
        XCTAssertEqual(result.map(\.id), phrases.map(\.id))
        XCTAssertEqual(result.map(\.text), lines)
        XCTAssertEqual(result[0].span?.start, 2)
        XCTAssertNil(result[2].span)
        XCTAssertEqual(result[2].source, .uncertain)
        XCTAssertEqual(result[3].span?.start, 14)
        XCTAssertEqual(result[4].span?.end, 19)
    }

    func testAlignmentRejectsRepeatedWordsWithCollapsedTimestamps() throws {
        let words = "sing with me sing with me sing with me"
        let phrase = Phrase(sourceIDs: [], text: words, span: nil, source: .uncertain)
        let collapsed = try LyricAligner.align(phrases: [phrase],
                                              anchors: [SpeechAnchor(words, Span(2, 2.25))], duration: 10)
        XCTAssertEqual(collapsed.first?.source, .uncertain)
        XCTAssertNil(collapsed.first?.span)
        let clear = try LyricAligner.align(phrases: [phrase],
                                          anchors: [SpeechAnchor(words, Span(2, 3.8))], duration: 10)
        XCTAssertEqual(clear.first?.source, .aligned)
        XCTAssertEqual(clear.first?.span, Span(2, 3.8))
    }

    func testEarlierOpeningRequiresUniquePrefixAndAudibleEnding() throws {
        let words = "夜空に星が光る"
        let prefix = [SpeechAnchor("夜", Span(99.7, 100.2), probability: 0.12),
                      SpeechAnchor("空", Span(100.2, 101.1), probability: 0.99)]
        let ending = SpeechAnchor("光る", Span(106.1, 107.2), probability: 0.98)
        let start = Span(98.1, 101.8)
        let end = Span(105.2, 108)
        XCTAssertEqual(LyricAligner.matchedOnset(words, anchors: prefix + [ending], startingIn: start, endingIn: end), 99.7)
        XCTAssertNil(LyricAligner.matchedOnset(words, anchors: prefix, startingIn: start, endingIn: end))
        let duplicate = [SpeechAnchor("夜", Span(98.2, 98.6)), SpeechAnchor("空", Span(98.6, 99.4))]
        XCTAssertNil(LyricAligner.matchedOnset(words, anchors: duplicate + prefix + [ending], startingIn: start, endingIn: end))
        if let path = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_JAPANESE_CHORUS_EVIDENCE"] {
            let observed = try LocalAnalysis.parseWhisper(Data(contentsOf: URL(fileURLWithPath: path))).map {
                SpeechAnchor($0.text, Span($0.span.start + 92, $0.span.end + 92), probability: $0.probability)
            }
            let onset = try XCTUnwrap(LyricAligner.matchedOnset(words, anchors: observed, startingIn: start, endingIn: end))
            XCTAssertEqual(onset, 99.76, accuracy: 0.08)
        }
    }

    func testSeparateRepeatWhenRecognitionCollapsesDistinctOriginalTimes() {
        let first = Phrase(sourceIDs: [UUID()], text: "また歌おうよ", span: Span(169.51, 172.01), source: .supplied)
        let second = Phrase(sourceIDs: [UUID()], text: first.text, span: Span(172.01, 173.59), source: .supplied)
        let next = Phrase(sourceIDs: [UUID()], text: "この歌のまま", span: Span(174.675, 178), source: .aligned)
        var observed = [first, second, next]
        observed[0].span = Span(171.1, 173.59)
        observed[1].span = Span(171.14, 174.64)
        let result = TimedLyricCalibration.separateCollapsedRepeats(observed, imported: [first, second, next], duration: 190)
        XCTAssertEqual(result[1].span?.start ?? 0, 173.60, accuracy: 0.001)
        XCTAssertEqual(result[1].span?.end, next.span?.start)
        XCTAssertEqual(result[1].source, .uncertain)
        observed[1].source = .manual
        XCTAssertEqual(TimedLyricCalibration.separateCollapsedRepeats(observed, imported: [first, second, next], duration: 190), observed)
    }

    func testTimedTracksRestoreAnOutOfOrderAutomaticRow() throws {
        let reference = [98.82, 102.01, 105.17, 108.23, 110.97].map {
            Phrase(sourceIDs: [UUID()], text: "行 \($0)", span: Span($0, $0 + 2.5), source: .supplied)
        }
        var observed = reference
        observed[0].source = .aligned
        observed[1].span = Span(113.44, 115.89)
        observed[1].source = .uncertain
        observed[2].span = Span(105.36, 108.27)
        observed[2].source = .uncertain
        let repaired = TimedLyricCalibration.restoreReversedTimedRows(observed, imported: reference, duration: 190)
        XCTAssertEqual(repaired[1].span, reference[1].span)
        XCTAssertEqual(repaired[2], observed[2])

        observed[1].source = .aligned
        observed[1].confidence = 0.94
        XCTAssertEqual(TimedLyricCalibration.restoreReversedTimedRows(observed, imported: reference, duration: 190), observed)
        observed[3].source = .aligned
        let corroborated = TimedLyricCalibration.restoreReversedTimedRows(observed, imported: reference, duration: 190)
        XCTAssertEqual(corroborated[1].span, reference[1].span)
        XCTAssertEqual(corroborated[1].source, .uncertain)
        XCTAssertNil(corroborated[1].confidence)
        observed[1].source = .manual
        XCTAssertEqual(TimedLyricCalibration.restoreReversedTimedRows(observed, imported: reference, duration: 190), observed)

        if let profile = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_REVERSED_PROFILE"] {
            let path = URL(fileURLWithPath: profile).appending(path: "Library.json")
            let library = try Library.load(from: path)
            let song = try XCTUnwrap(library.songs.first { $0.id == library.current })
            let rows = LyricImport.phrases(from: try XCTUnwrap(song.lyrics), duration: song.duration)
            let corrected = TimedLyricCalibration.restoreReversedTimedRows(song.phrases, imported: rows, duration: song.duration)
            let playable = TimedLyricCalibration.clipAutomaticOverlaps(corrected)
            for row in playable {
                let span = try XCTUnwrap(row.span)
                XCTAssertEqual(LyricTimeline.at(span.start + 0.014, in: playable)?.id, row.id, row.text)
                XCTAssertEqual(LyricTimeline.at(span.end - 0.014, in: playable)?.id, row.id, row.text)
            }
            let restored = try XCTUnwrap(playable.first { $0.text == "高鳴る鼓動に" }?.span)
            print("Repaired \(playable.count) rows: \(restored.start)–\(restored.end)")
        }
    }

    func testTimedOpeningRejectsALateMatchEvenWhenTheNextRowIsPartial() throws {
        let reference = [25.11, 29.64, 34.67, 40.21].map {
            Phrase(sourceIDs: [UUID()], text: "行 \($0)", span: Span($0, $0 + 4), source: .supplied)
        }
        var observed = reference
        observed[0].span = Span(48.10, 50)
        observed[0].source = .aligned
        observed[0].confidence = 0.99
        observed[1].span = Span(32.02, 34.01)
        observed[1].source = .uncertain
        observed[2].span = Span(35.355, 40.24)
        observed[2].source = .aligned
        observed[3].span = Span(40.555, 44.80)
        observed[3].source = .aligned

        let restored = TimedLyricCalibration.restoreReversedTimedRows(observed, imported: reference, duration: 200)
        XCTAssertEqual(try XCTUnwrap(restored[0].span).start, 25.795, accuracy: 0.001)
        XCTAssertEqual(restored[0].source, .uncertain)
        XCTAssertNil(restored[0].confidence)
        XCTAssertEqual(Array(restored.dropFirst()), Array(observed.dropFirst()))

        observed[3].span = Span(42.30, 46.00)
        XCTAssertEqual(TimedLyricCalibration.restoreReversedTimedRows(observed, imported: reference, duration: 200), observed)
    }

    func testRecoverEarlierOnsetFromOpenedTrackContext() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let profile = env["SINGYOURWAYUP_QA_OPENING_PROFILE"], let expected = env["SINGYOURWAYUP_QA_JAPANESE_CHORUS_START"].flatMap(Double.init) else {
            throw XCTSkip("Set the Japanese track profile and reference chorus onset")
        }
        let root = URL(fileURLWithPath: profile)
        let library = try Library.load(from: root.appending(path: "Library.json"))
        let song = try XCTUnwrap(library.songs.first(where: { $0.id == library.current }))
        let result = try await LocalAnalysis.recoverTimedOpenings(song.phrases, song: song, tools: WhisperTools.discover(in: root), temporary: root)
        let chorus = try XCTUnwrap(result.first { $0.text == "夜空に星が光る" }?.span)
        print("Recovered chorus: \(chorus.start)–\(chorus.end)")
        XCTAssertEqual(chorus.start, expected, accuracy: 1.2)
    }

    func testBilingualLRCExcludesCreditsAndKeepsShiftedTranslationWithOriginal() throws {
        let source = """
        [00:00]星祭 - Demo
        [00:00]词：Demo
        [00:00]曲：Demo
        [00:00]星のうたを覚えた
        [00:05]我记住了星之歌
        [00:05]夜の窓を開けた
        [00:09]我推开夜晚的窗
        [00:09]遠くから風が来る
        [00:13]远处有风吹来
        """
        let lyrics = try LyricImport.parse(Data(source.utf8), filename: "星祭.lrc")
        let phrases = LyricImport.phrases(from: lyrics, duration: 16)
        XCTAssertEqual(phrases.count, 3)
        XCTAssertEqual(phrases.map(\.text), ["星のうたを覚えた", "夜の窓を開けた", "遠くから風が来る"])
        XCTAssertEqual(phrases.map(\.translation), ["我记住了星之歌", "我推开夜晚的窗", "远处有风吹来"])
        XCTAssertEqual(phrases.map { $0.span?.start }, [0, 5, 9])
        XCTAssertTrue(lyrics.original.contains("词：Demo"))
        XCTAssertEqual(LyricTimeline.at(5.25, in: phrases)?.id, phrases[1].id)
    }

    func testCalibrationUsesNearbyOffsetsWithoutInventingConfidence() {
        let imported = [0.0, 4, 8, 12].map {
            Phrase(sourceIDs: [], text: "sample", span: Span($0, $0 + 3), source: .estimated)
        }
        var measured = imported
        for index in [0, 1, 3] {
            measured[index].span = imported[index].span.map { Span($0.start + 0.9, $0.end + 0.9) }
            measured[index].source = .aligned
        }
        measured[2].span = nil
        measured[2].source = .uncertain
        let updated = TimedLyricCalibration.applying(imported: imported, observed: measured, duration: 16)
        XCTAssertEqual(updated[2].span?.start ?? 0, 8.9, accuracy: 0.001)
        XCTAssertEqual(updated[2].source, .uncertain)
        XCTAssertEqual(updated[2].issue, "待校准 · 按相邻句估算")
        XCTAssertEqual(updated[3].span, measured[3].span)
    }

    func testFirstLyricAnchorUsesOriginalTimingAndKeepsConfirmedRows() throws {
        let imported = [9.0, 14.0, 20.0, 24.0].map { start in
            Phrase(sourceIDs: [UUID()], text: "line", span: Span(start, start + 2), source: .supplied)
        }
        var current = imported
        current[1].span = Span(11, 13)
        current[1].source = .uncertain
        current[2].span = Span(16, 18)
        current[2].source = .aligned
        current[3].span = Span(21, 23)
        current[3].source = .manual

        let updated = try XCTUnwrap(TimedLyricCalibration.anchoringFirst(current, imported: imported,
                                                                         onset: 4, duration: 30))
        XCTAssertEqual(updated[0].span, Span(4, 6))
        XCTAssertEqual(updated[0].source, .manual)
        XCTAssertEqual(updated[1].span, Span(9, 11))
        XCTAssertEqual(updated[1].source, .uncertain)
        XCTAssertEqual(Array(updated.suffix(2)), Array(current.suffix(2)))
        XCTAssertEqual(TimedLyricCalibration.anchoringFirst(updated, imported: imported, onset: 4, duration: 30), updated)
        XCTAssertNil(TimedLyricCalibration.anchoringFirst(current, imported: imported, onset: 17, duration: 30))
    }

    func testBilingualLRCTranslationFirstAndRealCodeSwitching() throws {
        let shared = "[00:02]群星闪耀\n[00:02]星がひかる\n[00:07]今天歌唱\n[00:07]今日は歌おう"
        let paired = try LyricImport.parse(Data(shared.utf8), filename: "shared.lrc")
        let rows = LyricImport.phrases(from: paired, duration: 14)
        XCTAssertEqual(rows.map(\.text), ["星がひかる", "今日は歌おう"])
        XCTAssertEqual(rows.map(\.translation), ["群星闪耀", "今天歌唱"])

        let mixed = "[00:01]就这样唱吧\n[00:04]Let's sing together\n[00:07]像一场梦一样\n[00:10]We'll find our way"
        let independent = try LyricImport.parse(Data(mixed.utf8), filename: "mixed.lrc")
        XCTAssertEqual(LyricImport.phrases(from: independent, duration: 14).count, 4)
    }

    func testBilingualLRCMovesShiftedTranslationBackAcrossInstrumental() throws {
        let source = """
        [00:01]星がひかる
        [00:05]群星闪耀
        [00:05]今日は歌おう
        [00:40]今天一起唱歌
        [00:40]遠くから風が来る
        [00:46]风从远方吹来
        """
        let lyrics = try LyricImport.parse(Data(source.utf8), filename: "shifted.lrc")
        let rows = LyricImport.phrases(from: lyrics, duration: 48)
        XCTAssertEqual(rows.map(\.text), ["星がひかる", "今日は歌おう", "遠くから風が来る"])
        XCTAssertEqual(rows.map(\.translation), ["群星闪耀", "今天一起唱歌", "风从远方吹来"])
        XCTAssertEqual(rows.map { $0.span?.start }, [1, 5, 40])
    }

    func testLRCHeaderAttributionAndSeparatorsAreKeptOutOfPractice() throws {
        let source = """
        [00:00.00]朝の歌 - 示例歌手
        [00:00.50]示例公司享有本翻译作品的著作权
        [00:00.50]词：示例作者
        [00:01.00]//
        [00:01.00]曲：示例作者
        [00:01.51]//
        [00:01.51]朝の光が窓にさす
        [00:04.70]晨光洒进窗边
        [00:04.70]風が頬をなでてゆく
        [00:07.82]微风轻抚脸庞
        [00:07.82]今日も歌おう
        [00:20.76]今天也来歌唱
        [00:23.99]-
        """
        let lyrics = try LyricImport.parse(Data(source.utf8), filename: "credits.lrc")
        let rows = LyricImport.phrases(from: lyrics, duration: 25)
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.first?.text, "朝の光が窓にさす")
        XCTAssertEqual(rows.first?.translation, "晨光洒进窗边")
        XCTAssertTrue(lyrics.original.contains("示例公司享有本翻译作品的著作权"))
    }

    func testRightsNoticeIsOmittedFromNewAndSavedPracticeLyrics() throws {
        let notice = "「版权所有未经许可请勿使用」"
        let source = "[00:01.435]\(notice)\n[00:01.466]风吹过山间\n[00:05.000]远方有微光"
        let lyrics = try LyricImport.parse(Data(source.utf8), filename: "sample.lrc")
        let usable = LyricImport.phrases(from: lyrics, duration: 10)
        XCTAssertEqual(usable.map(\.text), ["风吹过山间", "远方有微光"])
        let noticeLine = try XCTUnwrap(lyrics.lines.first(where: { $0.text == notice }))
        let old = Phrase(sourceIDs: [noticeLine.id], text: notice, span: nil, source: .uncertain)
        var saved = Song(id: "sample", audioURL: URL(fileURLWithPath: "/sample.wav"), duration: 10)
        saved.lyrics = lyrics
        saved.selected = old.id
        saved.phrases = [old] + usable
        LyricImport.removeLegacyRichLRCMetadata(from: &saved)
        XCTAssertEqual(saved.phrases, usable)
        XCTAssertEqual(saved.selected, usable.first?.id)
        XCTAssertEqual(saved.lyrics?.original, source)
    }

    func testMetadataOnlyLegacyLyricsAreClearedInsteadOfLeftEmpty() throws {
        let raw1 = "{\"t\":-1,\"c\":[{\"tx\":\"作词: \"},{\"tx\":\"Writer\"}]}"
        let raw2 = "{\"t\":-1,\"c\":[{\"tx\":\"作曲: \"},{\"tx\":\"Composer\"}]}"
        var lyrics = try LyricImport.parse(Data("[00:05.00]第一句真正歌词\n".utf8), filename: "legacy.lrc")
        lyrics.lines = [SourceLine(number: 1, paragraph: 0, text: raw1),
                        SourceLine(number: 2, paragraph: 0, text: raw2)]
        var song = Song(id: "legacy-credits", audioURL: URL(fileURLWithPath: "/legacy.wav"), duration: 30)
        song.lyrics = lyrics
        let old = Phrase(sourceIDs: [lyrics.lines[0].id], text: raw1, span: nil, source: .uncertain, issue: "待自动对齐")
        song.phrases = [old]
        song.selected = old.id
        LyricImport.removeLegacyRichLRCMetadata(from: &song)
        XCTAssertNil(song.lyrics)
        XCTAssertTrue(song.phrases.isEmpty)
        XCTAssertNil(song.selected)
    }

    func testRichLRCUsesItsTextAndTimingWithoutSingingTheCreditHeader() throws {
        let input = """
        {"t":-1,"c":[{"tx":"作词: "},{"tx":"Writer"}]}
        {"t":0,"c":[{"tx":"作词: "},{"tx":"示例作者","li":"https://example.com/image"}]}
        [00:00.966]朝の光が窓にさす
        {"t":3516,"c":[{"tx":"風が頬を"},{"tx":"なでてゆく"}]}
        """
        let lyrics = try LyricImport.parse(Data(input.utf8), filename: "rich.lrc")
        let rows = LyricImport.phrases(from: lyrics, duration: 10)
        XCTAssertEqual(rows.map(\.text), ["朝の光が窓にさす", "風が頬をなでてゆく"])
        XCTAssertEqual(rows.map { $0.span?.start }, [0.966, 3.516])
        XCTAssertTrue(lyrics.original.contains("https://example.com/image"))
    }

    func testRichLRCWithOnlyNegativeTimestampCreditsHasNoLyrics() {
        let input = """
        {"t":-1,"c":[{"tx":"作词: "},{"tx":"Writer"}]}
        {"t":-1,"c":[{"tx":"作曲: "},{"tx":"Composer"}]}
        """
        XCTAssertThrowsError(try LyricImport.parse(Data(input.utf8), filename: "credits.lrc")) { error in
            guard case LyricError.empty = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testAlbumSidecarDoesNotSingTitleOrInstrumentalPlaceholder() throws {
        let titled = "[00:00.33]朝の歌 - 示例歌手\n[00:01.71]朝の光が窓にさす"
        let chinese = try LyricImport.parse(Data(titled.utf8), filename: "朝の歌 - 示例歌手.lrc")
        let rows = LyricImport.phrases(from: chinese, duration: 100)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.span?.start, 1.71)
        XCTAssertEqual(chinese.original, titled)

        for marker in ["纯音乐，请欣赏", "Instrumental Only", "No Vocals"] {
            let music = try LyricImport.parse(Data("[00:01.50]\(marker)".utf8), filename: "instrumental.lrc")
            XCTAssertTrue(LyricImport.phrases(from: music, duration: 100).isEmpty)
        }
        let sungTitle = try LyricImport.parse(Data("[00:00.3]试唱\n[00:02.50]第二句".utf8), filename: "试唱.lrc")
        XCTAssertEqual(LyricImport.phrases(from: sungTitle, duration: 10).count, 2)
    }

    @MainActor
    func testOpenedSongSyncAndEditing() async throws {
        guard ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_OPENED_SONG"] == "1",
              let dir = ProcessInfo.processInfo.environment["SINGYOURWAYUP_DATA_DIR"] else {
            throw XCTSkip("Set the isolated opened-track profile before running this local validation")
        }
        let model = PracticeModel()
        let song = try XCTUnwrap(model.song)
        XCTAssertEqual(model.storeURL.deletingLastPathComponent().path, dir)
        XCTAssertGreaterThan(song.duration, 240)
        XCTAssertFalse(model.missingAudio)
        XCTAssertGreaterThan(model.phrases.filter { $0.translation != nil }.count, 40)
        XCTAssertLessThan(model.phrases.count, 65)
        await model.analysisJob?.value
        let analysis = try XCTUnwrap(model.song?.analysis)
        XCTAssertEqual(analysis.timingVersion, LocalAnalysis.timingVersion, model.notice.map { String(localized: $0) } ?? "")
        if ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_AUTOMATIC_VOCALS"] == "1" {
            XCTAssertNil(song.vocalReferenceURL)
            XCTAssertNil(model.song?.vocalReferenceURL)
            XCTAssertTrue(analysis.backend.hasSuffix(" / mix + Spleeter 2stems"), analysis.backend)
        }
        let verified = analysis.phrases.filter { $0.source == .aligned }.count
        let hasTime = model.phrases.filter { $0.span != nil }.count
        XCTAssertGreaterThan(verified, 0)
        model.setPracticeMode(false)
        var checkedEdges = 0
        let report = model.phrases.enumerated().map { index, row in
            let startsOnRow: Bool
            let endsOnRow: Bool
            if let span = row.span {
                model.seek(span.start + 0.014)
                startsOnRow = model.currentLyric?.id == row.id && model.lyricInView == row.id
                model.seek(span.end - 0.014)
                endsOnRow = model.currentLyric?.id == row.id && model.lyricInView == row.id
            } else {
                startsOnRow = false
                endsOnRow = false
            }
            checkedEdges += (startsOnRow ? 1 : 0) + (endsOnRow ? 1 : 0)
            return "\(index + 1)|\(row.span?.start ?? -1)|\(row.span?.end ?? -1)|\(row.source.rawValue)|\(row.confidence ?? 0)|\(startsOnRow)|\(endsOnRow)"
        }.joined(separator: "\n")
        print("Lyric at both edge probes: \(checkedEdges)/\(model.phrases.count * 2)")
        try report.write(to: URL(fileURLWithPath: dir).appending(path: "alignment-summary.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(checkedEdges, model.phrases.count * 2)
        print("Actual media: \(model.phrases.count) phrases, \(hasTime) playable, \(verified) matched")
        model.setPracticeMode(false)
        let row = try XCTUnwrap(model.phrases.dropFirst(5).first { $0.source == .aligned })
        let span = try XCTUnwrap(row.span)
        model.seek(span.start + 0.009)
        XCTAssertEqual(model.currentLyric?.id, row.id)
        XCTAssertEqual(model.lyricInView, row.id)
        model.resume()
        XCTAssertTrue(model.isPlaying)
        let later = try XCTUnwrap(model.phrases.last { $0.source == .aligned && ($0.span?.duration ?? 0) > 1 })
        let laterSpan = try XCTUnwrap(later.span)
        model.seek(laterSpan.start + 0.07)
        XCTAssertEqual(model.currentLyric?.id, later.id)
        XCTAssertEqual(model.lyricInView, later.id)
        XCTAssertTrue(model.isPlaying)
        model.pause()
        model.editPhrase(row.id)
        model.updateLyric(id: row.id, text: row.text + " ♪", translation: row.translation ?? "", typing: true)
        model.updateLyric(id: row.id, text: row.text + "♪", translation: row.translation ?? "", typing: true)
        model.setBounds(Span(span.start + 0.01, span.end))
        XCTAssertEqual(model.editingPhraseID, row.id)
        XCTAssertEqual(model.phrases.first { $0.id == row.id }?.text, row.text + "♪")
        XCTAssertEqual(model.phrases.first { $0.id == row.id }?.span?.start, span.start + 0.01)
        let persisted = PracticeModel()
        XCTAssertEqual(persisted.phrases.first { $0.id == row.id }?.text, row.text + "♪")
        XCTAssertEqual(persisted.phrases.first { $0.id == row.id }?.span?.start, span.start + 0.01)
        model.undoEdit()
        model.undoEdit()
        XCTAssertEqual(model.phrases.first { $0.id == row.id }?.text, row.text)
        let restored = PracticeModel()
        XCTAssertEqual(restored.phrases.first { $0.id == row.id }?.span, span)
        model.editPhrase(row.id)
        let revisedTranslation = (row.translation ?? "") + " ♪"
        model.updateLyric(id: row.id, text: row.text, translation: revisedTranslation)
        model.restoreAutomaticForSelected()
        XCTAssertEqual(model.phrases.first { $0.id == row.id }?.translation, revisedTranslation)
        model.undoEdit()
        model.undoEdit()
    }

    func testPracticeRepeatGapIsOptionalAndKeepsPreviouslySavedFixedValues() throws {
        let phrase = Span(2, 6)
        var settings = Practice()
        XCTAssertEqual(settings.repeatGap(for: phrase), 1)
        settings.gap = 2.5
        settings.speed = 0.8
        let saved = try JSONEncoder().encode(settings)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("waitForFullPhrase"))
        settings = try JSONDecoder().decode(Practice.self, from: saved)
        XCTAssertEqual(settings.repeatGap(for: phrase), 2.5)
        settings.waitForFullPhrase = true
        XCTAssertEqual(settings.repeatGap(for: phrase), 5)
        XCTAssertEqual(settings.repeatGap(for: Span(0, 0.1)), 1)
        settings.waitForFullPhrase = false
        XCTAssertEqual(settings.repeatGap(for: phrase), 2.5)
    }

    func testPracticePaddingStopsAtNeighboringLyricsWithoutCuttingTheSelectedSpan() throws {
        var settings = Practice()
        let lyrics = [
            Phrase(sourceIDs: [], text: "First", span: Span(2, 4), source: .aligned),
            Phrase(sourceIDs: [], text: "Untimed", span: nil, source: .uncertain),
            Phrase(sourceIDs: [], text: "Second", span: Span(4.1, 6), source: .aligned),
            Phrase(sourceIDs: [], text: "Third", span: Span(6.15, 8), source: .manual)
        ]
        let first = try XCTUnwrap(settings.playbackSpan(in: lyrics, at: 0, duration: 10))
        let second = try XCTUnwrap(settings.playbackSpan(in: lyrics, at: 2, duration: 10))
        let third = try XCTUnwrap(settings.playbackSpan(in: lyrics, at: 3, duration: 10))
        XCTAssertEqual(first.start, 1.15, accuracy: 0.001)
        XCTAssertEqual(first.end, 4.05, accuracy: 0.001)
        XCTAssertEqual(second.start, first.end)
        XCTAssertEqual(second.end, 6.075, accuracy: 0.001)
        XCTAssertEqual(third.start, second.end)
        XCTAssertEqual(third.end, 8.3, accuracy: 0.001)
        XCTAssertNil(settings.playbackSpan(in: lyrics, at: 1, duration: 10))
        settings.tailPadding = 0.8
        XCTAssertEqual(settings.playbackSpan(in: lyrics, at: 2, duration: 10), second)
        var overlapping = lyrics
        overlapping[0].span = Span(2, 4.2)
        overlapping[3].span = Span(5.8, 8)
        XCTAssertEqual(settings.playbackSpan(in: overlapping, at: 2, duration: 10), Span(4.1, 6))
    }

    func testPracticePaddingDoesNotReplayTheGapBetweenSeparatedLyrics() throws {
        var settings = Practice()
        let lyrics = [
            Phrase(sourceIDs: [], text: "First", span: Span(149, 152.760), source: .aligned),
            Phrase(sourceIDs: [], text: "Untimed", span: nil, source: .uncertain),
            Phrase(sourceIDs: [], text: "Second", span: Span(153.430, 156), source: .aligned)
        ]
        let first = try XCTUnwrap(settings.playbackSpan(in: lyrics, at: 0, duration: 160))
        let second = try XCTUnwrap(settings.playbackSpan(in: lyrics, at: 2, duration: 160))
        XCTAssertEqual(first.end, 152.910, accuracy: 0.000001)
        XCTAssertEqual(second.start, first.end)

        settings.tailPadding = 0
        XCTAssertEqual(settings.playbackSpan(in: lyrics, at: 0, duration: 160)?.end, 152.760)
        XCTAssertEqual(settings.playbackSpan(in: lyrics, at: 2, duration: 160)?.start, 152.760)

        settings.tailPadding = 1
        settings.lead = 1
        let longerTail = try XCTUnwrap(settings.playbackSpan(in: lyrics, at: 0, duration: 160))
        XCTAssertEqual(longerTail.end, 153.095, accuracy: 0.000001)
        XCTAssertEqual(settings.playbackSpan(in: lyrics, at: 2, duration: 160)?.start, longerTail.end)
    }

    func testPracticePaddingKeepsNoncompetingContextAndBoundsOfTheRecording() throws {
        var settings = Practice()
        settings.lead = 0.30
        settings.tailPadding = 0.40
        let lyrics = [
            Phrase(sourceIDs: [], text: "First", span: Span(0.5, 4), source: .aligned),
            Phrase(sourceIDs: [], text: "Second", span: Span(5.5, 7), source: .aligned),
            Phrase(sourceIDs: [], text: "Third", span: Span(9, 10), source: .aligned)
        ]
        let first = try XCTUnwrap(settings.playbackSpan(in: lyrics, at: 0, duration: 10.2))
        let second = try XCTUnwrap(settings.playbackSpan(in: lyrics, at: 1, duration: 10.2))
        let third = try XCTUnwrap(settings.playbackSpan(in: lyrics, at: 2, duration: 10.2))
        XCTAssertEqual(first.start, 0)
        XCTAssertEqual(first.end, 4.375, accuracy: 0.000001)
        XCTAssertEqual(second.start, first.end)
        XCTAssertEqual(second.end, 7.4, accuracy: 0.000001)
        XCTAssertEqual(third.start, 7.85, accuracy: 0.000001)
        XCTAssertEqual(third.end, 10.2)
    }

    @MainActor
    func testAdjacentOpenedSongRowsPlayTheirOwnPracticeLoop() async throws {
        guard ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_PRACTICE_SELECTION"] == "1",
              ProcessInfo.processInfo.environment["SINGYOURWAYUP_DATA_DIR"] != nil else {
            throw XCTSkip("Set the isolated opened-track profile to test adjacent practice loops")
        }
        let model = PracticeModel()
        let checkEveryRow = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_ALL_PRACTICE_ROWS"] == "1"
        let speed = checkEveryRow ? 3.0 : 1.25
        model.setPracticeMode(true)
        model.updateSettings {
            $0.lead = 0
            $0.tailPadding = checkEveryRow ? nil : 0.8
            $0.speed = speed
            $0.loop = true
            $0.repeatCount = 0
            $0.gap = 1
        }
        defer { model.pause() }
        let allTimed = model.phrases.filter { $0.span != nil }
        let rows: [Phrase]
        if checkEveryRow {
            rows = allTimed
        } else {
            rows = Array(allTimed.prefix(2))
        }
        XCTAssertFalse(rows.isEmpty)
        let duration = try XCTUnwrap(model.song?.duration)
        var protected = 0
        for (index, row) in allTimed.enumerated() {
            let span = try XCTUnwrap(row.span)
            let range = try XCTUnwrap(model.settings.playbackSpan(in: allTimed, at: index, duration: duration))
            if index > 0, let previous = allTimed[index - 1].span, previous.end <= span.start {
                XCTAssertGreaterThanOrEqual(range.start, previous.end)
            }
            if index + 1 < allTimed.count, let next = allTimed[index + 1].span, span.end <= next.start {
                XCTAssertLessThanOrEqual(range.end, next.start)
                protected += 1
            }
        }
        print("Protected tail boundaries: \(protected)/\(allTimed.count - 1)")
        for row in rows {
            let index = try XCTUnwrap(allTimed.firstIndex(where: { $0.id == row.id }))
            let range = try XCTUnwrap(model.settings.playbackSpan(in: allTimed, at: index, duration: duration))
            model.select(row.id)
            XCTAssertEqual(model.selected?.id, row.id, row.text)
            XCTAssertEqual(model.lyricInView, row.id, row.text)
            XCTAssertEqual(model.position, range.start, accuracy: 0.07, row.text)
            XCTAssertTrue(model.isPlaying, model.message.map { String(localized: $0) } ?? row.text)
            guard model.selected?.id == row.id else { continue }
            let deadline = Date.now.addingTimeInterval(range.duration / speed + 3)
            while !model.isWaiting && Date.now < deadline {
                try await Task.sleep(for: .milliseconds(30))
                model.tick()
            }
            XCTAssertTrue(model.isWaiting, row.text)
            XCTAssertEqual(model.position, range.end, accuracy: 0.07, row.text)
            XCTAssertEqual(model.lyricInView, row.id, row.text)
            if checkEveryRow { continue }
            let repeatDeadline = Date.now.addingTimeInterval(2)
            while model.isWaiting && Date.now < repeatDeadline {
                try await Task.sleep(for: .milliseconds(30))
                model.tick()
            }
            XCTAssertFalse(model.isWaiting, row.text)
            XCTAssertEqual(model.position, range.start, accuracy: 0.18, row.text)
        }
        print("Scheduled and reached the padded endpoint for \(rows.count) lyric rows")
        model.pause()
        model.setPracticeMode(false)
        let last = try XCTUnwrap(rows.last)
        let span = try XCTUnwrap(last.span)
        model.select(last.id)
        XCTAssertTrue(model.isPlaying, model.message.map { String(localized: $0) } ?? last.text)
        XCTAssertEqual(model.position, span.start, accuracy: 0.07, last.text)
        XCTAssertEqual(model.lyricInView, last.id)
        model.seek(span.start + 0.05)
        XCTAssertEqual(model.lyricInView, last.id)
    }

    @MainActor
    func testLocalJapaneseSongImportsAndCalibrates() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let mp3 = env["SINGYOURWAYUP_QA_JAPANESE_MP3"], let lrc = env["SINGYOURWAYUP_QA_JAPANESE_LRC"],
              let profile = env["SINGYOURWAYUP_DATA_DIR"] else {
            throw XCTSkip("Set a local Japanese MP3 and LRC plus an isolated profile")
        }
        let model = PracticeModel()
        model.ingest([URL(fileURLWithPath: mp3), URL(fileURLWithPath: lrc)])
        await model.loadJob?.value
        XCTAssertTrue(model.playable, model.message.map { String(localized: $0) } ?? "Audio import")
        let song = try XCTUnwrap(model.song)
        XCTAssertNil(song.vocalReferenceURL)
        let first = try XCTUnwrap(song.phrases.first)
        let importedFirst = first.span
        if model.analysisJob == nil { model.startAlignment() }
        XCTAssertNotNil(model.analysisJob, model.notice.map { String(localized: $0) } ?? "Alignment did not start")
        await model.analysisJob?.value
        let calibrated = try XCTUnwrap(model.song?.analysis, model.notice.map { String(localized: $0) } ?? "")
        XCTAssertTrue(calibrated.backend.hasSuffix(" / mix + Spleeter 2stems"), calibrated.backend)
        let rows = model.phrases
        let result = try XCTUnwrap(rows.first)
        let interval = try XCTUnwrap(result.span)
        XCTAssertEqual(result.id, first.id)
        XCTAssertEqual(rows.map(\.text), song.phrases.map(\.text))
        if let expected = env["SINGYOURWAYUP_QA_FIRST_START"].flatMap(Double.init) {
            XCTAssertEqual(interval.start, expected, accuracy: 1.0, "The first line must cover its opening words")
        }

        model.setPracticeMode(false)
        if interval.start > 0.1 {
            model.seek(max(0, interval.start - 2))
            XCTAssertNil(model.currentLyric)
        }
        var checked = 0
        for row in rows {
            guard let span = row.span else {
                print("No playable time: \(row.text)")
                continue
            }
            model.seek(span.start + 0.014)
            if model.currentLyric?.id == row.id && model.lyricInView == row.id { checked += 1 }
            else { print("Start display conflict at \(span.start): \(row.text)") }
            model.seek(span.end - 0.014)
            if model.currentLyric?.id == row.id && model.lyricInView == row.id { checked += 1 }
            else { print("End display conflict at \(span.end): \(row.text)") }
        }
        XCTAssertEqual(checked, rows.count * 2)

        if importedFirst != nil {
            model.editPhrase(result.id)
            model.seek(interval.start + 0.06)
            model.anchorFirstLyricAtPlayhead()
            XCTAssertEqual(model.phrases.first?.source, .manual)
            XCTAssertEqual(model.phrases.first?.span?.start ?? -1, interval.start + 0.06, accuracy: 0.001)
            model.undoEdit()
            XCTAssertEqual(model.phrases.first, result)
            model.editingPhraseID = nil
        }

        model.setPracticeMode(true)
        var selections = Array(rows.prefix(4))
        for row in selections {
            model.select(row.id, play: false)
            XCTAssertEqual(model.selected?.id, row.id)
            XCTAssertEqual(model.lyricInView, row.id)
        }
        let report = """
        Backend: \(calibrated.backend)
        First imported: \(importedFirst.map { String($0.start) } ?? "untimed")
        First calibrated: \(interval.start) - \(interval.end), \(result.source.rawValue)
        Full-song boundary display: \(checked)/\(rows.count * 2)
        Individual phrase selections: \(selections.count)
        Needs review: \(rows.filter { $0.source == .uncertain }.count)/\(rows.count)
        """ + "\n" + rows.map { "\($0.span?.start ?? -1)|\($0.span?.end ?? -1)|\($0.source.rawValue)|\($0.text)" }.joined(separator: "\n")
        print(report)
        try report.write(to: URL(fileURLWithPath: profile).appending(path: "alignment-summary.txt"), atomically: true, encoding: .utf8)
        if let expected = env["SINGYOURWAYUP_QA_JAPANESE_CHORUS_START"].flatMap(Double.init) {
            let chorus = try XCTUnwrap(rows.first { $0.text == "夜空に星が光る" }?.span)
            XCTAssertEqual(chorus.start, expected, accuracy: 1.2, "First chorus must cover the opening words")
        }
        let savedPosition = model.position
        let savedSelection = model.selected?.id
        model.ingest([URL(fileURLWithPath: mp3), URL(fileURLWithPath: lrc)])
        await model.loadJob?.value
        XCTAssertNil(model.analysisJob, "Opening the same audio and lyrics must reuse the saved analysis")
        XCTAssertEqual(model.song?.analysis?.date, calibrated.date)
        XCTAssertEqual(model.phrases, rows)
        XCTAssertEqual(model.position, savedPosition, accuracy: 0.001)
        XCTAssertEqual(model.selected?.id, savedSelection)
        let restarted = PracticeModel()
        XCTAssertNil(restarted.analysisJob)
        XCTAssertEqual(restarted.song?.analysis?.date, calibrated.date)
        XCTAssertEqual(restarted.phrases, rows)
        XCTAssertEqual(restarted.position, savedPosition, accuracy: 0.001)
        print("Same-pair reopen and restart reused the persisted alignment")
    }

    @MainActor
    func testOpenEveryMP3InLocalFolder() throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["SINGYOURWAYUP_QA_AUDIO_FOLDER"] else {
            throw XCTSkip("Set a local music folder")
        }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder),
                                                                includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "mp3" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(files.isEmpty)
        let transport = AudioTransport()
        for file in files {
            XCTAssertGreaterThan(try transport.load(file), 0, file.lastPathComponent)
        }
        print("MP3 playback engine opened: \(files.count) files")
    }

    func testAudioBackupDecodesSupportedFiles() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["SINGYOURWAYUP_QA_AUDIO_FOLDER"], let store = env["SINGYOURWAYUP_DATA_DIR"] else {
            throw XCTSkip("Set a local music folder and an isolated cache")
        }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)
            .filter { AudioImport.extensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let cache = URL(fileURLWithPath: store)
        XCTAssertFalse(files.isEmpty)
        var coverage: [String: Int] = [:]
        for file in files {
            do {
                let extensionName = file.pathExtension.lowercased()
                let fingerprint = try AudioFeatures.fingerprint(file)
                let url = try await AudioImport.prepare(file, fingerprint: fingerprint, cache: cache)
                let audio = try AVAudioFile(forReading: url)
                let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 8_192))
                try audio.read(into: buffer)
                XCTAssertGreaterThan(buffer.frameLength, 0, file.lastPathComponent)
                XCTAssertGreaterThan(audio.length, 0, file.lastPathComponent)
                coverage[extensionName, default: 0] += 1
            } catch {
                XCTFail("\(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        XCTAssertEqual(coverage.values.reduce(0, +), files.count)
        print("Decoded backup media: \(coverage)")
    }

    @MainActor
    func testNCMOpensAndRecoversMissingDecodedAudio() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let name = env["SINGYOURWAYUP_QA_NCM"], env["SINGYOURWAYUP_DATA_DIR"] != nil else {
            throw XCTSkip("Set a local NCM file and an isolated profile")
        }
        let source = URL(fileURLWithPath: name)
        let fingerprint = try AudioFeatures.fingerprint(source)
        let model = PracticeModel()
        model.ingest([source])
        await model.loadJob?.value
        let opened = try XCTUnwrap(model.song, model.message.map { String(localized: $0) } ?? "")
        XCTAssertEqual(opened.id, fingerprint)
        XCTAssertEqual(opened.originalAudioURL, source)
        XCTAssertTrue(["mp3", "flac"].contains(opened.audioURL.pathExtension))
        XCTAssertGreaterThan(opened.duration, 0)
        let sidecar = source.deletingPathExtension().appendingPathExtension("lrc")
        if FileManager.default.isReadableFile(atPath: sidecar.path) {
            XCTAssertEqual(opened.lyrics?.filename, sidecar.lastPathComponent)
            let punctuation = CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines)
            XCTAssertFalse(opened.phrases.contains { $0.text.unicodeScalars.allSatisfy(punctuation.contains) })
        }
        model.setPracticeMode(false)
        let position = min(12, opened.duration / 2)
        model.seek(position)
        model.resume()
        XCTAssertTrue(model.isPlaying, model.message.map { String(localized: $0) } ?? "")
        model.pause()

        let persisted = PracticeModel()
        XCTAssertEqual(persisted.song?.audioURL, opened.audioURL)
        XCTAssertEqual(persisted.position, position, accuracy: 0.15)
        let backup = opened.audioURL.deletingLastPathComponent().appending(path: "previous-audio")
        try FileManager.default.moveItem(at: opened.audioURL, to: backup)
        let restored = PracticeModel()
        await restored.loadJob?.value
        XCTAssertTrue(restored.playable, restored.message.map { String(localized: $0) } ?? "")
        XCTAssertEqual(restored.song?.audioURL, opened.audioURL)
        XCTAssertEqual(restored.song?.phrases.map(\.id), opened.phrases.map(\.id))
        XCTAssertEqual(try AudioFeatures.fingerprint(source), fingerprint)
        print("NCM opened as \(opened.audioURL.pathExtension), \(opened.duration) seconds, \(opened.phrases.count) lyrics; decoded file rebuilt on reopening")
    }

    func testResampleAudioForVocalSeparation() throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["SINGYOURWAYUP_QA_RESAMPLE_AUDIO"], let folder = env["SINGYOURWAYUP_DATA_DIR"] else {
            throw XCTSkip("Set a local decoded audio file and isolated profile")
        }
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: source))
        let output = try AutomaticVocals.stereoPCM(file, in: URL(fileURLWithPath: folder))
        XCTAssertEqual(output.processingFormat.sampleRate, 44_100)
        XCTAssertEqual(output.processingFormat.channelCount, 2)
        XCTAssertEqual(Double(output.length) / output.processingFormat.sampleRate,
                       Double(file.length) / file.processingFormat.sampleRate, accuracy: 0.06)
    }

    func testVocalSeparationPreservesQuietTailDuration() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let input = env["SINGYOURWAYUP_QA_QUIET_AUDIO"], let folder = env["SINGYOURWAYUP_DATA_DIR"],
              let model = AutomaticVocals.modelURL else {
            throw XCTSkip("Set a quiet local audio fixture, a profile, and the vocal model")
        }
        let inputURL = URL(fileURLWithPath: input)
        let source = try AVAudioFile(forReading: inputURL)
        let result = try await AutomaticVocals.separate(inputURL, modelURL: model,
                                                       in: URL(fileURLWithPath: folder)) { _ in }
        let output = try AVAudioFile(forReading: result)
        XCTAssertEqual(Double(output.length) / output.processingFormat.sampleRate,
                       Double(source.length) / source.processingFormat.sampleRate, accuracy: 0.001)
    }

    func testAudioPassesUseComplementaryMatchesAndFlagConflicts() {
        let mix = Phrase(sourceIDs: [], text: "line", span: Span(3, 4), source: .aligned)
        var vocal = mix
        vocal.span = Span(3.12, 4.42)
        XCTAssertEqual(TimedLyricCalibration.combine(mix: [mix], vocal: [vocal]).first?.span, vocal.span)
        vocal.source = .uncertain
        XCTAssertEqual(TimedLyricCalibration.combine(mix: [mix], vocal: [vocal]).first?.span, mix.span)
        vocal.source = .aligned
        vocal.span = Span(4.3, 5.7)
        XCTAssertEqual(TimedLyricCalibration.combine(mix: [mix], vocal: [vocal]).first?.source, .uncertain)
        let unrelated = Phrase(sourceIDs: [], text: "other", span: Span(7, 8), source: .aligned)
        let mismatch = TimedLyricCalibration.combine(mix: [mix], vocal: [unrelated])
        XCTAssertEqual(mismatch.first?.id, mix.id)
        XCTAssertEqual(mismatch.first?.source, .uncertain)
    }

    func testJapaneseLyricReadingAndOverlap() throws {
        let parts = JapaneseReading.parts("走馬灯を見た")
        XCTAssertEqual(parts.map(\.text).joined(), "走馬灯を見た")
        XCTAssertTrue(parts.contains { $0.text == "走馬灯" && $0.reading == "そうまとう" })
        let first = Phrase(sourceIDs: [], text: "first", span: Span(1, 2.4), source: .aligned)
        let next = Phrase(sourceIDs: [], text: "next", span: Span(2, 3), source: .aligned)
        let timeline = TimedLyricCalibration.clipAutomaticOverlaps([first, next])
        XCTAssertEqual(timeline.first?.span?.end, 2)
        XCTAssertEqual(LyricTimeline.at(1.99, in: timeline)?.id, first.id)
        XCTAssertEqual(LyricTimeline.at(2, in: timeline)?.id, next.id)
    }

    func testJapaneseWindReadingDistinguishesWeatherFromMannerAndCompounds() {
        let samples = [
            ("風は冷たい", "風", "かぜ"),
            ("風が吹く", "風", "かぜ"),
            ("この風を感じる", "風", "かぜ"),
            ("どんな風が吹く", "風", "かぜ"),
            ("こんな風に歌う", "風", "ふう"),
            ("台風の風景", "台風", "たいふう"),
            ("台風の風景", "風景", "ふうけい"),
        ]
        for (line, expression, reading) in samples {
            let parts = JapaneseReading.parts(line)
            XCTAssertEqual(parts.map(\.text).joined(), line)
            XCTAssertTrue(parts.contains { $0.text == expression && $0.reading == reading }, line)
        }
    }

    func testJapaneseRubyCompletesInflectionsAndPreservesExplicitReadings() {
        let snippets = [
            ("山をいくつ越えれば里に着く", "越", "こ"),
            ("悲しさでいい　強さでいい　素直なままで", "強", "つよ"),
            ("峠をいくつ〔越えれ〕ば", "越", "こ"),
            ("風《ふう》に歌う", "風", "ふう"),
        ]
        for (line, text, kana) in snippets {
            let parts = JapaneseReading.parts(line)
            XCTAssertTrue(parts.contains { $0.text == text && $0.reading == kana }, line)
            XCTAssertFalse(parts.map(\.text).joined().contains("〔"), line)
        }
    }

    func testConflictingAutomaticRangesAreFlaggedAndManualBoundsPreserved() {
        let first = Phrase(sourceIDs: [], text: "first", span: Span(1, 4), source: .aligned)
        let second = Phrase(sourceIDs: [], text: "second", span: Span(1, 3), source: .uncertain)
        let conflict = TimedLyricCalibration.clipAutomaticOverlaps([first, second])
        XCTAssertEqual(conflict.map(\.source), [.uncertain, .uncertain])
        XCTAssertTrue(conflict.allSatisfy { $0.issue == "待校准 · 相邻句时间冲突" })
        var manual = first
        manual.source = .manual
        let preserved = TimedLyricCalibration.clipAutomaticOverlaps([manual, second])
        XCTAssertEqual(preserved[0].span, manual.span)
        XCTAssertEqual(preserved[0].source, .manual)
        XCTAssertEqual(preserved[1].issue, "待校准 · 相邻句时间冲突")
        let uncertainFirst = Phrase(sourceIDs: [], text: "first", span: Span(201.515, 204.42), source: .uncertain)
        let uncertainNext = Phrase(sourceIDs: [], text: "second", span: Span(203.855, 206.2), source: .uncertain)
        let clipped = TimedLyricCalibration.clipAutomaticOverlaps([uncertainFirst, uncertainNext])
        XCTAssertEqual(clipped[0].span?.end, uncertainNext.span?.start)
        XCTAssertEqual(clipped.map(\.source), [.uncertain, .uncertain])
        XCTAssertEqual(LyricTimeline.at(203.84, in: clipped)?.id, uncertainFirst.id)
        XCTAssertEqual(LyricTimeline.at(203.855, in: clipped)?.id, uncertainNext.id)
        var retained = Phrase(sourceIDs: [], text: "retained", span: Span(3.8, 5.2), source: .uncertain)
        retained.issue = TimedLyricCalibration.retainedTimingIssue
        let joined = TimedLyricCalibration.clipAutomaticOverlaps([first, retained])
        XCTAssertEqual(joined[0], first)
        XCTAssertEqual(joined[1].span, Span(4, 5.2))
    }

    func testOpenedSongVocalOnsets() throws {
        guard let path = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_VOCAL"] else {
            throw XCTSkip("Set SINGYOURWAYUP_QA_VOCAL to the isolated, time-aligned vocal reference")
        }
        let edges = try VocalEdges(url: URL(fileURLWithPath: path))
        let rows = [
            Phrase(sourceIDs: [], text: "first", span: Span(18.66, 21.88), source: .uncertain),
            Phrase(sourceIDs: [], text: "second", span: Span(24.36, 27.4), source: .uncertain)
        ]
        let result = edges.refine(rows, duration: 254.9)
        XCTAssertEqual(result[0].span?.start ?? 0, 18.035, accuracy: 0.15)
        XCTAssertEqual(result[1].span?.start ?? 0, 23.635, accuracy: 0.15)
        XCTAssertEqual(result.map(\.source), [.uncertain, .uncertain])
        let neighbors = [
            Phrase(sourceIDs: [], text: "uncertain", span: Span(37.66, 39.38), source: .uncertain),
            Phrase(sourceIDs: [], text: "next", span: Span(39.36, 44.14), source: .aligned),
            Phrase(sourceIDs: [], text: "preceding", span: Span(44.415, 46.9), source: .aligned),
            Phrase(sourceIDs: [], text: "next", span: Span(46.92, 52.63), source: .aligned)
        ]
        let corrected = edges.refine(neighbors, duration: 254.9)
        XCTAssertEqual(corrected[1].span?.start ?? 0, 39.0, accuracy: 0.2)
        XCTAssertEqual(corrected[3].span?.start ?? 0, 46.49, accuracy: 0.2)
    }

    func testWhisperRejectsNextTokenTimestampOutsideSegment() throws {
        let json = """
        {"transcription":[{"text":"hello world","offsets":{"from":1000,"to":3000},
          "tokens":[
            {"text":" hello","offsets":{"from":1000,"to":1600},"p":0.95,"t_dtw":120},
            {"text":" world","offsets":{"from":1600,"to":2300},"p":0.95,"t_dtw":9900}
          ]}]}
        """
        let points = try LocalAnalysis.parseWhisper(Data(json.utf8))
        XCTAssertEqual(points.first?.span.start ?? 0, 1.2, accuracy: 0.001)
        XCTAssertEqual(points.first?.span.end ?? 0, 1.6, accuracy: 0.001)
    }

    func testWhisperRejoinsAnEnglishContractionWithoutLosingItsOnset() throws {
        let json = """
        {"transcription":[{"text":"We're singing","offsets":{"from":1000,"to":2800},
          "tokens":[
            {"text":" We","offsets":{"from":1000,"to":1200},"p":0.95,"t_dtw":100},
            {"text":"'re","offsets":{"from":1200,"to":1400},"p":0.92,"t_dtw":120},
            {"text":" singing","offsets":{"from":1400,"to":2800},"p":0.96,"t_dtw":140}
          ]}]}
        """
        let points = try LocalAnalysis.parseWhisper(Data(json.utf8))
        XCTAssertEqual(points.map(\.text), ["We're", "singing"])
        XCTAssertEqual(points.first?.span, Span(1, 1.4))
    }

    func testPublicWhisperMirrorsInstallVerifiedModel() async throws {
        guard let directory = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_DOWNLOAD"] else {
            throw XCTSkip("Set SINGYOURWAYUP_QA_DOWNLOAD to test public model sources")
        }
        let model = URL(fileURLWithPath: directory).appending(path: WhisperTools.filename)
        let tools = WhisperTools(helper: model, model: model)
        try await tools.install { stage, progress in
            if progress == 0 || progress >= 0.99 { print(stage, progress) }
        }
        XCTAssertTrue(tools.hasModel)
        XCTAssertEqual(try AudioFeatures.fingerprint(model), WhisperTools.sha256)
    }

    func testModelDownloadResumesOnAnotherMirror() async throws {
        guard let address = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_MIRROR_FIXTURE"],
              let server = URL(string: address) else {
            throw XCTSkip("Set SINGYOURWAYUP_QA_MIRROR_FIXTURE to the local range-test server")
        }
        let size = 16 * 1024 * 1024 + 4
        let body = Data(repeating: 0x5E, count: size)
        let sha: (Data) -> String = { bytes in SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
        let destination = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let mirrors = ["fast", "backup"].map { ModelMirror(name: $0, url: server.appending(path: $0)) }
        let download = ModelDownload(mirrors: mirrors, size: size, sha256: sha(body),
                                     sampleSHA256: sha(Data(body.prefix(128 * 1024))))
        try await download.fetch(to: destination) { _, _ in }
        XCTAssertEqual(try Data(contentsOf: destination), body)
    }

    func testOpenedSongRechecksConflictingRanges() throws {
        guard let root = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_RECHECK"] else {
            throw XCTSkip("Set SINGYOURWAYUP_QA_RECHECK to an isolated analyzed-song profile")
        }
        var library = try Library.load(from: URL(fileURLWithPath: root).appending(path: "Library.json"))
        let songIndex = try XCTUnwrap(library.songs.firstIndex { $0.id == library.current })
        let song = library.songs[songIndex]
        let rows = TimedLyricCalibration.clipAutomaticOverlaps(song.phrases)
        XCTAssertEqual(rows.count, 53)
        for row in rows {
            let span = try XCTUnwrap(row.span)
            XCTAssertEqual(LyricTimeline.at(span.start + 0.014, in: rows)?.id, row.id)
            XCTAssertEqual(LyricTimeline.at(span.end - 0.014, in: rows)?.id, row.id)
        }
        if let output = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_RECHECK_OUTPUT"] {
            library.songs[songIndex].phrases = rows
            if let analysis = song.analysis {
                library.songs[songIndex].analysis?.phrases = TimedLyricCalibration.clipAutomaticOverlaps(analysis.phrases)
            }
            try library.save(to: URL(fileURLWithPath: output).appending(path: "Library.json"))
        }
    }

    func testPitchAndSilence() throws {
        for frequency in [74.0, 220, 440, 780] {
            let rate = 10_000.0
            let samples = (0..<400).map { Float(0.5 * sin(2 * .pi * Double($0) * frequency / rate)) }
            let note = try XCTUnwrap(PitchDetector.estimate(samples, rate: rate, time: 1))
            XCTAssertLessThan(abs(PitchDetector.cents(from: frequency, to: note.frequency)), 22)
        }
        XCTAssertNil(PitchDetector.estimate(Array(repeating: 0, count: 400), rate: 10_000, time: 1))
    }

    func testLibraryRoundTripWithManualBounds() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "Library.json")
        var library = Library()
        var song = Song(id: "fingerprint", audioURL: dir.appending(path: "中文 文件.mp3"), duration: 20)
        let row = Phrase(sourceIDs: [], text: "rain", span: Span(2.25, 4.15), source: .manual)
        song.phrases = [row]
        song.selected = row.id
        song.position = 3.6
        song.settings.speed = 0.8
        library.current = song.id
        library.songs = [song]
        try library.save(to: url)
        let reopened = try Library.load(from: url)
        XCTAssertEqual(reopened.current, song.id)
        XCTAssertEqual(reopened.songs.first?.phrases.first, row)
        XCTAssertEqual(reopened.songs.first?.position, song.position)
        XCTAssertEqual(reopened.songs.first?.settings.speed, 0.8)
    }

    @MainActor
    func testM1ModelPlaybackAndReopen() async throws {
        guard let root = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_M1"],
              let isolation = ProcessInfo.processInfo.environment["SINGYOURWAYUP_DATA_DIR"] else {
            throw XCTSkip("Set SINGYOURWAYUP_QA_M1 and an isolated SINGYOURWAYUP_DATA_DIR")
        }
        let source = URL(fileURLWithPath: root, isDirectory: true)
        let mp3 = source.appending(path: "练唱样例.mp3")
        let lrc = source.appending(path: "练唱样例.lrc")
        let model = PracticeModel()
        XCTAssertEqual(model.storeURL.deletingLastPathComponent().path, isolation)
        model.ingest([mp3, lrc])
        await model.loadJob?.value
        XCTAssertEqual(model.phrases.count, 4)
        model.select(model.phrases[1].id, play: false)
        model.setBounds(Span(3.20, 4.55))
        model.updateSettings { $0.speed = 0.65 }
        model.resume(fromSelection: true)
        let deadline = Date.now.addingTimeInterval(8)
        var previous = model.position
        var wrapped = false
        while Date.now < deadline && !wrapped {
            try await Task.sleep(for: .milliseconds(25))
            model.tick()
            wrapped = model.position + 0.3 < previous
            previous = model.position
        }
        XCTAssertTrue(model.isPlaying, model.message.map { String(localized: $0) } ?? "audio engine did not start")
        XCTAssertTrue(wrapped, "the source playhead should return to the start of the same loop")
        XCTAssertGreaterThanOrEqual(model.position, 2.34)
        XCTAssertLessThan(model.position, 5.35)
        model.pause()
        let restarted = PracticeModel()
        XCTAssertEqual(restarted.selected?.span, Span(3.20, 4.55))
        XCTAssertEqual(restarted.settings.speed, 0.65)
        XCTAssertTrue(restarted.settings.loop)
        XCTAssertFalse(restarted.missingAudio)
    }

    @MainActor
    func testOfflineFixtureBenchmark() async throws {
        guard let directory = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_FIXTURES"],
              let modelPath = ProcessInfo.processInfo.environment["SINGYOURWAYUP_MODEL"],
              let helper = ProcessInfo.processInfo.environment["SINGYOURWAYUP_WHISPER"] else {
            throw XCTSkip("Set fixture, model and helper paths for local integration tests")
        }
        struct Truth: Decodable { let text: String; let start: Double; let end: Double }
        struct Report: Encodable {
            let text: String
            let start: Double?
            let end: Double?
            let startError: Double?
            let endError: Double?
            let confidence: Double?
            let state: String
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let tools = WhisperTools(helper: URL(fileURLWithPath: helper), model: URL(fileURLWithPath: modelPath))
        let items = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "mp3" }.sorted { $0.path < $1.path }
        XCTAssertFalse(items.isEmpty)
        var all: [String: [Report]] = [:]
        for item in items {
            let stem = item.deletingPathExtension()
            let truth = try JSONDecoder().decode([Truth].self, from: Data(contentsOf: stem.appendingPathExtension("json")))
            let md = stem.lastPathComponent.hasSuffix("2")
            let lyricURL = stem.appendingPathExtension(md ? "md" : "txt")
            let title = stem.lastPathComponent
            let audio = AudioTransport()
            let duration = try audio.load(item)
            let lyrics = try LyricImport.parse(Data(contentsOf: lyricURL), filename: lyricURL.lastPathComponent)
            for ext in ["lrc", "srt", "vtt"] {
                let timedURL = stem.appendingPathExtension(ext)
                let timed = try LyricImport.parse(Data(contentsOf: timedURL), filename: timedURL.lastPathComponent)
                XCTAssertEqual(timed.lines.map(\.text), truth.map(\.text))
                XCTAssertTrue(LyricImport.phrases(from: timed, duration: duration).allSatisfy { $0.span != nil })
            }
            var song = Song(id: title, audioURL: item, duration: duration)
            song.lyrics = lyrics
            song.phrases = LyricImport.phrases(from: lyrics, duration: duration)
            XCTAssertTrue(song.phrases.allSatisfy { $0.span == nil })
            let started = Date.now
            let record = try await LocalAnalysis.run(song: song, tools: tools) { _, _ in }
            XCTAssertEqual(record.phrases.map(\.text), truth.map(\.text))
            let rows = zip(record.phrases, truth).map { phrase, actual in
                Report(text: phrase.text, start: phrase.span?.start, end: phrase.span?.end,
                       startError: phrase.span.map { abs($0.start - actual.start) },
                       endError: phrase.span.map { abs($0.end - actual.end) },
                       confidence: phrase.confidence, state: phrase.source.rawValue)
            }
            all[title] = rows
            print("BENCH \(title): \(rows.filter { $0.start != nil }.count)/\(rows.count) matched, \(String(format: "%.2f", Date.now.timeIntervalSince(started))) s")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(all).write(to: root.appending(path: "whisper-report.json"), options: .atomic)
    }
}
