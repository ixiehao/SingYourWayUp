import CoreFoundation
import Foundation

public enum LyricError: LocalizedFailure {
    case encoding, empty, unsupported

    public var errorDescription: String? { String(localized: presentationText) }

    package var presentationText: LocalizedStringResource {
        switch self {
        case .encoding: return "无法识别歌词编码。请在「打开歌词」中选择编码后重试。"
        case .empty: return "文件中没有可导入的歌词行。"
        case .unsupported: return "支持 LRC、TXT、SRT、VTT 和 Markdown 歌词。"
        }
    }
}

public enum LyricImport {
    public static let extensions = ["lrc", "txt", "srt", "vtt", "md", "markdown"]

    public static func parse(_ data: Data, filename: String, encoding: TextEncoding = .automatic) throws -> Lyrics {
        let format = URL(fileURLWithPath: filename).pathExtension.lowercased()
        let calibrated = format == "lrc" && CalibratedLRC.recognizes(data)
        let (original, decoded) = try decode(data, encoding: calibrated ? .utf8 : encoding)
        let normalized = original.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var invalidSubtitleLines: [Int] = []
        let lines: [SourceLine]
        switch format {
        case "lrc": lines = calibrated ? CalibratedLRC.read(normalized) : readLRC(normalized)
        case "srt", "vtt": lines = readCues(normalized, invalidLines: &invalidSubtitleLines)
        case "md", "markdown", "txt": lines = plain(normalized, markdown: format != "txt", title: URL(fileURLWithPath: filename).deletingPathExtension().lastPathComponent)
        default: throw LyricError.unsupported
        }
        guard !lines.isEmpty else { throw LyricError.empty }
        return Lyrics(filename: filename, format: format, encoding: decoded, original: original, lines: lines,
                      warnings: invalidSubtitleLines.map { "第 \($0) 行的字幕时间无效。" },
                      firstInvalidSubtitleLine: invalidSubtitleLines.first)
    }

    package static func decode(_ data: Data, encoding: TextEncoding) throws -> (String, TextEncoding) {
        let detected: TextEncoding
        if encoding != .automatic { detected = encoding }
        else if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) { detected = .utf16 }
        else { detected = .utf8 }
        let value: String.Encoding
        switch detected {
        case .automatic, .utf8: value = .utf8
        case .utf16: value = .utf16
        case .shiftJIS: value = .shiftJIS
        case .windows1252: value = .windowsCP1252
        case .gb18030, .korean:
            let cf = detected == .gb18030 ? CFStringEncodings.GB_18030_2000 : .EUC_KR
            value = .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(cf.rawValue)))
        }
        guard var text = String(data: data, encoding: value), !text.contains("\0") else { throw LyricError.encoding }
        if text.first == "\u{feff}" { text.removeFirst() }
        return (text, detected)
    }

    private static let lrcTime = /\[(\d{1,4}:\d{2}(?:[.:]\d{1,3})?)\]/
    private static let lrcWord = /<(\d{1,4}:\d{2}(?:[.:]\d{1,3})?)>/
    private static let lrcOffset = /(?i)\[offset:\s*([+-]?\d+)\s*\]/
    private static let meta = /^\[[\p{L}]+:.*\]$/

    private struct RichLRCLine: Decodable {
        struct Fragment: Decodable { let tx: String }
        let t: Double
        let c: [Fragment]
    }

    private static func richLRCLine(_ text: String) -> RichLRCLine? {
        guard text.first == "{" else { return nil }
        return try? JSONDecoder().decode(RichLRCLine.self, from: Data(text.utf8))
    }

    private static func readLRC(_ text: String) -> [SourceLine] {
        let offset = text.firstMatch(of: lrcOffset).flatMap { Double($0.1) }.map { $0 / 1000 } ?? 0
        var paragraph = 0
        var timepoints: [SourceLine] = []
        var untimed: [SourceLine] = []
        for (index, raw) in text.components(separatedBy: "\n").enumerated() {
            let row = raw.trimmingCharacters(in: .whitespaces)
            if row.isEmpty { paragraph += 1; continue }
            if row.wholeMatch(of: meta) != nil { continue }
            if let entry = richLRCLine(row) {
                guard entry.t.isFinite, entry.t >= 0 else { continue }
                let lyrics = entry.c.map(\.tx).joined().trimmingCharacters(in: .whitespaces)
                if !lyrics.isEmpty {
                    timepoints.append(SourceLine(number: index + 1, paragraph: paragraph, text: lyrics, start: entry.t / 1000 + offset))
                }
                continue
            }
            let stamps = row.matches(of: lrcTime).compactMap { lrcSeconds($0.1) }
            let words = row.matches(of: lrcWord).compactMap { lrcSeconds($0.1) }
            let body = row.replacing(lrcTime, with: "").replacing(lrcWord, with: "").trimmingCharacters(in: .whitespaces)
            let closing = row.hasSuffix(">") && words.count >= 2 ? words.last : nil
            if stamps.isEmpty, let first = words.first {
                timepoints.append(SourceLine(number: index + 1, paragraph: paragraph, text: body, start: first + offset, end: closing.map { $0 + offset }, words: words.map { $0 + offset }))
            } else if stamps.isEmpty {
                if !body.isEmpty { untimed.append(SourceLine(number: index + 1, paragraph: paragraph, text: body)) }
            } else {
                for start in stamps {
                    let delta = start - (stamps.first ?? start) + offset
                    timepoints.append(SourceLine(number: index + 1, paragraph: paragraph, text: body, start: start + offset, end: closing.map { $0 + delta }, words: words.map { $0 + delta }))
                }
            }
        }
        timepoints.sort { ($0.start ?? 0, $0.number) < ($1.start ?? 0, $1.number) }
        for index in timepoints.indices {
            let next = timepoints.index(after: index)
            if timepoints[index].end == nil, next < timepoints.endIndex, timepoints[next].text.isEmpty, timepoints[next].start != timepoints[index].start {
                timepoints[index].end = timepoints[next].start
            }
        }
        let timed = timepoints.filter { !$0.text.isEmpty }
        return timed + untimed
    }

    /// Older versions saved some rich LRC metadata and rights notices as practice phrases.
    /// Preserve the raw source and any phrase a person has since edited or calibrated.
    public static func removeLegacyRichLRCMetadata(from song: inout Song) {
        guard var lyrics = song.lyrics, lyrics.format == "lrc", !lyrics.isCalibratedLRC else { return }
        let metadata = lyrics.lines.filter { $0.start == nil && (richLRCLine($0.text)?.t ?? 0) < 0 }
        let generated = Dictionary(metadata.map { ($0.id, splitLong($0.text)) }, uniquingKeysWith: { first, _ in first })
        let notices = Dictionary(lyrics.lines.lazy.filter { LRCPracticeLines.isRightsNotice($0.text) }
            .map { ($0.id, $0.text) }, uniquingKeysWith: { first, _ in first })
        guard !generated.isEmpty || !notices.isEmpty else { return }
        let removed = Set(song.phrases.lazy.filter { phrase in
            guard phrase.source != .manual, phrase.translation == nil,
                  phrase.sourceIDs.count == 1, let source = phrase.sourceIDs.first else { return false }
            if notices[source] == phrase.text { return true }
            return phrase.source == .uncertain && phrase.span == nil &&
                generated[source]?.contains(phrase.text) == true
        }.map(\.id))
        lyrics.lines.removeAll { generated[$0.id] != nil }
        song.phrases.removeAll { removed.contains($0.id) }
        // A file that only held rich-LRC metadata leaves no lyric document behind,
        // otherwise the song stays stuck with an empty lyric and no practice rows.
        song.lyrics = lyrics.lines.isEmpty && song.phrases.isEmpty ? nil : lyrics
        if let selected = song.selected, removed.contains(selected) { song.selected = song.phrases.first?.id }
        if var analysis = song.analysis, !removed.isEmpty {
            analysis.phrases.removeAll { removed.contains($0.id) }
            song.analysis = analysis.phrases.isEmpty ? nil : analysis
        }
    }

    private static let cue = /^\s*(\d{1,4}:\d{2}(?::\d{2})?[.,]\d{3})\s+-->\s+(\d{1,4}:\d{2}(?::\d{2})?[.,]\d{3})(?:\s.*)?$/

    private static func readCues(_ text: String, invalidLines: inout [Int]) -> [SourceLine] {
        let rows = text.components(separatedBy: "\n")
        var result: [SourceLine] = []
        var paragraph = 0
        var index = 0
        while index < rows.count {
            let header = rows[index].trimmingCharacters(in: .whitespaces)
            if header.isEmpty { index += 1; continue }
            let first = index
            while index < rows.count, !rows[index].trimmingCharacters(in: .whitespaces).isEmpty { index += 1 }
            if ["WEBVTT", "STYLE", "REGION", "NOTE"].contains(where: { header == $0 || header.hasPrefix($0 + " ") || header.hasPrefix($0 + "\t") }) { continue }
            let block = rows[first..<index]
            guard let timeRow = block.firstIndex(where: { $0.contains("-->") }),
                  let match = rows[timeRow].wholeMatch(of: cue),
                  let start = seconds(match.1), let end = seconds(match.2), end > start else {
                invalidLines.append(first + 1)
                continue
            }
            let body = rows[(timeRow + 1)..<index].map {
                $0.replacingOccurrences(of: "<[^>]+>|\\{\\\\an[1-9]\\}", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                    .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { result.append(SourceLine(number: timeRow + 2, paragraph: paragraph, text: body, start: start, end: end)) }
            paragraph += 1
        }
        return result.sorted { ($0.start ?? 0, $0.number) < ($1.start ?? 0, $1.number) }
    }

    public static func plain(_ text: String, markdown: Bool, title: String = "") -> [SourceLine] {
        var lines: [SourceLine] = []
        var paragraph = 0
        var fence: Character?
        let rows = text.components(separatedBy: "\n")
        let frontMatter = markdown && rows.first == "---" ? rows.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." }) : nil
        for (index, raw) in rows.enumerated() {
            if let frontMatter, index <= frontMatter { continue }
            var row = raw.trimmingCharacters(in: .whitespaces)
            if markdown, (row.hasPrefix("~~~") || row.hasPrefix("```")), let marker = row.first {
                if fence == marker { fence = nil }
                else if fence == nil { fence = marker }
                continue
            }
            if fence != nil { continue }
            if row.isEmpty { paragraph += 1; continue }
            if markdown {
                if row.firstMatch(of: /^#{1,6}\s+/) != nil || row.wholeMatch(of: /(?:-{3,}|_{3,}|\*{3,})/) != nil { paragraph += 1; continue }
                row = row.replacingOccurrences(of: "^(?:>\\s*|[-*+]\\s+|\\d+[.)]\\s+)+", with: "", options: .regularExpression)
                row = row.replacingOccurrences(of: "!?\\[([^\\]]+)\\]\\([^)]+\\)", with: "$1", options: .regularExpression)
                row = row.replacingOccurrences(of: "(\\*\\*|__|\\*|_|`|~~)([^\\s].*?)\\1", with: "$2", options: .regularExpression)
            }
            let section = row.wholeMatch(of: /(?i)(?:\[(?:verse|chorus|bridge|intro|outro|instrumental|refrain|hook|pre[- ]?chorus|主歌|副歌|间奏|前奏|尾奏|サビ|間奏|후렴|간주)[^\]]*\]|【(?:主歌|副歌|间奏|前奏|尾奏).*】)/) != nil
            if section || (lines.isEmpty && !title.isEmpty && row.localizedCaseInsensitiveCompare(title) == .orderedSame) {
                paragraph += 1
                continue
            }
            if !row.isEmpty { lines.append(SourceLine(number: index + 1, paragraph: paragraph, text: row)) }
        }
        return lines
    }

    static func lrcSeconds(_ stamp: Substring) -> Double? {
        let parts = stamp.split(separator: ":")
        if parts.count == 3 { return seconds(Substring(parts[0] + ":" + parts[1] + "." + parts[2])) }
        return seconds(stamp)
    }

    private static func seconds(_ stamp: Substring) -> Double? {
        let parts = stamp.replacingOccurrences(of: ",", with: ".").components(separatedBy: ":")
        let values = parts.compactMap(Double.init)
        guard values.count == parts.count, (2...3).contains(values.count) else { return nil }
        let base = values.last ?? 60
        guard base < 60, values.count == 2 || values[1] < 60 else { return nil }
        return values.reduce(0) { $0 * 60 + $1 }
    }

    public static func phrases(from lyrics: Lyrics, duration: Double, levels: [Float] = []) -> [Phrase] {
        let title = URL(fileURLWithPath: lyrics.filename).deletingPathExtension().lastPathComponent
        let calibrated = lyrics.isCalibratedLRC
        // Credit, watermark and speaker-cue filtering applies to every uncalibrated
        // lyric format; plain TXT lyrics used to keep "词：…" and contact lines as practice rows.
        let treatment = calibrated ? (lyrics.lines, [:]) : LRCPracticeLines.classify(lyrics.lines, title: title)
        let lines = treatment.0
        let translations = treatment.1
        var previous: Span?
        return lines.enumerated().flatMap { index, line -> [Phrase] in
            guard let start = line.start else {
                return (calibrated ? [line.text] : splitLong(line.text)).map {
                    var row = Phrase(sourceIDs: [line.id], text: $0, span: nil, source: .uncertain,
                                     issue: line.reviewIssue ?? "待自动对齐")
                    row.translation = line.translation
                    return row
                }
            }
            let newStart = max(0, start)
            let next = lines.dropFirst(index + 1).compactMap(\.start).first { $0 > newStart } ?? duration
            let hardEnd = min(duration, next)
            let end = line.end ?? estimateEnd(start: newStart, hardEnd: hardEnd, text: line.text, words: line.words, duration: duration, levels: levels)
            let span = Span(newStart, end).bounded(by: duration)
            let overlap = previous.map { $0.end > newStart + 0.03 } ?? false
            var issue: String?
            if span == nil { issue = "时间码超出可播放范围" }
            else if overlap { issue = "与前一句时间重叠" }
            else if start < 0 || end > duration { issue = "时间码已限制在曲长内" }
            else if line.end == nil { issue = "句尾估算" }
            if let span, span.end > previous?.end ?? 0 { previous = span }
            let source: BoundarySource = span == nil || line.reviewIssue != nil ? .uncertain : line.end == nil ? .estimated : .supplied
            var row = Phrase(sourceIDs: [line.id], text: line.text, span: span, source: source, issue: line.reviewIssue ?? issue)
            row.translation = line.translation
            if let translation = translations[line.id] {
                row.sourceIDs.append(translation.id)
                row.translation = translation.text
            }
            return [row]
        }
    }

    private static func splitLong(_ text: String) -> [String] {
        guard text.count > 68 else { return [text] }
        var result: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if current.count >= 22 && "。！？；.!?;".contains(character) {
                result.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { result.append(tail) }
        return result.isEmpty ? [text] : result
    }

    private static func estimateEnd(start: Double, hardEnd: Double, text: String, words: [Double], duration: Double, levels: [Float]) -> Double {
        guard hardEnd > start else { return start }
        let wordFloor = min(hardEnd, (words.last ?? start) + 0.32)
        let cap = min(hardEnd, max(wordFloor, start + max(2.4, min(8, Double(text.count) * 0.17 + 1.35))))
        guard !levels.isEmpty, duration > 0, hardEnd - start > 1.4 else { return cap }
        let step = duration / Double(levels.count)
        let left = min(levels.count, max(0, Int(start / step)))
        let right = min(levels.count, Int(cap / step))
        guard right > left, let peak = levels[left..<right].max(), peak > 0.02 else { return cap }
        let minimumGap = max(1, Int(0.35 / step))
        var run = 0
        var active = false
        for index in left..<right {
            if levels[index] >= peak * 0.13 { active = true; run = 0 }
            else if active {
                run += 1
                let edge = Double(index - run + 1) * step + 0.09
                if run >= minimumGap, edge >= max(wordFloor, start + 0.72) { return min(cap, edge) }
            }
        }
        return cap
    }
}
