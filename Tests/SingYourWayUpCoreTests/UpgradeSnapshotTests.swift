import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class UpgradeSnapshotTests: XCTestCase {
    @MainActor
    func testExistingLibrarySurvivesStartupInAnIsolatedProfile() throws {
        guard let path = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_UPGRADE_LIBRARY"] else {
            throw XCTSkip("Set SINGYOURWAYUP_QA_UPGRADE_LIBRARY to a library snapshot.")
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "SingYourWayUp-Upgrade-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var original = try Library.load(from: URL(fileURLWithPath: path))
        XCTAssertFalse(original.songs.isEmpty)
        // Avoid accessing the user's audio and adjacent lyric files during the isolated check.
        original.current = nil
        let store = root.appending(path: "Library.json")
        try original.save(to: store)
        let suite = "SingYourWayUp-Upgrade-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences: [String: Any]?
        if let path = ProcessInfo.processInfo.environment["SINGYOURWAYUP_QA_UPGRADE_PREFERENCES"] {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            preferences = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
            defaults.setPersistentDomain(try XCTUnwrap(preferences), forName: suite)
        } else {
            preferences = nil
        }
        let model = PracticeModel(profile: root, preferences: defaults)
        XCTAssertFalse(model.saveProtected)
        let restored = try Library.load(from: store)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(restored), try encoder.encode(original))
        if let preferences {
            XCTAssertEqual(defaults.persistentDomain(forName: suite) as NSDictionary?, preferences as NSDictionary)
        }
        print("Isolated upgrade retained \(restored.songs.count) songs and their stored data")
    }

    func testRecoveringLibraryBacksUpDamagedJSONAndKeepsValidEntries() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "SingYourWayUp-Recovery-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let store = root.appending(path: "Library.json")
        var original = Library()
        original.songs = [
            Song(id: "keep", audioURL: URL(fileURLWithPath: "/tmp/keep.flac"), duration: 12.5),
            Song(id: "broken", audioURL: URL(fileURLWithPath: "/tmp/broken.mp3"), duration: 3),
        ]
        original.current = "keep"
        original.practiceLog = ["2026-12-30": 42]
        let encoded = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var songs = try XCTUnwrap(object["songs"] as? [[String: Any]])
        var broken = songs[1]
        broken.removeValue(forKey: "audioURL")
        songs[1] = broken
        songs.append(["id": "not-a-song"])
        object["songs"] = songs
        object["current"] = "broken"
        object["practiceLog"] = [
            "2026-12-30": 42,
            "2026-12-31": -5,
            "2027-01-01": 1.5,
            "2027-01-02": true,
            "2027-01-03": "10",
        ]
        let damaged = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try damaged.write(to: store)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let result = Library.loadRecovering(from: store, now: now)
        XCTAssertNotNil(result.error)
        let backup = try XCTUnwrap(result.backupURL)
        XCTAssertTrue(backup.lastPathComponent.hasPrefix("Library.corrupt-"))
        XCTAssertEqual(try Data(contentsOf: backup), damaged)
        XCTAssertEqual(result.library.songs.map(\.id), ["keep"])
        XCTAssertEqual(result.library.songs[0].duration, 12.5)
        XCTAssertNil(result.library.current, "current pointing at a skipped song must be cleared")
        XCTAssertEqual(result.library.practiceLog, ["2026-12-30": 42])
        XCTAssertEqual(result.skippedSongs, 2)

        // A second recovery at the same instant keeps both backups.
        let second = Library.loadRecovering(from: store, now: now)
        let secondBackup = try XCTUnwrap(second.backupURL)
        XCTAssertNotEqual(secondBackup, backup)
        XCTAssertTrue(secondBackup.lastPathComponent.contains("-2.json"))
        XCTAssertEqual(try Data(contentsOf: backup), damaged)
        XCTAssertEqual(try Data(contentsOf: secondBackup), damaged)
    }

    func testRecoveringValidLibraryDoesNotWriteABackup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "SingYourWayUp-Healthy-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let store = root.appending(path: "Library.json")
        var library = Library()
        library.songs = [Song(id: "solo", audioURL: URL(fileURLWithPath: "/tmp/solo.wav"), duration: 5)]
        library.current = "solo"
        try library.save(to: store)

        let result = Library.loadRecovering(from: store)
        XCTAssertNil(result.error)
        XCTAssertNil(result.backupURL)
        XCTAssertEqual(result.skippedSongs, 0)
        XCTAssertEqual(result.library.songs.map(\.id), ["solo"])
        XCTAssertEqual(result.library.current, "solo")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["Library.json"])
    }

    func testMissingRecoveringLibraryStartsEmpty() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SingYourWayUp-Missing-\(UUID())")
        let result = Library.loadRecovering(from: root.appending(path: "Library.json"))
        XCTAssertNil(result.error)
        XCTAssertNil(result.backupURL)
        XCTAssertTrue(result.library.songs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}
