import AppKit
import AVFoundation
import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

/// Audit coverage for `PracticeModel`'s practice-loop state machine and persistence:
/// tick clock hygiene, the three-step breathing turn, loop counting, drawn phrases, guide
/// tone lifetime, demo flow, throat notice, insights refresh and settings rescheduling.
final class PracticeModelAuditTests: XCTestCase {
    // MARK: - tick() clock hygiene

    @MainActor
    func testTickDoesNotCreditStaleClockAfterPause() async throws {
        try await withModel { model, _ in
            let phrase = model.phrases[0]
            model.select(phrase.id)
            XCTAssertTrue(model.isPlaying)
            model.tick()
            model.pause()
            XCTAssertEqual(model.todayPracticeSeconds, 0)
            XCTAssertEqual(model.practiceLoop, PracticeLoopTracker())

            // The view timer only ticks while playing, so after a longer pause the previous
            // tick is well over a second old. Resuming must not turn that gap into practice time.
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            model.resume(fromSelection: true)
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.todayPracticeSeconds, 0)
            XCTAssertEqual(model.practiceLoop.seconds, 0, accuracy: 0.0001)
            XCTAssertNil(model.practiceLoop.phraseID)
            XCTAssertFalse(model.showsBreakHint)
            model.pause()
        }
    }

    @MainActor
    func testTickCreditsOngoingPlaybackOnly() async throws {
        try await withModel { model, _ in
            model.select(model.phrases[0].id)
            XCTAssertTrue(model.isPlaying)
            // Two ticks 1.2 s apart while playback really ran are credited (capped at 2 s).
            model.tick()
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            model.tick()
            XCTAssertGreaterThanOrEqual(model.todayPracticeSeconds, 1)
            XCTAssertGreaterThan(model.practiceLoop.seconds, 0.5)
            model.pause()
            // Pausing flushes the partial minute even though the minute count did not change.
            let seconds = model.todayPracticeSeconds
            let saved = try Library.load(from: model.storeURL)
            XCTAssertEqual(saved.practiceLog?[PracticeDay.key()], seconds)
            // Once paused, further ticks never add anything.
            for _ in 0..<5 { model.tick() }
            XCTAssertEqual(model.todayPracticeSeconds, seconds)
        }
    }

    // MARK: - Three-step turn and loop counting

    @MainActor
    func testLoopCountsOncePerWaitingRoomAndResetsOnPause() async throws {
        try await withModel { model, _ in
            let phrase = model.phrases[0]
            model.select(phrase.id)
            let entered = await waitFor(model) { $0.isWaiting }
            XCTAssertTrue(entered, "the phrase should reach the wait room after it has played once")
            XCTAssertEqual(model.practiceLoop.phraseID, phrase.id)
            XCTAssertEqual(model.practiceLoop.loops, 1)
            XCTAssertEqual(model.turnStage, .inhale, "the wait room opens with the inhale stage")
            // Ticking inside the same waiting room must not count more loops.
            for _ in 0..<8 { model.tick() }
            XCTAssertEqual(model.practiceLoop.loops, 1)

            model.pause()
            XCTAssertEqual(model.practiceLoop, PracticeLoopTracker())
            XCTAssertEqual(model.turnStage, .inhale)
            XCTAssertEqual(model.practicePlaybackPhase, .idle)
            XCTAssertFalse(model.showsBreakHint)
        }
    }

    @MainActor
    func testTurnStageDrivesAndResetsOnPausePhraseChangeAndWholeSong() async throws {
        try await withModel { model, _ in
            model.updateSettings { $0.waitForFullPhrase = true; $0.gap = 1 }
            let ids = model.phrases.map(\.id)
            model.select(ids[0])
            let waiting = await waitFor(model) { $0.isWaiting }
            XCTAssertTrue(waiting, "wait room with a full breathing turn")
            let singing = await waitFor(model, timeout: 2) { $0.turnStage == .sing }
            XCTAssertTrue(singing, "the wait should advance to the sing stage")
            XCTAssertTrue(model.isPlaying)

            // Turning "留足时间唱一句" off reschedules the phrase and leaves the staged turn.
            model.updateSettings({ $0.waitForFullPhrase = false }, reschedule: true)
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.turnStage, .inhale)
            XCTAssertEqual(model.practicePlaybackPhase, .listening)

            // Changing lines and pausing both return to the neutral inhale stage.
            model.select(ids[1])
            XCTAssertEqual(model.turnStage, .inhale)
            model.pause()
            XCTAssertEqual(model.turnStage, .inhale)
            XCTAssertEqual(model.practicePlaybackPhase, .idle)
        }
    }

    // MARK: - Drawn phrase

    @MainActor
    func testDrawPhraseEntersPhrasePracticeAndWholeSongClearsIt() async throws {
        try await withModel { model, _ in
            let phrases = model.phrases
            model.select(phrases[1].id, play: false)
            model.setPracticeMode(false)
            XCTAssertFalse(model.practiceMode)

            model.drawPhrase()
            let drawn = try XCTUnwrap(model.drawnPhraseID)
            XCTAssertEqual(model.selected?.id, drawn)
            XCTAssertTrue(model.practiceMode)
            XCTAssertEqual(model.settings.wholeSong, false)
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.practicePlaybackPhase, .listening)
            XCTAssertTrue(model.hidesCurrentFromAutoScroll)
            XCTAssertFalse(model.drawnLyricsRevealed)

            model.revealDrawnLyrics()
            XCTAssertFalse(model.hidesCurrentFromAutoScroll)

            // Whole-song playback follows the timeline again, so the drawn line is cleared.
            model.setPracticeMode(false)
            XCTAssertTrue(model.isPlaying)
            XCTAssertNil(model.drawnPhraseID)
            XCTAssertFalse(model.drawnLyricsRevealed)
            XCTAssertFalse(model.hidesCurrentFromAutoScroll)
            XCTAssertEqual(model.practicePlaybackPhase, .idle)
            XCTAssertEqual(model.turnStage, .inhale)
            model.pause()
        }
    }

    @MainActor
    func testPreviewBoundsClearsLoopHint() async throws {
        try await withModel { model, _ in
            model.select(model.phrases[0].id, play: false)
            for _ in 0..<PracticeLoopTracker.loopThreshold { model.recordPracticeLoop() }
            XCTAssertTrue(model.showsBreakHint)

            model.previewExactBounds(Span(1, 2))
            XCTAssertTrue(model.isPlaying)
            XCTAssertFalse(model.showsBreakHint)
            XCTAssertNil(model.practiceLoop.phraseID)
            model.pause()
        }
    }

    // MARK: - Insights

    @MainActor
    func testInsightsUseFirstPlayableWhenNothingIsSelected() async throws {
        try await withModel(audio: .tone) { model, _ in
            let first = try XCTUnwrap(model.firstPlayablePhrase)
            model.change { $0.selected = nil }
            model.refreshPhraseInsights()
            await model.insightJob?.value
            XCTAssertEqual(model.referencePhraseID, first.id)
            XCTAssertGreaterThanOrEqual(model.referencePitch.count, 5)
            XCTAssertTrue(model.canPlayGuideTone(for: first))
            XCTAssertNotNil(model.vocalRange(for: first.id))

            model.toggleGuideTone()
            XCTAssertTrue(model.isGuideTonePlaying)
            model.toggleGuideTone()
            XCTAssertFalse(model.isGuideTonePlaying)
            XCTAssertNil(model.guideTonePhraseID)
        }
    }

    @MainActor
    func testStaleInsightJobDoesNotOverwriteNewerSelection() async throws {
        try await withModel(audio: .tone) { model, _ in
            let ids = model.phrases.map(\.id)
            model.select(ids[0], play: false)
            let firstJob = model.insightJob
            model.select(ids[2], play: false)
            await firstJob?.value
            await model.insightJob?.value
            XCTAssertEqual(model.referencePhraseID, ids[2])
            XCTAssertGreaterThanOrEqual(model.referencePitch.count, 5)
            XCTAssertNil(model.vocalRange(for: ids[0]))
            XCTAssertNotNil(model.vocalRange(for: ids[2]))
        }
    }

    @MainActor
    func testInsightCompletionRespectsWriteProtectionAndClearsStaleValues() async throws {
        try await withModel(audio: .tone) { model, _ in
            let ids = model.phrases.map(\.id)
            model.select(ids[1], play: false)
            await model.insightJob?.value
            XCTAssertNotNil(model.vocalRange(for: ids[1]))

            let before = try Data(contentsOf: model.storeURL)
            model.saveProtected = true
            model.change { $0.phrases[1].breathCues = [1.5] }
            XCTAssertEqual(model.phrases[1].breathCues, [1.5])
            model.select(ids[1], play: false)
            await model.insightJob?.value
            // An empty re-analysis overwrites the stale value, but the protected file is untouched.
            XCTAssertNil(model.phrases[1].breathCues)
            XCTAssertEqual(try Data(contentsOf: model.storeURL), before)
            model.saveProtected = false

            // A span too short to measure a range clears the stored range instead of keeping it.
            model.change { $0.phrases[1].span = Span(3.0, 3.04) }
            model.select(ids[1], play: false)
            await model.insightJob?.value
            XCTAssertNil(model.vocalRange(for: ids[1]))
            XCTAssertFalse(model.canPlayGuideTone(for: model.phrases[1]))
        }
    }

    // MARK: - Guide tone

    @MainActor
    func testGuideToneStopsOnPhraseChangeTransposePreparedOpeningAndThroatCare() async throws {
        try await withModel(audio: .tone) { model, _ in
            let ids = model.phrases.map(\.id)
            model.select(ids[0], play: false)
            await model.insightJob?.value
            model.toggleGuideTone()
            XCTAssertTrue(model.isGuideTonePlaying)

            model.select(ids[1], play: false)
            XCTAssertFalse(model.isGuideTonePlaying)
            XCTAssertNil(model.guideTonePhraseID)
            await model.insightJob?.value
            model.toggleGuideTone()
            XCTAssertTrue(model.isGuideTonePlaying)

            // A new key would leave the tone in the old key.
            model.updateSettings({ $0.transpose = -2 }, reschedule: true)
            XCTAssertFalse(model.isGuideTonePlaying)
            XCTAssertNil(model.guideTonePhraseID)
            XCTAssertFalse(model.guideTone.active)
            XCTAssertEqual(model.audio.transpose, -2)
            XCTAssertEqual(model.feedback.transpose, -2)
            model.updateSettings { $0.transpose = 0 }
            XCTAssertNil(model.settings.transpose)
            XCTAssertEqual(model.audio.transpose, 0)
            XCTAssertEqual(model.feedback.transpose, 0)

            model.select(ids[0], play: false)
            await model.insightJob?.value
            model.toggleGuideTone()
            XCTAssertTrue(model.isGuideTonePlaying)
            // Playing the prepared opening takes over the audio output.
            model.practiceOpening = model.phrases[0]
            model.playPreparedOpening()
            XCTAssertFalse(model.isGuideTonePlaying)
            XCTAssertNil(model.guideTonePhraseID)
            XCTAssertTrue(model.isPlaying)
            model.pause()

            model.select(ids[0], play: false)
            await model.insightJob?.value
            model.toggleGuideTone()
            XCTAssertTrue(model.isGuideTonePlaying)
            for _ in 0..<PracticeLoopTracker.loopThreshold { model.recordPracticeLoop() }
            XCTAssertTrue(model.showsBreakHint)

            let songID = try XCTUnwrap(model.song?.id)
            model.removeSong(songID)
            XCTAssertFalse(model.isGuideTonePlaying)
            XCTAssertFalse(model.guideTone.active)
            XCTAssertNil(model.guideTonePhraseID)
            XCTAssertFalse(model.showsBreakHint)
            XCTAssertNil(model.practiceLoop.phraseID)
        }
    }

    @MainActor
    func testReportThroatDiscomfortStopsAudioFeedbackAndGuideTone() async throws {
        try await withModel(audio: .tone) { model, _ in
            model.select(model.phrases[0].id, play: false)
            await model.insightJob?.value
            model.toggleGuideTone()
            XCTAssertTrue(model.isGuideTonePlaying)

            model.reportThroatDiscomfort()
            XCTAssertFalse(model.isPlaying)
            XCTAssertFalse(model.isGuideTonePlaying)
            XCTAssertFalse(model.guideTone.active)
            XCTAssertNil(model.guideTonePhraseID)
            XCTAssertEqual(model.practicePlaybackPhase, .idle)
            XCTAssertEqual(model.turnStage, .inhale)
            XCTAssertTrue(model.throatRestNotice)
            // The notice is transient: dismissing it does not bring it back on its own.
            model.dismissThroatRestNotice()
            XCTAssertFalse(model.throatRestNotice)
            model.tick()
            XCTAssertFalse(model.throatRestNotice)
            let saved = try Library.load(from: model.storeURL)
            XCTAssertEqual(saved.practiceLog?[PracticeDay.key()] ?? 0, 0)
        }
    }

    // MARK: - Demo, marks and persistence

    @MainActor
    func testDemoControlsIgnoreRegularSongs() async throws {
        try await withModel(tracksPass: true) { model, _ in
            let progress = model.demoProgress
            XCTAssertEqual(progress.done, 0)
            XCTAssertEqual(progress.total, 0, "a regular song has no demo steps to show")
            let selectedID = model.selected?.id
            model.confirmDemoPhrase()
            XCTAssertTrue(model.demoConfirmed.isEmpty)
            XCTAssertFalse(model.demoFinished)
            XCTAssertEqual(model.selected?.id, selectedID)
            model.restartDemo()
            XCTAssertEqual(model.demoProgress.total, 0)
            XCTAssertEqual(model.selected?.id, selectedID)
            model.cyclePracticeState(for: model.phrases[0].id)
            XCTAssertEqual(model.demoProgress.total, 0)
        }
    }

    @MainActor
    func testMarksBreathCuesAndRecordsShareTheSameSavePath() async throws {
        try await withModel(tracksPass: true) { model, folder in
            let ids = model.phrases.map(\.id)
            model.select(ids[0], play: false)
            model.cyclePracticeState(for: ids[0])
            model.cyclePracticeState(for: ids[0])
            model.toggleHardMark(for: ids[1])
            model.recordPitchResult(cents: -40, for: ids[2])
            model.change { $0.phrases[2].breathCues = [1.5] }
            model.pause()

            let reloaded = PracticeModel(profile: folder)
            defer {
                reloaded.pause()
                reloaded.audio.unload()
            }
            XCTAssertEqual(reloaded.phrases.first { $0.id == ids[0] }?.practiceState, .passed)
            XCTAssertNotNil(reloaded.phrases.first { $0.id == ids[1] }?.hardMarkedAt)
            XCTAssertEqual(reloaded.phrases.first { $0.id == ids[2] }?.practiceRecord?.count, 1)
            XCTAssertEqual(reloaded.phrases.first { $0.id == ids[2] }?.breathCues, [1.5])
            XCTAssertEqual(reloaded.practiceStats, PracticeModel.PhrasePracticeStats(hard: 1, practicing: 0, notPassed: 2))
            // A saved selection change does not drop the other phrase fields.
            reloaded.change { $0.selected = ids[1] }
            reloaded.pause()
            let saved = try Library.load(from: reloaded.storeURL)
            let savedPhrases = try XCTUnwrap(saved.songs.first?.phrases)
            XCTAssertEqual(savedPhrases.first { $0.id == ids[0] }?.practiceState, .passed)
            XCTAssertNotNil(savedPhrases.first { $0.id == ids[1] }?.hardMarkedAt)
            XCTAssertEqual(savedPhrases.first { $0.id == ids[2] }?.practiceRecord?.count, 1)
            XCTAssertEqual(savedPhrases.first { $0.id == ids[2] }?.breathCues, [1.5])
            XCTAssertEqual(saved.songs.first?.selected, ids[1])
        }
    }

    // MARK: - Settings rescheduling

    @MainActor
    func testTransposeChangeReschedulesInNewKeyAndKeepsPlaying() async throws {
        try await withModel { model, _ in
            let phrase = model.phrases[0]
            model.select(phrase.id, play: false)
            model.updateSettings { $0.transpose = -2 }
            XCTAssertEqual(model.audio.transpose, -2)
            XCTAssertEqual(model.feedback.transpose, -2)
            XCTAssertEqual(model.audio.speed, 1)
            model.updateSettings { $0.transpose = 0 }
            XCTAssertNil(model.settings.transpose)
            XCTAssertEqual(model.audio.transpose, 0)
            XCTAssertEqual(model.feedback.transpose, 0)
            let saved = try Library.load(from: model.storeURL)
            XCTAssertNil(saved.songs.first?.settings.transpose)

            model.playPhrase(phrase)
            XCTAssertTrue(model.isPlaying)
            model.updateSettings({ $0.transpose = -3; $0.speed = 0.8 }, reschedule: true)
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.selected?.id, phrase.id)
            XCTAssertEqual(model.practicePlaybackPhase, .listening)
            XCTAssertEqual(model.turnStage, .inhale)
            XCTAssertEqual(model.audio.transpose, -3)
            XCTAssertEqual(model.audio.speed, 0.8)
            XCTAssertEqual(model.feedback.transpose, -3)
            XCTAssertEqual(model.settings.effectiveTranspose, -3)
            model.pause()
            let rescheduled = try Library.load(from: model.storeURL)
            XCTAssertEqual(rescheduled.songs.first?.settings.transpose, -3)
            XCTAssertEqual(rescheduled.songs.first?.settings.speed, 0.8)
        }
    }

    // MARK: - v3 console loop (pass / next / mode / whole song / filters)

    @MainActor
    func testMarkPhrasePassedAdvancesFocusWithoutPlayingAndTogglesOff() async throws {
        try await withModel(tracksPass: true) { model, _ in
            let ids = model.phrases.map(\.id)
            model.select(ids[0])
            XCTAssertTrue(model.isPlaying)

            // Passing the line in practice stops playback and hands focus to the next line.
            model.markPhrasePassed()
            XCTAssertFalse(model.isPlaying)
            XCTAssertEqual(model.phrases[0].practiceState, .passed)
            XCTAssertEqual(model.selected?.id, ids[1])
            XCTAssertEqual(model.practiceStats.notPassed, 2)

            // Passing an already-passed line clears the mark instead of re-marking it.
            model.markPhrasePassed(ids[0])
            XCTAssertNil(model.phrases[0].practiceState)
            XCTAssertEqual(model.practiceStats.notPassed, 3)

            // Passing the last line leaves the selection on it (no next line to offer).
            model.select(ids[2], play: false)
            model.markPhrasePassed()
            XCTAssertEqual(model.phrases[2].practiceState, .passed)
            XCTAssertEqual(model.selected?.id, ids[2])
        }
    }

    @MainActor
    func testCalibrationModePausesAndLeavingClosesOpenEdit() async throws {
        try await withModel { model, _ in
            let first = model.phrases[0]
            model.select(first.id)
            XCTAssertTrue(model.isPlaying)

            model.setViewMode(.calibrate)
            XCTAssertEqual(model.viewMode, .calibrate)
            XCTAssertFalse(model.isPlaying, "entering calibration stops phrase playback")

            // Leaving calibration commits an open lyric edit so no half-typed text is left behind.
            model.editPhrase(first.id, editText: true)
            XCTAssertNotNil(model.editingPhraseID)
            model.setViewMode(.practice)
            XCTAssertEqual(model.viewMode, .practice)
            XCTAssertNil(model.editingPhraseID)
        }
    }

    @MainActor
    func testWholeSongTransportAndFiltersMapToPhraseState() async throws {
        try await withModel(tracksPass: true) { model, _ in
            let ids = model.phrases.map(\.id)
            model.select(ids[0], play: false)
            XCTAssertFalse(model.isWholeSongPlaying)

            model.toggleWholeSong()
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.isWholeSongPlaying, true)
            model.toggleWholeSong()
            XCTAssertFalse(model.isWholeSongPlaying)

            model.markPhrasePassed(ids[0])
            model.toggleHardMark(for: ids[1])
            model.change { song in
                for index in song.phrases.indices {
                    song.phrases[index].source = .manual
                    song.phrases[index].issue = nil
                }
                song.phrases[2].source = .uncertain
            }
            XCTAssertEqual(model.practiceStats.notPassed, 2)
            XCTAssertEqual(model.practiceStats.hard, 1)

            model.practiceFilter = .notPassed
            XCTAssertEqual(model.visiblePhrases.map(\.id), [ids[1], ids[2]])
            model.practiceFilter = .hard
            XCTAssertEqual(model.visiblePhrases.map(\.id), [ids[1]])
            model.practiceFilter = .needsReview
            XCTAssertEqual(model.visiblePhrases.map(\.id), [ids[2]])
            model.practiceFilter = .all
            XCTAssertEqual(model.visiblePhrases.count, 3)
        }
    }

    @MainActor
    func testPassTrackingIsOffByDefaultAndKeepsMarksWhileHidden() async throws {
        try await withModel { model, _ in
            let ids = model.phrases.map(\.id)
            XCTAssertFalse(model.tracksPass, "学习过关 is opt-in and off by default")

            model.select(ids[0], play: false)
            model.markPhrasePassed()
            model.cyclePracticeState(for: ids[0])
            XCTAssertNil(model.phrases[0].practiceState, "pass actions do nothing while the feature is off")
            XCTAssertNil(model.nextUnpassedPhrase)
            model.practiceFilter = .notPassed
            XCTAssertEqual(model.visiblePhrases.count, 3, "the hidden filter never trims the list")

            // Turning it on restores the whole loop.
            model.practiceFilter = .all
            model.setTracksPass(true)
            model.select(ids[0], play: false)
            model.markPhrasePassed()
            XCTAssertEqual(model.phrases[0].practiceState, .passed)
            XCTAssertEqual(model.selected?.id, ids[1])
            XCTAssertEqual(model.nextUnpassedPhrase?.id, ids[2])

            // Turning it off keeps the saved marks, drops the filter and
            // stops the pass actions; re-enabling brings the marks back.
            model.practiceFilter = .notPassed
            model.setTracksPass(false)
            XCTAssertEqual(model.practiceFilter, .all)
            XCTAssertEqual(model.phrases[0].practiceState, .passed)
            XCTAssertEqual(model.visiblePhrases.count, 3)
            XCTAssertNil(model.nextUnpassedPhrase)
            model.markPhrasePassed(ids[1])
            XCTAssertNil(model.phrases[1].practiceState)

            model.setTracksPass(true)
            XCTAssertEqual(model.nextUnpassedPhrase?.id, ids[2])
            model.markPhrasePassed(ids[1])
            XCTAssertEqual(model.phrases[1].practiceState, .passed)
        }
    }

    // MARK: - Removal and window lifecycle

    @MainActor
    func testRemoveSongDeletesOnlyItsDecodedCache() async throws {
        try await withModel { model, folder in
            let removed = try XCTUnwrap(model.song)
            let cacheRoot = folder.appending(path: "DecodedAudio", directoryHint: .isDirectory)
            let own = cacheRoot.appending(path: removed.id, directoryHint: .isDirectory)
            let other = cacheRoot.appending(path: "other-song", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            try Data("cached".utf8).write(to: own.appending(path: "audio.flac"))
            try Data("keep".utf8).write(to: other.appending(path: "audio.flac"))

            model.removeSong(removed.id)
            XCTAssertFalse(FileManager.default.fileExists(atPath: own.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: other.appending(path: "audio.flac").path))
            XCTAssertNil(try Library.load(from: model.storeURL).songs.first(where: { $0.id == removed.id }))
            XCTAssertNil(model.song)
        }
    }

    @MainActor
    func testClosingPracticeWindowStopsAudioAndGuideTone() async throws {
        try await withModel(audio: .tone) { model, _ in
            let ids = model.phrases.map(\.id)
            model.select(ids[0], play: false)
            await model.insightJob?.value
            model.toggleGuideTone()
            XCTAssertTrue(model.isGuideTonePlaying)
            model.select(ids[0])
            XCTAssertTrue(model.isPlaying)

            let delegate = PracticeWindowDelegate()
            delegate.attach(model: model)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: true)
            delegate.register(window)
            NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)

            XCTAssertFalse(model.isPlaying)
            XCTAssertFalse(model.audio.active)
            XCTAssertFalse(model.isGuideTonePlaying)
            XCTAssertFalse(model.guideTone.active)
            XCTAssertNil(model.guideTonePhraseID)
        }
    }

    @MainActor
    func testTerminationHookSavesPlaybackProgress() async throws {
        try await withModel { model, _ in
            let delegate = PracticeWindowDelegate()
            delegate.attach(model: model)
            try FileManager.default.removeItem(at: model.storeURL)
            XCTAssertFalse(FileManager.default.fileExists(atPath: model.storeURL.path))

            delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            XCTAssertTrue(FileManager.default.fileExists(atPath: model.storeURL.path))
            let saved = try Library.load(from: model.storeURL)
            XCTAssertEqual(saved.songs.map(\.id), [model.song?.id].compactMap { $0 })
        }
    }

    // MARK: - Fixture

    private enum FixtureAudio: Equatable {
        case silence, tone
    }

    @MainActor
    private func withModel(
        audio: FixtureAudio = .silence,
        lyrics content: String = "[00:01.00]First line\n[00:03.00]Second line\n[00:05.00]Third line\n",
        expected: Int = 3,
        tracksPass: Bool = false,
        _ run: (PracticeModel, URL) async throws -> Void
    ) async throws {
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-Audit-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audioURL = folder.appending(path: "fixture.wav")
        let lyricsURL = folder.appending(path: "fixture.lrc")
        try writeAudio(to: audioURL, seconds: 8, tone: audio == .tone)
        try content.write(to: lyricsURL, atomically: true, encoding: .utf8)

        let preferences = UserDefaults(suiteName: "SingYourWayUpTests-\(UUID().uuidString)")!
        let model = PracticeModel(profile: folder, preferences: preferences)
        if tracksPass { model.setTracksPass(true) }
        defer {
            model.pause()
            model.previewJob?.cancel()
            model.cancelAlignment()
            model.insightJob?.cancel()
            model.stopGuideTone()
            model.audio.unload()
        }
        model.ingest([audioURL, lyricsURL])
        await model.loadJob?.value
        await model.previewJob?.value
        guard model.phrases.count == expected else {
            XCTFail("The fixture did not import \(expected) phrases: \(model.message?.inLocale(Locale(identifier: "zh-Hans")) ?? "")")
            return
        }
        try await run(model, folder)
    }

    /// Mirrors the view's 65 ms timer: ticks while waiting so stages and wait phases advance.
    @MainActor
    private func waitFor(_ model: PracticeModel, timeout: TimeInterval = 4,
                         until condition: (PracticeModel) -> Bool) async -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if condition(model) { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
            model.tick()
        }
        return condition(model)
    }

    private func writeAudio(to url: URL, seconds: Int, tone: Bool) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
        let samples = try XCTUnwrap(buffer.floatChannelData)
        buffer.frameLength = buffer.frameCapacity
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        for second in 0..<seconds {
            for index in 0..<Int(buffer.frameLength) {
                if tone {
                    let time = Double(second) + Double(index) / 44_100
                    samples[0][index] = Float(0.25 * sin(2 * Double.pi * 440 * time))
                } else {
                    samples[0][index] = 0
                }
            }
            try file.write(from: buffer)
        }
    }
}
