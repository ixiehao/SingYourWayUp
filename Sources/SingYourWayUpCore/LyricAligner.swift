import Foundation

public struct SpeechAnchor: Codable, Sendable {
    public var text: String
    public var span: Span
    public var probability: Double

    public init(_ text: String, _ span: Span, probability: Double = 1) {
        self.text = text
        self.span = span
        self.probability = probability
    }
}

public enum AlignmentError: LocalizedFailure {
    case referenceDuration, tooLarge, helperMissing, modelMissing, modelDamaged, inferenceFailed, noAudio, noLyricMatch, insufficientSpace

    public var errorDescription: String? { String(localized: presentationText) }

    package var presentationText: LocalizedStringResource {
        switch self {
        case .referenceDuration: return "人声文件和当前歌曲的时长不同。请选择由同一版本且未剪辑或移位的人声。"
        case .tooLarge: return "音频或歌词超出本地分析上限，请截取较短的曲目。"
        case .helperMissing: return "缺少本机对齐程序。请在「检查依赖」中安装基础组件。"
        case .modelMissing: return "请安装多语对齐模型，然后重试。"
        case .modelDamaged: return "模型的 SHA-256 校验失败，请重新安装。"
        case .inferenceFailed: return "本地语音分析失败。请重试或核对引擎版本。"
        case .noAudio: return "此音频未能解码供对齐使用。"
        case .noLyricMatch: return "未找到与歌词可靠匹配的演唱，已保留原歌词。请核对歌曲版本。"
        case .insufficientSpace: return "模型目录的剩余磁盘空间不足。"
        }
    }
}

public enum LyricAligner {
    private static let minimumOpeningTokens = 6
    // The same Mandarin characters recur across both recognition tracks, the
    // global match and local boundary checks. Reuse the deterministic system
    // transliteration in memory with a bounded, thread-safe cache.
    private static let mandarinSyllables: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 4096
        return cache
    }()

    private struct Unit {
        let key: String
        let row: Int
    }

    public static func suggestLanguage(for text: String) -> SongLanguage {
        var latin = 0
        var han = 0
        var kana = 0
        var hangul = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x41...0x5a, 0x61...0x7a, 0x00c0...0x024f: latin += 1
            case 0x4e00...0x9fff, 0x3400...0x4dbf, 0x20000...0x2fa1f: han += 1
            case 0x3040...0x30ff, 0x31f0...0x31ff: kana += 1
            case 0xac00...0xd7af, 0x1100...0x11ff, 0x3130...0x318f: hangul += 1
            default: break
            }
        }
        let eastAsian = han + kana + hangul
        if latin >= 4 && eastAsian >= 3 && Double(latin) / Double(eastAsian) >= 0.25 { return .mixed }
        if kana > 0 && hangul > 0 { return .mixed }
        if hangul > 0 { return .ko }
        if kana > 0 { return .ja }
        if han > 0 { return .zh }
        return latin > 0 ? .en : .auto
    }

    public static func tokens(_ text: String) -> [String] {
        let base = text.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let simplified = base.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? base
        let phonetic = simplified.applyingTransform(.hiraganaToKatakana, reverse: false) ?? simplified
        let matches = phonetic.matches(of: /[\p{Script=Latin}\p{Nd}]+(?:['’][\p{Script=Latin}]+)*|\p{Script=Han}|[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}ー]/)
        return matches.map { $0.0.replacingOccurrences(of: "’", with: "'").folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX")) }
    }

    package static func canMatchOnset(_ text: String, japaneseReadings: Bool) -> Bool {
        let form = japaneseReadings ? JapaneseReading.phonetic(text) : JapaneseReading.writtenForm(text)
        return tokens(form).count >= minimumOpeningTokens
    }

    public static func matchedOnset(_ text: String, anchors: [SpeechAnchor], startingIn start: Span,
                                    endingIn end: Span, japaneseReadings: Bool = false,
                                    homophones: Bool = false) -> Double? {
        let form: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : JapaneseReading.writtenForm
        let words = tokens(form(text))
        guard words.count >= minimumOpeningTokens, start.duration > 0, end.duration > 0, end.start > start.end else { return nil }
        let transform: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : { $0 }
        func locate(_ keys: [String], _ evidence: [SpeechAnchor]) -> Double? {
            let pairs = Array(zip(evidence, evidence.dropFirst()))
            let hasEnding = pairs.contains { first, last in
                first.text == keys[keys.count - 2] && last.text == keys[keys.count - 1] &&
                    (end.start...end.end).contains(last.span.end) &&
                    (first.probability + last.probability) >= 1
            }
            guard hasEnding else { return nil }
            let openings = pairs.filter { first, second in
                first.text == keys[0] && second.text == keys[1] &&
                    (start.start...start.end).contains(first.span.start) &&
                    second.span.start - first.span.start <= 1.7 &&
                    (first.probability + second.probability) >= 1
            }
            return openings.count == 1 ? openings[0].0.span.start : nil
        }
        let exact = locate(words, expand(anchors, transform: transform))
        if exact != nil || !homophones || japaneseReadings { return exact }
        return locate(words.map(syllableKey), expand(anchors, transform: transform, homophones: true))
    }

    /// Recovers a clipped sung ending within a fixed upper boundary. Activity should come from an isolated vocal track.
    public static func matchedEnding(_ text: String, anchors: [SpeechAnchor], current: Span,
                                     before upperBound: Double, japaneseReadings: Bool = false,
                                     followingText: String? = nil, vocalActivity: [Span] = [],
                                     homophones: Bool = false) -> Double? {
        let form: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : JapaneseReading.writtenForm
        let baseWords = tokens(form(text))
        guard baseWords.count >= 6, current.start.isFinite, current.duration > 0,
              upperBound.isFinite, upperBound > current.end + 0.35 else { return nil }
        let transform: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : { $0 }
        let baseFollowing = followingText.map { tokens(form($0)) } ?? []
        func recover(_ words: [String], following: [String], expanded: [SpeechAnchor]) -> Double? {
            let limit = endingLimit(upperBound, currentEnd: current.end, following: following, evidence: expanded)
            let evidence = expanded.filter { $0.span.start >= current.start && $0.span.end <= limit }
            let prefix = Array(words.prefix(words.count >= 9 ? 3 : 2))
            let suffix = Array(words.suffix(min(6, words.count - prefix.count)))
            guard Set(suffix).count >= 2 else { return nil }
            let endings = endingMatches(suffix, in: evidence).filter { range in
                let group = evidence[range]
                return meanProbability(group) >= 0.60 && joined(group, maximumStep: 1.8, maximumGap: 0.85)
            }
            guard endings.count <= 1 else { return nil }
            if let tail = endings.first {
                let first = evidence[tail.lowerBound]
                let last = evidence[tail.upperBound - 1]
                let openings = endingMatches(prefix, in: evidence).filter { range in
                    let group = evidence[range]
                    return evidence[range.upperBound - 1].span.end <= first.span.start &&
                        meanProbability(group) >= 0.60 && joined(group, maximumStep: 1.8, maximumGap: 0.85)
                }
                if first.span.start >= current.end - 0.25, last.span.end - first.span.start >= 0.15,
                   openings.count == 1, let opening = openings.first,
                   evidence[opening.upperBound - 1].span.end <= current.end,
                   let end = recoveredEnd(of: last, current: current, limit: limit, vocalActivity: vocalActivity) {
                    return end
                }
            }

            guard !japaneseReadings, suggestLanguage(for: text) == .zh else { return nil }
            return sustainedEnding(words, evidence: expanded, current: current, limit: limit, vocalActivity: vocalActivity)
        }
        let exact = recover(baseWords, following: baseFollowing, expanded: expand(anchors, transform: transform))
        if exact != nil || !homophones || japaneseReadings { return exact }
        return recover(baseWords.map(syllableKey), following: baseFollowing.map(syllableKey),
                       expanded: expand(anchors, transform: transform, homophones: true))
    }

    /// Locate neighboring lyric fragments in the same acoustic observation.
    /// The following word is the upper bound for the preceding word, even when the LRC puts it earlier.
    public static func matchedJoin(ending: String, opening: String, anchors: [SpeechAnchor], near window: Span,
                                   japaneseReadings: Bool = false,
                                   homophones: Bool = false) -> (tail: Span, onset: Double)? {
        let form: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : JapaneseReading.writtenForm
        let left = tokens(form(ending))
        let right = tokens(form(opening))
        guard left.count >= 2, right.count >= 2, window.duration > 0 else { return nil }
        let transform: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : { $0 }
        let nearby = anchors.filter { $0.span.start <= window.end && $0.span.end >= window.start }
        func locate(_ leftKeys: [String], _ rightKeys: [String],
                    _ heard: [SpeechAnchor]) -> (tail: Span, onset: Double)? {
            func matches(_ words: [String], suffix: Bool) -> [Range<Int>] {
                for count in stride(from: min(5, words.count), through: 2, by: -1) {
                    let fragment = Array(suffix ? words.suffix(count) : words.prefix(count))
                    guard Set(fragment).count >= 2 else { continue }
                    let found = endingMatches(fragment, in: heard).filter { range in
                        let evidence = heard[range]
                        return meanProbability(evidence) >= (count == 2 ? 0.67 : 0.55) &&
                            joined(evidence, maximumStep: 1.35, maximumGap: 0.7, minimumStep: 0.018)
                    }
                    if !found.isEmpty { return found }
                }
                return []
            }

            let tails = matches(leftKeys, suffix: true)
            var onsets = matches(rightKeys, suffix: false)
            if onsets.isEmpty, japaneseReadings, rightKeys.count >= 7 {
                // Alternate spellings of a sung name or the first kana can disagree with the score.
                // Match a longer run immediately after it and require an actual preceding sound.
                for skipped in 1...2 {
                    let keys = Array(rightKeys.dropFirst(skipped).prefix(5))
                    let found = endingMatches(keys, in: heard).compactMap { range -> Range<Int>? in
                        guard range.lowerBound >= 1 else { return nil }
                        let leading = range.lowerBound - 1
                        let run = leading..<range.upperBound
                        guard meanProbability(heard[range]) >= 0.70, heard[leading].probability >= 0.30,
                              joined(heard[run], maximumStep: 1.05, maximumGap: 0.5, minimumStep: 0.018) else { return nil }
                        return run
                    }
                    if !found.isEmpty {
                        onsets = found
                        break
                    }
                }
            }
            let joins = tails.flatMap { tail in
                onsets.compactMap { head -> (tail: Span, onset: Double)? in
                    guard tail.upperBound <= head.lowerBound else { return nil }
                    let final = heard[tail.upperBound - 1].span
                    let onset = heard[head.lowerBound].span.start
                    guard (window.start...window.end).contains(onset),
                          (-0.04...1.55).contains(onset - final.end),
                          (0.08...1.75).contains(onset - final.start) else { return nil }
                    return (final, onset)
                }
            }
            return joins.count == 1 ? joins.first : nil
        }
        let exact = locate(left, right, expand(nearby, transform: transform))
        if exact != nil || !homophones || japaneseReadings { return exact }
        return locate(left.map(syllableKey), right.map(syllableKey),
                      expand(nearby, transform: transform, homophones: true))
    }

    package static func repeatsMandarinTail(_ ending: String, _ opening: String) -> Bool {
        let left = tokens(ending)
        let right = tokens(opening)
        return (3...6).contains(right.count) && left.count >= right.count + 4 &&
            left.suffix(right.count).elementsEqual(right) && Set(right).count >= 2 &&
            left.allSatisfy { $0.wholeMatch(of: #/\p{Script=Han}/#) != nil }
    }

    /// A short response may repeat the end of the previous line with no pause.
    /// Identify the response only after locating the verse and both token runs in order.
    package static func matchedMandarinTailRepeat(ending: String, opening: String, anchors: [SpeechAnchor],
                                                near window: Span) -> (tail: Span, onset: Double)? {
        guard repeatsMandarinTail(ending, opening) else { return nil }
        var pronunciations: [String: String] = [:]
        let locale = Locale(identifier: "en_US_POSIX")
        func reading(_ token: String) -> String {
            if let existing = pronunciations[token] { return existing }
            let key = token.applyingTransform(.mandarinToLatin, reverse: false)?
                .folding(options: .diacriticInsensitive, locale: locale) ?? token
            pronunciations[token] = key
            return key
        }
        let response = tokens(opening).map(reading)
        let context = Array(tokens(ending).dropLast(response.count).suffix(7)).map(reading)
        let heard = expand(anchors.filter { $0.span.start <= window.end + 2.6 && $0.span.end >= window.start - 5.5 },
                           transform: { $0 }).map { SpeechAnchor(reading($0.text), $0.span, probability: $0.probability) }
        guard heard.count >= response.count * 2 + 3 else { return nil }
        let runs = (0...(heard.count - response.count)).compactMap { index -> Range<Int>? in
            let range = index..<(index + response.count)
            let group = heard[range]
            let exact = zip(group, response).filter { $0.text == $1 }.count
            guard exact >= response.count - 1, meanProbability(group) >= 0.38,
                  joined(group, maximumStep: 1.50, maximumGap: 0.58, minimumStep: 0.018) else { return nil }
            return range
        }
        func supportsVerse(before run: Range<Int>) -> Bool {
            let time = heard[run.lowerBound].span.start
            let lead = heard[..<run.lowerBound].suffix(8).filter { $0.span.start >= time - 3.8 }
            return context.indices.dropLast(2).contains { index in
                let fragment = Array(context[index...(index + 2)])
                return Set(fragment).count >= 2 && endingMatches(fragment, in: lead).contains {
                    $0.upperBound >= lead.count - 2 && meanProbability(lead[$0]) >= 0.53 &&
                        joined(lead[$0], maximumStep: 1.25, maximumGap: 0.55, minimumStep: 0.018)
                }
            }
        }
        var candidates: [(tail: Span, onset: Double)] = []
        for (first, second) in zip(runs, runs.dropFirst()) where first.upperBound <= second.lowerBound {
            let tail = heard[first.upperBound - 1].span
            let onset = heard[second.lowerBound].span.start
            let repetition = onset - heard[first.lowerBound].span.start
            guard (window.start...window.end).contains(onset), (0.60...4.6).contains(repetition),
                  (0.10...1.50).contains(onset - tail.start), (-0.05...0.95).contains(onset - tail.end),
                  second.lowerBound - first.upperBound <= 1, meanProbability(heard[second]) >= 0.57,
                  supportsVerse(before: first) else { continue }
            candidates.append((tail, onset))
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    /// Corroborate an acoustic onset with a distinctive run near the beginning
    /// of the original line, allowing the recognizer to miss its first syllable.
    public static func supportsOnset(_ text: String, anchors: [SpeechAnchor], near onset: Double,
                                     japaneseReadings: Bool = false, sustainedOpening: Bool = false,
                                     homophones: Bool = false) -> Bool {
        let form: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : JapaneseReading.writtenForm
        let expected = Array(tokens(form(text)).prefix(10))
        guard expected.count >= 4 else { return false }
        let transform: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : { $0 }
        let nearby = anchors.filter { $0.span.start <= onset + 3.4 && $0.span.end >= onset - 0.15 }
        func corroborates(_ keys: [String], _ heard: [SpeechAnchor]) -> Bool {
            return (0...(keys.count - 4)).contains { index in
                let fragment = Array(keys[index..<(index + 4)])
                guard Set(fragment).count >= 3 else { return false }
                // A later token can corroborate a missing opening syllable, but the
                // beginning of the phrase itself must be heard near the proposed attack.
                let latest = onset + (sustainedOpening ? 2.9 : min(1.65, 0.85 + 0.25 * Double(index)))
                let matches = endingMatches(fragment, in: heard).filter { range in
                    (onset - 0.15...latest).contains(heard[range.lowerBound].span.start) &&
                        meanProbability(heard[range]) >= 0.59 &&
                        joined(heard[range], maximumStep: 1.3, maximumGap: 0.6, minimumStep: 0.018)
                }
                return matches.count == 1
            }
        }
        let exact = corroborates(expected, expand(nearby, transform: transform))
        if exact || !homophones || japaneseReadings { return exact }
        return corroborates(expected.map(syllableKey), expand(nearby, transform: transform, homophones: true))
    }

    /// Locate a distinctive line opening in a bounded window. In Japanese, a
    /// matching continuation can repair up to two mistaken opening kana.
    public static func openingTime(_ text: String, anchors: [SpeechAnchor], in window: Span,
                                   japaneseReadings: Bool = false, homophones: Bool = false) -> Double? {
        let form: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : JapaneseReading.writtenForm
        let words = Array(tokens(form(text)).prefix(9))
        guard words.count >= 4, window.duration > 0 else { return nil }
        let transform: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : { $0 }
        let nearby = anchors.filter { $0.span.end >= window.start - 0.35 && $0.span.start <= window.end + 2.7 }
        func locate(_ keys: [String], _ heard: [SpeechAnchor]) -> Double? {
            let maxSkip = japaneseReadings ? min(2, keys.count - 4) : 0
            for skip in 0...maxSkip {
                let prefix = Array(keys.dropFirst(skip).prefix(5))
                guard Set(prefix).count >= 3 else { continue }
                let hits = endingMatches(prefix, in: heard).compactMap { hit -> Double? in
                    guard hit.lowerBound >= skip else { return nil }
                    let start = hit.lowerBound - skip
                    guard (window.start...window.end).contains(heard[start].span.start),
                          heard[hit.lowerBound].span.start - heard[start].span.start <= 0.62,
                          meanProbability(heard[hit]) >= (skip == 0 ? 0.59 : 0.66),
                          joined(heard[start..<hit.upperBound], maximumStep: 1.10, maximumGap: 0.46, minimumStep: 0.018)
                    else { return nil }
                    return heard[start].span.start
                }
                if !hits.isEmpty { return hits.count == 1 ? hits.first : nil }
            }
            return nil
        }
        let exact = locate(words, expand(nearby, transform: transform))
        if exact != nil || !homophones || japaneseReadings { return exact }
        return locate(words.map(syllableKey), expand(nearby, transform: transform, homophones: true))
    }

    /// Main calls can be recognized even when the quieter parenthesized responses are missed.
    public static func chantedTail(_ text: String, anchors: [SpeechAnchor], in window: Span,
                                   japaneseReadings: Bool = false, allowingOpeningSubstitution: Bool = false,
                                   homophones: Bool = false) -> Span? {
        guard let call = repeatedCall(text, japaneseReadings: japaneseReadings) else { return nil }
        let transform: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : { $0 }
        let nearby = anchors.filter { $0.span.start >= window.start && $0.span.start < window.end }
        func locate(_ words: [String], _ heard: [SpeechAnchor]) -> Span? {
            var matches = endingMatches(words, in: heard)
            if allowingOpeningSubstitution, japaneseReadings, words.count >= 3 {
                let suffix = Array(words.dropFirst())
                matches = endingMatches(suffix, in: heard).compactMap { range in
                    guard range.lowerBound > 0, meanProbability(heard[range]) >= 0.75 else { return nil }
                    let opening = range.lowerBound - 1
                    guard heard[opening].span.start >= heard[range.lowerBound].span.start - 0.95 else { return nil }
                    return opening..<range.upperBound
                }
            }
            matches = matches.filter {
                meanProbability(heard[$0]) >= 0.51 &&
                    joined(heard[$0], maximumStep: 2.75, maximumGap: 0.85, minimumStep: 0.018)
            }
            guard matches.count == call.repetitions, let first = matches.first, let last = matches.last,
                  heard[first.lowerBound].span.start <= window.start + 1.6,
                  zip(matches, matches.dropFirst()).allSatisfy({ $0.upperBound <= $1.lowerBound &&
                      heard[$1.lowerBound].span.start - heard[$0.lowerBound].span.start >= 1.0 })
            else { return nil }
            return heard[last.upperBound - 1].span
        }
        let exact = locate(call.words, expand(nearby, transform: transform))
        if exact != nil || !homophones || japaneseReadings { return exact }
        return locate(call.words.map(syllableKey), expand(nearby, transform: transform, homophones: true))
    }

    public static func hasRepeatedCall(_ text: String) -> Bool {
        repeatedCall(text, japaneseReadings: false) != nil
    }

    private static func repeatedCall(_ text: String, japaneseReadings: Bool) -> (words: [String], repetitions: Int)? {
        let responses = /\([^()]+\)|（[^（）]+）/
        guard text.firstMatch(of: responses) != nil else { return nil }
        let calls = text.replacing(responses, with: "\n").split(separator: "\n").map {
            let line = String($0)
            return tokens(japaneseReadings ? JapaneseReading.phonetic(line) : JapaneseReading.writtenForm(line))
        }.filter { !$0.isEmpty }
        guard (2...3).contains(calls.count), let first = calls.first, (2...6).contains(first.count),
              Set(first).count >= 2, calls.dropFirst().allSatisfy({ $0 == first }) else { return nil }
        return (first, calls.count)
    }

    private static func sustainedEnding(_ words: [String], evidence: [SpeechAnchor], current: Span,
                                        limit: Double, vocalActivity: [Span]) -> Double? {
        let local = evidence.filter { $0.span.start >= current.start - 0.45 && $0.span.start < limit - 0.10 }
        let prefix = Array(words.prefix(3))
        let suffix = Array(words.suffix(min(4, words.count - prefix.count)))
        guard Set(suffix).count >= 2 else { return nil }
        let openings = endingMatches(prefix, in: local).filter { range in
            local[range.lowerBound].span.start <= current.start + 1.40 &&
                local[range.upperBound - 1].span.end <= current.end + 0.15 && meanProbability(local[range]) >= 0.50
        }
        let endings = endingMatches(suffix, in: local)
        guard openings.count == 1, endings.count == 1, let opening = openings.first, let ending = endings.first,
              opening.upperBound <= ending.lowerBound else { return nil }

        // Constrain a weaker tail to a single, nearly complete rendition of the original line.
        let rendition = local[opening.lowerBound..<ending.upperBound]
        let tail = local[ending]
        var last = local[ending.upperBound - 1]
        guard matchesWithOneEdit(words, rendition.map(\.text)), meanProbability(rendition) >= 0.53,
              meanProbability(tail) >= 0.35, last.probability >= 0.50,
              joined(rendition, maximumStep: 3.80, maximumGap: 1.10, minimumStep: 0.03),
              last.span.start >= current.end - 0.90 else { return nil }

        if ending.upperBound < local.count {
            let repeated = local[ending.upperBound]
            if repeated.text == last.text, repeated.probability >= 0.40,
               (0.03...0.90).contains(repeated.span.start - last.span.start),
               abs(repeated.span.start - last.span.end) <= 0.25 {
                last = repeated
            }
        }
        return recoveredEnd(of: last, current: current, limit: limit, vocalActivity: vocalActivity)
    }

    private static func endingLimit(_ upperBound: Double, currentEnd: Double, following: [String],
                                    evidence: [SpeechAnchor]) -> Double {
        let prefix = Array(following.prefix(2))
        guard prefix.count == 2 else { return upperBound }
        let matches = endingMatches(prefix, in: evidence).filter { range in
            let onset = evidence[range.lowerBound].span.start
            return onset >= max(currentEnd + 0.18, upperBound - 1.5) && onset < upperBound &&
                meanProbability(evidence[range]) >= 0.57 &&
                joined(evidence[range], maximumStep: 1.5, maximumGap: 0.60, minimumStep: 0.03)
        }
        guard matches.count == 1, let match = matches.first else { return upperBound }
        return evidence[match.lowerBound].span.start
    }

    private static func recoveredEnd(of last: SpeechAnchor, current: Span, limit: Double,
                                     vocalActivity: [Span]) -> Double? {
        let region = vocalActivity.first {
            $0.start.isFinite && $0.end.isFinite && $0.start <= last.span.start + 0.12 &&
                $0.end > last.span.start + 0.10 && $0.end < limit - 0.12
        }
        let edge = min(limit, region?.end ?? last.span.end)
        return edge >= current.end + 0.35 ? edge : nil
    }

    private static func endingMatches(_ words: [String], in evidence: [SpeechAnchor]) -> [Range<Int>] {
        guard !words.isEmpty, words.count <= evidence.count else { return [] }
        return (0...(evidence.count - words.count)).compactMap { start in
            let range = start..<(start + words.count)
            return evidence[range].lazy.map(\.text).elementsEqual(words) ? range : nil
        }
    }

    private static func meanProbability(_ evidence: ArraySlice<SpeechAnchor>) -> Double {
        evidence.reduce(0) { $0 + $1.probability } / Double(evidence.count)
    }

    private static func joined(_ evidence: ArraySlice<SpeechAnchor>, maximumStep: Double,
                               maximumGap: Double, minimumStep: Double = 0) -> Bool {
        zip(evidence, evidence.dropFirst()).allSatisfy { first, next in
            (minimumStep...maximumStep).contains(next.span.start - first.span.start) &&
                next.span.start - first.span.end <= maximumGap
        }
    }

    private static func matchesWithOneEdit(_ expected: [String], _ heard: [String]) -> Bool {
        guard abs(expected.count - heard.count) <= 1 else { return false }
        var left = 0
        var right = 0
        var edits = 0
        while left < expected.count, right < heard.count {
            if expected[left] == heard[right] {
                left += 1
                right += 1
            } else {
                guard edits == 0 else { return false }
                if expected.count >= heard.count { left += 1 }
                if heard.count >= expected.count { right += 1 }
                edits += 1
            }
        }
        return edits + expected.count - left + heard.count - right <= 1
    }

    public static func align(phrases: [Phrase], anchors: [SpeechAnchor], duration: Double, japaneseReadings: Bool = false,
                             homophones: Bool = false) throws -> [Phrase] {
        let transform: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : { $0 }
        let homophones = homophones && !japaneseReadings
        let evidence = expand(anchors, transform: transform, homophones: homophones)
        let lyricForm: (String) -> String = japaneseReadings ? JapaneseReading.phonetic : JapaneseReading.writtenForm
        let byLine = phrases.map { tokens(lyricForm($0.text)).map { homophones ? syllableKey($0) : $0 } }
        let lyrics = byLine.enumerated().flatMap { row, keys in keys.map { Unit(key: $0, row: row) } }
        guard !lyrics.isEmpty, !evidence.isEmpty else { return phrases.map { candidate($0, span: nil, confidence: 0) } }
        let columns = evidence.count + 1
        guard lyrics.count < 30_000, columns < 30_000, (lyrics.count + 1) * columns <= 14_000_000 else { throw AlignmentError.tooLarge }

        // Global edit path, with free lead-in and lead-out in the recognized audio.
        // A mismatch consumes neither a trusted time nor a lyric match.
        var directions = [UInt8](repeating: 0, count: (lyrics.count + 1) * columns)
        var previous = [Float](repeating: 0, count: columns)
        var current = previous
        for row in 1...lyrics.count {
            try Task.checkCancellation()
            let word = lyrics[row - 1]
            let timeHint = phrases[word.row].source == .supplied || phrases[word.row].source == .estimated
                ? phrases[word.row].span : nil
            current[0] = Float(row)
            let rowOffset = row * columns
            directions[rowOffset] = 1
            for col in 1..<columns {
                let heard = evidence[col - 1]
                let omit = previous[col] + 1
                let extra = current[col - 1] + 0.68
                let same = word.key == heard.text
                let preferred: Float
                if let timeHint, same {
                    let dislocation = max(0, timeHint.start - heard.span.end, heard.span.start - timeHint.end)
                    preferred = Float(min(0.55, dislocation * 0.035))
                } else { preferred = 0 }
                let diagonal = previous[col - 1] + (same ? preferred + Float(1 - heard.probability) * 0.2 : 1.46)
                if diagonal <= omit && diagonal <= extra {
                    current[col] = diagonal
                    directions[rowOffset + col] = same ? 3 : 4
                } else if omit <= extra {
                    current[col] = omit
                    directions[rowOffset + col] = 1
                } else {
                    current[col] = extra
                    directions[rowOffset + col] = 2
                }
            }
            swap(&previous, &current)
        }

        var row = lyrics.count
        var col = previous.indices.min(by: { previous[$0] < previous[$1] }) ?? 0
        var matches: [[(lyric: Int, heard: Int)]] = Array(repeating: [], count: phrases.count)
        while row > 0 {
            switch directions[row * columns + col] {
            case 1: row -= 1
            case 2: col -= 1
            case 3:
                row -= 1
                col -= 1
                matches[lyrics[row].row].append((row, col))
            default:
                row -= 1
                col -= 1
            }
        }

        let usedHeard = Set(matches.flatMap { $0.map(\.heard) })
        var lineOffset = 0
        return phrases.indices.map { index in
            let count = byLine[index].count
            defer { lineOffset += count }
            let recovery = recoveringOpening(Array(matches[index].reversed()), evidence: evidence,
                                             keys: byLine[index], lineStart: lineOffset, usedHeard: usedHeard)
            let points = recovery.points
            guard count > 0, let first = points.first, let last = points.last else {
                return candidate(phrases[index], span: nil, confidence: 0)
            }
            let firstTime = evidence[first.heard].span
            let lastTime = evidence[last.heard].span
            let covered = Double(points.count) / Double(count)
            let compactness = Double(points.count) / Double(last.heard - first.heard + 1)
            let average = points.reduce(0.0) { $0 + evidence[$1.heard].probability } / Double(points.count)
            let time = Span(recovery.onset ?? firstTime.start, lastTime.end)
            let gaps = zip(points, points.dropFirst()).map { evidence[$1.heard].span.start - evidence[$0.heard].span.end }
            let extraLong = time.duration > max(7.0, Double(count) * 1.4) || (gaps.max() ?? 0) > 3.8
            // A cluster of duplicated Whisper timestamps can cover a line's text
            // with high probability while collapsing several words to one sound.
            let minimumDuration = points.reduce(0.0) { partial, point in
                let key = evidence[point.heard].text
                let latinWord = key.first.map { $0.isASCII && $0.isLetter } == true
                return partial + (latinWord ? 0.075 : 0.032)
            }
            let compressed = time.duration < minimumDuration
            let completeEnds = (first.lyric == lineOffset || recovery.openingCovered)
                && last.lyric == lineOffset + count - 1
            let confidence = min(1, covered * (0.72 + 0.28 * average) * sqrt(compactness)) *
                (completeEnds ? 1 : 0.72) * (extraLong || compressed ? 0.45 : 1)
            let enoughEvidence = count <= 2 ? covered == 1 && average > 0.50 : covered >= 0.55 && points.count >= 2
            let hasCredibleDuration = !extraLong && !compressed
            return candidate(phrases[index], span: enoughEvidence && hasCredibleDuration ? time.bounded(by: duration) : nil,
                             confidence: confidence)
        }
    }

    private struct OpeningRecovery {
        var points: [(lyric: Int, heard: Int)]
        var onset: Double?
        var openingCovered: Bool
    }

    /// The first word can be lost to a near-homophone in the same breath
    /// ("A silver…" heard as "The silver…"). Its acoustics still mark the line
    /// opening, so trust the unused token right in front of the continuous run.
    private static func recoveringOpening(_ raw: [(lyric: Int, heard: Int)], evidence: [SpeechAnchor],
                                          keys: [String], lineStart: Int, usedHeard: Set<Int>) -> OpeningRecovery {
        let points = separatingBridgedOpening(raw, evidence: evidence, keys: keys, lineStart: lineStart)
        guard let first = points.first, first.lyric == lineStart + 1, keys.count >= 4, points.count >= 3 else {
            return OpeningRecovery(points: points, onset: nil, openingCovered: false)
        }
        let previous = first.heard - 1
        guard previous >= 0, !usedHeard.contains(previous) else {
            return OpeningRecovery(points: points, onset: nil, openingCovered: false)
        }
        let before = evidence[previous].span
        let start = evidence[first.heard].span
        guard before.start < start.start - 0.02, (-0.15...0.15).contains(start.start - before.end),
              start.start - before.start <= 1.6, (0.05...1.2).contains(before.duration) else {
            return OpeningRecovery(points: points, onset: nil, openingCovered: false)
        }
        return OpeningRecovery(points: points, onset: before.start, openingCovered: true)
    }

    /// A short run of lyric words can be matched to a similar-sounding moment
    /// seconds before the line is actually sung — for example when a foreign
    /// line in the same song is transcribed in the wrong language. The rest of
    /// the line then follows after a long silence, and the reported onset sits
    /// on the wrong phrase. Keep the continuous run, and re-attach an omitted
    /// first word only when it is heard right in front of that run.
    private static func separatingBridgedOpening(_ points: [(lyric: Int, heard: Int)], evidence: [SpeechAnchor],
                                                 keys: [String], lineStart: Int) -> [(lyric: Int, heard: Int)] {
        guard points.count >= 4, keys.count >= 5 else { return points }
        var split = 0
        for index in 1...min(3, points.count - 1) {
            let gap = evidence[points[index].heard].span.start - evidence[points[index - 1].heard].span.end
            guard gap >= 2.2, Double(index) <= Double(points.count) * 0.30,
                  points.count - index >= max(3, Int((Double(keys.count) * 0.6).rounded(.up)))
            else { continue }
            split = index
            break
        }
        guard split > 0 else { return points }
        let kept = Array(points[split...])
        let omitted = kept[0].lyric - lineStart
        guard omitted >= 1, omitted <= 3, kept.count + omitted >= 4 else { return kept }
        // The first word is usually still there just ahead of the continuous
        // run; the global path had already spent it on the earlier phrase.
        var restored: [(lyric: Int, heard: Int)] = []
        var heard = kept[0].heard
        for offset in stride(from: omitted - 1, through: 0, by: -1) {
            let key = keys[offset]
            let floor = max(0, heard - 16)
            guard heard > floor,
                  let earlier = stride(from: heard - 1, through: floor, by: -1).first(where: {
                      evidence[$0].text == key
                          && evidence[$0].span.start >= evidence[heard].span.start - 1.8
                  })
            else { return kept }
            restored.append((lineStart + offset, earlier))
            heard = earlier
        }
        return Array(restored.reversed()) + kept
    }

    private static func candidate(_ phrase: Phrase, span: Span?, confidence: Double) -> Phrase {
        var result = phrase
        result.span = span
        result.confidence = confidence
        result.source = span != nil && confidence >= 0.72 ? .aligned : .uncertain
        result.issue = span == nil ? "待校准 · 未找到可靠匹配" : result.source == .uncertain ? "待校准 · 低置信度" : nil
        return result
    }

    /// Toneless Mandarin syllable used only by the alignment path, so a line still
    /// matches when the recognizer writes a homophone ("走遍" heard as "纵变").
    package static func syllableKey(_ token: String) -> String {
        guard token.unicodeScalars.count == 1, let scalar = token.unicodeScalars.first,
              (0x4e00...0x9fff).contains(scalar.value) || (0x3400...0x4dbf).contains(scalar.value) ||
              (0x20000...0x2fa1f).contains(scalar.value) else { return token }
        if let cached = mandarinSyllables.object(forKey: token as NSString) { return cached as String }
        guard let latin = token.applyingTransform(.mandarinToLatin, reverse: false) else { return token }
        let folded = latin.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let key = folded.isEmpty ? token : "~" + folded
        mandarinSyllables.setObject(key as NSString, forKey: token as NSString)
        return key
    }

    private static func expand(_ anchors: [SpeechAnchor], transform: (String) -> String, homophones: Bool = false) -> [SpeechAnchor] {
        anchors.filter {
            $0.span.start.isFinite && $0.span.end.isFinite && $0.span.duration > 0 &&
            $0.probability.isFinite && $0.probability >= 0.04
        }.sorted { $0.span.start < $1.span.start }.flatMap { anchor -> [SpeechAnchor] in
            let tokens = tokens(transform(anchor.text))
            let keys = homophones ? tokens.map(syllableKey) : tokens
            guard !keys.isEmpty else { return [] }
            let step = anchor.span.duration / Double(keys.count)
            return keys.enumerated().map { index, key in
                let time = anchor.span.start + Double(index) * step
                return SpeechAnchor(key, Span(time, time + step), probability: min(1, anchor.probability))
            }
        }
    }
}
