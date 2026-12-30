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
}
