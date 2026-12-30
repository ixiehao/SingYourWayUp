import Foundation
import XCTest
@testable import SingYourWayUp

final class ApplicationUpdatesTests: XCTestCase {
    func testStableReleaseIsComparedNumericallyAndPointsToConfiguredRepository() {
        let latest = release("v0.1.10")
        XCTAssertEqual(
            ApplicationUpdates.result(for: latest, status: 200, repository: "example/SingYourWayUp", installed: "0.1.9"),
            .available("v0.1.10", URL(string: "https://github.com/example/SingYourWayUp/releases/tag/v0.1.10")!)
        )
        XCTAssertEqual(
            ApplicationUpdates.result(for: latest, status: 200, repository: "example/SingYourWayUp", installed: "0.1.10"),
            .current
        )
    }

    func testPreviewPackageAndUnavailableReleasesHaveHonestStatus() async {
        let preview = await ApplicationUpdates.check(repository: nil, installed: "0.1.26")
        XCTAssertEqual(preview, .localPreview)
        XCTAssertEqual(
            ApplicationUpdates.result(for: Data(), status: 404, repository: "example/SingYourWayUp", installed: "0.1.26"),
            .unpublished
        )
        XCTAssertEqual(
            ApplicationUpdates.result(for: release("v0.2.0", prerelease: true), status: 200,
                                      repository: "example/SingYourWayUp", installed: "0.1.26"),
            .unavailable
        )
        XCTAssertEqual(
            ApplicationUpdates.result(for: release("v0.2.0/../../other"), status: 200,
                                      repository: "example/SingYourWayUp", installed: "0.1.26"),
            .unavailable
        )
    }

    private func release(_ tag: String, prerelease: Bool = false) -> Data {
        Data(#"{"tag_name":"\#(tag)","draft":false,"prerelease":\#(prerelease)}"#.utf8)
    }
}
