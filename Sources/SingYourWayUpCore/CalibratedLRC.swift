import CryptoKit
import Foundation

/// A portable copy of the practice lyrics. Enhanced LRC tags carry both ends of each phrase.
public enum CalibratedLRC {
    private static let marker = "[singyourwayup:1:"
    private static let recognizedMarkers = [marker, ApplicationIdentity.legacyCalibrationMarker]
    private static let untimed = "[psline:"
    private static let translation = "[pstr:"
    private static let review = "[psreview:"
    private static let timed = /^\[(\d{1,4}:\d{2}(?:[.:]\d{1,3})?)\](?:<\d{1,4}:\d{2}(?:[.:]\d{1,3})?>)?(.*?)(?:<(\d{1,4}:\d{2}(?:[.:]\d{1,3})?)>)?$/

    public static func destination(for song: Song) -> URL {
        song.originalAudioURL.deletingPathExtension().appendingPathExtension("lrc")
    }

    public static func hasPracticeTiming(_ song: Song) -> Bool {
        song.analysis != nil || song.lyrics?.isCalibratedLRC == true || song.phrases.contains {
            $0.source == .manual || $0.source == .aligned || $0.timingShiftedAsGroup == true
        }
    }

    public static func data(for song: Song) -> Data {
        var rows: [String] = []
        let language = song.language == .auto ? song.detectedLanguage : song.language
        for phrase in song.phrases {
            let text = escaped(JapaneseReading.applies(to: phrase, trackLanguage: language)
                               ? JapaneseReading.annotatedLyric(phrase.text) : phrase.text)
            if let span = phrase.span?.bounded(by: song.duration), let start = timeTag(span.start), let end = timeTag(span.end) {
                rows.append("[\(start)]<\(start)>\(text)<\(end)>")
            } else {
                rows.append(untimed + text + "]")
            }
            if let text = phrase.translation { rows.append(translation + escaped(text) + "]") }
            if phrase.source == .uncertain || (phrase.span == nil && phrase.issue != nil) {
                rows.append(review + escaped(phrase.issue ?? "待校准") + "]")
            }
        }
        let body = Data((rows.joined(separator: "\n") + "\n").utf8)
        return Data((signature(body, songID: song.id) + "\n").utf8) + body
    }

    /// Updates the portable timing and review fields without replacing the imported source or edited text.
    package static func updatingTimings(of song: Song, from sidecar: Data) -> [Phrase]? {
        guard song.pendingCalibrationWrite == nil, recordingMatches(sidecar, songID: song.id) == true else { return nil }
        let lines = read(String(decoding: sidecar, as: UTF8.self))
        guard lines.count == song.phrases.count else { return nil }
        var updated = song.phrases
        for (index, line) in lines.enumerated() {
            let current = song.phrases[index]
            guard line.translation == current.translation,
                  JapaneseReading.writtenForm(line.text) == JapaneseReading.writtenForm(current.text) else { return nil }
            let span: Span?
            switch (line.start, line.end) {
            case let (start?, end?):
                let range = Span(start, end)
                // The export rounds to milliseconds, including at the last sample of a track.
                guard end <= song.duration + 0.0005, let bounded = range.bounded(by: song.duration) else { return nil }
                span = bounded
            case (nil, nil): span = nil
            default: return nil
            }
            let previous = current.span.flatMap { $0.bounded(by: song.duration) }
            let sameTiming = previous.flatMap { old in
                span.map { timeTag(old.start) == timeTag($0.start) && timeTag(old.end) == timeTag($0.end) }
            } ?? (previous == span)
            let currentReview = current.source == .uncertain || (current.span == nil && current.issue != nil)
                ? current.issue ?? "待校准" : nil
            guard !sameTiming || line.reviewIssue != currentReview else { continue }
            updated[index].span = sameTiming ? current.span : span
            updated[index].source = line.reviewIssue != nil || span == nil ? .uncertain : .manual
            updated[index].issue = line.reviewIssue
            updated[index].confidence = nil
            updated[index].timingShiftedAsGroup = nil
        }
        return updated == song.phrases ? nil : updated
    }

    /// Replaces the generated copy only after safeguarding any independent or externally edited lyrics.
    @discardableResult
    public static func save(_ song: Song) throws -> URL? {
        try save(song, replacingDigest: nil)
    }

    package static func pendingWrite(for song: Song) -> PendingCalibrationWrite {
        let url = destination(for: song)
        let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let previous = size.flatMap { $0 <= 8 * 1024 * 1024 ? try? existingFile(at: url) : nil }
        return PendingCalibrationWrite(previousDigest: previous.map(digest))
    }

    package static func retryPendingWrite(_ song: Song) throws -> URL? {
        guard let expected = song.pendingCalibrationWrite?.previousDigest else { throw CalibratedLRCError.sidecarChanged }
        return try save(song, replacingDigest: expected)
    }

    private static func save(_ song: Song, replacingDigest: String?) throws -> URL? {
        guard !song.phrases.isEmpty else { return nil }
        let url = destination(for: song)
        let updated = data(for: song)
        let previous = try existingFile(at: url)
        guard previous != updated else { return nil }
        if let replacingDigest, previous.map(digest) != replacingDigest { throw CalibratedLRCError.sidecarChanged }
        var backup: URL?
        if let previous {
            switch recordingMatches(previous, songID: song.id) {
            case true?: break
            case false?: throw CalibratedLRCError.recordingMismatch
            case nil: backup = try backUp(previous, at: url)
            }
        }
        guard try existingFile(at: url) == previous else { throw CocoaError(.fileWriteUnknown) }
        try updated.write(to: url, options: .atomic)
        return backup
    }

    /// Recreate a missing export on reopen without changing a file created or edited elsewhere.
    public static func restoreMissingFile(for song: Song) throws {
        guard !song.phrases.isEmpty else { return }
        let destination = destination(for: song)
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else { return }
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".singyourwayup-\(UUID()).lrc")
        defer { try? manager.removeItem(at: staging) }
        try data(for: song).write(to: staging, options: .atomic)
        do {
            try manager.moveItem(at: staging, to: destination)
        } catch CocoaError.fileWriteFileExists {
            // Another writer created the sidecar while this copy was being prepared.
        }
    }

    package static func replaceSourceFile(at url: URL, previous: Data, with replacement: Data) throws -> URL {
        guard try existingFile(at: url) == previous else { throw CocoaError(.fileWriteUnknown) }
        let backup = try backUp(previous, at: url)
        guard try existingFile(at: url) == previous else { throw CocoaError(.fileWriteUnknown) }
        try replacement.write(to: url, options: .atomic)
        return backup
    }

    static func recognizes(_ text: String) -> Bool { recognizedMarkers.contains { text.hasPrefix($0) } }

    static func recognizes(_ bytes: Data) -> Bool {
        let content = bytes.starts(with: [0xef, 0xbb, 0xbf]) ? bytes.dropFirst(3) : bytes
        return recognizedMarkers.contains { content.starts(with: $0.utf8) }
    }

    /// Returns nil for independent or edited files without an intact SingYourWayUp signature.
    public static func recordingMatches(_ data: Data, songID: String) -> Bool? {
        let content = data.starts(with: [0xef, 0xbb, 0xbf]) ? data.dropFirst(3) : data
        guard let matchedMarker = recognizedMarkers.first(where: { content.starts(with: $0.utf8) }),
              let newline = content.firstIndex(of: 0x0a) else { return nil }
        let header = String(decoding: content[..<newline], as: UTF8.self)
        guard header.hasSuffix("]") else { return nil }
        let fields = header.dropFirst(matchedMarker.count).dropLast().split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 2, fields[0].utf8.count == 64,
              fields[0].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              fields[1] == digest(Data(content[content.index(after: newline)...])) else { return nil }
        return fields[0] == digest(Data(songID.utf8))
    }

    static func read(_ text: String) -> [SourceLine] {
        var lines: [SourceLine] = []
        for (index, row) in text.components(separatedBy: "\n").enumerated() {
            if let match = row.wholeMatch(of: timed), let start = LyricImport.lrcSeconds(match.1) {
                let end = match.3.flatMap { LyricImport.lrcSeconds($0) }
                lines.append(SourceLine(number: index + 1, paragraph: 0, text: unescaped(String(match.2)), start: start, end: end))
            } else if row.hasPrefix(untimed), row.hasSuffix("]") {
                let lyric = String(row.dropFirst(untimed.count).dropLast())
                lines.append(SourceLine(number: index + 1, paragraph: 0, text: unescaped(lyric)))
            } else if row.hasPrefix(translation), row.hasSuffix("]"), !lines.isEmpty {
                lines[lines.count - 1].translation = unescaped(String(row.dropFirst(translation.count).dropLast()))
            } else if row.hasPrefix(review), row.hasSuffix("]"), !lines.isEmpty {
                lines[lines.count - 1].reviewIssue = unescaped(String(row.dropFirst(review.count).dropLast()))
            }
        }
        return lines
    }

    private static func timeTag(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds >= 0, seconds < 600_000 else { return nil }
        let milliseconds = Int((seconds * 1_000).rounded())
        guard milliseconds < 600_000_000 else { return nil }
        return String(format: "%02d:%02d.%03d", milliseconds / 60_000, (milliseconds / 1_000) % 60, milliseconds % 1_000)
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r", with: "\\r").replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func unescaped(_ text: String) -> String {
        text.replacing(/\\([\\nr])/) { match in
            switch match.output.1 {
            case "n": return "\n"
            case "r": return "\r"
            default: return "\\"
            }
        }
    }

    private static func signature(_ body: Data, songID: String) -> String {
        marker + digest(Data(songID.utf8)) + ":" + digest(body) + "]"
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func existingFile(at url: URL) throws -> Data? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileWriteInvalidFileName) }
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        }
    }

    private static func backUp(_ data: Data, at url: URL) throws -> URL {
        let base = url.deletingPathExtension()
        var ordinal = 1
        while true {
            let suffix = (ordinal == 1 ? "original" : "original-\(ordinal)") + "." + url.pathExtension
            let backup = base.appendingPathExtension(suffix)
            do {
                try data.write(to: backup, options: .withoutOverwriting)
                return backup
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                if (try? existingFile(at: backup)) == data { return backup }
                ordinal += 1
            }
        }
    }
}

public enum CalibratedLRCError: LocalizedFailure {
    case recordingMismatch, sidecarChanged

    public var errorDescription: String? { String(localized: presentationText) }

    package var presentationText: LocalizedStringResource {
        switch self {
        case .recordingMismatch: return "同名的校准歌词属于另一份录音。两份录音使用不同的文件名后即可各自保存。"
        case .sidecarChanged: return "同名 LRC 中的时间与曲库记录不同，两个版本均已保留。"
        }
    }
}
