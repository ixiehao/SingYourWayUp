import Foundation
import XCTest
@testable import SingYourWayUpCore

final class ApplicationIdentityTests: XCTestCase {
    func testCurrentEnvironmentWinsAndLegacySettingsRemainReadable() {
        let legacy = "PHRASESING_"
        let values = ApplicationIdentity.normalizedEnvironment([
            legacy + "DATA_DIR": "/legacy", legacy + "MODEL": "/model",
            "SINGYOURWAYUP_DATA_DIR": "/current", "SINGYOURWAYUP_MODEL": "", "HOME": "/home"
        ])
        XCTAssertEqual(values["SINGYOURWAYUP_DATA_DIR"], "/current")
        XCTAssertEqual(values["SINGYOURWAYUP_MODEL"], "")
        XCTAssertEqual(values["HOME"], "/home")
        XCTAssertNil(values[legacy + "DATA_DIR"])
        XCTAssertEqual(ApplicationIdentity.normalizedEnvironment([legacy + "WHISPER": "/helper"])["SINGYOURWAYUP_WHISPER"], "/helper")
    }

    func testExistingLibraryWinsOverAnEmptyNewDirectoryWithoutMovingData() throws {
        let root = URL.temporaryDirectory.appending(path: "SingYourWayUp-Identity-\(UUID())")
        let old = root.appending(path: ApplicationIdentity.legacyProfileDirectory, directoryHint: .isDirectory)
        let current = root.appending(path: ApplicationIdentity.name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: current, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data("existing library".utf8)
        try bytes.write(to: old.appending(path: "Library.json"))
        XCTAssertEqual(ApplicationIdentity.profile(applicationSupport: root, environment: [:]), old)
        XCTAssertEqual(try Data(contentsOf: old.appending(path: "Library.json")), bytes)
        try bytes.write(to: current.appending(path: "Library.json"))
        XCTAssertEqual(ApplicationIdentity.profile(applicationSupport: root, environment: [:]), current)
        XCTAssertEqual(ApplicationIdentity.profile(applicationSupport: root, environment: ["PHRASESING_DATA_DIR": "/isolated"]), URL(fileURLWithPath: "/isolated", isDirectory: true))
    }

    func testFreshInstallUsesCurrentDirectory() {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        XCTAssertEqual(ApplicationIdentity.profile(applicationSupport: root, environment: [:]), root.appending(path: "SingYourWayUp", directoryHint: .isDirectory))
    }

    func testLegacyLyricSignatureStillChecksRecordingAndIntegrity() throws {
        var song = Song(id: "recording", audioURL: URL(fileURLWithPath: "/fixture/test.wav"), duration: 4)
        song.phrases = [Phrase(sourceIDs: [], text: "test line", span: Span(1, 3), source: .manual)]
        let current = CalibratedLRC.data(for: song)
        let text = String(decoding: current, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("[singyourwayup:1:"))
        let legacy = Data(text.replacingOccurrences(of: "[singyourwayup:1:", with: ApplicationIdentity.legacyCalibrationMarker).utf8)
        for bytes in [current, legacy, Data([0xef, 0xbb, 0xbf]) + legacy] {
            XCTAssertEqual(CalibratedLRC.recordingMatches(bytes, songID: song.id), true)
            XCTAssertEqual(CalibratedLRC.recordingMatches(bytes, songID: "other"), false)
            XCTAssertTrue(try LyricImport.parse(bytes, filename: "test.lrc").isCalibratedLRC)
            XCTAssertNil(CalibratedLRC.recordingMatches(bytes + Data("changed".utf8), songID: song.id))
        }
    }
}
