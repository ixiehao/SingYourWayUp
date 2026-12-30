import AVFoundation
import CryptoKit
import Foundation
import SingYourWayUpCore

enum AudioFeatures {
    static func fingerprint(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let block = try file.read(upToCount: 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func levels(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let count = file.length
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192) else { return [] }
        let bins = max(1, min(3200, Int(Double(count) / file.processingFormat.sampleRate * 32)))
        var peaks = [Float](repeating: 0, count: bins)
        var cursor: Int64 = 0
        while cursor < count {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            for i in stride(from: 0, to: Int(buffer.frameLength), by: 4) {
                let bin = min(bins - 1, Int((cursor + Int64(i)) * Int64(bins) / count))
                for channel in 0..<Int(buffer.format.channelCount) {
                    peaks[bin] = max(peaks[bin], abs(channels[channel][i]))
                }
            }
            cursor += Int64(buffer.frameLength)
        }
        return peaks
    }

    static func trimmingTerminalSilence(_ rows: [Phrase], song: Song) throws -> [Phrase] {
        guard let index = rows.indices.last else { return rows }
        let last = rows[index]
        guard last.source == .aligned || last.source == .supplied,
              last.issue == nil, let span = last.span?.bounded(by: song.duration),
              !song.phrases.contains(where: { $0.id == last.id && $0.source == .manual }) else { return rows }

        try Task.checkCancellation()
        let file = try AVAudioFile(forReading: song.audioURL, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        let length = file.length
        let framesToScan = min(length, AVAudioFramePosition((6 * sampleRate).rounded(.up)))
        guard framesToScan > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(framesToScan)) else { return rows }
        let firstFrame = length - framesToScan
        file.framePosition = firstFrame
        try file.read(into: buffer, frameCount: AVAudioFrameCount(framesToScan))
        guard buffer.frameLength == framesToScan, let channels = buffer.floatChannelData else { return rows }

        // A single nonzero sample in any channel protects the audio up to that point.
        let channelCount = Int(format.channelCount)
        guard let lastSignal = (0..<Int(buffer.frameLength)).reversed().first(where: { frame in
            (0..<channelCount).contains { channels[$0][frame] != 0 }
        }) else { return rows }
        let signalEnd = Double(firstFrame + Int64(lastSignal) + 1) / sampleRate
        let paddedEnd = signalEnd + 0.08
        let actualDuration = Double(length) / sampleRate
        guard signalEnd > span.start, min(span.end, actualDuration) - paddedEnd >= 0.12 else { return rows }

        var trimmed = rows
        trimmed[index].span?.end = paddedEnd
        return trimmed
    }
}
