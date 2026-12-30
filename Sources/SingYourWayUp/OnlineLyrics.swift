import AVFoundation
import Foundation
import SingYourWayUpCore

struct OnlineLyric: Decodable, Identifiable {
    let id: Int
    let trackName: String
    let artistName: String
    let albumName: String?
    let duration: Double?
    let instrumental: Bool?
    let plainLyrics: String?
    let syncedLyrics: String?
    var timingReusedAcrossVersions = false
    var recordingUnverified = false

    private enum CodingKeys: String, CodingKey {
        case id, trackName, artistName, albumName, duration, instrumental, plainLyrics, syncedLyrics
    }

    var file: (text: String, suffix: String)? {
        guard instrumental != true else { return nil }
        if let syncedLyrics, !syncedLyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (syncedLyrics, "lrc")
        }
        if let plainLyrics, !plainLyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (plainLyrics, "txt")
        }
        return nil
    }

    func usesDifferentTiming(duration localDuration: Double, localTitle: String) -> Bool {
        if timingReusedAcrossVersions || recordingUnverified { return true }
        if let duration, duration > 0, abs(duration - localDuration) >= 5 { return true }
        return OnlineLyrics.isPerformanceVariant(localTitle) !=
            OnlineLyrics.isPerformanceVariant(trackName + " " + (albumName ?? ""))
    }

    func download(for localDuration: Double, localTitle: String) throws -> (text: String, suffix: String) {
        guard let file else { throw OnlineLyricsError.invalidLyrics }
        guard file.suffix == "lrc" else { return file }
        guard let parsed = try? LyricImport.parse(Data(file.text.utf8), filename: "online.lrc") else {
            throw OnlineLyricsError.invalidLyrics
        }
        let timed = parsed.lines.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let last = timed.compactMap { $0.end ?? $0.start }.max()
        let advertised = duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? localDuration
        let expectedEnd = max(localDuration, advertised)
        if let last, last > expectedEnd + max(8, expectedEnd * 0.10) {
            throw OnlineLyricsError.inconsistentTiming
        }
        if let last, !usesDifferentTiming(duration: localDuration, localTitle: localTitle),
           last <= localDuration + 2 { return file }
        let text = plainLyrics?.trimmingCharacters(in: .whitespacesAndNewlines)
        let untimed = text.flatMap { $0.isEmpty ? nil : $0 } ?? timed.map(\.text).joined(separator: "\n")
        guard !untimed.isEmpty else { throw OnlineLyricsError.invalidLyrics }
        return (untimed, "txt")
    }
}

enum OnlineLyricsError: LocalizedFailure {
    case rateLimited, unavailable, invalidLyrics, inconsistentTiming, songChanged, existingFile(String)

    package var presentationText: LocalizedStringResource {
        switch self {
        case .rateLimited: return "歌词服务请求过于频繁，请稍后重试。"
        case .unavailable: return "无法搜索在线歌词。请检查网络后重试。"
        case .invalidLyrics: return "这份歌词没有可导入的唱词。"
        case .inconsistentTiming: return "这份歌词的时间码明显超过录音时长，请选择其他版本。"
        case .songChanged: return "当前歌曲已切换或已有歌词，请重新打开歌词搜索。"
        case .existingFile(let name): return "同目录已存在歌词「\(name)」。请用「打开歌词」选取。"
        }
    }
}

enum OnlineLyrics {
    struct SearchResults {
        let matches: [OnlineLyric]
        let instrumental: Bool
    }

    static let source = URL(string: "https://lrclib.net")!

    static func isPerformanceVariant(_ title: String) -> Bool {
        title.range(of: #"(?i)(?:\blive\b|现场|演唱会|音乐会|巡回|remix|吉特巴|\bdj\b|短版|short\s+ver)"#,
                    options: .regularExpression) != nil
    }

    static func searchTitle(_ title: String) -> String {
        let cleaned = title.replacingOccurrences(
            of: #"\s*[（(]\s*(?i:live\b[^)）]*|[^)）]*(?:现场|演唱会|音乐会|巡回|remix|吉特巴|短版|short\s+ver)[^)）]*|\d+)[)）]\s*$"#,
            with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? title : cleaned
    }

    static func audioTags(at url: URL) async -> (title: String?, artist: String?) {
        guard url.isFileURL, let items = try? await AVURLAsset(url: url).load(.commonMetadata) else {
            return (nil, nil)
        }
        func value(_ identifier: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier).first,
                  let raw = try? await item.load(.stringValue) else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
            return trimmed.isEmpty ? nil : trimmed
        }
        return (await value(.commonIdentifierTitle), await value(.commonIdentifierArtist))
    }

    static func search(title: String, artist: String, duration: Double, localTitle: String? = nil,
                       session: URLSession = .shared) async throws -> SearchResults {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let preferredTitle = titleKey(title)
        let preferredArtist = artistKey(artist)
        guard !preferredTitle.isEmpty else { return SearchResults(matches: [], instrumental: false) }

        func sameSong(_ entry: OnlineLyric) -> Bool {
            titleKey(entry.trackName) == preferredTitle && artistKey(entry.artistName) == preferredArtist
        }
        func difference(_ entry: OnlineLyric) -> Double {
            guard duration.isFinite, duration > 0, let length = entry.duration, length.isFinite, length > 0 else { return .infinity }
            return abs(length - duration)
        }
        func sameRecording(_ entry: OnlineLyric) -> Bool {
            !preferredArtist.isEmpty && sameSong(entry) && difference(entry) < 5 &&
                isPerformanceVariant(localTitle ?? title) == isPerformanceVariant(entry.trackName + " " + (entry.albumName ?? ""))
        }

        var candidates = try await request(title: title, artist: artist, session: session)
        if !preferredArtist.isEmpty, !candidates.contains(where: { sameRecording($0) && ($0.instrumental == true || $0.file != nil) }) {
            try Task.checkCancellation()
            candidates += try await request(title: title, artist: "", session: session)
        }
        var seen = Set<Int>()
        let named = candidates.filter { titleKey($0.trackName) == preferredTitle && seen.insert($0.id).inserted }
        let instrumental = named.contains { $0.instrumental == true && sameRecording($0) }
        var matches = named.filter { $0.file != nil }
        if instrumental, !matches.contains(where: sameRecording) {
            return SearchResults(matches: [], instrumental: true)
        }
        markReusedTiming(in: &matches)
        let ranked = matches.map { entry in
            var match = entry
            match.recordingUnverified = instrumental || !sameRecording(entry)
            return match
        }.sorted { first, second in
            if first.recordingUnverified != second.recordingUnverified { return !first.recordingUnverified }
            let firstArtist = sameSong(first), secondArtist = sameSong(second)
            if firstArtist != secondArtist { return firstArtist }
            if difference(first) != difference(second) { return difference(first) < difference(second) }
            let firstTimed = first.file?.suffix == "lrc", secondTimed = second.file?.suffix == "lrc"
            return firstTimed != secondTimed ? firstTimed : first.id < second.id
        }
        return SearchResults(matches: ranked, instrumental: false)
    }

    private static func markReusedTiming(in matches: inout [OnlineLyric]) {
        var groups: [String: [(index: Int, duration: Double)]] = [:]
        for (index, match) in matches.enumerated() {
            guard let duration = match.duration, duration.isFinite, duration > 0,
                  let file = match.file, file.suffix == "lrc" else { continue }
            let timing = file.text.replacingOccurrences(of: "\r\n", with: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            groups[timing, default: []].append((index, duration))
        }
        for (timing, versions) in groups where versions.count > 1 {
            let durations = versions.map(\.duration)
            guard let shortest = durations.min(), let longest = durations.max(),
                  longest - shortest >= max(30, longest * 0.20),
                  let parsed = try? LyricImport.parse(Data(timing.utf8), filename: "online.lrc"),
                  let last = parsed.lines.filter({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
                    .compactMap({ $0.end ?? $0.start }).max(),
                  let shorterRecording = durations.filter({ $0 >= last }).min() else { continue }
            for version in versions where version.duration - shorterRecording >= max(30, version.duration * 0.20) {
                matches[version.index].timingReusedAcrossVersions = true
            }
        }
    }

    private static func request(title: String, artist: String, session: URLSession) async throws -> [OnlineLyric] {
        var endpoint = URLComponents(url: source.appending(path: "api/search"), resolvingAgainstBaseURL: false)
        endpoint?.queryItems = [URLQueryItem(name: "track_name", value: title)]
        if !artist.isEmpty { endpoint?.queryItems?.append(URLQueryItem(name: "artist_name", value: artist)) }
        if let query = endpoint?.percentEncodedQuery {
            endpoint?.percentEncodedQuery = query.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = endpoint?.url else { throw OnlineLyricsError.unavailable }
        var request = URLRequest(url: url, timeoutInterval: 15)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "local"
        request.setValue("SingYourWayUp/\(version) (https://github.com/ixiehao)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, let finalURL = http.url,
              finalURL.scheme == "https", finalURL.host == "lrclib.net",
              finalURL.port == nil || finalURL.port == 443 else { throw OnlineLyricsError.unavailable }
        if http.statusCode == 429 { throw OnlineLyricsError.rateLimited }
        guard http.statusCode == 200 else { throw OnlineLyricsError.unavailable }
        let limit = 8 * 1024 * 1024
        if http.expectedContentLength > Int64(limit) { throw OnlineLyricsError.unavailable }
        var data = Data()
        if http.expectedContentLength > 0 { data.reserveCapacity(Int(http.expectedContentLength)) }
        for try await byte in stream {
            if data.count >= limit { throw OnlineLyricsError.unavailable }
            data.append(byte)
        }
        return try JSONDecoder().decode([OnlineLyric].self, from: data)
    }

    private static func artistKey(_ name: String) -> String {
        let romanized = name.applyingTransform(.mandarinToLatin, reverse: false) ?? name
        return romanized.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                locale: Locale(identifier: "en_US_POSIX")).filter { $0.isLetter || $0.isNumber }
    }

    private static func titleKey(_ name: String) -> String {
        let title = searchTitle(name)
        let simplified = title.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? title
        return simplified.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US_POSIX")).filter { $0.isLetter || $0.isNumber }
    }
}
