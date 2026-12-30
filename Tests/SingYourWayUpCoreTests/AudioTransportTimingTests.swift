import AVFoundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class AudioTransportTimingTests: XCTestCase {
    @MainActor
    func testFinitePracticeRepeatsPreserveTheConfiguredSilence() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "Repeat-\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        let rate = 44_100.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
        buffer.frameLength = buffer.frameCapacity
        let samples = try XCTUnwrap(buffer.floatChannelData?.pointee)
        for index in 0..<Int(buffer.frameLength) {
            samples[index] = Float(0.3 * sin(2 * .pi * 800 * Double(index) / rate))
        }
        do {
            let output = try AVAudioFile(forWriting: file, settings: format.settings)
            try output.write(from: buffer)
        }

        let cases: [(Double, Span, Double, Int, Double, Span?)] = [
            (1.0, Span(0.07, 0.54), 0.13, 3, 1.0, nil),
            (0.65, Span(0.07, 0.54), 0.13, 3, 1.0, nil),
            (1.0, Span(0, 0.04), 0, 10, 0, nil),
            (1.0, Span(0.07, 0.54), 0.07, 3, 0.6, Span(0.61, 0.84))
        ]
        for (speed, clip, start, repeatCount, gap, replacement) in cases {
            let engine = AVAudioEngine()
            let audio = AudioTransport(engine: engine)
            _ = try audio.load(file)
            engine.mainMixerNode.outputVolume = 0
            let pitch = try XCTUnwrap(engine.attachedNodes.compactMap { $0 as? AVAudioUnitTimePitch }.first)
            let probe = SignalProbe()
            pitch.installTap(onBus: 0, bufferSize: 512, format: nil) { buffer, _ in
                probe.append(buffer)
            }
            defer {
                pitch.removeTap(onBus: 0)
                audio.unload()
            }
            audio.speed = speed
            var needsReplacement = replacement != nil
            var activations = 0
            let replacementGap = gap + 0.15
            audio.beforeRepeat = {
                guard needsReplacement, let replacement else { return nil }
                needsReplacement = false
                return (replacement, { replacementGap }, { activations += 1 })
            }
            try audio.play(clip, from: start, repeats: repeatCount, buffersLoop: replacement == nil) { gap }
            let deadline = ContinuousClock.now + .seconds(6)
            while audio.active, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertFalse(audio.active)
            XCTAssertEqual(activations, replacement == nil ? 0 : 1)
            XCTAssertEqual(audio.position, (replacement ?? clip).end, accuracy: 0.005)
            // The tap delivers its last buffers slightly after playback reports completion; under
            // load the final segment would otherwise look up to ~80 ms short.
            try await Task.sleep(for: .milliseconds(150))
            let audible = probe.ranges(rate: rate)
            if gap == 0 {
                let run = try XCTUnwrap(audible.first)
                XCTAssertEqual(audible.count, 1)
                XCTAssertEqual(Double(run.count) / rate, clip.duration * Double(repeatCount), accuracy: 0.035)
                continue
            }
            XCTAssertEqual(audible.count, repeatCount, "Expected exactly three audible segments at \(speed)×")
            for (index, (first, second)) in zip(audible, audible.dropFirst()).enumerated() {
                let expectedGap = index > 0 && replacement != nil ? replacementGap : gap
                XCTAssertEqual(Double(second.lowerBound - first.upperBound) / rate, expectedGap, accuracy: 0.065)
            }
            if audible.count == repeatCount {
                XCTAssertEqual(Double(audible[0].count) / rate, (clip.end - start) / speed, accuracy: 0.065)
                XCTAssertEqual(Double(audible[1].count) / rate, (replacement ?? clip).duration / speed, accuracy: 0.065)
                XCTAssertEqual(Double(audible[2].count) / rate, (replacement ?? clip).duration / speed, accuracy: 0.065)
            }
        }
    }
}

private final class SignalProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [Float] = []

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData?.pointee else { return }
        lock.withLock {
            frames.append(contentsOf: UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
        }
    }

    func ranges(rate: Double) -> [ClosedRange<Int>] {
        let frames = lock.withLock { self.frames }
        let separation = Int(rate * 0.10)
        var result: [ClosedRange<Int>] = []
        var start: Int?
        var last: Int?
        for index in frames.indices where abs(frames[index]) >= 0.015 {
            if let lower = start, let upper = last, index - upper > separation {
                result.append(lower...upper)
                start = index
            } else if start == nil {
                start = index
            }
            last = index
        }
        if let start, let last { result.append(start...last) }
        return result
    }
}
