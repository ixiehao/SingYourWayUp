import Foundation
import XCTest
@testable import SingYourWayUp

final class BatchImportPlanTests: XCTestCase {
    func testSameFolderWinsAndSharedStemIsNotGuessed() {
        func url(_ path: String) -> URL { URL(fileURLWithPath: "/tmp/batch-test/" + path) }
        let live = url("live/Song.mp3")
        let studio = url("studio/Song.wav")
        let unique = url("live/Other.wav")
        let exact = url("studio/song.LRC")
        let ambiguous = url("translations/song.md")
        let crossFolder = url("translations/other.lrc")
        let plan = BatchImportPlan(tracks: [live, studio, unique], lyrics: [crossFolder, ambiguous, exact])

        XCTAssertNil(plan.items[0].lyrics)
        XCTAssertEqual(plan.items[1].lyrics, exact)
        XCTAssertEqual(plan.items[2].lyrics, crossFolder)
        XCTAssertEqual(plan.unmatchedLyrics, [ambiguous])
    }
}
