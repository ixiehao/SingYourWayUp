import AVFoundation
import Foundation
import Observation
import SingYourWayUpCore
import SwiftUI

struct PitchSegment: Equatable, Sendable {
    let start: Double
    let cents: Double
    let direction: PitchDeviationDirection
}

struct PitchAssessment: Equatable, Sendable {
    let cents: Double
    let direction: PitchDeviationDirection
    let segments: [PitchSegment]
}

@MainActor
@Observable
final class PitchFeedback {
    private(set) var enabled = false
    private(set) var reference: [PitchPoint] = []
    private(set) var measured: [PitchPoint] = []
    private(set) var status: LocalizedStringResource = "开启麦克风后，播放一句并跟唱。"
    private(set) var inputName = ""
    private(set) var turnCoverage: TurnCoverage?
    /// True after a waiting turn whose window was long enough but contained no voice at all.
    private(set) var turnSilent = false
    var deviceCorrection = 0.0
    private var appliedTranspose = 0
    /// Semitone transposition currently applied to playback; the reference curve is shifted
    /// by the same amount before comparison. Clamped to ±12 so it always matches `AudioTransport`.
    /// Written through a computed setter (not `didSet`) so an out-of-range assignment still
    /// runs the reset below — a self-assignment inside `didSet` does not re-enter the observer.
    var transpose: Int {
        get { appliedTranspose }
        set {
            let clamped = max(-12, min(12, newValue))
            guard clamped != appliedTranspose else { return }
            appliedTranspose = clamped
            // Everything captured before this point was sung in the previous key. Comparing it
            // with the newly shifted reference (or reporting it as the new key's comfort range)
            // would mix keys, so the per-key samples start over.
            measured = []
            previousTime = nil
            wasSinging = false
            sungPitches = []
        }
    }
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private var capture: MicSamples?
    @ObservationIgnored private var hasTap = false
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var assetTask: Task<Void, Never>?
    @ObservationIgnored private var previousTime: Double?
    @ObservationIgnored private var lastVoice = Date.distantPast
    @ObservationIgnored private var sungPitches: [Double] = []
    @ObservationIgnored private var sungSongID: String?
    @ObservationIgnored private var waitWindow: (begin: Double, end: Double)?
    @ObservationIgnored private var lastVoicedAt: Double?
    @ObservationIgnored private var waitingWasActive = false
    @ObservationIgnored private var waitingPhraseID: UUID?
    @ObservationIgnored private var wasSinging = false

    var referenceShift: Double {
        pow(2, Double(max(-12, min(12, transpose))) / 12)
    }

    var assessment: PitchAssessment? {
        Self.analyze(reference: reference, measured: measured, transpose: transpose)
    }

    var comparison: Double? { assessment?.cents }

    /// Highest pitch the user has actually sung comfortably this song (90th percentile of the
    /// detected pitches), used for transposition suggestions.
    ///
    /// This is deliberately the absolute pitch heard from the microphone in the key currently
    /// being played back — it is NOT converted back to the original key. `VocalRangeAnalyzer
    /// .suggestedTranspose` returns an absolute drop relative to the original phrase top, so
    /// comparing it with the absolute pitch the user really sang gives the drop that fits the
    /// voice: singing comfortably at -2 yields `comfortableHigh == originalHigh * 2^(-2/12)` and
    /// the suggestion is -2 again (already applied), never a further drop. Converting back to the
    /// original key before comparing would make the suggestion relative to the current key and
    /// could even ask to raise the key while more lowering is needed. `sungPitches` is cleared
    /// whenever `transpose` changes, so keys are never mixed.
    var comfortableHigh: Double? { Self.comfortableHigh(from: sungPitches) }

    nonisolated static func comfortableHigh(from sungPitches: [Double]) -> Double? {
        guard sungPitches.count >= 8 else { return nil }
        let sorted = sungPitches.suffix(2_000).sorted()
        let value = sorted[Int(Double(sorted.count - 1) * 0.90)]
        guard value.isFinite, value > 0 else { return nil }
        // Keep the raw absolute pitch. `VocalRangeAnalyzer.suggestedTranspose` already tolerates
        // the floating-point noise of an exact semitone gap (see its `semitones - 1e-6` step), so
        // no second nudge here: a user exactly on the current top note gets the same suggestion
        // again instead of one semitone more.
        return value
    }

    /// Records a confidently detected sung pitch for the comfortable-range estimate.
    func noteSungPitch(_ frequency: Double) {
        guard frequency.isFinite, frequency > 0 else { return }
        sungPitches.append(frequency)
        if sungPitches.count > 4_000 { sungPitches.removeFirst(1_000) }
    }

    nonisolated static func compare(reference: [PitchPoint], measured: [PitchPoint], transpose: Int = 0) -> Double? {
        analyze(reference: reference, measured: measured, transpose: transpose)?.cents
    }

    nonisolated static func analyze(reference: [PitchPoint], measured: [PitchPoint], transpose: Int = 0) -> PitchAssessment? {
        // A short cluster of matches or a sparse reference does not warrant feedback.
        guard reference.count >= 5 else { return nil }
        guard let newest = measured.last?.time else { return nil }
        let recent = measured.suffix(100).filter { newest - $0.time <= 1.5 }
        let shift = pow(2, Double(max(-12, min(12, transpose))) / 12)
        var matches: [(time: Double, cents: Double)] = []
        for user in recent where user.confidence >= 0.86 {
            guard let original = reference.min(by: { abs($0.time - user.time) < abs($1.time - user.time) }),
                  abs(original.time - user.time) <= 0.07, original.confidence >= 0.88 else { continue }
            let cents = PitchDetector.cents(from: original.frequency * shift, to: user.frequency)
            guard cents.isFinite else { continue }
            matches.append((original.time, cents))
        }
        guard matches.count >= 10, Set(matches.map(\.time)).count >= 6,
              let first = matches.map(\.time).min(), let last = matches.map(\.time).max(),
              last - first >= 0.40 else { return nil }
        let cents = matches.map(\.cents).sorted()[matches.count / 2]

        var groups: [[(time: Double, cents: Double)]] = []
        for match in matches.sorted(by: { $0.time < $1.time }) {
            if let lastTime = groups.last?.last?.time, match.time - lastTime <= 0.14 {
                groups[groups.count - 1].append(match)
            } else {
                groups.append([match])
            }
        }
        // A continuous sung line arrives as one long cluster. Split it into at
        // most three time windows so the hint can say which part was off.
        if groups.count == 1, let first = matches.map(\.time).min(), let last = matches.map(\.time).max(),
           last - first >= 0.80 {
            let sorted = matches.sorted { $0.time < $1.time }
            let spanSeconds = last - first
            let parts = spanSeconds >= 1.2 ? 3 : 2
            groups = (0..<parts).map { part in
                let lower = first + spanSeconds * Double(part) / Double(parts)
                let upper = part == parts - 1 ? last + 0.001 : first + spanSeconds * Double(part + 1) / Double(parts)
                return sorted.filter { $0.time >= lower && $0.time < upper }
            }.filter { !$0.isEmpty }
        }
        while groups.count > 3 {
            var closest = 0
            var gap = Double.infinity
            for index in 0..<(groups.count - 1) {
                let next = (groups[index + 1].first?.time ?? 0) - (groups[index].last?.time ?? 0)
                if next < gap { gap = next; closest = index }
            }
            groups[closest] += groups[closest + 1]
            groups.remove(at: closest + 1)
        }
        let segments = groups.map { group -> PitchSegment in
            let values = group.map(\.cents).sorted()
            let median = values[values.count / 2]
            return PitchSegment(start: group.first?.time ?? 0, cents: median,
                                direction: PitchDeviationDirection.classify(cents: median))
        }
        return PitchAssessment(cents: cents, direction: PitchDeviationDirection.classify(cents: cents), segments: segments)
    }

    func start(model: PracticeModel) {
        guard model.playable, let song = model.song, let phrase = model.selected, let span = phrase.span else {
            status = "先选择有时间范围的练习句。"
            return
        }
        stop()
        let id = generation
        transpose = model.settings.effectiveTranspose
        prepareSong(song.id)
        status = "准备本机原唱参考与音频输入。"
        Task { [weak self, weak model] in
            let granted: Bool
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: granted = true
            case .notDetermined: granted = await AVCaptureDevice.requestAccess(for: .audio)
            default: granted = false
            }
            guard let self, let model, self.generation == id else { return }
            guard granted else {
                self.status = "麦克风权限不可用。可继续播放和逐句循环。"
                return
            }
            do {
                let input = self.engine.inputNode
                let format = input.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0,
                      let capture = MicSamples(sampleRate: format.sampleRate, callback: { [weak self, weak model] point, energy, time in
                          Task { @MainActor in
                              guard let self, let model, self.generation == id else { return }
                              self.receive(point, energy: energy, at: time, model: model)
                          }
                      }) else { throw AudioError.unreadable }
                self.capture = capture
                input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in capture.append(buffer, at: time) }
                self.hasTap = true
                try self.engine.start()
                self.enabled = true
                self.inputName = AVCaptureDevice.default(for: .audio)?.localizedName ?? "默认输入"
                self.status = "播放当前句并用耳机跟唱。"
                self.loadReference(ReferencePitch.sourceURL(for: song), fallback: song.audioURL, span: span, generation: id)
            } catch {
                self.stop()
                self.status = "音频输入无法启动。可在系统设置检查默认麦克风后重试。"
            }
        }
    }

    func stop(status: LocalizedStringResource = "开启麦克风后，播放一句并跟唱。") {
        generation = UUID()
        assetTask?.cancel()
        assetTask = nil
        engine.stop()
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        capture = nil
        enabled = false
        reference = []
        measured = []
        previousTime = nil
        lastVoice = .distantPast
        turnCoverage = nil
        turnSilent = false
        waitWindow = nil
        lastVoicedAt = nil
        waitingWasActive = false
        waitingPhraseID = nil
        wasSinging = false
        self.status = status
    }

    func updateRange(model: PracticeModel) {
        guard enabled, let song = model.song, let phrase = model.selected, let span = phrase.span else {
            if enabled { stop() }
            return
        }
        transpose = model.settings.effectiveTranspose
        prepareSong(song.id)
        measured = []
        reference = []
        previousTime = nil
        lastVoice = .distantPast
        turnCoverage = nil
        turnSilent = false
        waitWindow = nil
        lastVoicedAt = nil
        waitingWasActive = false
        waitingPhraseID = nil
        wasSinging = false
        status = "正在读取原唱参考。"
        loadReference(ReferencePitch.sourceURL(for: song), fallback: song.audioURL, span: span, generation: generation)
    }

    private func prepareSong(_ id: String) {
        guard sungSongID != id else { return }
        sungSongID = id
        sungPitches = []
    }

    private func loadReference(_ url: URL, fallback: URL? = nil, span: Span, generation id: UUID) {
        assetTask?.cancel()
        assetTask = Task {
            let worker = Task.detached(priority: .utility) { try ReferencePitch.read(url, fallback: fallback, span: span) }
            do {
                let data = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, generation == id else { return }
                reference = data
                status = reference.count < 5
                    ? "此句的原唱参考音高不足。仍可查看自己的音高。"
                    : "播放当前句并用耳机跟唱。"
            } catch {
                if !Task.isCancelled && generation == id { status = "无法读取当前句的原唱参考。" }
            }
        }
    }

    private func receive(_ point: PitchPoint?, energy: Float, at hostTime: Double, model: PracticeModel) {
        guard enabled, let phrase = model.selected, let span = phrase.span else { return }
        if model.isWaiting {
            handleWaiting(energy: energy, at: hostTime, phrase: phrase, model: model)
            return
        }
        if waitingWasActive {
            finishWaiting()
        }
        if model.isPlaying {
            wasSinging = true
        } else if wasSinging {
            finishSingingTurn(phrase: phrase, model: model)
            wasSinging = false
        }
        guard model.isPlaying else { return }
        guard let point else {
            if Date.now.timeIntervalSince(lastVoice) > 0.40 {
                status = "等待清晰的人声输入。"
                measured = []
            }
            return
        }
        guard let mediaTime = model.audio.mediaTime(at: point.time, correction: deviceCorrection),
              mediaTime >= span.start, mediaTime <= span.end else { return }
        if let previousTime, mediaTime + 0.18 < previousTime { measured = [] }
        previousTime = mediaTime
        lastVoice = .now
        measured.append(PitchPoint(time: mediaTime, frequency: point.frequency, confidence: point.confidence))
        if point.confidence >= 0.86, point.frequency.isFinite, point.frequency > 0 {
            noteSungPitch(point.frequency)
        }
        if measured.count > 450 { measured.removeFirst(100) }
        status = reference.count < 5 ? "原唱参考音高不足。" : "正在对照本句音高。"
    }

    private func finishSingingTurn(phrase: Phrase, model: PracticeModel) {
        guard let assessment = Self.analyze(reference: reference, measured: measured, transpose: transpose) else { return }
        model.recordPitchResult(cents: assessment.cents, for: phrase.id)
    }

    private func handleWaiting(energy: Float, at hostTime: Double, phrase: Phrase, model: PracticeModel) {
        if !waitingWasActive {
            waitingWasActive = true
            if wasSinging {
                finishSingingTurn(phrase: phrase, model: model)
                wasSinging = false
            }
            let remaining = max(0, model.audio.waitingUntil?.timeIntervalSinceNow ?? 0)
            guard remaining > 0.20 else { return }
            waitWindow = (hostTime, hostTime + remaining)
            lastVoicedAt = nil
            waitingPhraseID = phrase.id
            turnCoverage = nil
            turnSilent = false
        }
        guard let window = waitWindow, let phraseID = waitingPhraseID, phraseID == phrase.id else { return }
        let total = window.end - window.begin
        guard total > 0.20 else { return }
        if energy >= 0.010 {
            lastVoicedAt = max(lastVoicedAt ?? hostTime, hostTime)
        }
    }

    private func finishWaiting() {
        defer {
            waitingWasActive = false
            waitWindow = nil
            lastVoicedAt = nil
            waitingPhraseID = nil
        }
        turnCoverage = Self.coverage(window: waitWindow, lastVoiced: lastVoicedAt)
        if let window = waitWindow, window.end - window.begin > Self.minimumWaitWindow, lastVoicedAt == nil {
            turnSilent = true
        }
    }

    /// Waiting windows shorter than this are not judged for coverage.
    nonisolated static let minimumWaitWindow = 0.30

    /// Neutral "how far into the turn did we hear a voice" figure for the waiting window.
    /// Host times are clamped into the window so a frame that lands just outside it cannot
    /// skew the fraction. Returns nil when the window is too short or no voice was heard at
    /// all, so a silent turn never reads as "唱到约 0%"; `finishWaiting` reports the silent
    /// case separately as `turnSilent`.
    nonisolated static func coverage(window: (begin: Double, end: Double)?, lastVoiced: Double?) -> TurnCoverage? {
        guard let window, window.end - window.begin > minimumWaitWindow, let lastVoiced else { return nil }
        let total = window.end - window.begin
        let voiced = min(window.end, max(window.begin, lastVoiced))
        return TurnCoverage(voicedFraction: (voiced - window.begin) / total, trailingSilence: window.end - voiced)
    }
}

private final class MicSamples: @unchecked Sendable {
    private let rate: Double
    private let ratio: Int
    private let window: Int
    private let callback: @Sendable (PitchPoint?, Float, Double) -> Void
    private var samples: [Float] = []
    private let analysisQueue = DispatchQueue(label: "dev.singyourwayup.pitch", qos: .userInitiated)
    private let gate = DispatchSemaphore(value: 1)

    init?(sampleRate: Double, callback: @escaping @Sendable (PitchPoint?, Float, Double) -> Void) {
        guard sampleRate > 6_000 else { return nil }
        ratio = max(1, Int((sampleRate / 10_000).rounded()))
        rate = sampleRate / Double(ratio)
        window = Int(rate * 0.038)
        self.callback = callback
        samples.reserveCapacity(window + 700)
    }

    func append(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        guard let stream = buffer.floatChannelData?[0], time.isHostTimeValid else { return }
        let count = Int(buffer.frameLength)
        guard count >= ratio else { return }
        for index in stride(from: 0, through: count - ratio, by: ratio) {
            var sum: Float = 0
            for offset in 0..<ratio { sum += stream[index + offset] }
            samples.append(sum / Float(ratio))
        }
        guard samples.count >= window else { return }
        let block = Array(samples.suffix(window))
        samples.removeAll(keepingCapacity: true)
        guard gate.wait(timeout: .now()) == .success else { return }
        let center = AVAudioTime.seconds(forHostTime: time.hostTime) +
            Double(count) / buffer.format.sampleRate - Double(window) / rate / 2
        analysisQueue.async { [self] in
            let point = PitchDetector.estimate(block, rate: rate, time: center)
            let mean = block.reduce(Float(0), +) / Float(block.count)
            let energy = sqrt(block.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) } / Float(block.count))
            callback(point, energy, center)
            gate.signal()
        }
    }
}

struct FeedbackPanel: View {
    @Bindable var feedback: PitchFeedback
    let model: PracticeModel
    let accent: Color
    let surface: Color
    @Environment(\.locale) private var locale
    @State private var showsDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("跟唱音准").font(.subheadline.weight(.semibold))
                Spacer()
                if feedback.enabled, !feedback.inputName.isEmpty {
                    Text(feedback.inputName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Button(feedback.enabled ? "停止使用麦克风" : "开启麦克风") {
                    if feedback.enabled { feedback.stop() }
                    else { feedback.start(model: model) }
                }
                .disabled(model.selected?.span == nil)
            }
            if feedback.enabled {
                if let assessment = feedback.assessment {
                    Text(actionText(for: assessment.direction))
                        .font(.callout.weight(.semibold))
                    Text("这是整句平均，不是每个字都错。")
                        .font(.caption).foregroundStyle(.secondary)
                    let details = segmentText(assessment.segments)
                    if !details.isEmpty {
                        Text(verbatim: details).font(.caption).foregroundStyle(.secondary)
                    }
                } else if !feedback.measured.isEmpty {
                    Text("可比较的片段太少，暂时无法判断。")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(feedback.status)
                        .font(.callout).foregroundStyle(.secondary)
                }
                if let coverage = feedback.turnCoverage {
                    if coverage.isIncomplete {
                        // The percent sign travels as an argument rather than being typed into the
                        // format string: a literal `%` there is parsed as a specifier and the sign
                        // is swallowed (it renders as "约 78，"), while `%%` would force every
                        // translator to escape it.
                        let percent = "\(coverage.percent)%"
                        Text("这一句唱到约 \(percent)，最后 \(String(format: "%.1f", coverage.trailingSilence)) 秒未检测到人声。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if coverage.voicedFraction >= 0.95 {
                        Text("这一句基本唱到结尾了。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else if feedback.turnSilent {
                    Text("这一轮没检测到人声，可确认麦克风后再试。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                DisclosureGroup("音高曲线与延迟", isExpanded: $showsDetails) {
                    VStack(alignment: .leading, spacing: 9) {
                        if let span = model.selected?.span { plot(span) }
                        Text("原唱音高从歌曲估算，伴奏可能影响结果。")
                            .font(.caption).foregroundStyle(.secondary)
                        if let assessment = feedback.assessment {
                            Text("典型偏差：\(Int(assessment.cents.rounded())) 音分")
                                .font(.caption.monospacedDigit())
                        }
                        HStack(spacing: PhraseControl.spacing) {
                            Text("输入延迟修正").font(.caption)
                            Slider(value: $feedback.deviceCorrection, in: -0.2...0.2, step: 0.005)
                                .frame(maxWidth: 140).accessibilityLabel("输入延迟修正")
                            Text(String(format: "%+.0f ms", feedback.deviceCorrection * 1000)).monospacedDigit().font(.caption)
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.callout)
            } else {
                Text(feedback.status)
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func actionText(for direction: PitchDeviationDirection) -> LocalizedStringKey {
        switch direction {
        case .low: return "重播先记住第一个字多高再进"
        case .high: return "开头起高了，像说话那样放下再找"
        case .matched: return "接近原唱，可试着关掉原唱"
        }
    }

    private func segmentText(_ segments: [PitchSegment]) -> String {
        let items = segments.enumerated().compactMap { index, segment -> String? in
            guard segment.direction != .matched else { return nil }
            let direction: LocalizedStringResource = segment.direction == .low ? "偏低" : "偏高"
            return LocalizedStringResource("第 \(index + 1) 段\(direction.inLocale(locale))").inLocale(locale)
        }
        return items.isEmpty ? "" : items.joined(separator: locale.identifier.hasPrefix("zh") || locale.identifier.hasPrefix("ja") || locale.identifier.hasPrefix("ko") ? "、" : ", ")
    }

    private func plot(_ span: Span) -> some View {
        let shifted = feedback.reference.map {
            PitchPoint(time: $0.time, frequency: $0.frequency * feedback.referenceShift, confidence: $0.confidence)
        }
        let hertz = (shifted + feedback.measured).map { log2($0.frequency) }
        let bottom = (hertz.min() ?? log2(90)) - 0.08
        let top = max(bottom + 0.4, (hertz.max() ?? log2(440)) + 0.08)
        return VStack(alignment: .leading, spacing: 5) {
            Canvas { ctx, size in
                var grid = Path()
                for row in 1..<4 {
                    let y = size.height * Double(row) / 4
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                ctx.stroke(grid, with: .color(.secondary.opacity(0.16)), lineWidth: 1)
                for (points, color) in [(shifted, accent), (feedback.measured, Color.orange)] {
                    var curve = Path()
                    var previous: Double?
                    for point in points {
                        let x = (point.time - span.start) / span.duration * size.width
                        let y = (top - log2(point.frequency)) / (top - bottom) * size.height
                        let target = CGPoint(x: x, y: y)
                        if let previous, point.time >= previous, point.time - previous < 0.14 { curve.addLine(to: target) }
                        else { curve.move(to: target); curve.addLine(to: CGPoint(x: x + 0.6, y: y)) }
                        previous = point.time
                    }
                    ctx.stroke(curve, with: .color(color), style: StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(height: 59)
            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
            .accessibilityLabel("原唱参考与麦克风音高曲线")
            HStack(spacing: 14) {
                legend("原唱参考（从当前音频估算）", color: accent)
                legend("我的音高", color: .orange)
            }.font(.caption)
        }
    }

    private func legend(_ title: LocalizedStringKey, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(title)
        }
    }
}
