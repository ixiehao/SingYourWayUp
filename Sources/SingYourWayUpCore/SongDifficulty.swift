import Foundation

/// Rates the demands of following the lyrics at the recording's original speed.
public struct SongDifficulty: Equatable, Sendable {
    public enum Level: Hashable, Sendable { case beginner, intermediate, advanced }
    public enum Reason: Equatable, Sendable {
        case pace, longLines, tightPhrasing, fewerRepeats, repeats, steadyPace
    }

    public let level: Level
    public let reasons: [Reason]

    public static func assess(_ song: Song) -> Self? {
        let trackLanguage = song.language == .auto ? song.detectedLanguage : song.language
        var lyrics = 0
        var timed: [Line] = []
        for phrase in song.phrases {
            guard !Task.isCancelled else { return nil }
            let written = JapaneseReading.writtenForm(phrase.text)
            let key = written
                .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                .filter { $0.isLetter || $0.isNumber }
            guard !key.isEmpty else { continue }
            lyrics += 1
            guard let span = phrase.span?.bounded(by: song.duration), span.duration >= 0.55 else { continue }
            let reading = JapaneseReading.applies(to: phrase, trackLanguage: trackLanguage)
                ? JapaneseReading.parts(phrase.text).map { $0.reading ?? $0.text }.joined()
                : written
            timed.append(Line(span: span, key: key, units: speechUnits(in: reading)))
        }
        // Equal timestamps and heavy overlaps cannot tell us which line is being sung.
        timed.sort { $0.span.start < $1.span.start }
        let lines = timed.enumerated().filter { index, line in
            if index > 0 && line.span.start - timed[index - 1].span.start < 0.08 { return false }
            if index + 1 < timed.count && line.span.end - timed[index + 1].span.start > 0.45 { return false }
            return line.units > 0
        }.map(\.element)
        guard lines.count >= 3, Double(lines.count) >= Double(lyrics) * 0.60,
              lines.reduce(0, { $0 + $1.span.duration }) >= 4 else { return nil }

        let pace = percentile75(lines.map { Double($0.units) / $0.span.duration })
        let length = percentile75(lines.map { Double($0.units) })
        let closeJoins = zip(lines, lines.dropFirst()).filter { line, next in
            let gap = next.span.start - line.span.end
            return gap >= -0.1 && gap < 0.26 && line.units >= 6 && next.units >= 6
        }.count
        let tightness = Double(closeJoins) / Double(lines.count - 1)
        let unique = Set(lines.map(\.key)).count
        let shareNew = Double(unique) / Double(lines.count)
        let variety = 0.65 * shareNew + 0.35 * scaled(Double(unique), from: 6, to: 35)

        let score = 0.56 * scaled(pace, from: 2.4, to: 6.5)
            + 0.21 * scaled(length, from: 8, to: 27)
            + 0.11 * tightness
            + 0.12 * variety
        let level: Level = score >= 0.62 ? .advanced : score >= 0.35 ? .intermediate : .beginner
        var reasons: [Reason] = []
        if pace >= 4.4 { reasons.append(.pace) }
        if length >= 17 { reasons.append(.longLines) }
        if tightness >= 0.42 { reasons.append(.tightPhrasing) }
        if shareNew <= 0.65 { reasons.append(.repeats) }
        else if unique >= 18 && shareNew > 0.8 { reasons.append(.fewerRepeats) }
        if reasons.isEmpty { reasons.append(.steadyPace) }
        return Self(level: level, reasons: reasons)
    }

    private struct Line {
        let span: Span
        let key: String
        let units: Int
    }

    private static func percentile75(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let position = Double(sorted.count - 1) * 0.75
        let lower = Int(position)
        let fraction = position - Double(lower)
        return sorted[lower] + fraction * (sorted[min(lower + 1, sorted.count - 1)] - sorted[lower])
    }

    private static func scaled(_ value: Double, from low: Double, to high: Double) -> Double {
        min(1, max(0, (value - low) / (high - low)))
    }

    private static func speechUnits(in text: String) -> Int {
        let text = text.precomposedStringWithCompatibilityMapping.lowercased()
        let latinWord = /[\p{Script=Latin}]+(?:['’][\p{Script=Latin}]+)*/
        let latin = text.matches(of: latinWord).reduce(0) { count, match in
            let word = match.output
            var syllables = word.matches(of: /[aeiouy]+/).count
            if syllables > 1, word.hasSuffix("e"), !word.hasSuffix("le") { syllables -= 1 }
            return count + max(1, syllables)
        }
        var other = 0
        for character in text.replacing(latinWord, with: "") {
            // Contracted kana share a mora. Small tsu, n and the long vowel mark each take one.
            if "ぁぃぅぇぉゃゅょゎァィゥェォャュョヮ".contains(character) { continue }
            if character.isLetter || character.isNumber || character == "ー" { other += 1 }
        }
        return latin + other
    }
}
