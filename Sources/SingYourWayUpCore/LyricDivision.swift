import Foundation

/// A split can fall between visible characters or annotated words, never inside a reading.
public struct LyricDivision {
    private let originalUnits: [String]
    public let visibleUnits: [String]
    public let availableCuts: [Int]

    public init(_ lyric: String) {
        var units: [String] = []
        var start = lyric.startIndex
        for range in JapaneseReading.explicitReadingRanges(in: lyric) {
            units += lyric[start..<range.lowerBound].map(String.init)
            units.append(String(lyric[range]))
            start = range.upperBound
        }
        units += lyric[start...].map(String.init)
        let visible = units.map { JapaneseReading.writtenForm($0) }
        let starts = visible.indices.filter { visible[$0].contains { !$0.isWhitespace } }
        originalUnits = units
        visibleUnits = visible
        availableCuts = Array(starts.dropFirst())
    }

    public func segments(at cuts: [Int]) -> [String]? {
        guard cuts == Array(Set(cuts)).sorted(), Set(cuts).isSubset(of: Set(availableCuts)) else { return nil }
        let indices = [0] + cuts + [originalUnits.count]
        return zip(indices, indices.dropFirst()).map { start, end in
            originalUnits[start..<end].joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public static func spans(for segments: [String], within span: Span?, playhead: Double) -> [Span?]? {
        guard !segments.isEmpty else { return nil }
        guard let span else { return Array(repeating: nil, count: segments.count) }
        // Leave enough room for floating-point arithmetic and millisecond LRC timestamps.
        let minimum = 0.041
        guard span.duration >= minimum * Double(segments.count) else { return nil }
        if segments.count == 2, playhead >= span.start + minimum, playhead <= span.end - minimum {
            return [Span(span.start, playhead), Span(playhead, span.end)]
        }
        let weights = segments.map { max(1, JapaneseReading.writtenForm($0).filter { !$0.isWhitespace }.count) }
        let total = Double(weights.reduce(0, +))
        var cumulative = 0
        var previous = span.start
        var result: [Span?] = []
        for (index, weight) in weights.dropLast().enumerated() {
            cumulative += weight
            let remaining = Double(weights.count - index - 1) * minimum
            let estimated = span.start + span.duration * Double(cumulative) / total
            let boundary = min(span.end - remaining, max(previous + minimum, estimated))
            result.append(Span(previous, boundary))
            previous = boundary
        }
        result.append(Span(previous, span.end))
        return result
    }
}
