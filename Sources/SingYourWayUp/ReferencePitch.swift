import AVFoundation
import Foundation
import SingYourWayUpCore

/// Reads the reference pitch curve of a phrase from the vocal stem when
/// available, otherwise from the mixed recording.
enum ReferencePitch {
    /// Longest stretch read for one phrase. Longer spans are truncated so the per-frame
    /// reads stay bounded; `VocalRangeAnalyzer` then simply sees fewer frames than it wants.
    static let maximumSeconds = 90.0
    /// Audio analysed around each frame, and the hop between frame starts. The hop matches
    /// `VocalRangeAnalyzer.hop` (~55 ms).
    static let windowSeconds = 0.040
    /// Detection confidence a reference frame must exceed to be kept. `PitchFeedback.analyze`
    /// accepts reference frames at `>= 0.88`, so every stored frame stays usable there.
    static let minimumConfidence = 0.88

    /// Prefers the vocal stem, but only when it can actually be read; a stem that was moved
    /// or removed falls back to the mixed recording instead of failing the whole curve.
    static func sourceURL(for song: Song) -> URL {
        if let vocal = song.vocalReferenceURL, FileManager.default.isReadableFile(atPath: vocal.path) {
            return vocal
        }
        return song.audioURL
    }

    /// Reads the curve from `url`. When the file cannot be opened or read and `fallback`
    /// (normally the mixed recording) is a different URL, retries there. Safe to call off
    /// the main actor; reads at most `maximumSeconds` of audio and never loads a whole file.
    static func read(_ url: URL, fallback: URL? = nil, span: Span) throws -> [PitchPoint] {
        do {
            return try readCurve(url, span: span)
        } catch {
            guard let fallback, fallback != url, !Task.isCancelled, !(error is CancellationError) else { throw error }
            return try readCurve(fallback, span: span)
        }
    }

    private static func readCurve(_ url: URL, span: Span) throws -> [PitchPoint] {
        guard span.start.isFinite, span.end.isFinite, span.end > span.start else { return [] }
        let file = try AVAudioFile(forReading: url)
        let rate = file.processingFormat.sampleRate
        guard rate > 0, file.length > 0 else { return [] }
        let down = max(1, Int((rate / 10_000).rounded()))
        let width = Int(rate * windowSeconds)
        let hop = max(width, Int((rate * VocalRangeAnalyzer.hop).rounded()))
        // Clamp the span to the file and cap it at `maximumSeconds` before converting to
        // frame positions, so out-of-range, negative or huge requests stay harmless.
        let seconds = Double(file.length) / rate
        let start = min(max(0, span.start), seconds)
        let end = min(span.end, start + maximumSeconds, seconds)
        guard width > 4, end > start else { return [] }
        let from = Int64((start * rate).rounded(.down))
        let to = min(file.length, Int64((end * rate).rounded(.up)))
        guard to > from,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(width)) else { return [] }
        var result: [PitchPoint] = []
        for frame in stride(from: from, to: max(from, to - Int64(width) + 1), by: hop) {
            try Task.checkCancellation()
            file.framePosition = frame
            try file.read(into: buffer, frameCount: AVAudioFrameCount(width))
            guard let channels = buffer.floatChannelData, buffer.frameLength >= width else { continue }
            let mono = stride(from: 0, to: width, by: down).dropLast().map { index in
                var sample: Float = 0
                for channel in 0..<Int(buffer.format.channelCount) {
                    for offset in 0..<down { sample += channels[channel][index + offset] }
                }
                return sample / Float(down * Int(buffer.format.channelCount))
            }
            if let point = PitchDetector.estimate(mono, rate: rate / Double(down),
                                                  time: (Double(frame) + Double(width) / 2) / rate),
               point.frequency.isFinite, point.frequency > 0,
               point.confidence > minimumConfidence {
                result.append(point)
            }
        }
        return result
    }
}
