import Foundation

public struct Span: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double

    public init(_ start: Double, _ end: Double) {
        self.start = start
        self.end = end
    }

    public var duration: Double { end - start }

    public func bounded(by duration: Double) -> Span? {
        guard start.isFinite, end.isFinite, duration.isFinite else { return nil }
        let result = Span(max(0, start), min(duration, end))
        return result.duration >= 0.04 ? result : nil
    }
}

public enum BoundarySource: String, Codable, Sendable {
    case supplied, estimated, aligned, uncertain, manual
}

public struct SourceLine: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var number: Int
    public var paragraph: Int
    public var text: String
    public var start: Double?
    public var end: Double?
    public var words: [Double] = []
    public var translation: String?
    public var reviewIssue: String?

    public init(number: Int, paragraph: Int, text: String, start: Double? = nil, end: Double? = nil, words: [Double] = []) {
        self.number = number
        self.paragraph = paragraph
        self.text = text
        self.start = start
        self.end = end
        self.words = words
    }
}

public struct Phrase: Codable, Equatable, Identifiable, Sendable {
    public var id = UUID()
    public var sourceIDs: [UUID]
    public var text: String
    public var span: Span?
    public var source: BoundarySource
    public var confidence: Double?
    public var issue: String?
    public var language: SongLanguage?
    public var translation: String?
    public var timingShiftedAsGroup: Bool?
    // Optional practice metadata. All fields stay optional so older Library.json
    // files continue to decode without migration.
    public var practiceState: PhrasePracticeState?
    public var hardMarkedAt: Date?
    public var breathCues: [Double]?
    public var practiceRecord: PhrasePracticeRecord?

    public init(sourceIDs: [UUID], text: String, span: Span?, source: BoundarySource, issue: String? = nil) {
        self.sourceIDs = sourceIDs
        self.text = text
        self.span = span
        self.source = source
        self.issue = issue
    }
}

public enum SongLanguage: String, Codable, CaseIterable, Sendable {
    case auto, zh, ja, en, ko, mixed
}

public enum TextEncoding: String, CaseIterable, Codable, Sendable {
    case automatic, utf8, utf16, gb18030, shiftJIS, korean, windows1252
}

public struct Lyrics: Codable, Sendable {
    public var filename: String
    public var format: String
    public var encoding: TextEncoding
    public var original: String
    public var lines: [SourceLine]
    public var warnings: [String]
    package var firstInvalidSubtitleLine: Int?

    public var isCalibratedLRC: Bool { format == "lrc" && CalibratedLRC.recognizes(original) }
}

public struct Practice: Codable, Sendable {
    public static let defaultTailPadding = 0.30
    public static let tightJoinGap = 0.36
    public var speed: Double = 1
    public var loop = true
    public var repeatCount = 0
    public var lead: Double = 0
    public var tailPadding: Double?
    public var gap: Double = 1
    public var gapDefaultVersion: Int? = 1
    public var waitForFullPhrase: Bool?
    public var wholeSong: Bool?
    public var transpose: Int?
    public var effectiveLead: Double { min(1, max(0, lead)) }
    public var effectiveTailPadding: Double { min(1, max(0, tailPadding ?? Self.defaultTailPadding)) }
    public var effectiveTranspose: Int { max(-12, min(12, transpose ?? 0)) }

    public init() {}

    public func repeatGap(for span: Span) -> Double {
        guard waitForFullPhrase == true, speed.isFinite, speed > 0 else { return gap }
        return max(1, span.duration / speed)
    }

    /// Waiting room for singing a whole phrase, measured against the audio that
    /// actually plays (including lead-in and tail padding) rather than the lyric span alone.
    public func repeatGap(forPlayed played: Span, lyric: Span) -> Double {
        guard waitForFullPhrase == true, speed.isFinite, speed > 0 else { return gap }
        // The gap is measured in wall-clock seconds. Replaying `played` at `speed`
        // takes played.duration / speed; singing the lyric at a natural pace keeps
        // lyric.duration even when the recording is slowed down or sped up.
        // A non-finite duration (a broken span) must not poison the returned wait.
        let playedDuration = played.duration.isFinite ? max(0, played.duration) : 0
        let lyricDuration = lyric.duration.isFinite ? max(0, lyric.duration) : 0
        let coverPlayback = playedDuration / speed
        let coverSinging = lyricDuration
        return max(1, max(coverPlayback, coverSinging))
    }

    public func turnStage(at now: Date, began: Date, waitUntil: Date) -> PracticeTurnStage {
        let total = waitUntil.timeIntervalSince(began)
        guard total > 0.05 else { return .sing }
        let fraction = min(1, max(0, now.timeIntervalSince(began) / total))
        if fraction < 0.35 { return .inhale }
        if fraction < 0.80 { return .sing }
        return .release
    }

    public func playbackSpan(in phrases: [Phrase], at index: Int, duration: Double) -> Span? {
        guard phrases.indices.contains(index), let span = phrases[index].span?.bounded(by: duration) else { return nil }
        let previousEnd = phrases[..<index].reversed().lazy.compactMap { $0.span?.bounded(by: duration) }.first?.end
        let nextStart = phrases[(index + 1)...].lazy.compactMap { $0.span?.bounded(by: duration) }.first?.start
        let leadPadding = 0.85 + effectiveLead
        let tailPadding = effectiveTailPadding

        func sharedCut(after end: Double, before start: Double) -> Double? {
            guard end <= start else { return nil }
            let requestedStart = max(end, start - leadPadding)
            let requestedEnd = min(start, end + tailPadding)
            guard requestedStart < requestedEnd else { return nil }
            return requestedStart + (requestedEnd - requestedStart) / 2
        }

        // Split only the requested padding that would play twice. Existing sung ranges keep their boundaries.
        let lower = previousEnd.map { neighbor in
            sharedCut(after: neighbor, before: span.start) ?? min(span.start, neighbor)
        } ?? 0
        let upper = nextStart.map { neighbor in
            sharedCut(after: span.end, before: neighbor) ?? max(span.end, neighbor)
        } ?? duration
        let start = max(0, span.start - leadPadding, lower)
        let end = min(duration, span.end + tailPadding, upper)
        return Span(start, end)
    }
}

public struct Song: Codable, Identifiable, Sendable {
    public var id: String
    public var audioURL: URL
    public var sourceAudioURL: URL?
    public var duration: Double
    public var lyrics: Lyrics?
    public var phrases: [Phrase] = []
    public var selected: UUID?
    public var position: Double = 0
    public var language: SongLanguage = .auto
    public var detectedLanguage: SongLanguage?
    public var cantonesePronunciation: Bool?
    public var lyricLayoutVersion: Int?
    public var vocalReferenceURL: URL?
    public var settings = Practice()
    public var analysis: AlignmentRecord?
    package var pendingCalibrationWrite: PendingCalibrationWrite?
    package var calibrationReceipt: String?
    package var unchangedAutomaticReviewReceipt: String?

    public var originalAudioURL: URL { sourceAudioURL ?? audioURL }
    public var title: String { originalAudioURL.deletingPathExtension().lastPathComponent }

    public init(id: String, audioURL: URL, duration: Double) {
        self.id = id
        self.audioURL = audioURL
        self.duration = duration
    }
}

package struct PendingCalibrationWrite: Codable, Sendable {
    package let previousDigest: String?

    package init(previousDigest: String?) {
        self.previousDigest = previousDigest
    }
}

public struct AlignmentRecord: Codable, Sendable {
    public var backend: String
    public var date: Date
    public var phrases: [Phrase]
    public var unmatchedAudio: [Span]?
    public var timingVersion: Int?

    public init(backend: String, date: Date = .now, phrases: [Phrase], unmatchedAudio: [Span]? = nil, timingVersion: Int? = nil) {
        self.backend = backend
        self.date = date
        self.phrases = phrases
        self.unmatchedAudio = unmatchedAudio
        self.timingVersion = timingVersion
    }
}

public struct Library: Codable, Sendable {
    public var songs: [Song] = []
    public var current: String?
    /// Seconds practiced per local calendar day (`yyyy-MM-dd`). Optional for old files.
    public var practiceLog: [String: Int]?
    /// A recovered or missing library may have left its only audio copies behind.
    /// Keep unreferenced decoded entries across saves and launches for manual recovery.
    package var preserveUnreferencedDecodedAudio: Bool?

    public init() {}

    public static func load(from url: URL) throws -> Library {
        guard FileManager.default.fileExists(atPath: url.path) else { return Library() }
        return try JSONDecoder().decode(Library.self, from: Data(contentsOf: url))
    }

    /// Reads the library without ever discarding a damaged file. When the
    /// stored JSON cannot be decoded as a whole, the raw bytes are copied to a
    /// timestamped sibling and each song is decoded on its own so one broken
    /// entry no longer locks the rest of the library out.
    public static func loadRecovering(from url: URL, now: Date = .now) -> LibraryLoadResult {
        guard FileManager.default.fileExists(atPath: url.path) else { return LibraryLoadResult(library: Library()) }
        do {
            return LibraryLoadResult(library: try load(from: url))
        } catch {
            guard let data = try? Data(contentsOf: url), let backup = backupDamagedFile(at: url, data: data, now: now) else {
                return LibraryLoadResult(library: Library(), error: error)
            }
            let recovered = recover(from: data)
            return LibraryLoadResult(library: recovered.library, backupURL: backup, skippedSongs: recovered.skipped, error: error)
        }
    }

    private static func backupDamagedFile(at url: URL, data: Data, now: Date) -> URL? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let directory = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        let stamp = formatter.string(from: now)
        var candidate = directory.appending(path: "\(base).corrupt-\(stamp).json")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appending(path: "\(base).corrupt-\(stamp)-\(suffix).json")
            suffix += 1
        }
        do {
            try data.write(to: candidate, options: .atomic)
            return candidate
        } catch {
            return nil
        }
    }

    private static func recover(from data: Data) -> (library: Library, skipped: Int) {
        var library = Library()
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return (library, 0) }
        var skipped = 0
        if let rawSongs = object["songs"] as? [Any] {
            for raw in rawSongs {
                guard let dictionary = raw as? [String: Any],
                      let songData = try? JSONSerialization.data(withJSONObject: dictionary),
                      let song = try? JSONDecoder().decode(Song.self, from: songData) else {
                    skipped += 1
                    continue
                }
                library.songs.append(song)
            }
        } else if object["songs"] != nil {
            skipped = 1
        }
        if let current = object["current"] as? String, library.songs.contains(where: { $0.id == current }) {
            library.current = current
        }
        if let log = object["practiceLog"] as? [String: Any] {
            var practiceLog: [String: Int] = [:]
            for (day, value) in log {
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { continue }
                let doubleValue = number.doubleValue
                if doubleValue.isFinite, doubleValue == doubleValue.rounded(),
                   doubleValue >= 0, doubleValue <= Double(Int.max) {
                    practiceLog[day] = number.intValue
                }
            }
            if !practiceLog.isEmpty { library.practiceLog = practiceLog }
        }
        return (library, skipped)
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

public struct LibraryLoadResult: Sendable {
    public var library: Library
    /// Timestamped copy of the undecodable file, when one was written.
    public var backupURL: URL?
    public var skippedSongs: Int
    /// Non-nil when the stored file could not be decoded as a whole.
    public var error: (any Error)?

    public init(library: Library, backupURL: URL? = nil, skippedSongs: Int = 0, error: (any Error)? = nil) {
        self.library = library
        self.backupURL = backupURL
        self.skippedSongs = skippedSongs
        self.error = error
    }
}
