import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class VocalModelDownloadTests: XCTestCase {
    func testFailedDownloadPreservesExistingModel() async throws {
        let fm = FileManager.default
        let profile = fm.temporaryDirectory.appending(path: "vocal-failure-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: profile) }
        let existing = profile.appending(path: "Dependencies/1/\(VocalModelDownload.installedName)")
        try fm.createDirectory(at: existing, withIntermediateDirectories: true)
        let sentinel = existing.appending(path: "existing")
        try Data("original".utf8).write(to: sentinel)
        do {
            try await VocalModelDownload.install(in: profile, hosts: []) { _, _ in }
            XCTFail("Missing sources must fail")
        } catch { }
        XCTAssertEqual(try Data(contentsOf: sentinel), Data("original".utf8))
        let parent = profile.appending(path: "Dependencies/1")
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: parent.path).contains { $0.hasPrefix(".vocal-incoming-") })
    }

    func testIntactRejectsSameSizeDamage() throws {
        let fm = FileManager.default
        let profile = fm.temporaryDirectory.appending(path: "vocal-intact-test-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: profile) }
        let model = DependencyPaths.installed(in: profile).appending(path: VocalModelDownload.installedName)
        let zeros = Data(count: 65_536)
        for part in VocalModelDownload.parts {
            let file = model.appending(path: part.path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            fm.createFile(atPath: file.path, contents: nil)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            var remaining = part.size
            while remaining > 0 {
                try handle.write(contentsOf: zeros.prefix(min(remaining, zeros.count)))
                remaining -= min(remaining, zeros.count)
            }
        }
        // The layout check only compares file sizes, so a same-size damaged copy
        // still looks installed; readiness and the digest check must reject it so
        // Core ML never parses it and aborts the process.
        VocalModelDownload.forgetVerification()
        XCTAssertNotNil(VocalModelDownload.installedModel(in: profile))
        XCTAssertFalse(VocalModelDownload.isIntact(model))
        XCTAssertNil(VocalModelDownload.verifiedModel(in: profile))
    }

    func testIntactRequiresEveryPart() throws {
        let fm = FileManager.default
        let profile = fm.temporaryDirectory.appending(path: "vocal-intact-missing-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: profile) }
        let model = DependencyPaths.installed(in: profile).appending(path: VocalModelDownload.installedName)
        try fm.createDirectory(at: model, withIntermediateDirectories: true)
        XCTAssertFalse(VocalModelDownload.isIntact(model))
        XCTAssertNil(VocalModelDownload.installedModel(in: profile))
    }

    func testIntactAcceptsInstalledPinnedModel() throws {
        guard ProcessInfo.processInfo.environment["SINGYOURWAYUP_TEST_INSTALLED_VOCAL_MODEL"] == "1" else {
            throw XCTSkip("Set SINGYOURWAYUP_TEST_INSTALLED_VOCAL_MODEL=1 to verify the model installed in the real profile")
        }
        guard let model = VocalModelDownload.installedModel(in: DependencyPaths.profile) else {
            throw XCTSkip("No installed vocal model at \(DependencyPaths.profile.path)")
        }
        XCTAssertTrue(VocalModelDownload.isIntact(model))
    }

    func testDownloadsAndLoadsPinnedModel() async throws {
        guard ProcessInfo.processInfo.environment["SINGYOURWAYUP_TEST_VOCAL_DOWNLOAD"] == "1" else {
            throw XCTSkip("Network integration test downloads about 39 MB")
        }
        let profile = FileManager.default.temporaryDirectory.appending(path: "vocal-download-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: profile) }
        try await VocalModelDownload.install(in: profile) { message, fraction in
            if fraction == 1 { print("Vocal install: \(message)") }
        }
        XCTAssertNotNil(VocalModelDownload.installedModel(in: profile))
        XCTAssertNotNil(VocalModelDownload.verifiedModel(in: profile))
    }
}
