import Foundation
import XCTest
import SingYourWayUpCore
@testable import SingYourWayUp

final class DependencyInstallTests: XCTestCase {
    func testLiveCoreDownloadAndInstall() async throws {
        guard ProcessInfo.processInfo.environment["SINGYOURWAYUP_TEST_NETWORK"] == "1" else {
            throw XCTSkip("Set SINGYOURWAYUP_TEST_NETWORK=1 to test the real download sources")
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "core-download-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try await CoreDependencyDownload.install(in: root) { _, _ in }
        XCTAssertTrue(Dependencies.ready("whisper-cli", in: root))
        XCTAssertTrue(Dependencies.ready("JMdict-readings.sqlite", in: root))
        XCTAssertNil(VocalModelDownload.installedModel(in: root))
    }
    func testInstallChecksFilesAndPreservesExistingVersionOnFailure() async throws {
        guard let fixture = ProcessInfo.processInfo.environment["SINGYOURWAYUP_DEPENDENCIES_FIXTURE"] else {
            throw XCTSkip("Requires a locally prepared dependency fixture")
        }
        let root = FileManager.default.temporaryDirectory.appending(path: "dependencies-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "source")
        let profile = root.appending(path: "profile")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: fixture), to: source)
        XCTAssertFalse(Dependencies.ready("whisper-cli", in: profile))
        try Dependencies.install(from: source, in: profile) { _, _ in }
        XCTAssertTrue(Dependencies.ready("whisper-cli", in: profile))
        XCTAssertTrue(Dependencies.ready("JMdict-readings.sqlite", in: profile))
        XCTAssertNil(VocalModelDownload.installedModel(in: profile))
        let installedHelper = DependencyPaths.installed(in: profile).appending(path: "core/whisper-cli")
        let originalHash = try AudioFeatures.fingerprint(installedHelper)
        try await CoreDependencyDownload.install(in: profile) { _, _ in }
        XCTAssertEqual(try AudioFeatures.fingerprint(installedHelper), originalHash)
        try Data("damaged".utf8).write(to: source.appending(path: "JMdict-readings.sqlite"))
        XCTAssertThrowsError(try Dependencies.install(from: source, in: profile) { _, _ in })
        XCTAssertTrue(Dependencies.ready("whisper-cli", in: profile))
        XCTAssertTrue(Dependencies.ready("JMdict-readings.sqlite", in: profile))
    }

}
