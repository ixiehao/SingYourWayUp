import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class RealPracticeJourneyQATests: XCTestCase {
    @MainActor
    func testMandarinRecordingRetainsVerifiedFirstPhraseAndFinalTiming() async throws {
        guard let path = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_FATHER"],
              let profile = ProcessInfo.processInfo.environment["SINGYOURWAYUP_DATA_DIR"] else {
            throw XCTSkip("Set SINGYOURWAYUP_QA_FATHER to a staged audio file and use an isolated profile.")
        }
        let audio = URL(fileURLWithPath: path)
        let root = URL(fileURLWithPath: profile, isDirectory: true)
        if let reference = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_FATHER_REFERENCE"] {
            let destination = URL(fileURLWithPath: reference, isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            _ = try await AutomaticVocals.separate(audio, modelURL: XCTUnwrap(AutomaticVocals.modelURL), in: destination) { _ in }
            return
        }
        let model = PracticeModel(profile: root)
        defer { model.pause(); model.previewJob?.cancel(); model.cancelAlignment(); model.audio.unload() }
        model.ingest([audio])
        await model.loadJob?.value
        let alignment = try XCTUnwrap(model.analysisJob)
        await alignment.value
        let song = try XCTUnwrap(model.song)
        XCTAssertEqual(song.phrases.count, 18)
        XCTAssertEqual(song.analysis?.timingVersion, LocalAnalysis.timingVersion)
        for (index, expected) in [(0, Span(29.65, 35.70)), (14, Span(192.80, 198.32)),
                                  (15, Span(198.72, 207.02)), (17, Span(213.19, 221.13))] {
            let actual = try XCTUnwrap(song.phrases[index].span)
            XCTAssertEqual(actual.start, expected.start, accuracy: 0.23, "Start of phrase \(index + 1)")
            XCTAssertEqual(actual.end, expected.end, accuracy: 0.28, "End of phrase \(index + 1)")
        }
        for index in [3, 7, 8, 9] {
            XCTAssertNil(song.phrases[index].span)
            XCTAssertEqual(song.phrases[index].issue, "待校准 · 未检测到独立人声")
        }
        let saved = try Data(contentsOf: CalibratedLRC.destination(for: song))
        XCTAssertEqual(CalibratedLRC.recordingMatches(saved, songID: song.id), true)
    }

    @MainActor
    func testMissingMandarinLyricsWithLocalSong() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["SINGYOURWAYUP_QA_UNTIMED_MANDARIN"],
              let profile = environment["SINGYOURWAYUP_DATA_DIR"] else {
            throw XCTSkip("Stage the local recording and its untimed TXT beside an isolated profile.")
        }
        let track = URL(fileURLWithPath: path)
        let model = PracticeModel(profile: URL(fileURLWithPath: profile, isDirectory: true))
        defer { model.pause(); model.previewJob?.cancel(); model.cancelAlignment(); model.audio.unload() }
        model.ingest([track])
        await model.loadJob?.value
        let job = try XCTUnwrap(model.analysisJob)
        await job.value
        let song = try XCTUnwrap(model.song)
        XCTAssertEqual(song.lyrics?.format, "txt")
        XCTAssertEqual(song.analysis?.timingVersion, LocalAnalysis.timingVersion)
        XCTAssertEqual(song.phrases.count, 25)
        let rows = [6, 14].map { song.phrases[$0] }
        print("Mandarin recovery:", rows.map { $0.span as Any })
        for (row, expected) in zip(rows, [Span(64.72, 68.94), Span(127.54, 131.90)]) {
            let actual = try XCTUnwrap(row.span)
            XCTAssertEqual(actual.start, expected.start, accuracy: 0.35)
            XCTAssertEqual(actual.end, expected.end, accuracy: 0.35)
            XCTAssertTrue(row.needsBoundaryReview)
        }
        XCTAssertNil(song.phrases[12].span, "A long interval with weak text evidence should remain available for review.")
        let sidecar = try Data(contentsOf: CalibratedLRC.destination(for: song))
        XCTAssertEqual(CalibratedLRC.recordingMatches(sidecar, songID: song.id), true)
        try await exercisePlayback(of: song, with: model)
    }

    @MainActor
    func testBatchCalibrationAndPracticeWithLocalSongs() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let songsPath = environment["SINGYOURWAYUP_QA_JOURNEY_SONGS"],
              let profilePath = environment["SINGYOURWAYUP_DATA_DIR"] else {
            throw XCTSkip("Use a staging directory containing local audio and lyrics, and an isolated profile.")
        }
        let directory = URL(fileURLWithPath: songsPath, isDirectory: true)
        let profile = URL(fileURLWithPath: profilePath, isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let tracks = files.filter { AudioImport.extensions.contains($0.pathExtension.lowercased()) }
        let timedStems = Set(files.filter { $0.pathExtension.lowercased() == "lrc" }.map {
            $0.deletingPathExtension().lastPathComponent
        })
        let ordered = tracks.filter { !timedStems.contains($0.deletingPathExtension().lastPathComponent) }
            + tracks.filter { timedStems.contains($0.deletingPathExtension().lastPathComponent) }
        let model = PracticeModel(profile: profile)
        defer { model.pause(); model.previewJob?.cancel(); model.cancelAlignment(); model.audio.unload() }
        if environment["SINGYOURWAYUP_QA_JOURNEY_PLAY_ONLY"] != "1" {
            XCTAssertTrue(model.library.songs.isEmpty, "Start the import test in an empty staging profile.")
            model.ingest(ordered)
            await model.loadJob?.value
            await model.analysisJob?.value
            let report = try XCTUnwrap(model.batchResult)
            XCTAssertEqual(report.added, tracks.count)
            XCTAssertEqual(report.paired, tracks.count)
            XCTAssertTrue(report.unreadable.isEmpty)
            XCTAssertTrue(report.missingLyrics.isEmpty)
            model.batchResult = nil
            print("Journey: imported and automatically paired \(report.paired) tracks.")
            model.startLibraryAlignment()
            let job = try XCTUnwrap(model.libraryAlignmentJob)
            await job.value
            let alignment = try XCTUnwrap(model.libraryAlignmentReport)
            print("Journey: calibration saved=\(alignment.saved) failed=\(alignment.failed) review=\(alignment.reviewLines) \(alignment.details)")
            XCTAssertEqual(alignment.saved, tracks.count)
            XCTAssertEqual(alignment.failed, 0)
            XCTAssertTrue(alignment.details.isEmpty, "All tracks should use the full production pipeline and export sidecars.")
        }
        XCTAssertEqual(model.library.songs.count, tracks.count)
        for original in model.library.songs {
            let data = try Data(contentsOf: CalibratedLRC.destination(for: original))
            XCTAssertEqual(CalibratedLRC.recordingMatches(data, songID: original.id), true)
            let sidecar = try LyricImport.parse(data, filename: "song.lrc")
            XCTAssertEqual(sidecar.lines.count, original.phrases.count)
            XCTAssertNotNil(original.analysis)
            let timed = original.phrases.filter { $0.span != nil }.count
            XCTAssertGreaterThanOrEqual(timed, 3)
            print("Journey: \(original.title), \(timed)/\(original.phrases.count) timed, \(original.analysis?.backend ?? "missing backend")")
            try await exercisePlayback(of: original, with: model)
        }
        let saved = try XCTUnwrap(model.song)
        let savedPosition = model.position
        model.audio.unload()
        let reopened = PracticeModel(profile: profile)
        defer { reopened.pause(); reopened.previewJob?.cancel(); reopened.audio.unload() }
        await reopened.loadJob?.value
        XCTAssertEqual(reopened.song?.id, saved.id)
        XCTAssertEqual(reopened.song?.phrases, saved.phrases)
        XCTAssertEqual(reopened.position, savedPosition, accuracy: 0.025)
        XCTAssertEqual(reopened.practiceMode, false)
    }

    @MainActor
    private func exercisePlayback(of song: Song, with model: PracticeModel) async throws {
        model.switchSong(song.id)
        await model.loadJob?.value
        XCTAssertTrue(model.playable)
        model.setPracticeMode(true)
        model.updateSettings { $0.speed = 1.25; $0.loop = true; $0.repeatCount = 2; $0.gap = 0.3 }
        let lines = model.phrases
        if let untimed = lines.indices.dropFirst().dropLast().first(where: {
            lines[$0].span == nil && lines[$0 - 1].span != nil && lines[$0 + 1].span != nil
        }) {
            for phraseMode in [false, true] {
                model.setPracticeMode(phraseMode)
                model.select(lines[untimed - 1].id)
                model.step(1)
                XCTAssertEqual(model.selected?.id, lines[untimed + 1].id)
                XCTAssertTrue(model.isPlaying)
                XCTAssertNil(model.editingPhraseID)
            }
            print("Journey: \(song.title), navigated across untimed lyric \(untimed + 1) in both modes.")
        }
        let candidate = try XCTUnwrap(model.phrases.enumerated().compactMap { index, line in
            model.settings.playbackSpan(in: model.phrases, at: index, duration: song.duration).map { (line.id, $0) }
        }.filter { $0.1.duration >= 0.45 }.min { $0.1.duration < $1.1.duration })
        model.select(candidate.0)
        XCTAssertTrue(model.isPlaying)
        try await observe(model, "wait for repeat gap") { model.isWaiting }
        XCTAssertEqual(model.position, candidate.1.end, accuracy: 0.04)
        try await observe(model, "restart after repeat gap") {
            model.isPlaying && !model.isWaiting && model.position < candidate.1.end - 0.05
        }
        XCTAssertEqual(model.selected?.id, candidate.0)
        model.setPracticeMode(false)
        XCTAssertTrue(model.isPlaying, "Switching to whole song must continue playback.")
        let pairs = zip(model.phrases, model.phrases.dropFirst()).compactMap { first, next -> (Phrase, Phrase, Span, Span)? in
            guard let a = first.span, let b = next.span, a.duration > 0.4, b.duration > 0.4,
                  b.start >= a.end - 0.025, b.start <= a.end + 1 else { return nil }
            return (first, next, a, b)
        }
        let pair = try XCTUnwrap(pairs.first)
        model.seek(pair.2.end - 0.25)
        try await observe(model, "follow first row during whole-song playback") { model.currentLyric?.id == pair.0.id }
        try await observe(model, "follow next row without interrupting playback") { model.currentLyric?.id == pair.1.id }
        XCTAssertEqual(model.selected?.id, pair.1.id)
        XCTAssertTrue(model.isPlaying)
        model.pause()
        XCTAssertNil(model.message)
        print("Journey: \(song.title), loop gap, live mode switch and successive lyrics passed.")
    }

    @MainActor
    private func observe(_ model: PracticeModel, _ goal: String, until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        repeat {
            model.tick()
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(15))
        } while ContinuousClock.now < deadline
        XCTFail("Could not \(goal). Position \(model.position), playing \(model.isPlaying)")
    }
}
