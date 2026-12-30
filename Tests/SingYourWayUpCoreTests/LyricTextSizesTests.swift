import XCTest
@testable import SingYourWayUp

final class LyricTextSizesTests: XCTestCase {
    func testIndividualSizesRoundTripAndScaleTogether() throws {
        var sizes = LyricTextSizes()
        sizes[.ruby] = 140
        XCTAssertNil(sizes.commonScale)
        XCTAssertEqual(sizes.points(for: .lyrics), 17)
        XCTAssertEqual(sizes.points(for: .ruby), 14)
        // Type ladder from the v2 lyric card: lyric 17 → ruby 10 → romanization
        // 13 → translation 12 at 100 %.
        XCTAssertEqual(sizes.points(for: .romanization), 13)
        XCTAssertEqual(sizes.points(for: .translation), 12)
        XCTAssertEqual(LyricTextSizes(rawValue: sizes.rawValue), sizes)

        sizes.adjust(by: 10)
        XCTAssertEqual(sizes.rawValue, "110,150,110,110")
        sizes.adjust(by: -10)
        XCTAssertEqual(sizes.rawValue, "100,140,100,100")
    }

    func testBoundsAndInvalidSavedSizes() throws {
        var sizes = try XCTUnwrap(LyricTextSizes(rawValue: "180,180,180,180"))
        XCTAssertFalse(sizes.canAdjust(by: 10))
        sizes.adjust(by: 10)
        XCTAssertEqual(sizes.commonScale, 180)
        sizes[.translation] = 50
        XCTAssertEqual(sizes[.translation], 80)
        XCTAssertTrue(sizes.canAdjust(by: 10))
        XCTAssertNil(LyricTextSizes(rawValue: "100,100,x,100,100"))
        XCTAssertNil(LyricTextSizes(rawValue: "100,100,100,90,100"))
        XCTAssertNil(LyricTextSizes(rawValue: "100,100,210,100"))
    }
}
