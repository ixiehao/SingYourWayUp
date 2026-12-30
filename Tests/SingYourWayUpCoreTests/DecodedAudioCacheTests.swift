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
        let folder = cache.deletingLastPathComponent()
        let source = folder.appending(path: "source.ncm")
        try Data("original".utf8).write(to: source)

        let current = try entry(cache, "current", bytes: 100, modified: Date(timeIntervalSince1970: 10))
        let missingSource = try entry(cache, "missing-source", bytes: 100, modified: Date(timeIntervalSince1970: 10))
        let unsourced = try entry(cache, "unsourced", bytes: 100, modified: Date(timeIntervalSince1970: 10))
        let recoverableOld = try entry(cache, "recoverable-old", bytes: 100, modified: Date(timeIntervalSince1970: 20))
        let recoverableNew = try entry(cache, "recoverable-new", bytes: 100, modified: Date(timeIntervalSince1970: 30))
        let orphan = try entry(cache, "orphan", bytes: 100, modified: Date(timeIntervalSince1970: 40))

        func song(_ id: String, source: URL?) -> Song {
            var song = Song(id: id, audioURL: cache.appending(path: id).appending(path: "audio.flac"), duration: 1)
            song.sourceAudioURL = source
            return song
        }
        var library = Library()
        library.songs = [
            song("current", source: nil),
            song("missing-source", source: folder.appending(path: "gone.ncm")),
            song("unsourced", source: nil),
            song("recoverable-old", source: source),
            song("recoverable-new", source: source),
        ]
        library.current = "current"
        try library.save(to: folder.appending(path: "Library.json"))

        let model = PracticeModel(profile: folder, preferences: temporaryPreferences(), decodedCacheLimitBytes: 250)
        defer { model.audio.unload() }

        XCTAssertEqual(model.library.songs.count, 5)
        XCTAssertEqual(model.library.current, "current")
        for kept in [current, missingSource, unsourced] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path), "\(kept.lastPathComponent) must be kept")
        }
        for evicted in [recoverableOld, recoverableNew, orphan] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: evicted.path), "\(evicted.lastPathComponent) should be evicted")
        }
        XCTAssertEqual(try Library.load(from: folder.appending(path: "Library.json")).songs.count, 5)
    }

    @MainActor
    func testStartupEvictionDoesNotRunWhenLibraryNeedsRecovery() throws {
        let (root, cache) = try makeCache()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = cache.deletingLastPathComponent()
        try Data("{not valid json".utf8).write(to: folder.appending(path: "Library.json"))
        let orphan = try entry(cache, "orphan", bytes: 100, modified: Date(timeIntervalSince1970: 10))

        let model = PracticeModel(profile: folder, preferences: temporaryPreferences(), decodedCacheLimitBytes: 1)
        defer { model.audio.unload() }

        XCTAssertTrue(FileManager.default.fileExists(atPath: orphan.path),
                      "a damaged library must not turn its cached songs into orphans")
    }

    // MARK: - Fixture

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
