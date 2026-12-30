import Foundation

/// Three steps of the breathing turn while the replay leaves room to sing.
public enum PracticeTurnStage: String, CaseIterable, Sendable {
    case inhale, sing, release
}

/// The user's own mark for a phrase. `nil` means not practised yet.
public enum PhrasePracticeState: String, Codable, CaseIterable, Sendable {
    case notStarted, practicing, passed

    /// A mark written by a newer build is read as "not started" instead of throwing,
    /// because one unknown string would otherwise fail the whole `Library.json`
    /// decode and push the session into write protection.
    public init(from decoder: Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(Self.init(rawValue:)) ?? .notStarted
    }

    public var next: PhrasePracticeState {
        switch self {
        case .notStarted: return .practicing
        case .practicing: return .passed
        case .passed: return .notStarted
        }
    }
}

public enum PitchDeviationDirection: String, Codable, Sendable {
    case low, matched, high

    public static let thresholdCents = 25.0

    /// Same leniency as `PhrasePracticeState`: an unreadable direction must not
    /// invalidate the stored library.
    public init(from decoder: Decoder) throws {
        let raw = try? decoder.singleValueContainer().decode(String.self)
        self = raw.flatMap(Self.init(rawValue:)) ?? .matched
    }

    public static func classify(cents: Double) -> PitchDeviationDirection {
        if cents < -thresholdCents { return .low }
        if cents > thresholdCents { return .high }
        return .matched
    }
}

public struct PhrasePracticeRecord: Codable, Equatable, Sendable {
    public var count: Int
    public var lastDirection: PitchDeviationDirection
    public var date: Date

    public init(count: Int = 1, lastDirection: PitchDeviationDirection, date: Date = .now) {
        self.count = count
        self.lastDirection = lastDirection
        self.date = date
    }

    public mutating func record(cents: Double, date: Date = .now) {
        // A non-finite comparison never counts and never turns into "matched".
        guard cents.isFinite else { return }
        if count < Int.max { count += 1 }
        lastDirection = PitchDeviationDirection.classify(cents: cents)
        self.date = date
    }
}

/// Counts repetitions and time on one phrase. Never persisted; the caller resets
/// it when the phrase changes or playback pauses.
public struct PracticeLoopTracker: Equatable, Sendable {
    public static let loopThreshold = 5
    public static let durationThreshold: Double = 180

    public private(set) var phraseID: UUID?
    public private(set) var loops = 0
    public private(set) var seconds = 0.0

    public init() {}

    public var shouldSuggestBreak: Bool {
        phraseID != nil && (loops >= Self.loopThreshold || seconds >= Self.durationThreshold)
    }

    public mutating func reset() {
        phraseID = nil
        loops = 0
        seconds = 0
    }

    public mutating func recordLoop(phraseID: UUID) {
        prepare(phraseID)
        loops += 1
    }

    public mutating func recordPlayback(phraseID: UUID?, seconds elapsed: Double) {
        guard let phraseID, elapsed.isFinite, elapsed > 0 else { return }
        prepare(phraseID)
        seconds += min(elapsed, 2)
    }

    private mutating func prepare(_ id: UUID) {
        guard phraseID != id else { return }
        phraseID = id
        loops = 0
        seconds = 0
    }
}

/// How much of the waiting window contained a voice. Used only for a neutral
/// "how far did you sing" hint, never to conclude anything about breath.
public struct TurnCoverage: Equatable, Sendable {
    public let voicedFraction: Double
    public let trailingSilence: Double

    public init(voicedFraction: Double, trailingSilence: Double) {
        // NaN is "no measurement"; infinities clamp like any other out-of-range value.
        self.voicedFraction = voicedFraction.isNaN ? 0 : min(1, max(0, voicedFraction))
        self.trailingSilence = trailingSilence.isNaN ? 0 : max(0, trailingSilence)
    }

    public var percent: Int { Int((voicedFraction * 100).rounded()) }

    public var isIncomplete: Bool {
        voicedFraction > 0 && voicedFraction < 0.95 && trailingSilence >= 0.35
    }
}

public struct PhraseVocalRange: Equatable, Sendable {
    public let lowFrequency: Double
    public let highFrequency: Double
    public let lowNote: String
    public let highNote: String
    public let spanSemitones: Int
    public let frameCount: Int

    public init(lowFrequency: Double, highFrequency: Double, lowNote: String, highNote: String,
                spanSemitones: Int, frameCount: Int) {
        self.lowFrequency = lowFrequency
        self.highFrequency = highFrequency
        self.lowNote = lowNote
        self.highNote = highNote
        self.spanSemitones = spanSemitones
        self.frameCount = frameCount
    }
}

public enum VocalRangeAnalyzer {
    /// Matches the ~55 ms hop used when reading the reference pitch curve.
    public static let hop = 0.055
    public static let minimumCoverage = 0.40
    /// The practice playback never transposes beyond an octave, so a larger
    /// suggestion would be silently clamped by `Practice.effectiveTranspose`.
    public static let maximumDrop = 12

    public static func noteName(forFrequency frequency: Double) -> String {
        guard frequency.isFinite, frequency > 0 else { return "—" }
        let midi = Int((69 + 12 * log2(frequency / 440)).rounded())
        let names = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        let index = ((midi % 12) + 12) % 12
        return "\(names[index])\(midi / 12 - 1)"
    }

    public static func summarize(points: [PitchPoint], span: Span) -> PhraseVocalRange? {
        guard span.duration > 0.08 else { return nil }
        let inside = points
            .filter { $0.time >= span.start && $0.time <= span.end && $0.frequency.isFinite && $0.frequency > 0 }
            .sorted { $0.time < $1.time }
        let expected = max(1, span.duration / hop)
        guard Double(inside.count) >= minimumCoverage * expected else { return nil }
        let frequencies = inside.map(\.frequency).sorted()
        let low = frequencies[Int(Double(frequencies.count - 1) * 0.10)]
        let high = frequencies[Int(Double(frequencies.count - 1) * 0.90)]
        guard low > 0, high >= low else { return nil }
        let semitones = Int((12 * log2(high / low)).rounded())
        return PhraseVocalRange(lowFrequency: low, highFrequency: high,
                                lowNote: noteName(forFrequency: low), highNote: noteName(forFrequency: high),
                                spanSemitones: max(0, semitones), frameCount: inside.count)
    }

    /// Returns the semitone change (negative = lower) that brings the phrase's
    /// top note down to the highest note the user has sung comfortably.
    public static func suggestedTranspose(range: PhraseVocalRange, comfortableHigh: Double?, maxDrop: Int = 4) -> Int? {
        guard let comfortableHigh, comfortableHigh.isFinite, comfortableHigh > 0,
              range.highFrequency.isFinite, range.highFrequency > comfortableHigh, maxDrop > 0 else { return nil }
        let semitones = 12 * log2(range.highFrequency / comfortableHigh)
        guard semitones.isFinite else { return nil }
        // An exact 3-semitone gap lands a hair above 3.0 in floating point, so a bare
        // `ceil` would suggest one semitone too many. The tolerance is 1e-6 of a
        // semitone (1/6000 of a cent), far below anything audible.
        let needed = (semitones - 1e-6).rounded(.up)
        let drop = min(Double(min(maxDrop, maximumDrop)), max(1, needed))
        return -Int(drop)
    }
}

public struct BreathCueEvidence: Sendable {
    public var wordTimes: [Double]
    public var vocalLevels: [Float]?
    public var vocalStep: Double
    public var pitchPoints: [PitchPoint]

    public init(wordTimes: [Double] = [], vocalLevels: [Float]? = nil, vocalStep: Double = 0.01,
                pitchPoints: [PitchPoint] = []) {
        self.wordTimes = wordTimes
        self.vocalLevels = vocalLevels
        self.vocalStep = vocalStep
        self.pitchPoints = pitchPoints
    }
}

/// Finds likely in-phrase breathing points from independent evidence. Without
/// agreeing evidence it returns no cues.
public enum BreathCueAnalyzer {
    public static func cues(in span: Span, evidence: BreathCueEvidence) -> [Double] {
        guard span.start.isFinite, span.end.isFinite, span.duration.isFinite, span.duration >= 1.2 else { return [] }
        let margin = min(0.35, span.duration * 0.15)
        let lower = span.start + margin
        let upper = span.end - margin
        guard upper > lower else { return [] }

        var candidates: [(time: Double, score: Int)] = []

        // 1. Gaps between word-level timestamps of at least 0.30 s.
        let words = evidence.wordTimes.filter(\.isFinite).sorted()
        for (previous, following) in zip(words, words.dropFirst()) where following - previous >= 0.30 {
            let middle = (previous + following) / 2
            if middle > lower, middle < upper { candidates.append((middle, 1)) }
        }

        // 2. Sustained quiet vocal band inside the phrase.
        if let levels = evidence.vocalLevels, evidence.vocalStep.isFinite, evidence.vocalStep >= 0.001,
           levels.count > 20 {
            let step = evidence.vocalStep
            // Clamp in `Double` space first: a tiny step or a start time before 0 s
            // would otherwise index out of the buffer.
            let first = Int(min(Double(levels.count - 1), max(0, (span.start / step).rounded(.up))))
            let last = Int(min(Double(levels.count - 1), max(0, (span.end / step).rounded(.down))))
            if last > first + 8 {
                let sorted = levels[first...last].sorted()
                let strong = sorted[Int(Double(sorted.count - 1) * 0.75)]
                if strong >= 0.008 {
                    let threshold = max(0.0025, strong * 0.22)
                    var runStart: Int?
                    for bin in first...last {
                        if levels[bin] < threshold {
                            if runStart == nil { runStart = bin }
                        } else if let begin = runStart {
                            let duration = Double(bin - begin) * step
                            let middle = Double(begin + bin) / 2 * step
                            if duration >= 0.16, middle > lower, middle < upper {
                                candidates.append((middle, 2))
                            }
                            runStart = nil
                        }
                    }
                }
            }
        }

        // 3. Just before the phrase's voice climbs toward its 90th-percentile pitch.
        let pitches = evidence.pitchPoints
            .filter { $0.time >= span.start && $0.time <= span.end && $0.frequency > 0 && $0.confidence >= 0.70 }
            .sorted { $0.time < $1.time }
        if pitches.count >= 6 {
            let sorted = pitches.map(\.frequency).sorted()
            let high = sorted[Int(Double(sorted.count - 1) * 0.90)]
            for index in 1..<pitches.count where pitches[index].frequency >= high {
                let candidate = pitches[index].time - 0.18
                guard candidate > lower, candidate < upper else { continue }
                let hadLowerPitch = pitches[..<index].contains {
                    $0.time >= candidate - 0.70 && $0.time < candidate + 0.10 && $0.frequency < high * 0.94
                }
                if hadLowerPitch {
                    candidates.append((candidate, 1))
                    break
                }
            }
        }

        guard !candidates.isEmpty else { return [] }
        candidates.sort { $0.time < $1.time }
        // Merge candidates that point to the same breath.
        var merged: [(time: Double, score: Int)] = []
        for candidate in candidates {
            if let last = merged.last, candidate.time - last.time < 0.35 {
                let total = last.score + candidate.score
                let weighted = (last.time * Double(last.score) + candidate.time * Double(candidate.score)) / Double(total)
                merged[merged.count - 1] = (weighted, total)
            } else {
                merged.append(candidate)
            }
        }
        let accepted = merged.filter { $0.score >= 2 }.sorted { $0.score > $1.score }
        var chosen: [Double] = []
        for cue in accepted where chosen.allSatisfy({ abs($0 - cue.time) >= 0.8 }) {
            chosen.append(cue.time)
            if chosen.count == 2 { break }
        }
        return chosen.sorted()
    }
}

/// Synthesises a soft "ng" guide tone from the reference pitch curve: a
/// phase-continuous sine stepped every 20 ms, played slower and transposed.
public enum GuideToneSynthesizer {
    public static let stepDuration = 0.020
    public static let slowRate = 0.75
    public static let amplitude = 0.22
    /// A phrase longer than this is not given a guide tone: rendering it up front
    /// would allocate tens of megabytes for audio nobody asked to hear whole.
    public static let maximumSpanDuration = 30.0
    /// Hard ceiling on the rendered buffer (~8 MB of `Float`).
    public static let maximumSamples = 2_000_000

    public static func samples(reference: [PitchPoint], span: Span, transpose: Int = 0,
                               slowRate: Double = GuideToneSynthesizer.slowRate,
                               sampleRate: Double = 44_100) -> [Float] {
        guard sampleRate.isFinite, sampleRate > 0,
              slowRate.isFinite, slowRate > 0,
              span.start.isFinite, span.end.isFinite, span.duration.isFinite,
              span.duration > 0.08, span.duration <= maximumSpanDuration else { return [] }
        let usable = reference
            .filter { $0.frequency.isFinite && $0.frequency > 0 && $0.time >= span.start - 0.05 && $0.time <= span.end + 0.05 }
            .sorted { $0.time < $1.time }
        guard usable.count >= 5 else { return [] }
        let estimated = span.duration / slowRate * sampleRate
        guard estimated.isFinite, estimated <= Double(maximumSamples) else { return [] }
        let totalSamples = Int(estimated.rounded())
        guard totalSamples > 16 else { return [] }
        let shift = pow(2, Double(max(-12, min(12, transpose))) / 12)

        func frequency(at mediaTime: Double) -> Double {
            if mediaTime <= usable[0].time { return usable[0].frequency }
            guard mediaTime < usable[usable.count - 1].time else { return usable[usable.count - 1].frequency }
            var low = 0
            var high = usable.count - 1
            while high - low > 1 {
                let middle = (low + high) / 2
                if usable[middle].time <= mediaTime { low = middle } else { high = middle }
            }
            let a = usable[low]
            let b = usable[high]
            let fraction = (mediaTime - a.time) / max(1e-6, b.time - a.time)
            let logFrequency = log2(a.frequency) + (log2(b.frequency) - log2(a.frequency)) * fraction
            return pow(2, logFrequency)
        }

        var output = [Float](repeating: 0, count: totalSamples)
        let stepSamples = max(1, Int((stepDuration * sampleRate).rounded()))
        var phase = 0.0
        var cursor = 0
        while cursor < totalSamples {
            let end = min(totalSamples, cursor + stepSamples)
            let first = frequency(at: span.start + Double(cursor) / sampleRate * slowRate) * shift
            let last = frequency(at: span.start + Double(end) / sampleRate * slowRate) * shift
            let divisor = Double(max(1, end - cursor - 1))
            for index in cursor..<end {
                let t = Double(index - cursor) / divisor
                let frequency = first + (last - first) * t
                phase += 2 * Double.pi * frequency / sampleRate
                phase.formTruncatingRemainder(dividingBy: 2 * Double.pi)
                output[index] = Float(sin(phase) * amplitude)
            }
            cursor = end
        }
        let fade = min(totalSamples / 2, Int(sampleRate * 0.012))
        if fade > 0 {
            for index in 0..<fade {
                let gain = Float(index) / Float(fade)
                output[index] *= gain
                output[totalSamples - 1 - index] *= gain
            }
        }
        return output
    }
}

public enum PracticeDay {
    public static func key(for date: Date = .now, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// Lightweight local self-check timers for breath support. No microphone and no storage.
public enum BreathSelfCheckExercise: String, CaseIterable, Sendable {
    case hiss, vowel

    public var targetSeconds: Int {
        switch self {
        case .hiss: return 25
        case .vowel: return 30
        }
    }
}
