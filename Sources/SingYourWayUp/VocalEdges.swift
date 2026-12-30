import AVFoundation
import SingYourWayUpCore

/// Broadband and high-frequency energy of a time-preserving vocal stem, sampled at 10 ms.
struct VocalEdges {
    let levels: [Float]
    let detail: [Float]
    let step = 0.01

    init(url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let width = Int((file.processingFormat.sampleRate * step).rounded())
        let channelCount = Int(file.processingFormat.channelCount)
        guard width > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384)
        else { throw AlignmentError.noAudio }
        var data: [Float] = []
        var high: [Float] = []
        var previous = [Float](repeating: 0, count: channelCount)
        var older = previous
        var power: Float = 0
        var highPower: Float = 0
        var frames = 0
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            for frame in 0..<Int(buffer.frameLength) {
                for channel in 0..<channelCount {
                    let sample = channels[channel][frame]
                    power += sample * sample
                    let difference = sample - 2 * previous[channel] + older[channel]
                    highPower += difference * difference
                    older[channel] = previous[channel]
                    previous[channel] = sample
                }
                frames += 1
                if frames == width {
                    let sampleCount = Float(width * channelCount)
                    data.append(sqrt(power / sampleCount))
                    high.append(sqrt(highPower / sampleCount))
                    frames = 0
                    power = 0
                    highPower = 0
                }
            }
        }
        levels = data
        detail = high
    }

    init(levels: [Float], detail: [Float]) {
        self.levels = levels
        self.detail = detail
    }

    func split(near onset: Double, tail: Span) -> (end: Double, start: Double) {
        let start = edge(near: onset, attack: true, lowerBound: max(tail.start, onset - 0.42))
            .map { max(tail.start + 0.04, $0 - 0.025) } ?? max(tail.start + 0.04, onset - 0.10)
        let release = edge(near: tail.end, attack: false).flatMap {
            $0 >= tail.start + 0.06 && $0 < start ? $0 + 0.04 : nil
        }
        return (min(start, release ?? tail.end + 0.04), start)
    }

    func candidateOnsets(in region: Span) -> [Double] {
        let first = max(9, Int(ceil(region.start / step)))
        let last = min(levels.count - 21, Int(region.end / step))
        guard first <= last else { return [] }
        var candidates: [(bin: Int, score: Float)] = []
        for bin in first...last {
            let quiet = median(levels[(bin - 8)..<bin])
            let voice = median(levels[(bin + 6)..<(bin + 20)])
            guard voice >= 0.026, quiet <= max(0.004, voice * 0.105),
                  median(levels[bin..<(bin + 5)]) < voice * 0.63 else { continue }
            let score = voice / max(0.0025, quiet)
            if let prior = candidates.last, bin - prior.bin < 25 {
                if score > prior.score { candidates[candidates.count - 1] = (bin, score) }
            } else {
                candidates.append((bin, score))
            }
        }
        return candidates.sorted { $0.score > $1.score }.map { Double($0.bin) * step }
    }

    func endBefore(onset: Double) -> Double {
        let end = min(levels.count, Int(onset / step))
        let start = max(0, end - 105)
        guard end - start > 20 else { return onset }
        let samples = levels[start..<end].sorted()
        let threshold = max(0.005, samples[samples.count * 8 / 10] * 0.16)
        guard let voice = (start..<(end - 7)).reversed().first(where: {
            levels[$0..<($0 + 8)].filter { $0 >= threshold }.count >= 6
        }) else { return onset }
        return min(onset, Double(voice + 8) * step + 0.23)
    }

    func extendContinuingTails(_ rows: [Phrase], locked: Set<UUID>) -> [Phrase] {
        var output = rows
        for index in rows.indices.dropLast() {
            let row = rows[index]
            let following = rows[index + 1]
            guard row.source == .uncertain, !locked.contains(row.id), following.source == .aligned,
                  let body = row.span, let next = following.span,
                  (0.18...2.9).contains(next.start - body.end) else { continue }
            let matched = row.issue == LocalAnalysis.recoveredEndingIssue
            let resumed = matched ? vocalRelease(after: Span(body.end + 0.10, body.end + 0.35),
                                                  before: next.start) : nil
            guard let firstRelease = resumed ?? continuingEnd(from: body.end, before: next.start, hasMatchedEnding: matched)
            else { continue }
            // A short gap can separate the last syllable from the rest of the same line.
            // Require one isolated new attack and a stable release before the confirmed next line.
            let localAttacks = next.start - firstRelease >= 0.72
                ? candidateOnsets(in: Span(firstRelease - 0.03, firstRelease + 0.29)) : []
            let release = localAttacks.count == 1 ? localAttacks.first.flatMap { attack in
                vocalRelease(after: Span(attack + 0.02, attack + 0.27), before: next.start)
            } : nil
            let ending = min(next.start - 0.06, max(firstRelease, release ?? firstRelease))
            output[index].span = Span(body.start, ending)
            output[index].issue = LocalAnalysis.recoveredEndingIssue
        }
        return output
    }

    func continuingEnd(from end: Double, before nextStart: Double, hasMatchedEnding: Bool = false) -> Double? {
        let center = Int((end / step).rounded())
        let start = max(0, center - 30)
        let stop = min(levels.count, Int((nextStart - 0.06) / step), center + 235)
        guard center - start >= 20, stop - center >= 13 else { return nil }
        let envelope = levels[start..<stop].sorted()
        let nearCut = levels[start..<min(stop, center + 15)].sorted()
        let voice = max(envelope[envelope.count * 8 / 10], nearCut[nearCut.count * 8 / 10])
        let floor = envelope[envelope.count / 10]
        guard voice >= max(0.025, floor * (hasMatchedEnding ? 2.9 : 3.5)) else { return nil }
        let threshold = max(0.005, floor * 1.55, voice * 0.22)
        var lastVoice: Int?
        // Ignore individual peaks, and stop at the first long quiet interval before another attack.
        let pauseBudget = hasMatchedEnding ? 39 : 29
        for bin in start..<(stop - 7) {
            if levels[bin..<(bin + 8)].filter({ $0 >= threshold }).count >= 6 {
                lastVoice = bin + 8
            } else if let lastVoice, bin - lastVoice >= pauseBudget {
                break
            }
        }
        guard let lastVoice, lastVoice >= center - 13, hasMatchedEnding || lastVoice <= stop - 9 else { return nil }
        let proposed = min(nextStart - 0.06, Double(lastVoice) * step + 0.25)
        return proposed >= end + 0.10 ? proposed : nil
    }

    func vocalRelease(after lastSyllable: Span, before limit: Double) -> Double? {
        let begin = max(20, Int(max(lastSyllable.start, min(lastSyllable.end - 0.55, lastSyllable.start + 0.65)) / step))
        let stop = min(levels.count - 23, Int(min(limit - 0.23, lastSyllable.end + 1.65) / step))
        guard begin < stop else { return nil }
        let neighborhood = levels[(begin - 20)..<(stop + 23)].sorted()
        let strong = neighborhood[neighborhood.count * 8 / 10]
        let floor = neighborhood[neighborhood.count / 10]
        guard strong >= max(0.026, floor * 3.0) else { return nil }
        let threshold = max(floor * 1.55, strong * 0.45)
        for bin in begin..<stop {
            let preceding = median(levels[(bin - 20)..<(bin - 6)])
            let release = levels[bin..<(bin + 23)]
            if preceding >= threshold * 1.45, release.filter({ $0 < threshold }).count >= 19,
               median(release) <= preceding * 0.52 {
                return Double(bin) * step + 0.08
            }
        }
        return nil
    }

    func refineTightJoins(_ rows: [Phrase], locked: Set<UUID> = []) -> [Phrase] {
        var result = rows
        for index in result.indices.dropFirst() {
            let left = result[index - 1]
            let right = result[index]
            guard left.source != .manual, right.source != .manual,
                  !locked.contains(left.id), !locked.contains(right.id),
                  right.source == .aligned || (right.source == .uncertain && (right.confidence ?? 0) >= 0.65),
                  let previous = left.span, let following = right.span,
                  (-0.10...Practice.tightJoinGap).contains(following.start - previous.end),
                  let onset = tightOnset(near: following.start),
                  onset >= previous.start + 0.20, onset < following.start - 0.015 else { continue }
            result[index].span = Span(onset, following.end)
            // Close an overlap at the attack. Keep a genuine gap when the prior line already ends before it.
            result[index - 1].span = Span(previous.start, min(previous.end, onset))
        }
        return result
    }

    func trimSilentTails(_ rows: [Phrase], preserving: Set<UUID>) -> [Phrase] {
        rows.map { row in
            guard row.source == .uncertain, !preserving.contains(row.id),
                  row.issue != LocalAnalysis.recoveredEndingIssue,
                  row.issue != TimedLyricCalibration.recoveredOpeningIssue, let span = row.span,
                  let end = lastAudibleEnd(in: span) else { return row }
            var shortened = row
            shortened.span = Span(span.start, end)
            shortened.issue = "待校准 · 已缩短无声句尾"
            return shortened
        }
    }

    func refineUntimedMandarin(_ rows: [Phrase], locked: Set<UUID>) -> [Phrase] {
        var output = rows
        for index in rows.indices.dropFirst() {
            let left = output[index - 1]
            let right = output[index]
            guard !locked.contains(left.id), !locked.contains(right.id), left.source != .manual, right.source != .manual,
                  (left.confidence ?? 0) >= 0.60, (right.confidence ?? 0) >= 0.60,
                  let before = left.span, let after = right.span,
                  abs(before.end - after.start) <= 0.24,
                  let gap = distinctPause(near: after.start),
                  gap.start >= before.start + 0.45, gap.end <= after.end - 0.45 else { continue }
            output[index - 1].span = Span(before.start, gap.start + 0.04)
            output[index].span = Span(gap.end - 0.045, after.end)
            for corrected in [index - 1, index] where output[corrected].issue == TimedLyricCalibration.overlapIssue &&
                (output[corrected].confidence ?? 0) >= 0.86 {
                output[corrected].source = .aligned
                output[corrected].issue = nil
            }
        }
        for index in output.indices {
            let row = output[index]
            if row.source == .aligned, !locked.contains(row.id), let span = row.span, let release = lastAudibleEnd(in: span) {
                output[index].span = Span(span.start, release)
            }
        }
        return output
    }

    private func distinctPause(near boundary: Double) -> Span? {
        let center = Int((boundary / step).rounded())
        let low = max(20, center - 105)
        let high = min(levels.count - 23, center + 100)
        guard high > low + 24 else { return nil }
        let neighborhood = levels[(low - 20)..<(high + 23)].sorted()
        let strong = neighborhood[neighborhood.count * 8 / 10]
        guard strong >= 0.035 else { return nil }
        let threshold = max(0.004, strong * 0.11)
        var pauses: [Span] = []
        var start: Int?
        for i in low...high {
            if levels[i] <= threshold {
                if start == nil { start = i }
            } else if let begin = start {
                if (20...120).contains(i - begin), begin > low,
                   abs(i - center) <= 92,
                   median(levels[(begin - 20)..<(begin - 4)]) >= threshold * 2.0,
                   median(levels[(i + 4)..<(i + 21)]) >= threshold * 2.0 {
                    pauses.append(Span(Double(begin) * step, Double(i) * step))
                }
                start = nil
            }
        }
        return pauses.count == 1 ? pauses.first : nil
    }

    func releaseAfterMatchedWord(_ time: Double, before limit: Double) -> Double? {
        let start = max(25, Int(ceil((time + 0.14) / step)))
        let stop = min(levels.count - 30, Int(min(limit - 0.25, time + 3.4) / step))
        guard stop > start else { return nil }
        let neighborhood = levels[(start - 25)..<(stop + 30)].sorted()
        let voice = neighborhood[neighborhood.count * 8 / 10]
        guard voice >= 0.024 else { return nil }
        let threshold = max(0.003, voice * 0.105)
        for i in start..<stop {
            if median(levels[(i - 22)..<(i - 7)]) >= threshold * 1.55,
               levels[i..<(i + 28)].filter({ $0 < threshold }).count >= 24 {
                return Double(i) * step + 0.09
            }
        }
        return nil
    }

    func isQuietVocalGap(_ gap: Span) -> Bool {
        let start = max(0, Int(ceil((gap.start + 0.38) / step)))
        let end = min(levels.count, Int((gap.end - 0.28) / step))
        guard end - start >= 140 else { return false }
        return stride(from: start, through: end - 14, by: 7).allSatisfy {
            median(levels[$0..<($0 + 14)]) < 0.009
        }
    }

    private func lastAudibleEnd(in span: Span) -> Double? {
        guard span.start.isFinite, span.end.isFinite else { return nil }
        let start = max(0, Int(ceil(max(span.start, span.end - 8) / step)))
        let stop = min(levels.count, Int((span.end / step).rounded(.down)))
        guard stop - start >= 180 else { return nil }
        let sorted = levels[start..<stop].sorted()
        let strong = sorted[sorted.count * 9 / 10]
        guard strong >= 0.014 else { return nil }
        let threshold = max(0.002, strong * 0.10)
        // Keep even a quiet sustained ending. An isolated peak late in the
        // instrumental stretch is insufficient to extend the sung line.
        let voiced = (start..<(stop - 7)).reversed().first { i in
            levels[i..<(i + 8)].filter { $0 >= threshold }.count >= 6
        }
        guard let voiced else { return nil }
        let proposed = Double(voiced + 8) * step + 0.12
        guard span.end - proposed >= 0.90, proposed - span.start >= 0.75 else { return nil }
        return proposed
    }

    func tightOnset(near time: Double) -> Double? {
        guard time.isFinite, time >= 0.25, time < Double(levels.count) * step else { return nil }
        let center = Int((time / step).rounded())
        let lower = max(6, center - 14)
        let upper = min(center + 1, levels.count - 10, detail.count - 4)
        guard lower <= upper else { return nil }
        var best: (bin: Int, score: Float)?
        var consonants = Set<Int>()
        for bin in lower...upper {
            let voiceBefore = median(levels[(bin - 5)..<bin])
            let voiceAfter = median(levels[bin..<(bin + 4)])
            let detailBefore = median(detail[(bin - 5)..<bin])
            let detailAfter = median(detail[bin..<(bin + 4)])
            // Require a sustained upswing and vocal energy nearby. A lone percussion spike or a dip is insufficient.
            let consonant = detailAfter >= max(0.005, detailBefore * 1.57)
                && median(levels[(bin + 4)..<(bin + 10)]) >= max(0.014, voiceBefore * 0.72)
            let vowel = voiceAfter >= max(0.018, voiceBefore * 1.9)
                && levels[bin + 3] >= voiceAfter * 0.75
            guard consonant || vowel else { continue }
            let growth = consonant ? min(3, detailAfter / max(0.002, detailBefore))
                                    : min(3, voiceAfter / max(0.005, voiceBefore))
            let score = growth - Float(abs(center - bin)) * 0.12
            if consonant, score >= 0.8 { consonants.insert(bin) }
            if score > best?.score ?? -.infinity { best = (bin, score) }
        }
        guard let best else { return nil }
        // A strong vowel can follow an already audible consonant. Trace that attack back before rounding the cut.
        let consonant = consonants.filter { (best.bin - 7...best.bin).contains($0) }.max()
        var attack = consonant ?? best.bin
        if let consonant {
            while attack > consonant - 4, consonants.contains(attack - 1) { attack -= 1 }
        }
        return Double(attack - 2) * step
    }

    private func median(_ samples: ArraySlice<Float>) -> Float {
        let sorted = samples.sorted()
        return sorted[sorted.count / 2]
    }

    func refine(_ rows: [Phrase], duration: Double) -> [Phrase] {
        rows.enumerated().map { index, row in
            guard let current = row.span, row.source != .manual else { return row }
            let previous = index > 0 ? rows[index - 1] : nil
            let nextStart = index + 1 < rows.count ? rows[index + 1].span?.start : nil
            let priorLimit = previous?.span.map {
                previous?.source == .manual ? min(current.start, $0.end) : $0.start + 0.16
            } ?? 0
            let lowerBound = max(0, current.start - 0.85, priorLimit)
            // A dip after the mapped onset can be an intra-word pause or the next syllable.
            let start = edge(near: current.start, attack: true, lowerBound: lowerBound + 0.025)
                .map { $0 - 0.025 } ?? current.start
            let end = edge(near: current.end, attack: false).map {
                min(nextStart.map { $0 + 0.05 } ?? duration, $0 + 0.04)
            } ?? current.end
            guard let proposed = Span(start, end).bounded(by: duration),
                  proposed.duration > max(0.21, current.duration * 0.53) else { return row }
            var adjusted = row
            adjusted.span = proposed
            return adjusted
        }
    }

    private func edge(near time: Double, attack: Bool, lowerBound: Double = 0) -> Double? {
        let index = Int((time / step).rounded())
        let before = attack ? 120 : 65
        let after = attack ? 2 : 78
        let start = max(10, index - before, Int(ceil(lowerBound / step)))
        let end = min(levels.count - 13, index + after)
        guard end > start else { return nil }
        let neighborhood = Array(levels[(start - 10)...(end + 12)]).sorted()
        let background = neighborhood[neighborhood.count / 10]
        let voice = neighborhood[neighborhood.count * 9 / 10]
        guard voice > max(0.007, background * 4) else { return nil }
        let threshold = max(0.0014, background * 1.9, voice * 0.085)
        var best: (bin: Int, score: Double)?
        for bin in start...end {
            let left = levels[(bin - 9)..<bin]
            let right = levels[bin..<(bin + 11)]
            let quiet = attack ? left : right
            let sound = attack ? right : left
            guard quiet.filter({ $0 < threshold }).count >= (attack ? 8 : 9),
                  sound.filter({ $0 >= threshold }).count >= 6 else { continue }
            let score = Double(abs(bin - index)) + Double(quiet.filter { $0 >= threshold }.count) * 3
            if score < best?.score ?? .infinity { best = (bin, score) }
        }
        return best.map { Double($0.bin) * step }
    }
}
