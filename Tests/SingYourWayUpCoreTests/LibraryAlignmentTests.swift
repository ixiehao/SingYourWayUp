import AVFoundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class LibraryAlignmentTests: XCTestCase {
    @MainActor
    func testLibraryContinuesAfterFailureAndSavesAnOffscreenSong() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try fixture("first", in: folder)
        let broken = try fixture("broken", in: folder)
        let last = try fixture("last", in: folder)
        let missing = try fixture("missing", in: folder)
        try FileManager.default.removeItem(at: missing.audioURL)
        var noLyrics = try fixture("no lyrics", in: folder)
        noLyrics.phrases = []
        noLyrics.lyrics = nil
        let original = Data("[00:00.50]Original local lyrics\n".utf8)
        try original.write(to: CalibratedLRC.destination(for: last))
        let model = try openLibrary([first, broken, noLyrics, last, missing], in: folder)
        await model.previewJob?.value

        model.beginLibraryAlignment { song, progress in
            if song.id == "broken" { throw CocoaError(.fileReadCorruptFile) }
            progress(0.5)
            return (song.audioURL, Self.result(for: song))
        }
        await model.libraryAlignmentJob?.value

        let result = try XCTUnwrap(model.libraryAlignmentReport)
        XCTAssertEqual(result.finished, 5)
        XCTAssertEqual(result.saved, 2)
        XCTAssertEqual(result.skipped, 2)
        XCTAssertEqual(result.failed, 1)
        XCTAssertFalse(result.stopped)
        XCTAssertNil(model.libraryAlignmentProgress)
        XCTAssertEqual(model.song?.id, first.id)
        let persisted = try Library.load(from: model.storeURL)
        let song = try XCTUnwrap(persisted.songs.first { $0.id == last.id })
        XCTAssertEqual(song.phrases[0].span, last.phrases[0].span, "Keep the manual boundary")
        XCTAssertEqual(song.phrases[1].span, Span(3, 4))
        XCTAssertEqual(song.position, last.position)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "last.original.lrc")), original)
        let saved = try Data(contentsOf: CalibratedLRC.destination(for: last))
        XCTAssertEqual(CalibratedLRC.recordingMatches(saved, songID: last.id), true)
        XCTAssertNil(persisted.songs.first { $0.id == broken.id }?.analysis)
        model.libraryAlignmentReport = nil
        XCTAssertTrue(model.hasCompletedLibraryAlignment)
        model.showCompletedLibraryAlignment()
        XCTAssertEqual(model.libraryAlignmentReport?.id, result.id)
        XCTAssertEqual(model.libraryAlignmentReport?.failed, 1)
        model.libraryAlignmentReport = nil
        model.change { $0.phrases[1].text += " edit" }
        XCTAssertFalse(model.hasCompletedLibraryAlignment)
        model.showCompletedLibraryAlignment()
        XCTAssertNil(model.libraryAlignmentReport)
    }

    @MainActor
    func testStoppingKeepsCompletedWorkAndDoesNotWriteTheInFlightSong() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try fixture("first", in: folder)
        let second = try fixture("second", in: folder)
        let model = try openLibrary([first, second], in: folder)
        await model.previewJob?.value
        let (secondStarted, signal) = AsyncStream<Void>.makeStream()
        model.beginLibraryAlignment { song, _ in
            if song.id == second.id {
                signal.yield(())
                signal.finish()
                try await Task.sleep(for: .seconds(20))
            }
            return (song.audioURL, Self.result(for: song))
        }
        for await _ in secondStarted { break }
        model.stopLibraryAlignment()
        await model.libraryAlignmentJob?.value
        let result = try XCTUnwrap(model.libraryAlignmentReport)
        XCTAssertTrue(result.stopped)
        XCTAssertEqual(result.finished, 1)
        XCTAssertEqual(result.saved, 1)
        XCTAssertFalse(model.hasCompletedLibraryAlignment)
        XCTAssertTrue(model.supplementalSongIDs(for: result).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: CalibratedLRC.destination(for: first).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: CalibratedLRC.destination(for: second).path))
        let persisted = try Library.load(from: model.storeURL)
        XCTAssertNotNil(persisted.songs.first?.analysis)
        XCTAssertNil(persisted.songs.last?.analysis)
    }

    @MainActor
    func testSavedBatchIsReusedAfterReopenAndCanBeRecalibrated() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var song = try fixture("saved", in: folder)
        song.id = try AudioFeatures.fingerprint(song.audioURL)
        let model = try openLibrary([song], in: folder)
        await model.previewJob?.value
        let check = LibraryCalibrationReuse(inferenceFiles: [])
        model.beginLibraryAlignment(reuse: check) { song, _ in (song.audioURL, Self.result(for: song)) }
        await model.libraryAlignmentJob?.value
        XCTAssertEqual(model.libraryAlignmentReport?.saved, 1)

        let persisted = try Library.load(from: model.storeURL)
        let saved = try XCTUnwrap(persisted.songs.first)
        XCTAssertNotNil(saved.calibrationReceipt)
        XCTAssertNil(saved.pendingCalibrationWrite)
        let sidecar = try Data(contentsOf: CalibratedLRC.destination(for: saved))
        let reopened = PracticeModel(profile: folder)
        await reopened.previewJob?.value
        reopened.beginLibraryAlignment(reuse: check) { _, _ in
            throw CocoaError(.fileReadUnknown)
        }
        await reopened.libraryAlignmentJob?.value
        XCTAssertEqual(reopened.libraryAlignmentReport?.reused, 1)
        XCTAssertEqual(reopened.libraryAlignmentReport?.failed, 0)
        XCTAssertEqual(try Data(contentsOf: CalibratedLRC.destination(for: saved)), sidecar)

        reopened.beginLibraryAlignment(reuse: LibraryCalibrationReuse(inferenceFiles: [], keepSaved: false)) {
            song, _ in (song.audioURL, Self.result(for: song))
        }
        await reopened.libraryAlignmentJob?.value
        XCTAssertEqual(reopened.libraryAlignmentReport?.saved, 1)
        XCTAssertEqual(reopened.libraryAlignmentReport?.reused, 0)
    }

    func testReceiptRejectsChangedInputsAndDirtySidecars() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var song = try fixture("saved", in: folder)
        song.id = try AudioFeatures.fingerprint(song.audioURL)
        let helper = folder.appending(path: "helper")
        try Data("engine".utf8).write(to: helper)
        let reuse = LibraryCalibrationReuse(inferenceFiles: [helper])
        let previous = try await reuse.recording(for: song)
        let recording = try XCTUnwrap(previous)
        let analysis = Self.result(for: song)
        song.analysis = analysis
        song.phrases = analysis.phrases
        let sidecar = CalibratedLRC.data(for: song)
        XCTAssertTrue(reuse.accepts(song, recording: recording, sidecar: sidecar), "Verified exports from older versions can be reused.")
        song.calibrationReceipt = LibraryCalibrationReuse.receipt(for: song, recording: recording)
        song.position = 4.5
        song.settings.speed = 0.6
        XCTAssertTrue(reuse.accepts(song, recording: recording, sidecar: sidecar))
        XCTAssertFalse(reuse.accepts(song, recording: recording, sidecar: sidecar + Data("edit".utf8)))
        XCTAssertFalse(reuse.accepts(song, recording: recording, sidecar: nil))

        var changed = song
        changed.phrases[1].source = .manual
        XCTAssertFalse(reuse.accepts(changed, recording: recording, sidecar: CalibratedLRC.data(for: changed)))
        changed = song
        changed.phrases[0].text += "!"
        XCTAssertFalse(reuse.accepts(changed, recording: recording, sidecar: CalibratedLRC.data(for: changed)))
        changed = song
        changed.language = .ja
        XCTAssertFalse(reuse.accepts(changed, recording: recording, sidecar: CalibratedLRC.data(for: changed)))
        changed = song
        changed.pendingCalibrationWrite = PendingCalibrationWrite(previousDigest: nil)
        XCTAssertFalse(reuse.accepts(changed, recording: recording, sidecar: sidecar))

        try Data("new engine".utf8).write(to: helper, options: .atomic)
        let updated = try await reuse.recording(for: song)
        XCTAssertFalse(reuse.accepts(song, recording: try XCTUnwrap(updated), sidecar: sidecar))
    }

    @MainActor
    func testBatchKeepsAnLRCThatWasEditedDuringAnalysis() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var song = try fixture("external edit", in: folder)
        song.id = try AudioFeatures.fingerprint(song.audioURL)
        let url = CalibratedLRC.destination(for: song)
        try CalibratedLRC.save(song)
        let model = try openLibrary([song], in: folder)
        await model.previewJob?.value

        let edited = Data("[00:02.000]Edited in another app\n".utf8)
        model.beginLibraryAlignment(reuse: LibraryCalibrationReuse(inferenceFiles: [])) { song, _ in
            try edited.write(to: CalibratedLRC.destination(for: song), options: .atomic)
            return (song.audioURL, Self.result(for: song))
        }
        await model.libraryAlignmentJob?.value

        let report = try XCTUnwrap(model.libraryAlignmentReport)
        XCTAssertEqual(report.finished, 1)
        XCTAssertEqual(report.skipped, 1)
        XCTAssertEqual(report.saved, 0)
        XCTAssertEqual(report.failed, 0)
        XCTAssertEqual(try Data(contentsOf: url), edited)
        XCTAssertNil(try Library.load(from: model.storeURL).songs.first?.analysis)
        XCTAssertTrue(model.supplementalSongIDs(for: report).isEmpty)
    }

    @MainActor
    func testReviewAndRetryUseSeparateQueuesAndKeepTheOtherWorkAvailable() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var review = try fixture("review", in: folder)
        let source = try LyricImport.parse(Data("[00:00.500]Opening\n[00:02.400]Needs review\n[00:04.500]Already confirmed\n".utf8),
                                          filename: "review.lrc")
        review.lyrics = source
        review.phrases = LyricImport.phrases(from: source, duration: review.duration)
        let reviewID = review.id
        let failed = try ["failed 1", "failed 2", "failed 3"].map { try fixture($0, in: folder) }
        let failedIDs = Set(failed.map(\.id))
        let finished = try fixture("finished", in: folder)
        var noLyrics = try fixture("no lyrics", in: folder)
        noLyrics.lyrics = nil
        noLyrics.phrases = []
        let model = try openLibrary([review, finished, noLyrics] + failed, in: folder)
        await model.previewJob?.value
        model.beginLibraryAlignment { song, _ in
            if failedIDs.contains(song.id) { throw CocoaError(.fileReadUnknown) }
            var result = Self.result(for: song)
            if song.id == reviewID {
                result.phrases[1].source = .uncertain
                result.phrases[1].issue = TimedLyricCalibration.overlapIssue
                result.phrases[2].source = .aligned
                result.phrases[2].span = Span(4.6, 5.8)
                result.phrases[2].issue = nil
            }
            return (song.audioURL, result)
        }
        await model.libraryAlignmentJob?.value
        let initial = try XCTUnwrap(model.libraryAlignmentReport)
        XCTAssertEqual(initial.reviewSongIDs, [review.id])
        XCTAssertEqual(model.reviewableSongIDs(for: initial), [reviewID])
        let retries = model.supplementalSongIDs(for: initial)
        XCTAssertEqual(retries, failedIDs)
        XCTAssertEqual(retries.count, 3)
        let finishedDate = model.library.songs.first(where: { $0.id == finished.id })?.analysis?.date
        let reviewTargets = model.reviewableSongIDs(for: initial)
        model.beginLibraryAlignment(only: reviewTargets, reviewOnly: reviewTargets, previousReport: initial) { song, _ in
            var result = Self.result(for: song)
            if song.id == reviewID {
                result.phrases[1].span = Span(3.1, 4.3)
                result.phrases[2].span = Span(5, 5.5)
            }
            return (song.audioURL, result)
        }
        await model.libraryAlignmentJob?.value
        let afterReview = try XCTUnwrap(model.libraryAlignmentReport)
        XCTAssertEqual(afterReview.scope, .review)
        XCTAssertEqual(afterReview.saved, 1)
        XCTAssertEqual(afterReview.reviewLines, 0)
        XCTAssertTrue(model.reviewableSongIDs(for: afterReview).isEmpty)
        XCTAssertEqual(model.supplementalSongIDs(for: afterReview), failedIDs)
        let adjusted = try XCTUnwrap(model.library.songs.first(where: { $0.id == review.id }))
        XCTAssertEqual(adjusted.phrases[1].span, Span(3.1, 4.3))
        XCTAssertEqual(adjusted.phrases[2].span, Span(4.6, 5.8))

        model.beginLibraryAlignment(only: retries, previousReport: afterReview) { song, _ in
            (song.audioURL, Self.result(for: song))
        }
        await model.libraryAlignmentJob?.value
        let afterRetry = try XCTUnwrap(model.libraryAlignmentReport)
        XCTAssertEqual(afterRetry.scope, .supplement)
        XCTAssertEqual(afterRetry.saved, 3)
        XCTAssertTrue(model.reviewableSongIDs(for: afterRetry).isEmpty)
        XCTAssertTrue(model.supplementalSongIDs(for: afterRetry).isEmpty)
        XCTAssertEqual(model.library.songs.first(where: { $0.id == finished.id })?.analysis?.date, finishedDate)
    }

    @MainActor
    func testUnchangedReviewIsReusedAfterReopenAndInvalidatedByEngineChange() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var song = try fixture("reviewed", in: folder)
        song.id = try AudioFeatures.fingerprint(song.audioURL)
        song.phrases[1].source = .uncertain
        song.phrases[1].issue = TimedLyricCalibration.retainedTimingIssue
        try CalibratedLRC.save(song)
        let helper = folder.appending(path: "engine")
        let dictionary = folder.appending(path: "readings")
        try Data("engine before".utf8).write(to: helper)
        try Data("readings before".utf8).write(to: dictionary)
        let review = LibraryCalibrationReuse(inferenceFiles: [helper], readingDictionary: dictionary, keepSaved: false)
        let ids = Set([song.id])
        let model = try openLibrary([song], in: folder)
        await model.previewJob?.value

        model.beginLibraryAlignment(only: ids, reviewOnly: ids, reuse: review) { song, _ in
            (song.audioURL, AlignmentRecord(backend: "fixture", phrases: song.phrases))
        }
        await model.libraryAlignmentJob?.value
        let firstReport = try XCTUnwrap(model.libraryAlignmentReport)
        XCTAssertEqual(firstReport.reviewLines, 1)
        XCTAssertTrue(firstReport.reviewSongIDs.isEmpty)
        let stored = try XCTUnwrap(Library.load(from: model.storeURL).songs.first)
        XCTAssertNotNil(stored.unchangedAutomaticReviewReceipt)
        XCTAssertEqual(stored.phrases[1].issue, TimedLyricCalibration.retainedTimingIssue)
        let sidecar = CalibratedLRC.destination(for: stored)
        let sidecarBytes = try Data(contentsOf: sidecar)

        let reopened = PracticeModel(profile: folder)
        await reopened.previewJob?.value
        reopened.beginLibraryAlignment(only: ids, reviewOnly: ids, reuse: review) { _, _ in
            XCTFail("An unchanged review should not launch inference again.")
            throw CocoaError(.fileReadUnknown)
        }
        await reopened.libraryAlignmentJob?.value
        let reused = try XCTUnwrap(reopened.libraryAlignmentReport)
        XCTAssertEqual(reused.reused, 1)
        XCTAssertEqual(reused.reviewLines, 1)
        XCTAssertTrue(reused.reviewSongIDs.isEmpty)
        XCTAssertEqual(try Data(contentsOf: sidecar), sidecarBytes)

        try Data("readings updated".utf8).write(to: dictionary, options: .atomic)
        let updatedDictionary = try await review.recording(for: stored)
        XCTAssertNil(review.savedCalibration(stored, recording: try XCTUnwrap(updatedDictionary),
                                              sidecar: sidecarBytes, reviewOnly: true))
        try Data("readings before".utf8).write(to: dictionary, options: .atomic)
        try Data("engine updated".utf8).write(to: helper, options: .atomic)
        reopened.beginLibraryAlignment(only: ids, reviewOnly: ids, reuse: review) { song, _ in
            (song.audioURL, Self.result(for: song))
        }
        await reopened.libraryAlignmentJob?.value
        XCTAssertEqual(reopened.libraryAlignmentReport?.saved, 1)
        XCTAssertEqual(reopened.libraryAlignmentReport?.reused, 0)
        XCTAssertEqual(reopened.libraryAlignmentReport?.reviewLines, 0)
    }

    func testReadOnlyReuseAuditForLocalLibrary() async throws {
        guard let root = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_REUSE_AUDIT"] else {
            throw XCTSkip("Set SINGYOURWAYUP_QA_REUSE_AUDIT to audit an existing local library without modifying it.")
        }
        let profile = URL(fileURLWithPath: root, isDirectory: true)
        let library = try Library.load(from: profile.appending(path: "Library.json"))
        let audit = LibraryCalibrationReuse(tools: WhisperTools.discover(in: profile), keepSaved: true)
        let start = ContinuousClock.now
        var reused = 0
        var eligible = 0
        for song in library.songs where song.phrases.contains(where: { $0.source != .manual }) {
            eligible += 1
            guard let recording = try? await audit.recording(for: song) else { continue }
            if audit.accepts(song, recording: recording, sidecar: LibraryCalibrationReuse.sidecar(for: song)) {
                reused += 1
            }
        }
        print("Whole-song reuse audit: \(reused)/\(eligible) eligible; \(start.duration(to: .now))")
        XCTAssertGreaterThan(reused, 0)
    }

    @MainActor
    func testRunsBothOriginalAudioFilesWithTheProductionEngine() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let paths = environment["SINGYOURWAYUP_QA_BATCH_AUDIO"],
              let profile = environment["SINGYOURWAYUP_DATA_DIR"] else { throw XCTSkip("Set two newline-separated WAV paths and a QA profile.") }
        let audio = paths.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
        XCTAssertEqual(audio.count, 2)
        let model = PracticeModel(profile: URL(fileURLWithPath: profile))
        model.ingest(audio)
        await model.loadJob?.value
        XCTAssertEqual(model.library.songs.count, 2)
        model.startLibraryAlignment()
        await model.libraryAlignmentJob?.value
        let result = try XCTUnwrap(model.libraryAlignmentReport)
        XCTAssertEqual(result.saved, 2)
        XCTAssertEqual(result.failed, 0)
        for song in model.library.songs {
            XCTAssertEqual(song.analysis?.timingVersion, LocalAnalysis.timingVersion)
            XCTAssertEqual(CalibratedLRC.recordingMatches(try Data(contentsOf: CalibratedLRC.destination(for: song)), songID: song.id), true)
        }
    }

    private func makeFolder() throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-Library-Test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func fixture(_ name: String, in folder: URL) throws -> Song {
        let audio = folder.appending(path: "\(name).wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 96_000))
        buffer.frameLength = buffer.frameCapacity
        try AVAudioFile(forWriting: audio, settings: format.settings).write(from: buffer)
        var song = Song(id: name, audioURL: audio, duration: 6)
        let lyric = try LyricImport.parse(Data("[00:00.500]Sing a line\n[00:02.400]Sing another line\n".utf8), filename: "\(name).lrc")
        song.lyrics = lyric
        song.phrases = LyricImport.phrases(from: lyric, duration: song.duration)
        song.phrases[0].span = Span(0.5, 2)
        song.phrases[0].source = .manual
        song.phrases[0].issue = nil
        song.position = 1.2
        return song
    }

    @MainActor
    private func openLibrary(_ songs: [Song], in folder: URL) throws -> PracticeModel {
        var library = Library()
        library.songs = songs
        library.current = songs.first?.id
        try library.save(to: folder.appending(path: "Library.json"))
        return PracticeModel(profile: folder)
    }

    private static func result(for song: Song) -> AlignmentRecord {
        var rows = song.phrases
        rows[0].span = Span(0.8, 1.8)
        if rows[0].source != .manual { rows[0].source = .aligned }
        rows[0].issue = nil
        rows[1].span = Span(3, 4)
        rows[1].source = .aligned
        rows[1].issue = nil
        return AlignmentRecord(backend: "fixture", phrases: rows, timingVersion: LocalAnalysis.timingVersion)
    }
}
