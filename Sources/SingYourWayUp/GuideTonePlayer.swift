import AVFoundation
import Foundation

/// Independent playback node for the synthesised "ng" guide tone. It never
/// shares the practice transport's engine, so it can stop the phrase playback
/// and play the guide on its own.
@MainActor
final class GuideTonePlayer {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var token = UUID()
    nonisolated(unsafe) private var configurationObserver: NSObjectProtocol?
    private(set) var active = false
    var finished: (() -> Void)?

    init() {
        engine.attach(player)
        // The guide shares the output hardware with the practice transport but not its
        // engine, so the app-level configuration-change handler does not cover it. Without
        // this observer a device change mid-tone would leave `active` stuck at true.
        configurationObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                // The notification can also arrive while `play` rebuilds and restarts the
                // engine; give it a moment and only tear down if it really stopped running.
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, self.active, !self.engine.isRunning else { return }
                self.stop()
                self.finished?()
            }
        }
    }

    deinit {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
    }

    func owns(_ object: Any?) -> Bool { (object as? AVAudioEngine) === engine }

    /// Plays a synthesised mono buffer. Any tone already playing is stopped first, so
    /// repeated calls are safe and the stale completion callback is ignored.
    func play(samples: [Float], sampleRate: Double) throws {
        stop()
        guard !samples.isEmpty, sampleRate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0] else { throw AudioError.unreadable }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            channel.update(from: source.baseAddress!, count: samples.count)
        }
        engine.stop()
        engine.reset()
        engine.connect(player, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
        } catch {
            // Leave no half-configured connection behind for the next attempt.
            stop()
            throw error
        }
        let current = token
        active = true
        player.scheduleBuffer(buffer, at: nil, options: [], completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.token == current else { return }
                self.active = false
                self.finished?()
            }
        }
        player.play()
    }

    func stop() {
        token = UUID()
        player.stop()
        if engine.isRunning { engine.stop() }
        active = false
    }
}
