import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class PitchFeedbackTests: XCTestCase {
    func testSparseReferenceDoesNotProduceAnAssessment() {
        let reference = (0..<2).map { index in
            PitchPoint(time: 0.04 + Double(index) * 0.05, frequency: 440, confidence: 0.99)
        }
        let measured = (0..<12).map { index in
            PitchPoint(time: Double(index) * 0.01, frequency: 420, confidence: 0.99)
        }
        XCTAssertNil(PitchFeedback.compare(reference: reference, measured: measured))
    }

    func testRecentSustainedComparisonRetainsPitchDirection() throws {
        let reference = (0..<12).map { index in
            PitchPoint(time: Double(index) * 0.05, frequency: 440, confidence: 0.99)
        }
        let measured = reference.map {
            PitchPoint(time: $0.time, frequency: 440 * pow(2, -0.5 / 12), confidence: 0.99)
        }
        let cents = try XCTUnwrap(PitchFeedback.compare(reference: reference, measured: measured))
        XCTAssertEqual(cents, -50, accuracy: 0.01)
    }
}
