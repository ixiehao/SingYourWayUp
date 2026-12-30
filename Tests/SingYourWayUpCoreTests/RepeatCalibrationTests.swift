import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class RepeatCalibrationTests: XCTestCase {
    private func material() -> (levels: [Float], detail: [Float], rows: [Phrase], imported: [Phrase]) {
        var levels = Array(repeating: Float(0.001), count: 3_600)
        var detail = levels
        for i in 100..<550 {
            let envelope = 0.09 + sin(Double(i) * 0.057) * 0.045 + sin(Double(i * i) * 0.00133) * 0.035
            levels[i] = Float(max(0.002, envelope))
            detail[i] = Float(0.011 + 0.009 * cos(Double(i * i) * 0.00072))
            levels[i + 1600] = levels[i]
            detail[i + 1600] = detail[i]
        }
        let a = "How the morning lanterns glow"
        let b = "While the river carries on"
        let rows = [
            Phrase(sourceIDs: [], text: a, span: Span(1, 3.05), source: .aligned),
            Phrase(sourceIDs: [], text: b, span: Span(3.1, 5.5), source: .aligned),
            Phrase(sourceIDs: [], text: a, span: nil, source: .uncertain),
            Phrase(sourceIDs: [], text: b, span: nil, source: .uncertain),
        ]
        var imported = rows
        imported[2].span = Span(17.6, 18.7)
        imported[3].span = Span(19.35, 20.60)
        return (levels, detail, rows, imported)
    }

    func testRecoversMissingRepeatedLyricsFromBothVocalFeatures() throws {
        let m = material()
        let voice = VocalEdges(levels: m.levels, detail: m.detail)
        let result = try voice.recoverRepeatedPassages(m.rows, imported: m.imported, locked: [])
        let first = try XCTUnwrap(result[2].span)
        let second = try XCTUnwrap(result[3].span)
        XCTAssertEqual(first.start, 17, accuracy: 0.02)
        XCTAssertEqual(first.end, 19.05, accuracy: 0.02)
        XCTAssertEqual(second.start, 19.1, accuracy: 0.02)
        XCTAssertEqual(second.end, 21.5, accuracy: 0.02)
        XCTAssertEqual(result[2].source, .uncertain)
        XCTAssertEqual(result[2].issue, VocalEdges.repeatedPassageIssue)
        XCTAssertEqual(Array(result.prefix(2)), Array(m.rows.prefix(2)))
    }

    func testRejectsAmbiguousOrUncorroboratedMatches() throws {
        let m = material()
        let oneBand = VocalEdges(levels: m.levels, detail: Array(repeating: 0, count: m.detail.count))
        XCTAssertEqual(try oneBand.recoverRepeatedPassages(m.rows, imported: m.imported, locked: []), m.rows)
        var labels = m.rows
        labels[3].text = "While the city turns to grey"
        let voice = VocalEdges(levels: m.levels, detail: m.detail)
        XCTAssertEqual(try voice.recoverRepeatedPassages(labels, imported: m.imported, locked: []), labels)

        var competing = m
        for i in 100..<550 {
            competing.levels[i + 2050] = m.levels[i]
            competing.detail[i + 2050] = m.detail[i]
        }
        competing.imported[2].span = Span(19.25, 20.4)
        competing.imported[3].span = Span(21.35, 22.4)
        let ambiguous = VocalEdges(levels: competing.levels, detail: competing.detail)
        XCTAssertEqual(try ambiguous.recoverRepeatedPassages(m.rows, imported: competing.imported, locked: []), m.rows)
    }

    func testDoesNotReplaceManualOrCollideWithALaterConfirmedLine() throws {
        let m = material()
        let voice = VocalEdges(levels: m.levels, detail: m.detail)
        var rows = m.rows
        rows[3].source = .manual
        rows[3].span = Span(18.7, 21.3)
        XCTAssertEqual(try voice.recoverRepeatedPassages(rows, imported: m.imported, locked: [rows[3].id]), rows)
    }

    func testMovesAWeakStartOnlyWhenTheEarlierMatchAndImportedHintAgree() throws {
        let m = material()
        var rows = m.rows
        rows[2].span = Span(17.68, 19.05)
        rows[2].confidence = 0.48
        let voice = VocalEdges(levels: m.levels, detail: m.detail)
        let repaired = try voice.recoverRepeatedPassages(rows, imported: m.imported, locked: [])
        XCTAssertEqual(try XCTUnwrap(repaired[2].span).start, 17, accuracy: 0.02)
        XCTAssertEqual(repaired[2].source, .uncertain)

        rows[2].source = .aligned
        let protected = try voice.recoverRepeatedPassages(rows, imported: m.imported, locked: [])
        XCTAssertEqual(protected[2], rows[2])
    }
}
