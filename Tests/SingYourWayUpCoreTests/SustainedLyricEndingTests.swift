import SingYourWayUpCore
import XCTest

final class SustainedLyricEndingTests: XCTestCase {
    private let lyric = "我仍盼望清晨的海风"
    private let current = Span(10, 13)

    private var slowRecording: [SpeechAnchor] {
        [SpeechAnchor("我仍盼望", Span(10.15, 12.85), probability: 0.83),
         SpeechAnchor("清晨的", Span(13.10, 14.30), probability: 0.87),
         SpeechAnchor("海", Span(14.30, 17.52), probability: 0.96),
         SpeechAnchor("风", Span(17.52, 18.22), probability: 0.71)]
    }

    func testRecoversLateFinalWordAfterAnExtendedNote() throws {
        let edge = try XCTUnwrap(LyricAligner.matchedEnding(lyric, anchors: slowRecording, current: current, before: 20))
        XCTAssertEqual(edge, 18.22, accuracy: 0.001)

        let shortened = try XCTUnwrap(LyricAligner.matchedEnding(lyric, anchors: slowRecording,
            current: current, before: 20, vocalActivity: [Span(17.44, 18.02), Span(19, 19.6)]))
        XCTAssertEqual(shortened, 18.02, accuracy: 0.001)

        let held = try XCTUnwrap(LyricAligner.matchedEnding(lyric, anchors: slowRecording,
            current: current, before: 20, vocalActivity: [Span(17.44, 18.85)]))
        XCTAssertEqual(held, 18.85, accuracy: 0.001)
    }

    func testRecoversARepeatedSungInterjectionAfterAShortPause() throws {
        let recording = [SpeechAnchor("落下的星", Span(1.05, 2.9), probability: 0.9),
                         SpeechAnchor("光", Span(2.9, 3.9), probability: 0.61),
                         SpeechAnchor("啊", Span(4.9, 5.2), probability: 0.47),
                         SpeechAnchor("呀", Span(5.2, 5.6), probability: 0.68),
                         SpeechAnchor("呀", Span(5.6, 6.2), probability: 0.72)]
        let end = try XCTUnwrap(LyricAligner.matchedEnding("落下的星光啊呀", anchors: recording,
            current: Span(1, 3.3), before: 6.1))
        XCTAssertEqual(end, 6.1, accuracy: 0.001)
    }

    func testRejectsATailFromTheNextLineOrAChorusRepeat() {
        let next = SpeechAnchor("照亮了", Span(16.8, 17.45), probability: 0.95)
        let borrowed = Array(slowRecording.dropLast()) + [next, slowRecording[3]]
        XCTAssertNil(LyricAligner.matchedEnding(lyric, anchors: borrowed, current: current, before: 18.0,
                                                 followingText: "照亮了我的家"))
        let repeatChorus = slowRecording.map { anchor in
            SpeechAnchor(anchor.text, Span(anchor.span.start + 9, anchor.span.end + 9), probability: anchor.probability)
        }
        XCTAssertNil(LyricAligner.matchedEnding(lyric, anchors: slowRecording + repeatChorus,
                                                 current: current, before: 29))
        let incomplete = Array(slowRecording.prefix(1)) + repeatChorus
        XCTAssertNil(LyricAligner.matchedEnding(lyric, anchors: incomplete, current: current, before: 29))
    }

    func testAllowsOneRecognitionErrorInTheBodyButRejectsAnUnrelatedMiddle() {
        var recording = slowRecording
        recording[0].text = "我仍盼见"
        XCTAssertNotNil(LyricAligner.matchedEnding(lyric, anchors: recording, current: current, before: 20))
        recording[0].text = "我仍盼见它"
        XCTAssertNil(LyricAligner.matchedEnding(lyric, anchors: recording, current: current, before: 20))
    }

    func testRecognizedNextLineOnsetWinsOverACompatibleEnding() {
        let recording = [SpeechAnchor("旧梦散开", Span(1.10, 2.50)),
                         SpeechAnchor("我轻", Span(2.60, 3.75)),
                         SpeechAnchor("轻走", Span(4.40, 5.30))]
        let shortened = Span(1, 3.60)
        XCTAssertNotNil(LyricAligner.matchedEnding("旧梦散开我轻轻走", anchors: recording,
                                                    current: shortened, before: 5.80))
        XCTAssertNil(LyricAligner.matchedEnding("旧梦散开我轻轻走", anchors: recording,
                                                 current: shortened, before: 5.80, followingText: "轻走过山坡"))
    }
}
