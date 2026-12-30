import AVFoundation
import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class EditingReliabilityTests: XCTestCase {
    func testReadOnlyLibraryPortableLyricsRoundTrip() throws {
        guard let path = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_EDIT_LIBRARY"] else {
            throw XCTSkip("Set SINGYOURWAYUP_QA_EDIT_LIBRARY to a read-only library snapshot.")
        }
        let snapshot = try Library.load(from: URL(fileURLWithPath: path))
        var lyricsCount = 0
        var phraseCount = 0
        for (index, song) in snapshot.songs.enumerated() where !song.phrases.isEmpty {
            let bytes = CalibratedLRC.data(for: song)
            let restored = try LyricImport.parse(bytes, filename: "check.lrc")
            lyricsCount += 1
            phraseCount += song.phrases.count
            XCTAssertTrue(CalibratedLRC.recordingMatches(bytes, songID: song.id) == true, "Song \(index + 1) signature")
            XCTAssertTrue(restored.lines.count == song.phrases.count, "Song \(index + 1) line count")
            for (row, pair) in zip(song.phrases, restored.lines).enumerated() {
                let (before, after) = pair
                let context = "Song \(index + 1) row \(row + 1)"
                let shouldAnnotate = JapaneseReading.applies(to: before, trackLanguage: song.detectedLanguage)
                let original = shouldAnnotate ? JapaneseReading.writtenForm(before.text) : before.text
                let returned = shouldAnnotate ? JapaneseReading.writtenForm(after.text) : after.text
                XCTAssertTrue(original == returned, "\(context) written lyric")
                XCTAssertTrue(before.translation == after.translation, "\(context) translation")
                if let span = before.span?.bounded(by: song.duration) {
                    XCTAssertTrue(abs((after.start ?? -1) - span.start) <= 0.00051, "\(context) start")
                    XCTAssertTrue(abs((after.end ?? -1) - span.end) <= 0.00051, "\(context) end")
                } else {
                    XCTAssertNil(after.start, "\(context) untimed line")
                }
            }
        }
        print("Portable lyric round-trip: \(lyricsCount)/\(snapshot.songs.count) songs contain practice lines, \(phraseCount) lines checked")
    }

    @MainActor
    func testRestoringImportedTimingAfterReopenRetainsSeparateBoundaryEditsAndEditedText() async throws {
        try await withTemporaryProfile { folder in
            let audio = folder.appending(path: "Synthetic.wav")
            try writeSilentAudio(to: audio, seconds: 8)
            let lrc = audio.deletingPathExtension().appendingPathExtension("lrc")
            let imported = """
            [00:01.000]<00:01.000>First line<00:02.000>
            [00:02.200]<00:02.200>Second line<00:03.200>
            [00:03.400]<00:03.400>Third line<00:04.400>
            [00:04.600]<00:04.600>Fourth line<00:05.600>
            """
            let originalLRC = Data(imported.utf8)
            try originalLRC.write(to: lrc)
            let model = PracticeModel(profile: folder)
            model.ingest([audio, lrc])
            await model.loadJob?.value
            await model.previewJob?.value
            let original = model.phrases
            XCTAssertEqual(original.count, 4)

            model.editPhrase(original[1].id, editText: false)
            XCTAssertTrue(model.setBounds(Span(2.3, 3.1)))
            model.updateLyric(id: original[2].id, text: "Edited third line", translation: "")
            model.offsetTimes(by: 0.25)
            XCTAssertEqual(model.phrases[0].timingShiftedAsGroup, true)
            XCTAssertNil(model.phrases[1].timingShiftedAsGroup)
            XCTAssertEqual(model.phrases[2].timingShiftedAsGroup, true)
            model.editPhrase(original[3].id, editText: false)
            XCTAssertTrue(model.setBounds(Span(5.0, 5.7)))
            XCTAssertNil(model.phrases[3].timingShiftedAsGroup)
            let shifted = model.phrases
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: "Synthetic.original.lrc")), originalLRC)
            let savedShift = try Data(contentsOf: lrc)

            let reopened = PracticeModel(profile: folder)
            await reopened.previewJob?.value
            XCTAssertEqual(reopened.phrases, shifted)
            reopened.restoreImportedTimes()
            XCTAssertEqual(reopened.phrases.map(\.span), [Span(1, 2), Span(2.55, 3.35), Span(3.4, 4.4), Span(5.0, 5.7)])
            XCTAssertEqual(reopened.phrases[2].text, "Edited third line")
            XCTAssertTrue(reopened.phrases.allSatisfy { $0.timingShiftedAsGroup == nil })
            let savedRestore = try Data(contentsOf: lrc)
            XCTAssertNotEqual(savedRestore, savedShift)
            let portable = try LyricImport.parse(savedRestore, filename: lrc.lastPathComponent)
            XCTAssertEqual(portable.lines[2].text, "Edited third line")
            XCTAssertEqual(portable.lines[2].start, 3.4)
            reopened.undoEdit()
            XCTAssertEqual(reopened.phrases, shifted)
            XCTAssertEqual(try Data(contentsOf: lrc), savedShift)

            reopened.editPhrase(original[0].id, editText: false)
            reopened.seekForCalibration(1.45, phraseID: original[0].id)
            reopened.anchorFirstLyricAtPlayhead()
            XCTAssertNil(reopened.phrases.first?.timingShiftedAsGroup)
            reopened.restoreImportedTimes()
            XCTAssertEqual(try XCTUnwrap(reopened.phrases.first?.span).start, 1.45, accuracy: 0.001)
        }
    }

    @MainActor
    func testWholeOffsetOutsideAudioCanStillRestoreOriginalTimingAndWriteTheSidecar() async throws {
        try await withTemporaryProfile { folder in
            let audio = folder.appending(path: "Synthetic.wav")
            try writeSilentAudio(to: audio, seconds: 5)
            let lrc = audio.deletingPathExtension().appendingPathExtension("lrc")
            try "[00:01.000]<00:01.000>First line<00:02.000>".write(to: lrc, atomically: true, encoding: .utf8)
            let model = PracticeModel(profile: folder)
            model.ingest([audio, lrc])
            await model.loadJob?.value
            await model.previewJob?.value
            model.offsetTimes(by: 6)

            let shifted = try XCTUnwrap(model.phrases.first)
            XCTAssertNil(shifted.span)
            XCTAssertEqual(shifted.timingShiftedAsGroup, true)
            let portable = try LyricImport.parse(Data(contentsOf: lrc), filename: lrc.lastPathComponent)
            XCTAssertTrue(portable.isCalibratedLRC)
            XCTAssertNil(portable.lines.first?.start)
            model.restoreImportedTimes()
            XCTAssertEqual(model.phrases.first?.span, Span(1, 2))
            XCTAssertNil(model.phrases.first?.timingShiftedAsGroup)
        }
    }

    @MainActor
    func testMergingWithAnUntimedLineRetainsTheEstablishedBoundaryForReview() async throws {
        try await withTemporaryProfile { folder in
            let audio = folder.appending(path: "Synthetic.wav")
            try writeSilentAudio(to: audio, seconds: 5)
            let lrc = audio.deletingPathExtension().appendingPathExtension("lrc")
            try "[00:01.000]<00:01.000>First line<00:02.000>\nUntimed neighbor".write(to: lrc, atomically: true, encoding: .utf8)
            let model = PracticeModel(profile: folder)
            model.ingest([audio, lrc])
            await model.loadJob?.value
            await model.previewJob?.value

            let firstID = try XCTUnwrap(model.phrases.first?.id)
            model.editPhrase(firstID, editText: false)
            XCTAssertTrue(model.setBounds(Span(1.1, 2.1)))
            let before = model.phrases
            XCTAssertEqual(before.count, 2)
            let untimed = try XCTUnwrap(before.last)
            XCTAssertNil(untimed.span)

            XCTAssertTrue(model.mergeWithNext(before[0], next: untimed))
            XCTAssertEqual(model.phrases.count, 1)
            XCTAssertEqual(model.phrases.first?.span, Span(1.1, 2.1))
            XCTAssertEqual(model.phrases.first?.source, .uncertain)
            XCTAssertEqual(model.phrases.first?.issue, TimedLyricCalibration.retainedTimingIssue)
            let restored = try LyricImport.parse(Data(contentsOf: lrc), filename: lrc.lastPathComponent)
            XCTAssertEqual(restored.lines.first?.start, 1.1)
            XCTAssertEqual(restored.lines.first?.reviewIssue, TimedLyricCalibration.retainedTimingIssue)
            model.undoEdit()
            XCTAssertEqual(model.phrases, before)
        }
    }

    func testInstrumentalProviderNoticeIsNotAPlayablePhrase() throws {
        let notice = "[00:05.00]此歌曲为没有填词的纯音乐，请您欣赏"
        let placeholder = try LyricImport.parse(Data(notice.utf8), filename: "Track.lrc")
        XCTAssertTrue(LyricImport.phrases(from: placeholder, duration: 20).isEmpty)
        let mixed = try LyricImport.parse(Data("\(notice)\n[00:10.00]听见钟声".utf8), filename: "Track.lrc")
        XCTAssertEqual(LyricImport.phrases(from: mixed, duration: 20).last?.text, "听见钟声")
    }

    @MainActor
    private func withTemporaryProfile(_ run: (URL) async throws -> Void) async throws {
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-EditingQA-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await run(folder)
    }

    private func writeSilentAudio(to url: URL, seconds: Int) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData)[0].initialize(repeating: 0, count: Int(buffer.frameLength))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        for _ in 0..<seconds { try file.write(from: buffer) }
    }
}
