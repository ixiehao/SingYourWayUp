import AVFoundation
import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class DecodedAudioCacheTests: XCTestCase {
    // MARK: - Eviction helper

    func testEvictsOldestUnkeptEntriesUntilWithinLimit() throws {
        try withCache { cache in
            let old = try entry(cache, "old", bytes: 400, modified: Date(timeIntervalSince1970: 100))
            let middle = try entry(cache, "middle", bytes: 400, modified: Date(timeIntervalSince1970: 200))
            let new = try entry(cache, "new", bytes: 400, modified: Date(timeIntervalSince1970: 300))

            let result = DecodedAudioCache.evict(in: cache, keeping: ["new"], limitBytes: 500)

            XCTAssertEqual(result.removed, ["old", "middle"])
            XCTAssertEqual(result.removedBytes, 800)
            XCTAssertEqual(result.remainingBytes, 400)
            XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: middle.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: new.path))
        }
    }

    func testLeavesEntriesUntouchedWhenWithinLimit() throws {
        try withCache { cache in
            let first = try entry(cache, "first", bytes: 100, modified: Date(timeIntervalSince1970: 100))
            let second = try entry(cache, "second", bytes: 100, modified: Date(timeIntervalSince1970: 200))

            let result = DecodedAudioCache.evict(in: cache, keeping: [], limitBytes: 200)

            XCTAssertTrue(result.removed.isEmpty)
            XCTAssertEqual(result.removedBytes, 0)
            XCTAssertEqual(result.remainingBytes, 200)
            XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        }
    }

    func testProtectedEntriesSurviveEvenWhenTheyAloneExceedLimit() throws {
        try withCache { cache in
            let current = try entry(cache, "current", bytes: 300, modified: Date(timeIntervalSince1970: 100))
            let pinned = try entry(cache, "pinned", bytes: 300, modified: Date(timeIntervalSince1970: 100))
            let orphan = try entry(cache, "orphan", bytes: 200, modified: Date(timeIntervalSince1970: 50))

            let result = DecodedAudioCache.evict(in: cache, keeping: ["current", "pinned"], limitBytes: 100)

            XCTAssertEqual(result.removed, ["orphan"])
            XCTAssertEqual(result.remainingBytes, 600)
            XCTAssertTrue(FileManager.default.fileExists(atPath: current.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: pinned.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))

            let again = DecodedAudioCache.evict(in: cache, keeping: ["current", "pinned"], limitBytes: 100)
            XCTAssertTrue(again.removed.isEmpty)
            XCTAssertEqual(again.remainingBytes, 600)
        }
    }

    func testIgnoresSymlinksPlainFilesAndHiddenEntries() throws {
        try withCache { cache in
            let outside = cache.deletingLastPathComponent().appending(path: "outside", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            let outsideFile = outside.appending(path: "precious.flac")
            try Data(repeating: 0x42, count: 5_000).write(to: outsideFile)
            let link = cache.appending(path: "linked", directoryHint: .isDirectory)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            let stray = cache.appending(path: "stray.txt")
            try Data(repeating: 0x43, count: 5_000).write(to: stray)
            let hidden = cache.appending(path: ".hidden", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
            try Data(repeating: 0x44, count: 5_000).write(to: hidden.appending(path: "audio.flac"))
            let stale = try entry(cache, "stale", bytes: 100, modified: Date(timeIntervalSince1970: 100))

            let result = DecodedAudioCache.evict(in: cache, keeping: [], limitBytes: 0)

            XCTAssertEqual(result.removed, ["stale"])
            XCTAssertEqual(result.removedBytes, 100)
            XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path), "a symlink target must never be evicted")
            XCTAssertTrue(FileManager.default.fileExists(atPath: link.path), "the symlink itself is not a cache entry")
            XCTAssertTrue(FileManager.default.fileExists(atPath: stray.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: hidden.appending(path: "audio.flac").path))
        }
    }

    func testSizingDoesNotFollowSymlinksInsideAnEntry() throws {
        try withCache { cache in
            let outside = cache.deletingLastPathComponent().appending(path: "outside", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
            try Data(repeating: 0x42, count: 5_000).write(to: outside.appending(path: "precious.flac"))
            let small = try entry(cache, "small", bytes: 100, modified: Date(timeIntervalSince1970: 100))
            try FileManager.default.createSymbolicLink(at: small.appending(path: "linked", directoryHint: .isDirectory),
                                                       withDestinationURL: outside)

            let result = DecodedAudioCache.evict(in: cache, keeping: [], limitBytes: 150)

            XCTAssertTrue(result.removed.isEmpty, "the entry is 100 bytes; the linked target must not count")
            XCTAssertEqual(result.remainingBytes, 100)
            XCTAssertTrue(FileManager.default.fileExists(atPath: small.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: outside.appending(path: "precious.flac").path))
        }
    }

    func testConfiguredLimitReadsMegabytesAndFallsBackToDefault() {
        XCTAssertEqual(DecodedAudioCache.defaultLimitBytes, 1024 * 1024 * 1024)
        XCTAssertEqual(DecodedAudioCache.configuredLimit(environment: [:]), DecodedAudioCache.defaultLimitBytes)
        XCTAssertEqual(DecodedAudioCache.configuredLimit(environment: ["SINGYOURWAYUP_DECODED_CACHE_LIMIT_MB": "64"]),
                       64 * 1024 * 1024)
        XCTAssertEqual(DecodedAudioCache.configuredLimit(environment: ["SINGYOURWAYUP_DECODED_CACHE_LIMIT_MB": " 32 "]),
                       32 * 1024 * 1024)
        for invalid in ["0", "-5", "abc", "", "99999999999999999999"] {
            XCTAssertEqual(DecodedAudioCache.configuredLimit(environment: ["SINGYOURWAYUP_DECODED_CACHE_LIMIT_MB": invalid]),
                           DecodedAudioCache.defaultLimitBytes, "invalid override: \(invalid)")
        }
    }

    // MARK: - Startup integration

    @MainActor
    func testStartupEvictionProtectsCurrentAndUnrecoverableCopies() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = Date(timeIntervalSince1970: 10)
        let current = try decodedSong("current", in: root, cache: cache, modified: old)
        let missing = try decodedSong("missing", in: root, cache: cache, modified: old)
        try FileManager.default.removeItem(at: XCTUnwrap(missing.sourceAudioURL))
        var unsourced = try decodedSong("unsourced", in: root, cache: cache, modified: old)
        unsourced.sourceAudioURL = nil
        let first = try decodedSong("first", in: root, cache: cache, modified: Date(timeIntervalSince1970: 20))
        let second = try decodedSong("second", in: root, cache: cache, modified: Date(timeIntervalSince1970: 30))
        let orphan = try entry(cache, "orphan", bytes: 100, modified: Date(timeIntervalSince1970: 40))
        try saveLibrary([current, missing, unsourced, first, second], current: current.id, in: root)
        let restore = try configureNCMHelper(in: root)
        defer { restore() }

        let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        defer { model.audio.unload() }

        XCTAssertEqual(model.library.songs.count, 5)
        XCTAssertEqual(model.library.current, current.id)
        for song in [current, missing, unsourced] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: song.audioURL.path), "\(song.id) must be kept")
        }
        for song in [first, second] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: song.audioURL.path), "\(song.id) should be evicted")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertEqual(try Library.load(from: model.storeURL).songs.count, 5)
    }

    @MainActor
    func testReadableSourceWithoutNCMHelperIsProtected() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceSong = try decodedSong("without-helper", in: root, cache: cache)
        let current = try directSong(in: root)
        try saveLibrary([current, sourceSong], current: current.id, in: root)
        let restore = setHelper(root.appending(path: "unavailable-ncmdump").path)
        defer { restore() }

        let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        defer { model.audio.unload() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: sourceSong.audioURL.path))

        model.switchSong(sourceSong.id)
        XCTAssertTrue(model.playable)
    }

    @MainActor
    func testChangedReadableOriginalIsProtectedEvenWithHelper() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let changed = try decodedSong("changed-source", in: root, cache: cache)
        try Data("replacement".utf8).write(to: XCTUnwrap(changed.sourceAudioURL))
        let current = try directSong(in: root)
        try saveLibrary([current, changed], current: current.id, in: root)
        let restore = try configureNCMHelper(in: root)
        defer { restore() }

        let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        defer { model.audio.unload() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: changed.audioURL.path))
        model.switchSong(changed.id)
        XCTAssertTrue(model.playable)
    }

    @MainActor
    func testStartupEvictionProtectsActualCacheEntryForCurrentSong() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        var current = try decodedSong("current", in: root, cache: cache)
        let movedEntry = cache.appending(path: "legacy-entry", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: current.audioURL.deletingLastPathComponent(), to: movedEntry)
        current.audioURL = movedEntry.appending(path: "audio.flac")
        try saveLibrary([current], current: current.id, in: root)
        let restore = try configureNCMHelper(in: root)
        defer { restore() }
        let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        defer { model.audio.unload() }
        XCTAssertTrue(model.playable)
        XCTAssertTrue(FileManager.default.fileExists(atPath: current.audioURL.path))
    }

    @MainActor
    func testCurrentSongAliasOutsideCacheProtectsPhysicalEntry() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        var current = try decodedSong("aliased-current", in: root, cache: cache)
        current.sourceAudioURL = nil
        let physical = current.audioURL
        let alias = root.appending(path: "aliased-audio.flac")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: physical)
        current.audioURL = alias
        try saveLibrary([current], current: current.id, in: root)

        let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        defer { model.audio.unload() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: physical.path))
        XCTAssertTrue(model.playable)
    }

    @MainActor
    func testOriginalThroughCacheDirectoryAliasProtectsSourcePathAndDecodedCopy() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        var song = try decodedSong("aliased-source", in: root, cache: cache)
        let source = try XCTUnwrap(song.sourceAudioURL)
        let outside = root.appending(path: "originals", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let moved = outside.appending(path: source.lastPathComponent)
        try FileManager.default.moveItem(at: source, to: moved)

        let entry = cache.appending(path: "source-reference", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
        let link = entry.appending(path: "originals", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        // The directory also has a normal file, so it participates in cache sizing.
        try Data("fixture".utf8).write(to: entry.appending(path: "marker"))
        song.sourceAudioURL = link.appending(path: source.lastPathComponent)
        let current = try directSong(in: root)
        try saveLibrary([current, song], current: current.id, in: root)
        let restore = try configureNCMHelper(in: root)
        defer { restore() }

        let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        defer { model.audio.unload() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: song.audioURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(song.sourceAudioURL).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
    }

    @MainActor
    func testStartupEvictionDoesNotRunWhenLibraryNeedsRecoveryOrAfterRestart() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let current = try directSong(in: root)
        let recoverable = try decodedSong("recoverable", in: root, cache: cache)
        try saveLibrary([current, recoverable], current: current.id, in: root)
        let store = root.appending(path: "Library.json")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [String: Any])
        var damaged = json
        var songs = try XCTUnwrap(damaged["songs"] as? [[String: Any]])
        songs.append(["id": "unreadable-song"])
        damaged["songs"] = songs
        try JSONSerialization.data(withJSONObject: damaged).write(to: store)
        let orphan = try entry(cache, "unreadable-song", bytes: 100, modified: Date(timeIntervalSince1970: 10))
        let restore = try configureNCMHelper(in: root)
        defer { restore() }

        let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recoverable.audioURL.path))
        XCTAssertEqual(try Library.load(from: store).preserveUnreferencedDecodedAudio, true)
        model.audio.unload()

        let reopened = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        defer { reopened.audio.unload() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: recoverable.audioURL.path))
    }

    @MainActor
    func testMissingLibraryProtectsUnreferencedCacheAcrossRestarts() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let orphan = try entry(cache, "lost-library-song", bytes: 100, modified: .distantPast)

        for _ in 0..<2 {
            let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
            XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))
            XCTAssertEqual(try Library.load(from: model.storeURL).preserveUnreferencedDecodedAudio, true)
            model.audio.unload()
        }
    }

    @MainActor
    func testEarlierRecoveryBackupProtectsOrphans() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        try Library().save(to: root.appending(path: "Library.json"))
        try Data("previous damaged library".utf8).write(to: root.appending(path: "Library.corrupt-20260101-010101.json"))
        let orphan = try entry(cache, "older-recovery", bytes: 100, modified: .distantPast)
        let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path))
        XCTAssertEqual(try Library.load(from: model.storeURL).preserveUnreferencedDecodedAudio, true)
    }

    func testSymlinkCacheRootIsNeverTouched() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appending(path: "outside", directoryHint: .isDirectory)
        let precious = try entry(target, "precious", bytes: 100, modified: Date(timeIntervalSince1970: 100))
        try FileManager.default.removeItem(at: cache)
        try FileManager.default.createSymbolicLink(at: cache, withDestinationURL: target)
        let linkedFile = cache.appending(path: "precious/audio.flac")
        let before = try precious.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate

        XCTAssertTrue(DecodedAudioCache.evict(in: cache, keeping: [], limitBytes: 1).removed.isEmpty)
        DecodedAudioCache.markUsed(linkedFile, in: cache)
        DecodedAudioCache.removeEntry(named: "precious", in: cache)
        XCTAssertTrue(FileManager.default.fileExists(atPath: precious.path))
        XCTAssertEqual(try precious.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, before)
    }

    @MainActor
    func testSwitchAfterEvictionRebuildsAudioAndPreservesPracticeState() async throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let current = try directSong(in: root)
        var saved = try decodedSong("switch-recovery", in: root, cache: cache)
        saved.position = 1.2
        saved.settings.speed = 0.8
        saved.phrases[0].source = .manual
        saved.phrases[0].span = Span(0.5, 1.6)
        saved.selected = saved.phrases[0].id
        saved.analysis = AlignmentRecord(backend: "fixture", phrases: saved.phrases)
        try saveLibrary([current, saved], current: current.id, in: root)
        let restore = try configureNCMHelper(in: root)
        defer { restore() }

        let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        defer { model.audio.unload(); model.previewJob?.cancel() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.audioURL.path))
        model.switchSong(saved.id)
        await model.loadJob?.value

        XCTAssertTrue(model.playable, model.message.map { String(localized: $0) } ?? "")
        XCTAssertEqual(model.song?.audioURL, saved.audioURL)
        XCTAssertEqual(model.song?.phrases, saved.phrases)
        XCTAssertEqual(model.song?.lyrics?.original, saved.lyrics?.original)
        XCTAssertEqual(model.song?.selected, saved.selected)
        XCTAssertEqual(model.position, saved.position, accuracy: 0.05)
        XCTAssertEqual(model.settings.speed, saved.settings.speed)
        let persisted = try XCTUnwrap(Library.load(from: model.storeURL).songs.first { $0.id == saved.id })
        XCTAssertEqual(persisted.phrases, saved.phrases)
        XCTAssertEqual(persisted.position, saved.position, accuracy: 0.05)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.audioURL.path))
    }

    @MainActor
    func testLibraryAlignmentRebuildsEvictedAudioAndPersistsCalibration() async throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let current = try directSong(in: root)
        let saved = try decodedSong("batch-recovery", in: root, cache: cache)
        try saveLibrary([current, saved], current: current.id, in: root)
        let restore = try configureNCMHelper(in: root)
        defer { restore() }

        let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        defer { model.audio.unload(); model.previewJob?.cancel() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: saved.audioURL.path))
        model.beginLibraryAlignment(only: [saved.id], reuse: LibraryCalibrationReuse(inferenceFiles: [])) { song, _ in
            let audio = try await AudioImport.prepareForAlignment(song, cache: cache)
            var phrases = song.phrases
            phrases[0].source = .aligned
            phrases[0].span = Span(0.6, 1.8)
            return (audio, AlignmentRecord(backend: "fixture", phrases: phrases, timingVersion: LocalAnalysis.timingVersion))
        }
        await model.libraryAlignmentJob?.value
        XCTAssertEqual(model.libraryAlignmentReport?.saved, 1)
        XCTAssertEqual(model.libraryAlignmentReport?.failed, 0)
        let persisted = try XCTUnwrap(Library.load(from: model.storeURL).songs.first { $0.id == saved.id })
        XCTAssertTrue(FileManager.default.fileExists(atPath: persisted.audioURL.path))
        XCTAssertEqual(persisted.phrases[0].span, Span(0.6, 1.8))
        XCTAssertNotNil(persisted.calibrationReceipt)
    }

    @MainActor
    func testNormalSwitchRefreshesRecencyBeforeNextStartupEviction() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let current = try directSong(in: root)
        let visited = try decodedSong("visited", in: root, cache: cache, modified: Date(timeIntervalSince1970: 10))
        let unused = try decodedSong("unused", in: root, cache: cache, modified: Date(timeIntervalSince1970: 20))
        try saveLibrary([current, visited, unused], current: current.id, in: root)
        let restore = try configureNCMHelper(in: root)
        defer { restore() }

        let model = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: .max)
        model.switchSong(visited.id)
        XCTAssertTrue(model.playable)
        let updated = try XCTUnwrap(visited.audioURL.deletingLastPathComponent()
            .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        XCTAssertGreaterThan(updated, Date(timeIntervalSince1970: 20))
        model.switchSong(current.id)
        model.audio.unload()

        let bytes = try XCTUnwrap(visited.audioURL.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        let reopened = PracticeModel(profile: root, preferences: temporaryPreferences(), decodedCacheLimitBytes: Int64(bytes))
        defer { reopened.audio.unload() }
        XCTAssertTrue(FileManager.default.fileExists(atPath: visited.audioURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unused.audioURL.path))
    }

    // MARK: - Fixture

    private func writeAudio(to url: URL) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = buffer.frameCapacity
        try XCTUnwrap(buffer.floatChannelData)[0].initialize(repeating: 0, count: Int(buffer.frameLength))
        let settings: [String: Any] = url.pathExtension == "flac"
            ? [AVFormatIDKey: kAudioFormatFLAC, AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVEncoderBitDepthHintKey: 16]
            : format.settings
        try AVAudioFile(forWriting: url, settings: settings).write(from: buffer)
    }

    private func decodedSong(_ name: String, in root: URL, cache: URL, modified: Date = .distantPast) throws -> Song {
        let source = root.appending(path: "\(name).ncm")
        try Data("synthetic source \(name)".utf8).write(to: source)
        let id = try AudioFeatures.fingerprint(source)
        let directory = cache.appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let audio = directory.appending(path: "audio.flac")
        try writeAudio(to: audio)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: directory.path)
        var song = Song(id: id, audioURL: audio, duration: 3)
        song.sourceAudioURL = source
        let lyrics = try LyricImport.parse(Data("[00:00.50]First line\n[00:02.00]Second line".utf8), filename: "\(name).lrc")
        song.lyrics = lyrics
        song.phrases = LyricImport.phrases(from: lyrics, duration: song.duration)
        return song
    }

    private func directSong(in root: URL) throws -> Song {
        let url = root.appending(path: "direct.wav")
        try writeAudio(to: url)
        return Song(id: try AudioFeatures.fingerprint(url), audioURL: url, duration: 3)
    }

    private func saveLibrary(_ songs: [Song], current: String, in root: URL) throws {
        var library = Library()
        library.songs = songs
        library.current = current
        try library.save(to: root.appending(path: "Library.json"))
    }

    /// A hermetic decoder double returns a synthetic FLAC, without any real NCM material.
    private func configureNCMHelper(in root: URL) throws -> () -> Void {
        let fixture = root.appending(path: "fixture.flac")
        try writeAudio(to: fixture)
        let helper = root.appending(path: "fixture-ncmdump")
        try """
        #!/bin/bash
        set -e
        /bin/cp "$(dirname "$0")/fixture.flac" "$3/audio.flac"
        """.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        return setHelper(helper.path)
    }

    private func setHelper(_ path: String) -> () -> Void {
        let key = "SINGYOURWAYUP_NCMDUMP"
        let previous = ProcessInfo.processInfo.environment[key]
        setenv(key, path, 1)
        return {
            if let previous { setenv(key, previous, 1) }
            else { unsetenv(key) }
        }
    }

    private func temporaryPreferences() -> UserDefaults {
        UserDefaults(suiteName: "SingYourWayUpCacheTests-\(UUID().uuidString)")!
    }

    private func makeCache() throws -> (root: URL, cache: URL) {
        let root = URL.temporaryDirectory.appending(path: "SingYourWayUp-Cache-\(UUID())", directoryHint: .isDirectory)
        let cache = root.appending(path: "DecodedAudio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        return (root, cache)
    }

    private func withCache(_ run: (URL) throws -> Void) throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        try run(cache)
    }

    @discardableResult
    private func entry(_ cache: URL, _ name: String, bytes: Int, modified: Date) throws -> URL {
        let directory = cache.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: bytes).write(to: directory.appending(path: "audio.flac"))
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: directory.path)
        return directory
    }
}
