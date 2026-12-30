import AVFoundation
import Darwin
import Foundation
import SingYourWayUpCore

enum AudioError: LocalizedFailure {
    case unreadable, invalidRange

    package var presentationText: LocalizedStringResource {
        switch self {
        case .unreadable: return "无法读取此音频。请检查文件格式与完整性。"
        case .invalidRange: return "所选范围没有可播放的音频。"
        }
    }
}

@MainActor
final class AudioTransport {
    private struct Segment: Sendable {
        let fileFrame: AVAudioFramePosition
        var count: AVAudioFrameCount
        let playerFrame: AVAudioFramePosition
        var end: AVAudioFramePosition { playerFrame + AVAudioFramePosition(count) }
    }

    private struct RenderClock {
        let frame: AVAudioFramePosition
        let rate: Double
        let hostSeconds: Double

        func renders(_ target: AVAudioFramePosition, speed: Double) -> Double {
            hostSeconds + Double(target - frame) / (rate * speed)
        }
    }

    private let engine: AVAudioEngine
    private let player = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var file: AVAudioFile?
    private var ticket = UUID()
    private var repeatTask: Task<Void, Never>?
    private var gapBeganAt: Double?
    private var rateChangedDuringGap = false
    private var repeatGap: () -> Double = { 0 }
    private var range = Span(0, 0)
    private var segment: Segment?
    private var queued: (segment: Segment, repeatGap: (() -> Double)?, activated: (() -> Void)?)?
    private var contiguous: (clip: Segment, end: AVAudioFramePosition?)?
    private var repeats = 0
    private var followsRepeatClock = false
    private var recordedPosition = 0.0
    private(set) var active = false
    private(set) var waitingUntil: Date?
    var waiting: Bool { waitingUntil != nil }
    var beforeRepeat: (() -> (span: Span, gap: () -> Double, activated: () -> Void)?)?
    var repeatPhaseChanged: (() -> Void)?
    var finished: (() -> Void)?
    var failed: ((Error) -> Void)?
    var speed: Double = 1 {
        didSet {
            guard speed != oldValue else { return }
            if active, contiguous == nil, queued == nil, let segment, let clock = renderClock(), clock.frame >= segment.end {
                if gapBeganAt == nil { gapBeganAt = clock.renders(segment.end, speed: oldValue) }
                rateChangedDuringGap = true
            }
            pitch.rate = Float(speed)
            if let queued {
                activateWhenPresented(queued.segment, ticket: ticket)
                if waiting { updateCountdown() }
            } else if active {
                planRepeat()
            }
        }
    }

    private var storedTranspose = 0
    /// Semitones applied by the time-pitch unit. Negative values lower the key.
    /// Values outside ±12 are clamped before they are stored or written, so reads agree
    /// with what the unit received. A computed setter is used instead of `didSet` because
    /// assigning to the same property inside `didSet` does not re-enter the observer.
    var transpose: Int {
        get { storedTranspose }
        set {
            let clamped = max(-12, min(12, newValue))
            guard clamped != storedTranspose else { return }
            storedTranspose = clamped
            pitch.pitch = Float(clamped) * 100
        }
    }

    init(engine: AVAudioEngine = AVAudioEngine()) {
        self.engine = engine
        engine.attach(player)
        engine.attach(pitch)
        applyTimePitch()
    }

    /// `AVAudioUnitTimePitch` keeps `rate` and `pitch` as independent parameters; both are
    /// written together because `pitch.reset()` restores the unit defaults and a single
    /// parameter write never touches the other one.
    private func applyTimePitch() {
        pitch.rate = Float(speed)
        pitch.pitch = Float(storedTranspose) * 100
    }

    var position: Double {
        guard active, let segment else { return recordedPosition }
        if waiting, let file { return Double(segment.fileFrame + Int64(segment.count)) / file.processingFormat.sampleRate }
        guard let clock = renderClock() else { return recordedPosition }
        let elapsed = followsRepeatClock ? hostNow - clock.hostSeconds - presentationLatency : 0
        return mediaPosition(at: Double(clock.frame) + elapsed * clock.rate * speed, rate: clock.rate)
    }

    func owns(_ object: Any?) -> Bool { (object as? AVAudioEngine) === engine }

    func mediaTime(at hostSeconds: Double, correction: Double) -> Double? {
        guard active, !waiting, segment != nil, let clock = renderClock() else { return nil }
        let elapsed = hostSeconds - clock.hostSeconds - presentationLatency + correction
        guard abs(elapsed) < 1 else { return nil }
        let frame = Double(clock.frame) + elapsed * speed * clock.rate
        guard frame >= 0 else { return nil }
        return mediaPosition(at: frame, rate: clock.rate)
    }

    private var presentationLatency: Double { engine.outputNode.presentationLatency + pitch.latency }

    private func renderClock() -> RenderClock? {
        guard let rate = file?.processingFormat.sampleRate, let render = player.lastRenderTime, render.isHostTimeValid,
              let sample = player.playerTime(forNodeTime: render), sample.sampleRate > 0 else { return nil }
        let frame = AVAudioFramePosition((Double(sample.sampleTime) * rate / sample.sampleRate).rounded())
        return RenderClock(frame: frame, rate: rate, hostSeconds: AVAudioTime.seconds(forHostTime: render.hostTime))
    }

    private func mediaPosition(at frame: Double, rate: Double) -> Double {
        guard let segment else { return recordedPosition }
        if let contiguous, frame >= Double(contiguous.clip.playerFrame) {
            if let end = contiguous.end, frame >= Double(end) { return range.end }
            let played = frame - Double(contiguous.clip.playerFrame)
            let offset = played.truncatingRemainder(dividingBy: Double(contiguous.clip.count))
            return (Double(contiguous.clip.fileFrame) + offset) / rate
        }
        let clip: Segment
        if let queued, frame >= Double(queued.segment.playerFrame) { clip = queued.segment }
        else { clip = segment }
        let played = max(0, frame - Double(clip.playerFrame))
        return (Double(clip.fileFrame) + min(played, Double(clip.count))) / rate
    }

    func load(_ url: URL) throws -> Double {
        let next = try AVAudioFile(forReading: url)
        guard next.length > 0, next.processingFormat.sampleRate > 0 else { throw AudioError.unreadable }
        stop(at: 0)
        engine.stop()
        engine.disconnectNodeOutput(player)
        engine.disconnectNodeOutput(pitch)
        engine.connect(player, to: pitch, format: next.processingFormat)
        engine.connect(pitch, to: engine.mainMixerNode, format: next.processingFormat)
        file = next
        return Double(next.length) / next.processingFormat.sampleRate
    }

    func unload() {
        stop(at: 0)
        engine.stop()
        file = nil
    }

    func stop(at position: Double? = nil) {
        recordedPosition = position ?? self.position
        ticket = UUID()
        repeatTask?.cancel()
        repeatTask = nil
        gapBeganAt = nil
        rateChangedDuringGap = false
        segment = nil
        queued = nil
        contiguous = nil
        player.stop()
        pitch.reset()
        applyTimePitch()
        active = false
        waitingUntil = nil
        repeatGap = { 0 }
    }

    func play(_ span: Span, from start: Double? = nil, repeats: Int = 1, gap: Double = 0) throws {
        try play(span, from: start, repeats: repeats, repeatGap: { gap })
    }

    func play(_ span: Span, from start: Double? = nil, repeats: Int, buffersLoop: Bool = true,
              repeatGap gap: @escaping () -> Double) throws {
        stop(at: start ?? span.start)
        guard let file, span.duration > 0 else { throw AudioError.invalidRange }
        range = span
        self.repeats = repeats
        repeatGap = gap
        // Rate and transposition must be in place before the engine renders a single frame.
        applyTimePitch()
        if !engine.isRunning { try engine.start() }
        active = true
        do { try scheduleFirst(file, from: start ?? span.start, buffersLoop: buffersLoop) }
        catch { stop(); throw error }
    }

    private func makeSegment(_ file: AVAudioFile, from start: Double, on playerFrame: AVAudioFramePosition) throws -> Segment {
        let sampleRate = file.processingFormat.sampleRate
        let frameStart = max(0, AVAudioFramePosition((start * sampleRate).rounded(.up)))
        let end = min(file.length, AVAudioFramePosition((range.end * sampleRate).rounded()))
        guard end > frameStart, end - frameStart <= Int64(UInt32.max) else { throw AudioError.invalidRange }
        return Segment(fileFrame: frameStart, count: AVAudioFrameCount(end - frameStart), playerFrame: playerFrame)
    }

    private func scheduleFirst(_ file: AVAudioFile, from start: Double, buffersLoop: Bool) throws {
        let first = try makeSegment(file, from: start, on: 0)
        segment = first
        recordedPosition = Double(first.fileFrame) / file.processingFormat.sampleRate
        if buffersLoop, repeats != 1, gap == 0 {
            try enqueueContiguousRepeats(first, file: file)
        }
        if contiguous == nil { enqueue(first, file: file, final: repeats == 1) }
        followsRepeatClock = repeats != 1
        player.play()
        planRepeat()
    }

    private func enqueueContiguousRepeats(_ first: Segment, file: AVAudioFile) throws {
        var loop = try makeSegment(file, from: range.start, on: first.end)
        let maxBufferedSamples: Double = 6_000_000
        if repeats == 0, Double(loop.count) * Double(file.processingFormat.channelCount) <= maxBufferedSamples,
           let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: loop.count) {
            file.framePosition = loop.fileFrame
            try file.read(into: buffer, frameCount: loop.count)
            guard buffer.frameLength > 0 else { throw AudioError.invalidRange }
            if first.fileFrame == loop.fileFrame {
                loop = Segment(fileFrame: loop.fileFrame, count: buffer.frameLength, playerFrame: 0)
            } else {
                loop.count = buffer.frameLength
                enqueue(first, file: file, final: false)
            }
            player.scheduleBuffer(buffer, at: playerTime(loop, file: file), options: .loops)
            contiguous = (loop, nil)
        } else if (2...10).contains(repeats) {
            // The settings menu offers at most ten finite repeats. Queue them before starting
            // so even a very short selection can loop without waiting for the main actor.
            enqueue(first, file: file, final: false)
            for index in 1..<repeats {
                let clip = Segment(fileFrame: loop.fileFrame, count: loop.count,
                                   playerFrame: first.end + Int64(index - 1) * Int64(loop.count))
                enqueue(clip, file: file, final: index == repeats - 1)
            }
            contiguous = (loop, first.end + Int64(repeats - 1) * Int64(loop.count))
        }
    }

    private func playerTime(_ clip: Segment, file: AVAudioFile) -> AVAudioTime? {
        clip.playerFrame == 0 ? nil : AVAudioTime(sampleTime: clip.playerFrame, atRate: file.processingFormat.sampleRate)
    }

    private func enqueue(_ clip: Segment, file: AVAudioFile, final: Bool) {
        let current = ticket
        player.scheduleSegment(file, startingFrame: clip.fileFrame, frameCount: clip.count, at: playerTime(clip, file: file),
                               completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in self?.segmentEnded(clip, final: final, ticket: current) }
        }
    }

    private var gap: Double {
        let value = repeatGap()
        return value.isFinite ? max(0, value) : 0
    }

    private var hostNow: Double { AVAudioTime.seconds(forHostTime: mach_absolute_time()) }

    private func segmentEnded(_ completed: Segment, final: Bool, ticket current: UUID) {
        guard current == ticket, active else { return }
        if final {
            stop(at: range.end)
            finished?()
            return
        }
        guard segment?.playerFrame == completed.playerFrame, gap > 0, let clock = renderClock() else { return }
        if gapBeganAt == nil { gapBeganAt = clock.renders(completed.end, speed: speed) }
        updateCountdown()
    }

    private func updateCountdown() {
        guard let began = gapBeganAt else { return }
        let nextStart = queued.flatMap { next in renderClock()?.renders(next.segment.playerFrame, speed: speed) } ?? began + gap
        let remaining = max(0, nextStart + presentationLatency - hostNow)
        waitingUntil = .now.addingTimeInterval(remaining)
        repeatPhaseChanged?()
    }

    private func planRepeat() {
        guard repeats != 1, contiguous == nil, queued == nil, let segment else { return }
        repeatTask?.cancel()
        let current = ticket
        // Leave decoder and renderer headroom. The sample timestamp determines when audio starts.
        let scheduleLead = 0.12
        repeatTask = Task { [weak self] in
            while !Task.isCancelled {
                let delay: Double
                if let audio = self, audio.active, current == audio.ticket {
                    if let clock = audio.renderClock() {
                        let target = audio.repeatFrame(after: segment, clock: clock)
                        delay = clock.renders(target, speed: audio.speed) - audio.hostNow - scheduleLead
                        if delay <= 0 {
                            // A stalled main actor may miss the intended frame. Schedule ahead
                            // in that case so the next phrase still plays from its first frame.
                            let start = target > clock.frame ? target : clock.frame + Int64(clock.rate * audio.speed * 0.04)
                            audio.queueRepeat(on: start, ticket: current)
                            return
                        }
                    } else {
                        delay = 0.01
                    }
                } else {
                    return
                }
                try? await Task.sleep(for: .seconds(min(delay, 1)))
            }
        }
        if waiting { updateCountdown() }
    }

    private func repeatFrame(after segment: Segment, clock: RenderClock) -> AVAudioFramePosition {
        let framesPerSecond = clock.rate * speed
        if rateChangedDuringGap, let began = gapBeganAt {
            return max(segment.end, clock.frame + Int64(((began + gap - clock.hostSeconds) * framesPerSecond).rounded()))
        }
        return segment.end + Int64((gap * framesPerSecond).rounded())
    }

    private func queueRepeat(on frame: AVAudioFramePosition, ticket current: UUID) {
        guard current == ticket, active, let file else { return }
        let replacement = beforeRepeat?()
        guard current == ticket else { return }
        do {
            if let replacement { range = replacement.span }
            let next = try makeSegment(file, from: range.start, on: frame)
            if repeats > 1 { repeats -= 1 }
            queued = (next, replacement?.gap, replacement?.activated)
            enqueue(next, file: file, final: repeats == 1)
            activateWhenPresented(next, ticket: current)
        } catch {
            stop()
            failed?(error)
        }
    }

    private func activateWhenPresented(_ next: Segment, ticket current: UUID) {
        // Keep the wait UI visible until the queued sound reaches the output. If the
        // user changes rate after queuing, update the UI from the queued sample.
        let latency = gap > 0 || queued?.activated != nil ? presentationLatency : 0
        let delay = renderClock().map {
            $0.renders(next.playerFrame, speed: speed) + latency - hostNow
        } ?? 0
        repeatTask?.cancel()
        repeatTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self, current == self.ticket, let file = self.file else { return }
            self.segment = next
            if let gap = self.queued?.repeatGap { self.repeatGap = gap }
            let activated = self.queued?.activated
            self.queued = nil
            self.gapBeganAt = nil
            self.rateChangedDuringGap = false
            self.waitingUntil = nil
            self.recordedPosition = Double(next.fileFrame) / file.processingFormat.sampleRate
            activated?()
            guard current == self.ticket else { return }
            self.repeatPhaseChanged?()
            self.planRepeat()
        }
    }
}
