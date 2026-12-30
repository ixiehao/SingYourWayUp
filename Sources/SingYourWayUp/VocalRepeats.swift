import Foundation
import SingYourWayUpCore

extension VocalEdges {
    static let repeatedPassageIssue = "待校准 · 已按相同唱段恢复"

    /// Reuse the timing of an earlier rendition only when two distinct consecutive
    /// lyric lines and both isolated vocal envelopes recur at one unambiguous lag.
    func recoverRepeatedPassages(_ rows: [Phrase], imported: [Phrase], locked: Set<UUID>) throws -> [Phrase] {
        guard rows.count == imported.count, rows.count >= 4, levels.count == detail.count else { return rows }
        let words = rows.map { LyricAligner.tokens(JapaneseReading.writtenForm($0.text)) }
        var previous: [[[String]]: [Int]] = [:]
        var result = rows
        var levelsByBand: [[Double]]?
        var comparisons = 0

        for index in rows.indices.dropLast() {
            try Task.checkCancellation()
            let lines = [words[index], words[index + 1]]
            guard lines[0].count >= 4, lines[1].count >= 4, lines[0] != lines[1] else { continue }
            defer { previous[lines, default: []].append(index) }
            let weak = [index, index + 1].filter {
                let row = result[$0]
                return row.source == .uncertain && !locked.contains(row.id) &&
                    (row.span == nil || (row.confidence ?? 0) < 0.56) &&
                    row.issue != Self.repeatedPassageIssue &&
                    row.issue != LocalAnalysis.recoveredEndingIssue &&
                    row.issue != TimedLyricCalibration.recoveredOpeningIssue
            }
            guard !weak.isEmpty, let hints = previous[lines] else { continue }
            for earlier in hints.reversed().prefix(3) where earlier + 1 < index {
                guard comparisons < 20,
                      let first = rows[earlier].span, let second = rows[earlier + 1].span,
                      first.duration >= 1.20, second.duration >= 1.20, second.end - first.start <= 25,
                      (-0.01...1.5).contains(second.start - first.end),
                      hasRepeatReference(rows[earlier]), hasRepeatReference(rows[earlier + 1]),
                      let a = imported[earlier].span, let b = imported[earlier + 1].span,
                      let c = imported[index].span, let d = imported[index + 1].span,
                      abs(first.start - a.start) <= 3.5, abs(second.start - b.start) <= 3.5,
                      abs((c.start - a.start) - (d.start - b.start)) <= 2.2,
                      c.start > second.end + 2 else { continue }
                comparisons += 1
                if levelsByBand == nil {
                    levelsByBand = [levels.map { log1p(60 * Double($0)) }, detail.map { log1p(400 * Double($0)) }]
                }
                guard let levelsByBand,
                      let shift = try repeatLag(first, second, expected: (c.start - a.start + d.start - b.start) / 2,
                                                bands: levelsByBand) else { continue }
                let candidate = [Span(first.start + shift, first.end + shift), Span(second.start + shift, second.end + shift)]
                guard abs(candidate[0].start - c.start) <= 3.5, abs(candidate[1].start - d.start) <= 3.5 else { continue }
                let targets = weak.filter { row in
                    let current = result[row]
                    guard let old = current.span, (current.confidence ?? 0) >= 0.28 else { return true }
                    // Keep a plausible existing span unless a reliable earlier boundary and
                    // the imported onset both agree with the shifted vocal template.
                    let offset = row - index
                    let reference = rows[earlier + offset]
                    let proposed = candidate[offset]
                    let importedStart = offset == 0 ? c.start : d.start
                    return (reference.source == .aligned || reference.source == .manual) &&
                        abs(proposed.start - importedStart) <= 0.65 &&
                        abs(proposed.start - old.start) >= 0.32
                }
                guard !targets.isEmpty else { continue }
                // Check the whole replacement together so two newly recovered lines can meet at one boundary.
                var fitted: [Int: Span] = [:]
                for row in targets {
                    let proposed = candidate[row - index]
                    let before = result.indices[..<row].last { result[$0].span != nil || targets.contains($0) }
                    let after = result.indices[(row + 1)...].first { result[$0].span != nil || targets.contains($0) }
                    let lower = before.flatMap {
                        targets.contains($0) ? candidate[$0 - index].end : result[$0].span?.end
                    } ?? 0
                    let upper = after.flatMap {
                        targets.contains($0) ? candidate[$0 - index].start : result[$0].span?.start
                    } ?? Double(levels.count) * step
                    let span = Span(max(lower, proposed.start), min(upper, proposed.end))
                    guard span.start - proposed.start <= 0.12, proposed.end - span.end <= 0.12,
                          span.duration >= 1.0 else { break }
                    fitted[row] = span
                }
                guard fitted.count == targets.count else { continue }
                for row in targets {
                    result[row].span = fitted[row]
                    result[row].issue = Self.repeatedPassageIssue
                }
                break
            }
        }
        return result
    }

    private func hasRepeatReference(_ row: Phrase) -> Bool {
        if row.source == .manual || row.source == .aligned { return true }
        return row.source == .uncertain && (row.confidence ?? 0) >= 0.35 &&
            row.issue != TimedLyricCalibration.retainedTimingIssue &&
            row.issue != TimedLyricCalibration.restoredOrderIssue &&
            row.issue != "待校准 · 按相邻句估算"
    }

    private func repeatLag(_ first: Span, _ second: Span, expected: Double, bands: [[Double]]) throws -> Double? {
        // Twenty millisecond steps are finer than the displayed lyric timing and keep this pass bounded.
        let sampleRanges = [first, second].map {
            Array(stride(from: max(0, Int(($0.start / step).rounded())),
                         to: min(levels.count, Int(($0.end / step).rounded())), by: 2))
        }
        guard let firstSample = sampleRanges.first?.first, let lastSample = sampleRanges.last?.last else { return nil }
        let middle = Int((expected / step).rounded())
        let low = max(-firstSample, middle - 240)
        let high = min(levels.count - 1 - lastSample, middle + 240)
        guard low <= high else { return nil }
        var scores: [(lag: Int, score: Double)] = []
        for lag in stride(from: low, through: high, by: 2) {
            try Task.checkCancellation()
            var scoresByLine: [Double] = []
            for samples in sampleRanges {
                let correlations = bands.map { band -> Double in
                    var x = 0.0, y = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
                    for i in samples {
                        let a = band[i], b = band[i + lag]
                        x += a; y += b; xx += a * a; yy += b * b; xy += a * b
                    }
                    let count = Double(samples.count)
                    let vx = xx - x * x / count, vy = yy - y * y / count
                    guard vx > 0.025 * count, vy > 0.025 * count else { return 0 }
                    return (xy - x * y / count) / sqrt(vx * vy)
                }
                guard correlations.allSatisfy({ $0 >= 0.60 }) else { break }
                scoresByLine.append((correlations[0] + correlations[1]) / 2)
            }
            guard scoresByLine.count == 2 else { continue }
            scores.append((lag, min(scoresByLine[0], scoresByLine[1])))
        }
        guard let best = scores.max(by: { $0.score < $1.score }), best.score >= 0.75,
              !scores.contains(where: { abs($0.lag - best.lag) >= 28 && $0.score >= best.score - 0.10 })
        else { return nil }
        return Double(best.lag) * step
    }
}
