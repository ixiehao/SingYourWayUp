import AVFoundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class CalibrationStorageTests: XCTestCase {
    func testCalibratedLRCRoundTripsTimingsReadingsAndTranslations() throws {
        var row = Phrase(sourceIDs: [], text: "輝く街の灯《ひ》と走馬灯\n[00:00.123]<00:02.903>\\n", span: Span(1.2344, 3.5034), source: .manual)
        row.translation = "第一行\n第二行]"
        let untimed = Phrase(sourceIDs: [], text: "[Repeat] まだ歌う", span: nil, source: .uncertain)
        let last = Phrase(sourceIDs: [], text: "次へ", span: Span(5.163, 6.891), source: .uncertain,
                          issue: "待校准 · 两种转写不一致\n[复核句尾]")
        var song = Song(id: "test", audioURL: URL(fileURLWithPath: "/fixtures/DecodedAudio/audio.flac"), duration: 8)
        song.sourceAudioURL = URL(fileURLWithPath: "/fixtures/Music/歌.ncm")
        song.detectedLanguage = .ja
        song.phrases = [row, untimed, last]

        XCTAssertEqual(CalibratedLRC.destination(for: song).path, "/fixtures/Music/歌.lrc")
        let bytes = CalibratedLRC.data(for: song)
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("[00:01.234]<00:01.234>"))
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("輝《かがや》く"))
        let source = try LyricImport.parse(bytes, filename: "歌.lrc", encoding: .shiftJIS)
        XCTAssertTrue(source.isCalibratedLRC)
        let rows = LyricImport.phrases(from: source, duration: song.duration)
        XCTAssertEqual(rows.map(\.span), [Span(1.234, 3.503), nil, last.span])
        XCTAssertEqual(rows.first?.translation, row.translation)
        XCTAssertEqual(rows.first.map { JapaneseReading.writtenForm($0.text) }, JapaneseReading.writtenForm(row.text))
        let readings = JapaneseReading.parts(try XCTUnwrap(rows.first?.text))
        XCTAssertTrue(readings.contains { $0.text == "走馬灯" && $0.reading == "そうまとう" })
        XCTAssertTrue(readings.contains { $0.text == "灯" && $0.reading == "ひ" })
        XCTAssertEqual(JapaneseReading.writtenForm(rows[1].text), untimed.text)
        XCTAssertTrue(JapaneseReading.parts(rows[1].text).contains { $0.text == "歌" && $0.reading == "うた" })
        XCTAssertEqual(rows[0].source, .supplied)
        XCTAssertEqual(rows[2].source, .uncertain)
        XCTAssertEqual(rows[2].issue, last.issue)
    }

    func testCalibratedLRCDoesNotReplaceTimingForADifferentRecordingWithTheSameName() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var first = Song(id: "first", audioURL: directory.appending(path: "曲.mp3"), duration: 10)
        first.phrases = [Phrase(sourceIDs: [], text: "灯が見える", span: Span(1, 5), source: .manual)]
        var second = Song(id: "second", audioURL: directory.appending(path: "曲.ncm"), duration: 12)
        second.phrases = [Phrase(sourceIDs: [], text: "灯が見える", span: Span(2, 8), source: .manual)]
        try CalibratedLRC.save(first)

        let url = CalibratedLRC.destination(for: first)
        let existing = try Data(contentsOf: url)
        XCTAssertEqual(CalibratedLRC.recordingMatches(existing, songID: first.id), true)
        XCTAssertEqual(CalibratedLRC.recordingMatches(existing, songID: second.id), false)
        XCTAssertThrowsError(try CalibratedLRC.save(second)) { error in
            XCTAssertTrue(error is CalibratedLRCError)
        }
        XCTAssertEqual(try Data(contentsOf: url), existing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "曲.original.lrc").path))
    }

    @MainActor
    func testRestoresSignedAdjacentCalibrationForASavedUncalibratedSong() throws {
        let profile = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: profile) }
        let audio = profile.appending(path: "song.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        try AVAudioFile(forWriting: audio, settings: format.settings).write(from: buffer)

        let lyrics = try LyricImport.parse(Data("[00:00.200]灯が見える\n".utf8), filename: "song.lrc")
        var song = Song(id: "fixture", audioURL: audio, duration: 3)
        song.lyrics = lyrics
        song.phrases = LyricImport.phrases(from: lyrics, duration: 3)
        song.position = 1.25
        var library = Library()
        library.current = song.id
        library.songs = [song]
        let libraryURL = profile.appending(path: "Library.json")
        try library.save(to: libraryURL)
        var calibrated = song
        calibrated.phrases[0].span = Span(0.4, 2.3)
        calibrated.phrases[0].text = "灯《ともしび》が見える"
        calibrated.phrases[0].source = .uncertain
        calibrated.phrases[0].issue = "待校准 · 仅建议位置"
        try CalibratedLRC.save(calibrated)

        let model = PracticeModel(profile: profile)
        XCTAssertEqual(model.phrases.first?.span, calibrated.phrases[0].span)
        XCTAssertEqual(model.phrases.first?.source, .uncertain)
        XCTAssertEqual(model.phrases.first?.issue, calibrated.phrases[0].issue)
        XCTAssertTrue(model.phrases.first?.text.contains("灯《ともしび》") == true)
        XCTAssertEqual(model.position, 1.25, accuracy: 0.001)
        XCTAssertNil(model.analysisJob)
        model.previewJob?.cancel()

        library.songs[0].phrases[0].text = "手动修改的歌词"
        try library.save(to: libraryURL)
        let edited = PracticeModel(profile: profile)
        XCTAssertEqual(edited.phrases.first?.text, "手动修改的歌词")
        edited.previewJob?.cancel()
    }

    @MainActor
    func testSignedTimingChangesRefreshAlreadyCalibratedSongAndKeepPracticeState() async throws {
        let profile = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: profile) }
        let audio = profile.appending(path: "song.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64_000))
        buffer.frameLength = buffer.frameCapacity
        try AVAudioFile(forWriting: audio, settings: format.settings).write(from: buffer)

        let lyrics = try LyricImport.parse(Data("灯が見える\nもう一度歌う".utf8), filename: "original.txt")
        var song = Song(id: try AudioFeatures.fingerprint(audio), audioURL: audio, duration: 4)
        song.lyrics = lyrics
        song.detectedLanguage = .ja
        song.phrases = LyricImport.phrases(from: lyrics, duration: song.duration)
        song.phrases[0].text = "灯《ひ》が見える"
        song.phrases[0].span = Span(0.4, 1.6)
        song.phrases[0].source = .aligned
        song.analysis = AlignmentRecord(backend: "fixture", phrases: song.phrases)
        song.position = 1.25
        song.selected = song.phrases[0].id
        song.settings.speed = 0.8
        var library = Library()
        library.current = song.id
        library.songs = [song]
        let libraryURL = profile.appending(path: "Library.json")
        try library.save(to: libraryURL)
        try CalibratedLRC.save(song)
        let model = PracticeModel(profile: profile)
        defer { model.previewJob?.cancel() }

        var revision = song
        revision.phrases[0].span = Span(0.4, 1.4)
        revision.phrases[0].text = "灯《あかり》が見える"
        revision.phrases[1].span = Span(2.1, 3.6)
        revision.phrases[1].issue = "待校准 · 按相邻句估算"
        try CalibratedLRC.save(revision)
        model.switchSong(song.id)
        XCTAssertEqual(model.phrases.map(\.span), revision.phrases.map(\.span))
        XCTAssertEqual(model.phrases.map(\.id), song.phrases.map(\.id))
        XCTAssertEqual(model.phrases.map(\.sourceIDs), song.phrases.map(\.sourceIDs))
        XCTAssertEqual(model.phrases[0].text, song.phrases[0].text)
        XCTAssertEqual(model.phrases[1].issue, revision.phrases[1].issue)
        XCTAssertEqual(model.selected?.id, song.selected)
        XCTAssertEqual(model.song?.lyrics?.original, lyrics.original)
        XCTAssertEqual(model.song?.analysis?.phrases, song.analysis?.phrases)
        XCTAssertEqual(model.position, song.position, accuracy: 0.001)
        XCTAssertEqual(model.settings.speed, song.settings.speed)
        XCTAssertEqual(try Library.load(from: libraryURL).songs.first?.phrases, model.phrases)

        // A previous sidecar must not undo a newer local edit after the export failed.
        library.songs[0].pendingCalibrationWrite = .init(previousDigest: nil)
        try library.save(to: libraryURL)
        let reopened = PracticeModel(profile: profile)
        defer { reopened.previewJob?.cancel() }
        XCTAssertEqual(reopened.phrases, song.phrases)
        XCTAssertNotNil(reopened.lyricFileNotice)

        library.songs[0].pendingCalibrationWrite = CalibratedLRC.pendingWrite(for: song)
        try library.save(to: libraryURL)
        let retry = PracticeModel(profile: profile)
        defer { retry.previewJob?.cancel() }
        XCTAssertEqual(retry.phrases, song.phrases)
        XCTAssertNil(retry.song?.pendingCalibrationWrite)
        XCTAssertEqual(try Data(contentsOf: CalibratedLRC.destination(for: song)), CalibratedLRC.data(for: song))

        let moved = profile.appending(path: "moved", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        revision.audioURL = moved.appending(path: audio.lastPathComponent)
        try FileManager.default.copyItem(at: audio, to: revision.audioURL)
        try CalibratedLRC.save(revision)
        retry.openAudio(revision.audioURL, lyrics: nil, relink: true)
        await retry.loadJob?.value
        XCTAssertEqual(retry.song?.originalAudioURL, revision.audioURL)
        XCTAssertEqual(retry.phrases, song.phrases)
        XCTAssertNotNil(retry.lyricFileNotice)
        XCTAssertEqual(try Data(contentsOf: CalibratedLRC.destination(for: revision)), CalibratedLRC.data(for: revision))
    }

    func testCalibratedLRCKeepsOriginalAndExternalEditsWithoutDuplicatingCopies() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var song = Song(id: "song", audioURL: directory.appending(path: "曲.mp3"), duration: 10)
        song.phrases = [Phrase(sourceIDs: [], text: "The original", span: Span(1, 5), source: .manual)]
        let url = CalibratedLRC.destination(for: song)
        let original = Data("[00:02.00]元の歌詞\r\n".utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] })
        try original.write(to: url)
        let first = try XCTUnwrap(CalibratedLRC.save(song))
        XCTAssertEqual(first.lastPathComponent, "曲.original.lrc")
        XCTAssertEqual(try Data(contentsOf: first), original)
        XCTAssertNil(try CalibratedLRC.save(song))

        song.phrases[0].span = Span(2, 6)
        XCTAssertNil(try CalibratedLRC.save(song))
        XCTAssertEqual(try Data(contentsOf: url), CalibratedLRC.data(for: song))
        try Data("[00:01.0]外部编辑\n".utf8).write(to: url)
        let second = try XCTUnwrap(CalibratedLRC.save(song))
        XCTAssertEqual(second.lastPathComponent, "曲.original-2.lrc")
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "[00:01.0]外部编辑\n")
    }

    @MainActor
    func testOpeningOlderLyricsRemovesSpeakerCuesAndKeepsManualEdits() throws {
        let profile = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: profile) }
        let audio = profile.appending(path: "song.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64_000))
        buffer.frameLength = buffer.frameCapacity
        try AVAudioFile(forWriting: audio, settings: format.settings).write(from: buffer)

        let text = "[00:00.100]女：\n[00:00.300]男：听见钟声\n[00:02.000]灯还亮着"
        let lyrics = try LyricImport.parse(Data(text.utf8), filename: "song.lrc")
        var song = Song(id: "fixture", audioURL: audio, duration: 4)
        song.lyrics = lyrics
        song.lyricLayoutVersion = 5
        song.phrases = zip(lyrics.lines, [Span(0.1, 0.3), Span(0.3, 1.8), Span(2, 3.6)]).map { line, span in
            Phrase(sourceIDs: [line.id], text: line.text, span: span, source: .aligned)
        }
        song.phrases[2].source = .manual
        song.phrases[2].text = "街灯还亮着"
        song.position = 2.7
        song.selected = song.phrases[2].id
        var library = Library()
        library.songs = [song]
        library.current = song.id
        try library.save(to: profile.appending(path: "Library.json"))

        let model = PracticeModel(profile: profile)
        defer { model.previewJob?.cancel() }
        XCTAssertEqual(model.phrases.map(\.text), ["听见钟声", "街灯还亮着"])
        XCTAssertEqual(model.phrases[0].span, song.phrases[1].span)
        XCTAssertEqual(model.selected, song.phrases[2])
        XCTAssertEqual(model.position, 2.7, accuracy: 0.001)
    }

    @MainActor
    func testCalibrationSavesLyricsAndBoundsAndCanRetryAFailedWrite() throws {
        let profile = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: profile) }
        let audio = profile.appending(path: "fixture.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_000))
        buffer.frameLength = 32_000
        try AVAudioFile(forWriting: audio, settings: format.settings).write(from: buffer)

        let row = Phrase(sourceIDs: [], text: "灯が見える", span: Span(0.5, 1.5), source: .estimated)
        let savedFile = profile.appending(path: "Library.json")
        var song = Song(id: "fixture", audioURL: audio, duration: 2)
        song.phrases = [row]
        let lrc = CalibratedLRC.destination(for: song)
        var library = Library()
        library.current = song.id
        library.songs = [song]
        try library.save(to: savedFile)

        let model = PracticeModel(profile: profile)
        model.updateLyric(id: row.id, text: "灯《ひ》が見える", translation: "看见灯火")
        var candidate = try XCTUnwrap(model.phrases.first)
        candidate.span = Span(0.3, 1.2)
        candidate.source = .aligned
        let record = AlignmentRecord(backend: "fixture", phrases: [candidate], timingVersion: LocalAnalysis.timingVersion)
        model.alignmentPreview = record

        let before = try Data(contentsOf: savedFile)
        try FileManager.default.removeItem(at: savedFile)
        try FileManager.default.createDirectory(at: savedFile, withIntermediateDirectories: false)
        model.applyAlignment(ids: nil)
        XCTAssertEqual(model.phrases.first?.span, row.span)
        XCTAssertNil(model.song?.analysis)
        XCTAssertTrue(model.showAlignmentPreview)
        XCTAssertEqual(model.alignmentPreview?.date, record.date)
        XCTAssertNotNil(model.message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: lrc.path))

        try FileManager.default.removeItem(at: savedFile)
        try before.write(to: savedFile)
        try FileManager.default.createDirectory(at: lrc, withIntermediateDirectories: false)
        model.message = nil
        model.applyAlignment(ids: nil)
        XCTAssertNil(model.alignmentPreview)
        XCTAssertEqual(model.notice?.key, "已保存校准结果。")
        XCTAssertNotNil(model.lyricFileNotice)
        try FileManager.default.removeItem(at: lrc)

        let reopened = PracticeModel(profile: profile)
        XCTAssertEqual(reopened.phrases.first, candidate)
        XCTAssertEqual(reopened.song?.analysis?.timingVersion, LocalAnalysis.timingVersion)
        XCTAssertNil(reopened.analysisJob)
        XCTAssertEqual(reopened.notice, "已恢复上次校准和练唱进度。")
        XCTAssertEqual(try Data(contentsOf: lrc), CalibratedLRC.data(for: try XCTUnwrap(reopened.song)))
        let olderSidecar = try Data(contentsOf: lrc)
        reopened.updateLyric(id: row.id, text: "灯《ともしび》が見える")
        let updated = try LyricImport.parse(Data(contentsOf: lrc), filename: lrc.lastPathComponent)
        let annotated = try XCTUnwrap(updated.lines.first?.text)
        XCTAssertEqual(JapaneseReading.writtenForm(annotated), "灯が見える")
        XCTAssertTrue(JapaneseReading.parts(annotated).contains { $0.text == "灯" && $0.reading == "ともしび" })
        XCTAssertEqual(updated.lines.first?.end, 1.2)
        XCTAssertEqual(updated.lines.first?.translation, "看见灯火")
        reopened.importLyrics(lrc)
        XCTAssertEqual(reopened.phrases.first?.id, row.id)
        XCTAssertEqual(reopened.song?.analysis?.timingVersion, LocalAnalysis.timingVersion)
        try olderSidecar.write(to: lrc)
        reopened.importLyrics(lrc)
        XCTAssertEqual(reopened.phrases.first?.text, "灯《ともしび》が見える")
        XCTAssertEqual(reopened.song?.analysis?.timingVersion, LocalAnalysis.timingVersion)
        model.previewJob?.cancel()
        reopened.previewJob?.cancel()
    }
}
