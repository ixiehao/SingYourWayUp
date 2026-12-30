import Foundation

public enum TimedLyricCalibration {
    public static let recoveredOpeningIssue = "待校准 · 已找回句首"
    public static let retainedTimingIssue = "待校准 · 保留现有时间"
    public static let restoredOrderIssue = "待校准 · 按原歌词顺序估算"
    public static let overlapIssue = "待校准 · 相邻句时间冲突"
    /// Automatic lines that the recording never confirmed: none was matched to
    /// audio, and at least half still fall back to the timestamps supplied with
    /// the lyric file. This usually means the audio and lyric are different
    /// versions, so callers can ask the user to check the pairing instead of
    /// tagging every line "kept current timing".
    public static func suggestsVersionMismatch(_ rows: [Phrase]) -> Bool {
        let automatic = rows.filter { $0.source != .manual }
        let retained = automatic.filter { $0.issue == retainedTimingIssue }.count
        guard retained >= 2, !automatic.contains(where: { $0.source == .aligned }) else { return false }
        return retained * 2 > automatic.count
    }
    /// Rebase only timing which is still provisional, using the imported first line as the reference.
    public static func anchoringFirst(_ rows: [Phrase], imported: [Phrase], onset: Double, duration: Double) -> [Phrase]? {
        guard let first = rows.first, onset.isFinite, onset >= 0, onset < duration else { return nil }
        let bySource = Dictionary(grouping: imported) { $0.sourceIDs.first }
        func original(_ row: Phrase) -> Span? {
            guard let id = row.sourceIDs.first, let matches = bySource[id], matches.count == 1 else { return nil }
            return matches[0].span
        }
        guard let reference = original(first) else { return nil }
        let delta = onset - reference.start
        let nextFixedStart = rows.dropFirst().first {
            ($0.source == .aligned || $0.source == .manual) && $0.span != nil
        }?.span?.start ?? duration
        let firstEnd = first.span.flatMap { abs($0.start - onset) < 0.8 ? $0.end : nil }
            ?? reference.end + delta
        let end = min(nextFixedStart, firstEnd, duration)
        guard end - onset >= 0.04 else { return nil }
        var result = rows
        result[0].span = Span(onset, end)
        result[0].source = .manual
        result[0].confidence = nil
        result[0].issue = nil
        var lower = end
        for index in rows.indices.dropFirst() {
            let row = rows[index]
            let provisional = row.source == .supplied || row.source == .estimated ||
                (row.source == .uncertain && ((row.confidence ?? 0) < 0.45 || row.issue == "待校准 · 按相邻句估算"))
            guard provisional, let old = original(row) else {
                lower = max(lower, row.span?.end ?? lower)
                continue
            }
            let nextFixed = rows.dropFirst(index + 1).first {
                ($0.source == .aligned || $0.source == .manual) && $0.span != nil
            }?.span?.start ?? duration
            let rebased = Span(max(lower, old.start + delta), min(nextFixed, old.end + delta)).bounded(by: duration)
            result[index].span = rebased
            result[index].source = .uncertain
            result[index].confidence = nil
            result[index].issue = rebased == nil ? "待校准 · 首句偏移后时间冲突" : "待校准 · 按首句估算"
            lower = rebased?.end ?? lower
        }
        return result
    }

    public static func combine(mix: [Phrase], vocal: [Phrase]) -> [Phrase] {
        guard mix.count == vocal.count,
              zip(mix, vocal).allSatisfy({ $0.0.id == $0.1.id }) else {
            return mix.map { row in
                guard row.source != .manual else { return row }
                var needsReview = row
                needsReview.source = .uncertain
                needsReview.issue = "待校准 · 音轨匹配结果不一致"
                return needsReview
            }
        }
        return zip(mix, vocal).map { original, isolated in
            if original.source == .aligned, isolated.source != .aligned { return original }
            if original.issue == recoveredOpeningIssue, isolated.source != .aligned,
               isolated.issue != recoveredOpeningIssue { return original }
            guard isolated.span != nil else { return original }
            guard original.source == .aligned, isolated.source == .aligned,
                  let a = original.span, let b = isolated.span else { return isolated }
            guard abs(a.start - b.start) > 0.95 || abs(a.end - b.end) > 1.1 else { return isolated }
            var needsReview = isolated
            needsReview.source = .uncertain
            needsReview.issue = "待校准 · 混音和人声的起止不同"
            return needsReview
        }
    }

    public static func separateCollapsedRepeats(_ rows: [Phrase], imported: [Phrase], duration: Double) -> [Phrase] {
        guard rows.count >= 2, !imported.isEmpty else { return rows }
        let original = Dictionary(grouping: imported) { $0.sourceIDs.first }
        var result = rows
        for index in rows.indices.dropFirst() {
            let previous = result[index - 1]
            let current = rows[index]
            guard current.source != .manual, current.text == previous.text,
                  let before = previous.span, let after = current.span,
                  let beforeID = previous.sourceIDs.first, let afterID = current.sourceIDs.first,
                  beforeID != afterID, let originalBefore = original[beforeID], originalBefore.count == 1,
                  let originalAfter = original[afterID], originalAfter.count == 1,
                  let first = originalBefore[0].span, let second = originalAfter[0].span else { continue }
            let spacing = second.start - first.start
            guard (0.5...12).contains(spacing), after.start - before.start < spacing * 0.45 else { continue }
            let next = rows.dropFirst(index + 1).first(where: { $0.text != current.text && $0.span != nil })
            let upper = next?.span?.start ?? duration
            let onset = before.start + spacing
            let end = min(upper, max(after.end, onset + min(first.duration, second.duration)))
            guard end >= onset + 0.24, before.end <= onset + 0.4 || previous.source != .manual else { continue }
            result[index].span = Span(onset, end)
            result[index].source = .uncertain
            result[index].issue = "待校准 · 重复歌词按原间隔分开"
        }
        return result
    }

    public static func restoreReversedTimedRows(_ rows: [Phrase], imported: [Phrase], duration: Double) -> [Phrase] {
        guard rows.count >= 2, !imported.isEmpty else { return rows }
        let bySource = Dictionary(grouping: imported) { $0.sourceIDs.first }
        let original: [Span?] = rows.map { row in
            guard let id = row.sourceIDs.first, let entries = bySource[id], entries.count == 1 else { return nil }
            return entries[0].span
        }
        var result = rows
        for index in rows.indices.dropFirst() {
            guard let before = result[index - 1].span, let after = result[index].span,
                  before.start > after.start + 0.25, let beforeOriginal = original[index - 1],
                  let afterOriginal = original[index], beforeOriginal.start < afterOriginal.start else { continue }
            let neighborhood = max(0, index - 5)...min(rows.count - 1, index + 4)
            let offsets = neighborhood.compactMap { candidate -> Double? in
                guard candidate != index - 1, candidate != index,
                      result[candidate].source == .aligned || result[candidate].source == .manual,
                      let old = original[candidate], let observed = result[candidate].span else { return nil }
                let delta = observed.start - old.start
                return abs(delta) <= 8 ? delta : nil
            }.sorted()
            let offset = offsets.isEmpty ? 0 : offsets[offsets.count / 2]
            let beforeError = abs(before.start - beforeOriginal.start - offset)
            let afterError = abs(after.start - afterOriginal.start - offset)
            guard abs(beforeError - afterError) > 0.65 else { continue }
            let target = beforeError > afterError ? index - 1 : index
            // A confident text match can still land at the wrong occurrence. Require corroboration before moving it.
            let spread = (offsets.last ?? offset) - (offsets.first ?? offset)
            let stableOffsets = offsets.count >= 2 && spread <= 1
            let farError = max(beforeError, afterError)
            let nearError = min(beforeError, afterError)
            let outlier = stableOffsets && ((farError >= 2.5 && nearError <= 0.8) ||
                                            (farError >= 8 && nearError <= 2.4))
            guard result[target].source == .uncertain || (result[target].source == .aligned && outlier),
                  let raw = original[target] else { continue }
            let lower = result[..<target].last(where: { $0.span != nil })?.span?.end ?? 0
            let upper = result.dropFirst(target + 1).first(where: { $0.span != nil })?.span?.start ?? duration
            let repaired = Span(max(lower, raw.start + offset), min(upper, raw.end + offset))
            guard let repaired = repaired.bounded(by: duration), repaired.duration >= 0.20 else { continue }
            result[target].span = repaired
            result[target].source = .uncertain
            result[target].confidence = nil
            result[target].issue = restoredOrderIssue
        }
        return result
    }

    public static func clipAutomaticOverlaps(_ rows: [Phrase]) -> [Phrase] {
        let timed = rows.indices.filter { rows[$0].span != nil }
        var result = rows
        for (index, followingIndex) in zip(timed, timed.dropFirst()) {
            let current = result[index]
            let following = result[followingIndex]
            guard let own = current.span, let next = following.span,
                  next.start < own.end else { continue }
            if following.issue == retainedTimingIssue,
               following.source != .manual,
               current.source == .aligned || current.source == .manual,
               own.end - next.start <= 0.5, next.end - own.end >= 0.16 {
                result[followingIndex].span = Span(own.end, next.end)
                continue
            }
            let safeToClip = rows[index].source != .manual && next.start > own.start + 0.16
            guard safeToClip else {
                for conflict in [index, followingIndex] where rows[conflict].source != .manual {
                    result[conflict].source = .uncertain
                    result[conflict].issue = overlapIssue
                }
                continue
            }
            result[index].span = Span(own.start, next.start)
            if own.end - next.start > 0.5 {
                for conflict in [index, followingIndex] where rows[conflict].source != .manual {
                    result[conflict].source = .uncertain
                    result[conflict].issue = overlapIssue
                }
            }
        }
        return result
    }

    /// Refines an existing score with nearby independently matched vocal onsets.
    /// Interpolated ranges retain their uncertain status.
    public static func applying(imported: [Phrase], observed: [Phrase], duration: Double) -> [Phrase] {
        guard imported.count == observed.count else { return observed }

        let offsets: [(time: Double, delta: Double)] = zip(imported, observed).compactMap { input, result in
            guard result.source == .aligned, let original = input.span, let recognized = result.span,
                  abs(original.start - recognized.start) < 26 else { return nil }
            return (original.start, recognized.start - original.start)
        }
        guard offsets.count >= 3 else { return observed }

        let candidates: [Span?] = zip(imported, observed).map { input, result in
            guard result.source != .aligned, let original = input.span else { return result.span }
            let nearby = offsets.filter { abs($0.time - original.start) <= 48 }
                .sorted { abs($0.time - original.start) < abs($1.time - original.start) }
            let values = nearby.prefix(5).map(\.delta).sorted()
            guard values.count >= 2,
                  let low = values.first, let high = values.last, high - low <= 3.2 else { return result.span }
            let offset = values[values.count / 2]
            let target = original.start + offset
            if let recognized = result.span, (result.confidence ?? 0) >= 0.45,
               abs(recognized.start - target) <= 0.8 {
                return recognized
            }
            return Span(target, original.end + offset).bounded(by: duration)
        }

        return observed.indices.map { index in
            var row = observed[index]
            guard row.source != .aligned, let original = imported[index].span, let proposed = candidates[index],
                  let valid = proposed.bounded(by: duration) else { return row }
            let nextStart = index + 1 < candidates.count ? candidates[index + 1]?.start : nil
            let usableEnd = nextStart.flatMap { $0 > valid.start + 0.10 ? min(valid.end, $0) : nil } ?? valid.end
            row.span = Span(valid.start, usableEnd)
            if row.span != observed[index].span {
                let retained = observed[index].span != nil && abs(valid.start - (observed[index].span?.start ?? 0)) < 0.02
                row.issue = retained ? "待校准 · 低置信度" : "待校准 · 按相邻句估算"
            } else if abs(valid.start - original.start) > 0.05 {
                row.issue = "待校准 · 低置信度"
            }
            return row
        }
    }
}
