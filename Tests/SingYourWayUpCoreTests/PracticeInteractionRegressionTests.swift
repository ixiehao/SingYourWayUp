import AVFoundation
import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class PracticeInteractionRegressionTests: XCTestCase {
    @MainActor
    func testPreviousPlayablePhraseSkipsUntimedRowsAndStopsAtFirstLine() async throws {
        try await withFixture { model, _ in
            let ids = model.phrases.map(\.id)
            XCTAssertNil(model.previousPlayablePhrase(before: ids[0]))
            XCTAssertEqual(model.previousPlayablePhrase(before: ids[2])?.id, ids[1])
            model.change { song in song.phrases[1].span = nil }
            XCTAssertEqual(model.previousPlayablePhrase(before: ids[2])?.id, ids[0])
            XCTAssertNil(model.previousPlayablePhrase(before: UUID()))
        }
    }

    @MainActor
    func testWelcomeDemoPlaysItsFirstLineAndKeepsItsFilesInTheProfile() async throws {
        let profile = URL.temporaryDirectory.appending(path: "SingYourWayUp-Demo-\(UUID())", directoryHint: .isDirectory)
        let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Resources/PracticeDemo")
        let model = PracticeModel(profile: profile)
        defer {
            model.pause()
            model.previewJob?.cancel()
            model.audio.unload()
            try? FileManager.default.removeItem(at: profile)
        }

        model.openDemo(title: "Demo Test", assets: assets)
        await model.loadJob?.value

        let song = try XCTUnwrap(model.song)
        XCTAssertEqual(song.audioURL.standardizedFileURL, profile.appending(path: "PracticeDemo/Demo Test.wav").standardizedFileURL)
        XCTAssertEqual(song.phrases.count, 3)
        XCTAssertEqual(song.phrases.first?.span, Span(0.45, 2.15))
        XCTAssertEqual(song.lyrics?.format, "srt")
        XCTAssertTrue(model.isPracticeDemo)
        XCTAssertEqual(song.settings.waitForFullPhrase, true)
        XCTAssertEqual(song.settings.gap, 1)
        XCTAssertNil(model.analysisJob)
        XCTAssertTrue(model.isPlaying)
        let first = try XCTUnwrap(model.firstPlayablePhrase)
        XCTAssertEqual(model.selected?.id, first.id)
        let following = try XCTUnwrap(model.nextPlayablePhrase(after: first.id))
        model.playPhrase(following)
        XCTAssertTrue(model.isPlaying)
        XCTAssertEqual(model.selected?.id, following.id)

        model.updateSettings {
            $0.waitForFullPhrase = false
            $0.gap = 3
        }
        model.openDemo(title: "デモの別名", assets: assets)
        await model.loadJob?.value
        XCTAssertEqual(model.song?.id, song.id)
        XCTAssertEqual(model.song?.audioURL, song.audioURL)
        XCTAssertEqual(model.selected?.id, following.id)
        XCTAssertEqual(model.settings.waitForFullPhrase, false)
        XCTAssertEqual(model.settings.gap, 3)
        XCTAssertEqual(try Library.load(from: model.storeURL).songs.count, 1)

        let ownLyrics = profile.appending(path: "Own.srt")
        try "1\n00:00:01,000 --> 00:00:02,500\nMy first lyric\n".write(to: ownLyrics, atomically: true, encoding: .utf8)
        model.ingest([ownLyrics])
        XCTAssertEqual(model.pendingLyrics?.standardizedFileURL, ownLyrics.standardizedFileURL)
        XCTAssertEqual(model.song?.phrases.first?.text, "慢慢唱")

        let ownAudio = profile.appending(path: "Own.wav")
        try writeSilentAudio(to: ownAudio)
        model.ingest([ownAudio])
        await model.loadJob?.value
        XCTAssertNil(model.pendingLyrics)
        XCTAssertEqual(model.song?.phrases.first?.text, "My first lyric")
        XCTAssertNil(model.settings.waitForFullPhrase, "A personal song should start with the regular one-second gap.")
    }

    @MainActor
    func testReadingPausesOriginalAndStopsWhenPracticeResumesOrSelectionChanges() async throws {
        try XCTSkipUnless(AVSpeechSynthesisVoice(language: "ja-JP") != nil)
        try await withFixture { model, _ in
            let phrase = try XCTUnwrap(model.phrases.first)
            let target = LyricSpeech.Target(phraseID: phrase.id, wordIndex: nil)
            model.resume(fromSelection: true)
            XCTAssertTrue(model.isPlaying)
            model.lyricSpeech.read("ゆっくりよみましょう", target: target, beforeSpeaking: model.pause)
            XCTAssertEqual(model.lyricSpeech.speaking, target)
            XCTAssertFalse(model.isPlaying)
            XCTAssertEqual(model.selected?.id, phrase.id)

            model.resume(fromSelection: true)
            XCTAssertNil(model.lyricSpeech.speaking)
            XCTAssertTrue(model.isPlaying)

            model.lyricSpeech.read("ゆっくりよみましょう", target: target, beforeSpeaking: model.pause)
            model.select(model.phrases[1].id, play: false)
            XCTAssertNil(model.lyricSpeech.speaking)
            XCTAssertEqual(model.selected?.id, model.phrases[1].id)
        }
    }

    @MainActor
    func testTimedImportOnACleanProfileDoesNotPresentDependencySetup() async throws {
        try await withFixture(audioOnly: true) { model, folder in
            XCTAssertTrue(model.playable)
            XCTAssertTrue(model.phrases.allSatisfy { $0.span != nil })
            XCTAssertFalse(model.showModels)
            XCTAssertNil(model.analysisJob)
            XCTAssertEqual(model.song?.lyrics?.filename, "fixture.lrc")

            let first = try XCTUnwrap(model.phrases.first)
            model.editPhrase(first.id, editText: false)
            XCTAssertTrue(model.setBounds(Span(1.2, 2.8)))
            let sidecar = try Data(contentsOf: folder.appending(path: "fixture.lrc"))
            XCTAssertTrue(try LyricImport.parse(sidecar, filename: "fixture.lrc").isCalibratedLRC)
        }
    }

    @MainActor
    func testExplicitLyricsAndRelinkPreserveAStagedLyricFile() async throws {
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-StagedLyrics-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = PracticeModel(profile: folder)
        defer {
            model.previewJob?.cancel()
            try? FileManager.default.removeItem(at: folder)
        }
        let staged = folder.appending(path: "Staged.srt")
        let explicit = folder.appending(path: "Explicit.srt")
        try "1\n00:00:01,000 --> 00:00:02,500\nStaged line\n".write(to: staged, atomically: true, encoding: .utf8)
        try "1\n00:00:01,000 --> 00:00:02,500\nExplicit line\n".write(to: explicit, atomically: true, encoding: .utf8)
        let firstAudio = folder.appending(path: "Staged.wav")
        let secondAudio = folder.appending(path: "Explicit.wav")
        try writeSilentAudio(to: firstAudio, seconds: 8)
        try writeSilentAudio(to: secondAudio)

        model.ingest([staged])
        model.ingest([secondAudio, explicit])
        await model.loadJob?.value
        XCTAssertEqual(model.phrases.first?.text, "Explicit line")
        XCTAssertEqual(model.pendingLyrics, staged.standardizedFileURL)
        let explicitSongID = try XCTUnwrap(model.song?.id)

        let relinked = folder.appending(path: "Moved.wav")
        try FileManager.default.moveItem(at: secondAudio, to: relinked)
        model.ingest([relinked], relink: true)
        await model.loadJob?.value
        XCTAssertEqual(model.phrases.first?.text, "Explicit line")
        XCTAssertEqual(model.pendingLyrics, staged.standardizedFileURL)

        let unrelated = folder.appending(path: "Unrelated.wav")
        try writeSilentAudio(to: unrelated, seconds: 9)
        model.ingest([unrelated])
        await model.loadJob?.value
        XCTAssertTrue(model.phrases.isEmpty)
        XCTAssertEqual(model.pendingLyrics, staged.standardizedFileURL)
        model.switchSong(explicitSongID)
        XCTAssertTrue(model.notice.map { String(localized: $0).contains(staged.lastPathComponent) } ?? false)

        let backup = folder.appending(path: "Staged backup.srt")
        try FileManager.default.moveItem(at: staged, to: backup)
        model.ingest([firstAudio])
        await model.loadJob?.value
        XCTAssertTrue(model.phrases.isEmpty)
        XCTAssertEqual(model.pendingLyrics, staged.standardizedFileURL)
        XCTAssertNotNil(model.message)

        try FileManager.default.moveItem(at: backup, to: staged)
        model.message = nil
        model.pairPending()
        XCTAssertEqual(model.phrases.first?.text, "Staged line")
        XCTAssertNil(model.pendingLyrics)
        XCTAssertEqual(try Library.load(from: model.storeURL).songs.count, 3)
    }

    @MainActor
    func testLegacyEmptyLyricDocumentIsClearedWhenTheLibraryOpens() async throws {
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-PracticeInteraction-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let raw = "{\"t\":-1,\"c\":[{\"tx\":\"作词: \"},{\"tx\":\"Writer\"}]}"
        var lyrics = try LyricImport.parse(Data("[00:05.00]真正歌词\n".utf8), filename: "legacy.lrc")
        lyrics.lines = [SourceLine(number: 1, paragraph: 0, text: raw)]
        var song = Song(id: "legacy-credits", audioURL: folder.appending(path: "missing.wav"), duration: 10)
        song.lyrics = lyrics
        let old = Phrase(sourceIDs: [lyrics.lines[0].id], text: raw, span: nil, source: .uncertain, issue: "待自动对齐")
        song.phrases = [old]
        song.selected = old.id
        song.lyricLayoutVersion = 6
        var library = Library()
        library.songs = [song]
        library.current = song.id
        try library.save(to: folder.appending(path: "Library.json"))

        let model = PracticeModel(profile: folder)
        defer {
            model.pause()
            model.previewJob?.cancel()
            model.cancelAlignment()
        }
        XCTAssertNil(model.song?.lyrics)
        XCTAssertTrue(model.phrases.isEmpty)
        let saved = try Library.load(from: model.storeURL)
        XCTAssertNil(saved.songs.first?.lyrics)
        XCTAssertTrue(saved.songs.first?.phrases.isEmpty == true)
    }

    @MainActor
    func testReplacingLyricsCanBeRetriedAfterTheLibraryWriteFails() async throws {
        try await withFixture { model, folder in
            let original = model.phrases
            let replacement = folder.appending(path: "Replacement.srt")
            try "1\n00:00:02,000 --> 00:00:04,500\nReplacement line\n".write(to: replacement, atomically: true, encoding: .utf8)
            let backup = folder.appending(path: "Library.backup.json")
            try FileManager.default.moveItem(at: model.storeURL, to: backup)
            try FileManager.default.createDirectory(at: model.storeURL, withIntermediateDirectories: false)

            XCTAssertFalse(model.importLyrics(replacement))
            XCTAssertEqual(model.phrases, original)

            try FileManager.default.removeItem(at: model.storeURL)
            try FileManager.default.moveItem(at: backup, to: model.storeURL)
            XCTAssertTrue(model.importLyrics(replacement))
            XCTAssertEqual(model.phrases.first?.text, "Replacement line")
            XCTAssertEqual(try Library.load(from: model.storeURL).songs.first?.phrases.first?.text, "Replacement line")
        }
    }

    @MainActor
    func testCancelledImportCannotReportAnErrorAgainstItsReplacement() async throws {
        try await withFixture { model, folder in
            let missing = folder.appending(path: "Missing.wav")
            let replacement = folder.appending(path: "Replacement.wav")
            try writeSilentAudio(to: replacement, seconds: 8)

            model.ingest([missing])
            let cancelled = model.loadJob
            model.ingest([replacement])
            await cancelled?.value
            await model.loadJob?.value

            XCTAssertEqual(model.song?.originalAudioURL, replacement.standardizedFileURL)
            XCTAssertFalse(model.isLoading)
            XCTAssertNil(model.message)
        }
    }

    @MainActor
    func testSingleImportRecoversFromUnreadableLibraryWithoutLosingOriginal() async throws {
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-UnreadableLibrary-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = folder.appending(path: "Library.json")
        let unreadable = Data("incomplete library".utf8)
        try unreadable.write(to: library)
        let audio = folder.appending(path: "New song.wav")
        try writeSilentAudio(to: audio)

        let model = PracticeModel(profile: folder)
        defer { model.previewJob?.cancel() }
        // The damaged bytes are kept verbatim in a timestamped backup, and the
        // library opens writeable again instead of locking the user out.
        let backups = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("Library.corrupt-") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(backups.first)), unreadable)
        XCTAssertFalse(model.saveProtected)
        XCTAssertNotNil(model.message)

        model.ingest([audio])
        await model.loadJob?.value

        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.song?.originalAudioURL.standardizedFileURL, audio.standardizedFileURL)
        let saved = try Library.load(from: library)
        XCTAssertEqual(saved.songs.map(\.originalAudioURL.standardizedFileURL), [audio.standardizedFileURL])
    }

    @MainActor
    func testReopeningAnImportedSongFindsLyricsAddedToTheAudioFolder() async throws {
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-NearbyLyrics-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = folder.appending(path: "Practice.wav")
        try writeSilentAudio(to: audio)
        let model = PracticeModel(profile: folder)
        model.ingest([audio])
        await model.loadJob?.value
        model.previewJob?.cancel()
        XCTAssertNil(model.song?.lyrics)

        let lyric = folder.appending(path: "Ｐractice.SRT")
        try "1\n00:00:01,000 --> 00:00:02,500\nAdded after import\n".write(to: lyric, atomically: true, encoding: .utf8)
        let reopened = PracticeModel(profile: folder)
        defer { reopened.previewJob?.cancel() }
        XCTAssertEqual(reopened.song?.lyrics?.format, "srt")
        XCTAssertEqual(reopened.phrases.first?.text, "Added after import")
        XCTAssertEqual(reopened.phrases.first?.span, Span(1, 2.5))
        XCTAssertEqual(reopened.song?.originalAudioURL.standardizedFileURL, audio.standardizedFileURL)

        try "1\n00:00:03,000 --> 00:00:04,500\nReplaced outside the app\n".write(to: lyric, atomically: true, encoding: .utf8)
        let withSavedLyrics = PracticeModel(profile: folder)
        defer { withSavedLyrics.previewJob?.cancel() }
        XCTAssertEqual(withSavedLyrics.phrases.first?.text, "Added after import")
    }

    @MainActor
    func testReopenFiltersLegacyRichLRCCreditsWithoutDeletingEdits() async throws {
        try await withFixture { model, folder in
            await model.previewJob?.value
            var lyrics = try XCTUnwrap(model.song?.lyrics)
            let raw = #"{"t":-1,"c":[{"tx":"作词: "},{"tx":"Writer"}]}"#
            let metadata = SourceLine(number: 4, paragraph: 0, text: raw)
            lyrics.original += raw + "\n"
            lyrics.lines.append(metadata)
            let phantom = Phrase(sourceIDs: [metadata.id], text: raw, span: nil, source: .uncertain)
            let edited = Phrase(sourceIDs: [metadata.id], text: "My own lyric", span: nil, source: .uncertain)
            let originalRows = model.phrases
            model.change {
                $0.lyrics = lyrics
                $0.phrases += [phantom, edited]
                $0.selected = phantom.id
            }

            let reopened = try makeIsolatedModel(folder: folder)

            XCTAssertEqual(reopened.phrases, originalRows + [edited])
            XCTAssertEqual(reopened.song?.selected, originalRows.first?.id)
            XCTAssertEqual(reopened.song?.lyrics?.original, lyrics.original)
            XCTAssertFalse(reopened.song?.lyrics?.lines.contains(where: { $0.id == metadata.id }) ?? true)
        }
    }

    @MainActor
    func testOpeningACalibratedSongLeavesAnExternallyEditedLRCInPlace() async throws {
        try await withFixture { model, folder in
            await model.previewJob?.value
            let lyricURL = folder.appending(path: "fixture.lrc")
            let audioURL = folder.appending(path: "fixture.wav")
            model.editPhrase(model.phrases[0].id, editText: false)
            model.setBounds(Span(1.2, 2.8))
            let saved = model.phrases
            let external = Data("[00:01.35]Updated in an external editor\n".utf8)
            try external.write(to: lyricURL, options: .atomic)

            let reopened = try makeIsolatedModel(folder: folder)
            await reopened.loadJob?.value
            XCTAssertEqual(try Data(contentsOf: lyricURL), external)
            XCTAssertEqual(reopened.phrases, saved)

            reopened.openAudio(audioURL, lyrics: nil)
            await reopened.loadJob?.value
            XCTAssertEqual(try Data(contentsOf: lyricURL), external)
            XCTAssertEqual(reopened.phrases, saved)
        }
    }

    @MainActor
    func testInstrumentalPlaceholderDoesNotReplaceExistingPracticeLyrics() async throws {
        try await withFixture { model, folder in
            await model.previewJob?.value
            let previous = model.phrases
            let placeholder = folder.appending(path: "instrumental.lrc")
            try "[00:05.00]此歌曲为没有填词的纯音乐，请您欣赏\n".write(to: placeholder, atomically: true, encoding: .utf8)

            model.importLyrics(placeholder)

            XCTAssertEqual(model.phrases, previous)
            XCTAssertEqual(model.notice?.key, "这份歌词没有可练唱的唱词，已保留当前歌词。")
        }
    }

    func testReviewDetectsOverlapsInSavedRowsWithoutChangingIntervals() {
        let first = Phrase(sourceIDs: [], text: "First", span: Span(0, 1), source: .manual)
        let untimed = Phrase(sourceIDs: [], text: "Untimed", span: nil, source: .uncertain)
        let conflicting = Phrase(sourceIDs: [], text: "Second", span: Span(0.909, 2), source: .supplied)
        let roundingOnly = Phrase(sourceIDs: [], text: "Third", span: Span(1.975, 3), source: .manual)
        let outOfOrder = Phrase(sourceIDs: [], text: "Fourth", span: Span(0.2, 0.4), source: .supplied)

        XCTAssertEqual(LyricTimeline.overlappingFollowers(in: [first, untimed, conflicting, roundingOnly, outOfOrder]),
                       [conflicting.id])
    }

    @MainActor
    func testSeekingToTheEndDuringWholeSongPlaybackStopsAtTheRequestedPosition() async throws {
        try await withFixture { model, _ in
            let duration = try XCTUnwrap(model.song).duration
            model.setPracticeMode(false)
            model.resume()
            XCTAssertTrue(model.isPlaying)

            model.seek(duration)

            XCTAssertFalse(model.isPlaying)
            XCTAssertEqual(model.position, duration, accuracy: 0.001)
            model.resume()
            XCTAssertTrue(model.isPlaying)
            XCTAssertLessThan(model.position, 0.15)
            model.seek(duration - 0.010)
            XCTAssertFalse(model.isPlaying)
            XCTAssertEqual(model.position, duration - 0.010, accuracy: 0.001)
        }
    }

    @MainActor
    func testBoundaryAuditionPlaysOnlyTheRequestedIntervalOnce() async throws {
        try await withFixture { model, _ in
            model.editPhrase(model.phrases[1].id)
            let requested = Span(3.4, 3.7)
            model.previewExactBounds(requested)
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.practicePlaybackPhase, .idle)
            XCTAssertEqual(model.position, requested.start, accuracy: 0.03)

            model.updateSettings({ $0.repeatCount = 3 }, reschedule: true)
            XCTAssertEqual(model.settings.repeatCount, 3)
            XCTAssertTrue(model.isPlaying)

            let deadline = Date.now.addingTimeInterval(2)
            while model.isPlaying, Date.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
                model.tick()
            }
            XCTAssertFalse(model.isPlaying)
            XCTAssertFalse(model.isWaiting)
            XCTAssertEqual(model.position, requested.end, accuracy: 0.03)
            XCTAssertEqual(model.editingPhraseID, model.phrases[1].id)
        }
    }

    @MainActor
    func testSingAlongWaitRespectsSpeedAndCancelsWhenAuditioning() async throws {
        try await withFixture(lyrics: "[00:00.00]First line\n[00:01.50]Second line\n[00:03.00]Third line\n") { model, _ in
            model.updateSettings {
                $0.speed = 0.8
                $0.gap = 0.25
                $0.repeatCount = 3
                $0.waitForFullPhrase = true
            }
            model.playPhrase(model.phrases[0])
            XCTAssertEqual(model.practicePlaybackPhase, .listening)
            let timeout = Date.now.addingTimeInterval(5)
            while !model.isWaiting, .now < timeout {
                try await Task.sleep(for: .milliseconds(15))
            }
            guard case .singing(let slowDeadline) = model.practicePlaybackPhase else {
                return XCTFail("The wait must be observable without polling the playhead")
            }
            let lyricSpan = try XCTUnwrap(model.phrases.first?.span)
            let played = try XCTUnwrap(model.settings.playbackSpan(in: model.phrases, at: 0,
                                                                   duration: try XCTUnwrap(model.song?.duration)))
            let slowGap = max(1, max(played.duration / 0.8, lyricSpan.duration))
            let fastGap = max(1, max(played.duration / 1.25, lyricSpan.duration))
            XCTAssertEqual(slowDeadline.timeIntervalSinceNow, slowGap, accuracy: 0.20)

            model.updateSettings { $0.speed = 1.25 }
            guard case .singing(let fasterDeadline) = model.practicePlaybackPhase else {
                return XCTFail("The speed change should keep the user in the current singing interval")
            }
            XCTAssertEqual(slowDeadline.timeIntervalSince(fasterDeadline), slowGap - fastGap, accuracy: 0.03)

            let replayTimeout = fasterDeadline.addingTimeInterval(0.8)
            while model.isWaiting, .now < replayTimeout {
                try await Task.sleep(for: .milliseconds(15))
            }
            XCTAssertEqual(model.practicePlaybackPhase, .listening)

            let nextWaitTimeout = Date.now.addingTimeInterval(3)
            while !model.isWaiting, .now < nextWaitTimeout {
                try await Task.sleep(for: .milliseconds(15))
            }
            guard model.isWaiting else { return XCTFail("The following loop must also leave time to sing") }

            model.previewExactBounds(Span(0.1, 0.3))
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.practicePlaybackPhase, .idle)
            try await Task.sleep(for: .seconds(1.5))
            XCTAssertFalse(model.isPlaying)
            XCTAssertEqual(model.practicePlaybackPhase, .idle)
            XCTAssertEqual(model.position, 0.3, accuracy: 0.03, "A cancelled repeat must not restart the old phrase")
        }
    }

    @MainActor
    func testPreparedOpeningSelectsItsOwnLyricAndStopsOnAnalysisOrDownloadCancellation() async throws {
        try await withFixture { model, _ in
            var opening = try XCTUnwrap(model.phrases.first)
            opening.span = Span(0.45, 0.75)
            model.change { song in
                for index in song.phrases.indices { song.phrases[index].span = nil }
            }
            model.updateSettings { $0.gap = 0.6 }
            let second = model.phrases[1]
            for cancelDownload in [false, true] {
                model.setPracticeMode(false)
                model.select(second.id)
                XCTAssertEqual(model.editingPhraseID, second.id)
                model.practiceOpening = opening
                model.playPreparedOpening()
                XCTAssertTrue(model.practiceMode)
                XCTAssertEqual(model.selected?.id, opening.id)
                XCTAssertEqual(model.lyricInView, opening.id)
                XCTAssertNil(model.editingPhraseID)
                XCTAssertEqual(model.practicePlaybackPhase, .listening)
                model.togglePlayback()
                XCTAssertFalse(model.isPlaying)
                model.togglePlayback()
                XCTAssertEqual(model.practicePlaybackPhase, .listening, "Global play should return to the prepared phrase")
                let startWaitTimeout = Date.now.addingTimeInterval(2)
                while !model.isWaiting, .now < startWaitTimeout { try await Task.sleep(for: .milliseconds(15)) }
                guard model.isWaiting else { return XCTFail("The prepared first line did not reach its repeat interval") }

                if cancelDownload {
                    model.preparationSongID = model.song?.id
                    model.cancelDownload()
                } else {
                    model.cancelAlignment()
                }
                XCTAssertNil(model.practiceOpening)
                XCTAssertEqual(model.practicePlaybackPhase, .idle)
                XCTAssertFalse(model.isPlaying)
                try await Task.sleep(for: .milliseconds(750))
                XCTAssertFalse(model.isPlaying, "The previous prepared phrase must not start again")
            }
            model.resume(continueWholeSong: true)
            model.cancelAlignment()
            XCTAssertTrue(model.isPlaying, "Cancelling preparation should leave whole-song playback running")
            XCTAssertEqual(model.practicePlaybackPhase, .idle)
            model.togglePlayback()
            model.change { $0.phrases[0].span = Span(3.2, 4.1) }
            model.togglePlayback()
            XCTAssertTrue(model.followingFullSong, "The global play button should preserve an explicit listen-to-original session")
            XCTAssertEqual(model.practicePlaybackPhase, .idle)
        }
    }

    @MainActor
    func testPreparedOpeningSwitchesToSavedTimingAtTheNextRepeat() async throws {
        try await withFixture { model, _ in
            var opening = try XCTUnwrap(model.phrases.first)
            opening.span = Span(0.45, 0.75)
            model.change { song in
                for index in song.phrases.indices { song.phrases[index].span = nil }
            }
            model.updateSettings { $0.gap = 0.55 }
            model.practiceOpening = opening
            model.playPreparedOpening()
            let startWaitTimeout = Date.now.addingTimeInterval(2)
            while !model.isWaiting, .now < startWaitTimeout { try await Task.sleep(for: .milliseconds(15)) }
            guard model.isWaiting else { return XCTFail("The prepared first line did not reach its repeat interval") }

            model.change { $0.phrases[0].span = Span(3.2, 4.1) }
            model.clearPreparedOpening(continuingWithAlignedPhrase: true)
            XCTAssertTrue(model.isWaiting, "Saving formal timing must allow the existing singing interval to finish")
            let repeatTimeout = Date.now.addingTimeInterval(2)
            while !model.shouldReschedulePhrase, .now < repeatTimeout { try await Task.sleep(for: .milliseconds(15)) }
            XCTAssertTrue(model.shouldReschedulePhrase, "The replacement should use regular phrase playback")
            XCTAssertEqual(model.practicePlaybackPhase, .listening)
            XCTAssertEqual(model.position, 2.35, accuracy: 0.12)
        }
    }

    @MainActor
    func testPreparedOpeningWithZeroGapStillTransitionsToSavedTiming() async throws {
        try await withFixture { model, _ in
            var opening = try XCTUnwrap(model.phrases.first)
            opening.span = Span(0.45, 0.75)
            model.change { $0.phrases[0].span = nil }
            model.updateSettings { $0.gap = 0 }
            model.practiceOpening = opening
            model.playPreparedOpening()
            XCTAssertEqual(model.practicePlaybackPhase, .listening)
            model.change { $0.phrases[0].span = Span(2.05, 2.6) }
            model.clearPreparedOpening(continuingWithAlignedPhrase: true)
            let repeatTimeout = Date.now.addingTimeInterval(2)
            while !model.shouldReschedulePhrase, .now < repeatTimeout { try await Task.sleep(for: .milliseconds(15)) }
            XCTAssertTrue(model.shouldReschedulePhrase, "A gapless prepared loop must still yield to the saved timing")
            XCTAssertEqual(model.practicePlaybackPhase, .listening)
            XCTAssertGreaterThanOrEqual(model.position, 1.19)
        }
    }

    @MainActor
    func testRapidSongSwitchWhileWaitingCancelsOldLoopAndKeepsWholeSongFollowing() async throws {
        try await withFixture { model, folder in
            let firstSong = try XCTUnwrap(model.song?.id)
            let nextAudio = folder.appending(path: "Next song.wav")
            let nextLyrics = folder.appending(path: "Next song.lrc")
            try writeSilentAudio(to: nextAudio, seconds: 6)
            try "[00:00.00]Next first line\n[00:00.55]Next second line\n[00:01.25]Next third line\n"
                .write(to: nextLyrics, atomically: true, encoding: .utf8)
            model.openAudio(nextAudio, lyrics: nextLyrics)
            await model.loadJob?.value
            let secondSong = try XCTUnwrap(model.song?.id)
            XCTAssertNotEqual(firstSong, secondSong)
            let secondLine = try XCTUnwrap(model.phrases.dropFirst().first?.id)

            model.switchSong(firstSong)
            model.updateSettings { $0.speed = 1.25; $0.gap = 0.6 }
            model.playPhrase(model.phrases[0])
            let startWaitTimeout = Date.now.addingTimeInterval(4)
            while !model.isWaiting, .now < startWaitTimeout { try await Task.sleep(for: .milliseconds(15)) }
            guard model.isWaiting else { return XCTFail("The first song did not reach its repeat interval") }
            model.switchSong(secondSong)
            model.switchSong(firstSong)
            model.switchSong(secondSong)
            XCTAssertEqual(model.song?.id, secondSong)
            XCTAssertEqual(model.practicePlaybackPhase, .idle)
            try await Task.sleep(for: .milliseconds(750))
            XCTAssertFalse(model.isPlaying, "The first song's timer must not restart either track")

            model.setPracticeMode(false)
            model.resume()
            let lyricTimeout = Date.now.addingTimeInterval(2)
            while model.lyricInView != secondLine, .now < lyricTimeout {
                try await Task.sleep(for: .milliseconds(15))
                model.tick()
            }
            XCTAssertEqual(model.lyricInView, secondLine)
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.practicePlaybackPhase, .idle)
        }
    }

    @MainActor
    func testCalibrationSeekPausesAndKeepsTheEditedPhraseWhenCrossingIntoItsNeighbor() async throws {
        try await withFixture { model, _ in
            let first = model.phrases[0]
            let second = model.phrases[1]
            let target = try XCTUnwrap(second.span).start + 0.12
            model.setPracticeMode(false)
            model.select(first.id)
            XCTAssertTrue(model.isPlaying)

            model.seekForCalibration(target, phraseID: first.id)

            XCTAssertFalse(model.isPlaying)
            XCTAssertEqual(model.position, target, accuracy: 0.001)
            XCTAssertEqual(model.currentLyric?.id, second.id)
            XCTAssertEqual(model.lyricInView, first.id)
            XCTAssertEqual(model.selected, first)
            XCTAssertFalse(model.canUndoEdit)
        }
    }

    @MainActor
    func testWholeSongClickShowsTheLyricImmediatelyAtAFractionalAudioFrame() async throws {
        try await withFixture { model, _ in
            let second = model.phrases[1].id
            let start = 3.000_01
            model.editPhrase(second)
            model.setBounds(Span(start, 4.8))
            model.editingPhraseID = nil
            model.setPracticeMode(false)

            model.select(second)

            XCTAssertTrue(model.isPlaying)
            XCTAssertGreaterThanOrEqual(model.position, start)
            XCTAssertEqual(model.lyricInView, second)
        }
    }

    @MainActor
    func testClickingTimedLyricsLeavesCalibrationAndStartsAtTheClickedLine() async throws {
        try await withFixture { model, _ in
            let first = model.phrases[0]
            let second = model.phrases[1]
            for phraseMode in [true, false] {
                model.setPracticeMode(phraseMode)
                let start = try XCTUnwrap(phraseMode
                    ? model.settings.playbackSpan(in: model.phrases, at: 1, duration: model.song?.duration ?? 0)?.start
                    : second.span?.start)
                for edited in [first.id, second.id] {
                    model.editPhrase(edited)
                    XCTAssertFalse(model.isPlaying)
                    model.select(second.id)
                    XCTAssertTrue(model.isPlaying)
                    XCTAssertNil(model.editingPhraseID)
                    XCTAssertEqual(model.lyricInView, second.id)
                    XCTAssertEqual(model.position, start, accuracy: 0.10)
                    XCTAssertEqual(model.practiceMode, phraseMode)
                }
            }
        }
    }

    func testWaveformWindowRemainsOrderedWhenThePreviousTrackWasLonger() {
        let oldBounds = Span(121, 130)
        XCTAssertEqual(CalibrationView.waveformWindow(for: oldBounds, center: 121, duration: 0), Span(0, 0))
        XCTAssertEqual(CalibrationView.waveformWindow(for: oldBounds, center: 121, duration: 7), Span(0, 7))
        XCTAssertEqual(CalibrationView.waveformWindow(for: Span(5, 2), center: 4, duration: 7), Span(0, 7))
        XCTAssertEqual(CalibrationView.waveformWindow(for: Span(10, 12), center: 5, duration: 20), Span(8.5, 13.5))
    }

    @MainActor
    func testPlaybackControlsSkipUntimedLyricsInBothModes() async throws {
        try await withFixture { model, _ in
            model.change { $0.phrases[1].span = nil }
            let first = model.phrases[0]
            let untimed = model.phrases[1]
            let third = model.phrases[2]
            for phraseMode in [false, true] {
                model.setPracticeMode(phraseMode)
                model.select(first.id)
                model.step(1)
                XCTAssertEqual(model.selected?.id, third.id)
                XCTAssertTrue(model.isPlaying)
                XCTAssertNil(model.editingPhraseID)
                model.step(-1)
                XCTAssertEqual(model.selected?.id, first.id)
                XCTAssertTrue(model.isPlaying)
                XCTAssertNil(model.editingPhraseID)
            }
            model.select(untimed.id)
            XCTAssertEqual(model.editingPhraseID, untimed.id)
        }
    }

    @MainActor
    func testStartingPracticeSkipsRestoredUntimedSelectionButClickingItOpensCalibration() async throws {
        try await withFixture { model, _ in
            let first = model.phrases[0].id
            let second = model.phrases[1].id
            model.change {
                $0.phrases[0].span = nil
                $0.selected = first
            }
            model.resume()
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.selected?.id, second)
            XCTAssertNil(model.editingPhraseID)
            model.select(first)
            XCTAssertFalse(model.isPlaying)
            XCTAssertEqual(model.editingPhraseID, first)
        }
    }

    @MainActor
    func testGlobalPlayKeepsPlaybackRunningWhileUntimedLyricsAreAligned() async throws {
        try await withFixture { model, folder in
            let plain = folder.appending(path: "untimed.txt")
            try "Follow the light\nWalk along the sea\n".write(to: plain, atomically: true, encoding: .utf8)
            model.importLyrics(plain)
            model.setPracticeMode(true)
            model.updateSettings { $0.loop = true }
            XCTAssertEqual(model.phrases.count, 2)
            XCTAssertTrue(model.phrases.allSatisfy { $0.span == nil })
            let first = try XCTUnwrap(model.phrases.first?.id)
            let second = try XCTUnwrap(model.phrases.last?.id)
            model.seek(1.2)

            model.togglePlayback()

            XCTAssertTrue(model.isPlaying)
            XCTAssertNil(model.editingPhraseID)
            XCTAssertTrue(model.followingFullSong)
            model.seek(4.5)
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.position, 4.5, accuracy: 0.05)

            model.change {
                $0.phrases[0].span = Span(0.5, 1.5)
                $0.phrases[1].span = Span(5, 6)
            }
            model.refreshAfterAlignment(previousSpan: nil)
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.position, 4.5, accuracy: 0.05)
            model.seek(5.2)
            XCTAssertTrue(model.isPlaying)
            XCTAssertTrue(model.followingFullSong)
            XCTAssertEqual(model.highlightedLyric?.id, second)

            model.select(first)
            XCTAssertTrue(model.isPlaying)
            XCTAssertFalse(model.followingFullSong)
            XCTAssertEqual(model.highlightedLyric?.id, first)
        }
    }

    @MainActor
    func testStepKeepsLyricsEditorOnAdjacentLineAndPauses() async throws {
        try await withFixture { model, _ in
            let first = model.phrases[0]
            let second = model.phrases[1]
            model.editPhrase(first.id)
            model.updateLyric(id: first.id, text: "Edited first line", translation: "", typing: true)

            model.step(1)

            XCTAssertEqual(model.selected?.id, second.id)
            XCTAssertEqual(model.editingPhraseID, second.id)
            XCTAssertEqual(model.lyricInView, second.id)
            XCTAssertFalse(model.isPlaying)
            XCTAssertEqual(model.phrases[0].text, "Edited first line")

            model.undoEdit()

            XCTAssertEqual(model.phrases[0].text, first.text)
            XCTAssertEqual(model.selected?.id, first.id)
            XCTAssertEqual(model.editingPhraseID, first.id)
            XCTAssertEqual(model.lyricInView, first.id)
            XCTAssertFalse(model.isPlaying)
        }
    }

    @MainActor
    func testUndoMergeAfterClosingEditorRestoresBothPhrasesAndSavedLRC() async throws {
        try await withFixture { model, folder in
            await model.previewJob?.value
            let lyrics = folder.appending(path: "fixture.lrc")
            let first = model.phrases[0].id, second = model.phrases[1].id
            model.editPhrase(first)
            model.setBounds(Span(1.255, 2.855))
            model.updateLyric(id: first, text: "First line", translation: "第一句")
            model.editPhrase(second)
            model.setBounds(Span(3.045, 4.849))
            model.updateLyric(id: second, text: "Second line", translation: "第二句")
            model.editPhrase(first, editText: false)
            let original = model.phrases
            let originalLRC = try Data(contentsOf: lyrics)

            XCTAssertFalse(model.mergeWithNext(original[0], next: original[2]))
            XCTAssertEqual(model.phrases, original)
            XCTAssertTrue(model.mergeWithNext(original[0], next: original[1]))

            XCTAssertTrue(model.canUndoMerge)
            XCTAssertEqual(model.phrases.count, 2)
            XCTAssertEqual(model.phrases.first?.text, "First line\nSecond line")
            XCTAssertEqual(model.phrases.first?.span, Span(1.255, 4.849))
            XCTAssertNotEqual(try Data(contentsOf: lyrics), originalLRC)

            model.updateLyric(id: first, text: "Later edit", translation: "")
            XCTAssertFalse(model.canUndoMerge)
            model.undoEdit()
            XCTAssertTrue(model.canUndoMerge)
            XCTAssertFalse(model.editsLyricText)
            model.editingPhraseID = nil
            model.undoEdit()

            XCTAssertFalse(model.canUndoMerge)
            XCTAssertNil(model.editingPhraseID)
            XCTAssertEqual(model.phrases, original)
            XCTAssertEqual(try Data(contentsOf: lyrics), originalLRC)

            let reopened = try makeIsolatedModel(folder: folder)
            await reopened.loadJob?.value
            XCTAssertEqual(reopened.phrases, original)
        }
    }

    @MainActor
    func testMultipleCutsSaveContiguousIntervalsAndUndoAsOneEdit() async throws {
        try await withFixture { model, folder in
            await model.previewJob?.value
            let id = model.phrases[0].id
            model.editPhrase(id, editText: false)
            model.setBounds(Span(1, 3))
            model.updateLyric(id: id, text: "Alpha Beta Gamma", translation: "原译文")
            let original = model.phrases
            let lrc = folder.appending(path: "fixture.lrc")
            let before = try Data(contentsOf: lrc)

            XCTAssertTrue(model.splitPhrase(original[0], at: [6, 11], playhead: 1.3))

            let parts = Array(model.phrases.prefix(3))
            XCTAssertEqual(parts.map(\.text), ["Alpha", "Beta", "Gamma"])
            XCTAssertEqual(parts.map(\.translation), ["原译文", nil, nil])
            XCTAssertEqual(parts[0].span?.end, parts[1].span?.start)
            XCTAssertEqual(parts[1].span?.end, parts[2].span?.start)
            XCTAssertEqual(parts[0].span?.start, 1)
            XCTAssertEqual(parts[2].span?.end, 3)
            XCTAssertNotEqual(try Data(contentsOf: lrc), before)

            model.undoEdit()
            XCTAssertEqual(model.phrases, original)
            XCTAssertEqual(try Data(contentsOf: lrc), before)
        }
    }

    func testSplitPreservesExplicitReadingAndGraphemeClusters() {
        let division = LyricDivision("日本語《にほんご》👨‍👩‍👧 夜")
        XCTAssertEqual(division.visibleUnits, ["日本語", "👨‍👩‍👧", " ", "夜"])
        XCTAssertEqual(division.availableCuts, [1, 3])
        XCTAssertEqual(division.segments(at: [1, 3]), ["日本語《にほんご》", "👨‍👩‍👧", "夜"])
        XCTAssertNil(division.segments(at: [2]))
    }

    @MainActor
    func testGlobalOffsetInBothDirectionsPreservesIntervalsAndSupportsUndo() async throws {
        try await withFixture { model, _ in
            await model.previewJob?.value
            let original = model.phrases
            let interval = try XCTUnwrap(original[1].span)
            model.offsetTimes(by: 0)
            XCTAssertFalse(model.canUndoEdit)
            for offset in [0.25, -0.25] {
                model.offsetTimes(by: offset)
                XCTAssertEqual(model.phrases[1].span, Span(interval.start + offset, interval.end + offset))
                model.undoEdit()
                XCTAssertEqual(model.phrases, original)
            }
        }
    }

    @MainActor
    func testReplacingWithUntimedLyricsResetsSavedPosition() async throws {
        try await withFixture { model, folder in
            model.seek(4)
            XCTAssertEqual(model.position, 4, accuracy: 0.001)
            let lyrics = folder.appending(path: "untimed.txt")
            try "A new line\nAnother new line\n".write(to: lyrics, atomically: true, encoding: .utf8)

            model.importLyrics(lyrics)

            XCTAssertEqual(model.phrases.first?.text, "A new line")
            XCTAssertNil(model.phrases.first?.span)
            XCTAssertEqual(model.position, 0, accuracy: 0.001)
            let reopened = try makeIsolatedModel(folder: folder)
            await reopened.loadJob?.value
            XCTAssertEqual(reopened.position, 0, accuracy: 0.001)
            XCTAssertEqual(reopened.phrases.first?.text, "A new line")
        }
    }

    @MainActor
    func testReopeningSameAudioAndLyricsKeepsCalibrationEditsAndPosition() async throws {
        let bilingual = """
        [00:01.00]明日になれば君と歌える
        [00:01.00]到了明天就能与你一起唱歌
        [00:03.00]青い空を見上げて歩こう
        [00:03.00]抬起头望着蓝天往前走
        [00:05.00]夜の向こうに光を探す
        [00:05.00]在夜色的另一边寻找光亮
        """
        try await withFixture(lyrics: bilingual) { model, folder in
            let audio = folder.appending(path: "fixture.wav")
            let lyrics = folder.appending(path: "fixture.lrc")
            XCTAssertGreaterThanOrEqual(model.phrases.filter { $0.translation != nil }.count, 2)
            var aligned = model.phrases
            aligned[0].span = Span(1.3, 2.7)
            aligned[0].source = .aligned
            aligned[0].confidence = 0.9
            let priorTimingVersion = LocalAnalysis.timingVersion - 1
            model.alignmentPreview = AlignmentRecord(backend: "Fixture alignment", phrases: aligned, timingVersion: priorTimingVersion)
            model.applyAlignment(ids: nil)
            let second = model.phrases[1].id
            model.editPhrase(second)
            model.setBounds(Span(3.2, 4.6))
            model.updateLyric(id: second, text: "Edited second line", translation: "我的翻译")
            model.editingPhraseID = nil
            model.seek(3.9)
            let savedPhrases = model.phrases

            let models = folder.appending(path: "Models", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
            let fixtureModel = models.appending(path: WhisperTools.filename)
            try Data().write(to: fixtureModel)
            let modelHandle = try FileHandle(forWritingTo: fixtureModel)
            try modelHandle.truncate(atOffset: UInt64(WhisperTools.modelBytes))
            try modelHandle.close()
            let previousHelper = setEnvironment("SINGYOURWAYUP_WHISPER", to: "/usr/bin/true")
            let previousModel = setEnvironment("SINGYOURWAYUP_MODEL", to: fixtureModel.path)
            defer {
                setEnvironment("SINGYOURWAYUP_WHISPER", to: previousHelper)
                setEnvironment("SINGYOURWAYUP_MODEL", to: previousModel)
            }
            XCTAssertTrue(model.whisper.hasHelper)
            XCTAssertTrue(model.whisper.hasModel)

            model.ingest([audio, lyrics])
            await model.loadJob?.value

            XCTAssertEqual(model.phrases, savedPhrases)
            XCTAssertEqual(model.song?.analysis?.timingVersion, priorTimingVersion)
            XCTAssertEqual(model.position, 3.9, accuracy: 0.001)
            XCTAssertNil(model.analysisJob)
            let reopened = try makeIsolatedModel(folder: folder)
            await reopened.loadJob?.value
            XCTAssertEqual(reopened.phrases, savedPhrases)
            XCTAssertEqual(reopened.song?.analysis?.timingVersion, priorTimingVersion)
            XCTAssertEqual(reopened.position, 3.9, accuracy: 0.001)
            XCTAssertNil(reopened.analysisJob)

            try "[00:02.00]A different lyric file\n".write(to: lyrics, atomically: true, encoding: .utf8)
            reopened.ingest([audio, lyrics])
            await reopened.loadJob?.value
            XCTAssertEqual(reopened.phrases.map(\.text), ["A different lyric file"])
            XCTAssertNil(reopened.song?.analysis)
            XCTAssertEqual(reopened.position, 2, accuracy: 0.001)
        }
    }

    @MainActor
    func testRemovingSongsKeepsLocalFilesAndPersistsTheNextSelection() async throws {
        try await withFixture { model, folder in
            let first = try XCTUnwrap(model.song)
            let firstLyrics = folder.appending(path: "fixture.lrc")
            let sourceLyrics = try Data(contentsOf: firstLyrics)
            let secondAudio = folder.appending(path: "second.wav")
            try writeSilentAudio(to: secondAudio, seconds: 6)
            model.ingest([secondAudio])
            await model.loadJob?.value
            let second = try XCTUnwrap(model.song)
            XCTAssertNotEqual(first.id, second.id)

            model.switchSong(first.id)
            model.resume()
            model.removeSong(second.id)
            XCTAssertTrue(model.isPlaying)
            XCTAssertEqual(model.song?.id, first.id)
            XCTAssertTrue(FileManager.default.fileExists(atPath: secondAudio.path))

            model.removeSong(first.id)
            XCTAssertFalse(model.isPlaying)
            XCTAssertNil(model.song)
            XCTAssertTrue(FileManager.default.fileExists(atPath: first.audioURL.path))
            XCTAssertEqual(try Data(contentsOf: firstLyrics), sourceLyrics)

            let reopened = try makeIsolatedModel(folder: folder)
            XCTAssertTrue(reopened.library.songs.isEmpty)
            XCTAssertNil(reopened.library.current)
        }
    }

    @MainActor
    func testUndoAutomaticCalibrationRestoresPreviousAnalysisAndLRC() async throws {
        try await withFixture { model, folder in
            await model.previewJob?.value
            let original = model.phrases
            var first = original
            first[0].span = Span(1.20, 2.70)
            first[0].source = .aligned
            model.alignmentPreview = AlignmentRecord(backend: "First calibration", phrases: first)
            model.applyAlignment(ids: [first[0].id])
            let firstLRC = try Data(contentsOf: folder.appending(path: "fixture.lrc"))

            var second = first
            second[0].span = Span(1.35, 2.80)
            model.alignmentPreview = AlignmentRecord(backend: "Second calibration", phrases: second)
            model.applyAlignment(ids: [second[0].id])
            XCTAssertEqual(model.song?.analysis?.backend, "Second calibration")

            model.undoEdit()
            XCTAssertEqual(model.song?.analysis?.backend, "First calibration")
            XCTAssertEqual(model.phrases, first)
            XCTAssertEqual(try Data(contentsOf: folder.appending(path: "fixture.lrc")), firstLRC)
            let reopened = try makeIsolatedModel(folder: folder)
            XCTAssertEqual(reopened.song?.analysis?.backend, "First calibration")

            model.undoEdit()
            XCTAssertNil(model.song?.analysis)
            XCTAssertEqual(model.phrases, original)
        }
    }

    @MainActor
    func testBatchImportPairsByNameAndKeepsTheCurrentSong() async throws {
        try await withFixture { model, folder in
            let original = try XCTUnwrap(model.song)
            let one = folder.appending(path: "Breeze.wav")
            let two = folder.appending(path: "Cloud.wav")
            let missing = folder.appending(path: "No Lyrics.wav")
            let broken = folder.appending(path: "Corrupt.wav")
            try writeSilentAudio(to: one, seconds: 5)
            try writeSilentAudio(to: two, seconds: 6)
            try writeSilentAudio(to: missing, seconds: 8)
            try Data("not WAV".utf8).write(to: broken)
            let firstLyrics = folder.appending(path: "breeze.LRC")
            try "[00:01.00]Breeze line".write(to: firstLyrics, atomically: true, encoding: .utf8)
            let adjacent = folder.appending(path: "Cloud.lrc")
            try "[00:01.00]Cloud line".write(to: adjacent, atomically: true, encoding: .utf8)
            let unmatched = folder.appending(path: "Wrong.lrc")
            try "[00:01.00]Do not pair this".write(to: unmatched, atomically: true, encoding: .utf8)

            model.ingest([unmatched, two, broken, firstLyrics, one, missing])
            await model.loadJob?.value

            XCTAssertEqual(model.song?.id, original.id)
            XCTAssertEqual(model.library.songs.count, 4)
            XCTAssertEqual(model.library.songs.first { $0.title == "Breeze" }?.phrases.first?.text, "Breeze line")
            XCTAssertEqual(model.library.songs.first { $0.title == "Cloud" }?.phrases.first?.text, "Cloud line")
            let result = try XCTUnwrap(model.batchResult)
            XCTAssertEqual(result.added, 3)
            XCTAssertEqual(result.paired, 2)
            XCTAssertEqual(result.unreadable, [broken.lastPathComponent])
            XCTAssertEqual(result.unmatched, [unmatched.lastPathComponent])
            XCTAssertEqual(result.missingLyrics, [missing.lastPathComponent])

            model.ingest([one, two])
            await model.loadJob?.value
            XCTAssertEqual(model.library.songs.count, 4)
            XCTAssertEqual(model.batchResult?.existing, 2)
            XCTAssertEqual(model.batchResult?.added, 0)
        }
    }

    @MainActor
    func testBatchImportReplacesLegacyPlaceholdersWithoutCountingNewPlaceholdersAsPaired() async throws {
        try await withFixture { model, folder in
            let previousAudio = folder.appending(path: "Previous.wav")
            let previousLyrics = folder.appending(path: "Previous.lrc")
            let freshAudio = folder.appending(path: "Fresh.wav")
            let freshLyrics = folder.appending(path: "Fresh.lrc")
            try writeSilentAudio(to: previousAudio, seconds: 8)
            try writeSilentAudio(to: freshAudio, seconds: 9)
            for placeholder in [previousLyrics, freshLyrics] {
                try "[00:01.00]纯音乐，请欣赏\n".write(to: placeholder, atomically: true, encoding: .utf8)
            }
            model.ingest([previousAudio, previousLyrics])
            await model.loadJob?.value
            XCTAssertNotNil(model.song?.lyrics)
            XCTAssertTrue(model.phrases.isEmpty)
            try "[00:01.00]A lyric to sing\n".write(to: previousLyrics, atomically: true, encoding: .utf8)

            model.ingest([previousAudio, freshAudio, previousLyrics, freshLyrics])
            await model.loadJob?.value
            let report = try XCTUnwrap(model.batchResult)
            XCTAssertEqual(report.paired, 1)
            XCTAssertEqual(report.existingLyrics, [])
            XCTAssertEqual(report.missingLyrics, ["Fresh.wav"])
            let saved = try Library.load(from: model.storeURL)
            XCTAssertEqual(saved.songs.first { $0.title == "Previous" }?.phrases.first?.text, "A lyric to sing")
            XCTAssertNil(saved.songs.first { $0.title == "Fresh" }?.lyrics)
        }
    }

    @MainActor
    private func withFixture(
        lyrics content: String = "[00:01.00]First line\n[00:03.00]Second line\n[00:05.00]Third line\n",
        audioOnly: Bool = false,
        _ run: (PracticeModel, URL) async throws -> Void
    ) async throws {
        let folder = URL.temporaryDirectory.appending(path: "SingYourWayUp-PracticeInteraction-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = folder.appending(path: "fixture.wav")
        let lyrics = folder.appending(path: "fixture.lrc")
        try writeSilentAudio(to: audio)
        try content.write(to: lyrics, atomically: true, encoding: .utf8)

        let model = try makeIsolatedModel(folder: folder)
        model.ingest(audioOnly ? [audio] : [audio, lyrics])
        await model.loadJob?.value
        defer {
            model.pause()
            model.previewJob?.cancel()
            model.cancelAlignment()
        }
        guard model.phrases.count == 3 else {
            XCTFail("The fixture did not import all three phrases: \(model.message.map { String(localized: $0) } ?? "")")
            return
        }
        try await run(model, folder)
    }

    @MainActor
    private func makeIsolatedModel(folder: URL) throws -> PracticeModel {
        let key = "SINGYOURWAYUP_DATA_DIR"
        let previous = setEnvironment(key, to: folder.path)
        defer { setEnvironment(key, to: previous) }
        try XCTSkipUnless(ProcessInfo.processInfo.environment[key] == folder.path)
        let model = PracticeModel()
        XCTAssertEqual(model.storeURL.deletingLastPathComponent().standardizedFileURL, folder.standardizedFileURL)
        return model
    }

    @discardableResult
    private func setEnvironment(_ key: String, to value: String?) -> String? {
        let previous = ProcessInfo.processInfo.environment[key]
        if let value { setenv(key, value, 1) } else { unsetenv(key) }
        return previous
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
