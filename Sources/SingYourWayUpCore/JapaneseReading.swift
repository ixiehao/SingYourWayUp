import CoreFoundation
import Foundation
import SQLite3

// Adapted from Yomigoyomi. See Resources/Licenses/Yomigoyomi.txt.
public enum JapaneseReading {
    public struct Part: Equatable, Sendable {
        public let text: String
        public let reading: String?
    }

    public static func parts(_ text: String) -> [Part] {
        let annotated = annotate(text)
        var results: [Part] = []
        var index = annotated.startIndex
        func plain(_ text: Substring) {
            results.append(contentsOf: text.map { Part(text: String($0), reading: nil) })
        }
        for match in annotated.matches(of: existing) {
            plain(annotated[index..<match.range.lowerBound])
            if let stem = match.output.1, let reading = match.output.2 ?? match.output.4 ?? match.output.5 {
                results.append(Part(text: String(stem), reading: hiragana(String(reading))))
                if let suffix = match.output.3 { plain(suffix.dropFirst().dropLast()) }
            } else {
                let fields = match.output.0.dropFirst().dropLast().split(separator: "｜", maxSplits: 1, omittingEmptySubsequences: false)
                if fields.count == 2 {
                    results.append(Part(text: String(fields[0]), reading: hiragana(String(fields[1]))))
                } else if let word = fields.first { plain(word) }
            }
            index = match.range.upperBound
        }
        plain(annotated[index...])
        return results
    }

    public static func hasExplicitReading(_ text: String) -> Bool {
        text.matches(of: existing).contains { $0.output.1 != nil || $0.output.0.contains("｜") }
    }

    static func explicitReadingRanges(in text: String) -> [Range<String.Index>] {
        text.matches(of: existing).map(\.range)
    }

    public static func applies(to phrase: Phrase, trackLanguage: SongLanguage?) -> Bool {
        let hasReading = hasExplicitReading(phrase.text)
        let hasKana = phrase.text.contains(kanaScript)
        if let language = phrase.language, language != .auto {
            return language == .ja || (language == .mixed && (hasKana || hasReading))
        }
        if hasReading { return true }
        let language = LyricAligner.suggestLanguage(for: phrase.text)
        return language == .ja || (language == .mixed && hasKana)
            || (trackLanguage == .ja && (language == .zh || language == .mixed) && phrase.text.contains(han))
    }

    static func annotatedLyric(_ text: String) -> String {
        annotate(text).replacing(existing) { match in
            guard let suffix = match.output.3 else { return String(match.output.0) }
            return String(match.output.0.dropLast(suffix.count)) + suffix.dropFirst().dropLast()
        }
    }

    public static func writtenForm(_ text: String) -> String {
        text.replacing(existing) { match in
            if let stem = match.output.1 {
                return String(stem) + (match.output.3.map { String($0.dropFirst().dropLast()) } ?? "")
            }
            if let delimiter = match.output.0.firstIndex(of: "｜") {
                return String(match.output.0.dropFirst()[..<delimiter])
            }
            return String(match.output.0)
        }
    }

    static func phonetic(_ text: String) -> String {
        guard text.contains(han) else { return text }
        let text = applyingLyricReadings(text)
        var result = ""
        var position = text.startIndex
        for match in text.matches(of: existing) {
            result += phoneticPlain(String(text[position..<match.range.lowerBound]))
            if let reading = match.output.2 ?? match.output.4 ?? match.output.5 {
                result += hiragana(String(reading))
                if let suffix = match.output.3 {
                    result += hiragana(String(suffix.dropFirst().dropLast()))
                }
            } else {
                let fields = match.output.0.dropFirst().dropLast().split(separator: "｜", maxSplits: 1, omittingEmptySubsequences: false)
                result += fields.count == 2 ? hiragana(String(fields[1])) : phoneticPlain(String(match.output.0))
            }
            position = match.range.upperBound
        }
        return result + phoneticPlain(String(text[position...]))
    }

    package static var dictionaryURL: URL? {
        let installed = DependencyPaths.installed(in: DependencyPaths.profile).appending(path: "core/JMdict-readings.sqlite")
        if FileManager.default.fileExists(atPath: installed.path) { return installed }
        let bundle = Bundle.main
        if let bundled = bundle.url(forResource: "JMdict-readings", withExtension: "sqlite") { return bundled }
        // Command-line fixtures can use the dictionary in the project directory.
        return bundle.bundleURL.pathExtension == "app" ? nil : URL(fileURLWithPath: "Resources/JMdict-readings.sqlite")
    }

    // Unverified contextual readings can support matching. They are not shown as ruby.
    private static func phoneticPlain(_ text: String) -> String {
        guard text.contains(han) else { return text }
        var result = ""
        var cursor = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            if let match = mixedMatch(in: text, at: index) {
                result += phoneticTokens(String(text[cursor..<index]))
                result += match.reading
                index = match.end
                cursor = index
            } else {
                index = text.index(after: index)
            }
        }
        return result + phoneticTokens(String(text[cursor...]))
    }

    private static func phoneticTokens(_ text: String) -> String {
        guard text.contains(han) else { return text }
        let source = text as NSString
        let tokens = tokenize(text, source: source)
        var result = ""
        var position = 0
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            result += source.substring(with: NSRange(location: position, length: token.range.location - position))
            if let compound = joinedCompound(start: index, tokens: tokens) {
                result += compound.reading
                index = compound.end + 1
                position = NSMaxRange(tokens[compound.end].range)
                continue
            }
            if token.word.contains(han) {
                let verified = reading(for: token, in: source)
                result += splitCompound(token, in: source, reading: verified).map { $0.0.reading + $0.1.reading }
                    ?? verified ?? token.context ?? token.word
            } else {
                result += token.word
            }
            index += 1
            position = NSMaxRange(token.range)
        }
        return result + source.substring(from: position)
    }
    private static let japanese = Locale(identifier: "ja_JP") as CFLocale
    private static let han = /\p{Script=Han}/
    private static let kanaScript = /\p{Script=Hiragana}|\p{Script=Katakana}/
    private static let onlyHan = /[\p{Script=Han}ヶヵ]+/
    private static let startKana = /^[ぁ-ゖァ-ヺー]+/
    private static let endKana = /[ぁ-ゖァ-ヺー]+$/
    private static let followingKana = /^[ぁ-ゖァ-ヺー]{1,5}/
    private static let kanaOnly = /[ぁ-ゖー・]+/
    private static let missingRuby = /〔([^｜〔〕]+)〕/
    // Both the editor's 《かな》 form and inline Japanese LRC's (かな) form
    // specify a sung reading. Han script excludes adjoining Japanese quotes.
    private static let existing = /([\p{Script=Han}ヶヵ]+)(?:《([ぁ-ゖァ-ヺー・]+)》(\{[ぁ-ゖァ-ヺー]*\})?|\(([ぁ-ゖァ-ヺー・]+)\)|（([ぁ-ゖァ-ヺー・]+)）)|〔[^〕]+〕/
    private static let dictionary = ReadingDictionary()
    public static func refreshDictionary() {
        dictionary.reload()
        annotations.removeAllObjects()
    }
    private static let annotations: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 1200
        return cache
    }()

    // Stable textbook readings for a few common compounds, also available in
    // command-line fixtures if the larger dictionary resource is absent.
    private static let common: [String: String] = [
        "百舌鳥": "もず", "日本語": "にほんご", "日本人": "にほんじん", "日本円": "にほんえん",
        "図書館": "としょかん", "小学校": "しょうがっこう", "中学校": "ちゅうがっこう",
        "毎日": "まいにち", "東京": "とうきょう", "手袋": "てぶくろ",
        "風景": "ふうけい", "台風": "たいふう",
        "私達": "わたしたち", "私自身": "わたしじしん",
        // Common lyric readings that the tokenizer's contextual hint gets wrong.
        "一昨日": "おととい", "四月": "しがつ", "四人": "よにん", "二十歳": "はたち",
        "一日中": "いちにちじゅう", "今日中": "きょうじゅう",
        // Whole entries containing kana (何時までも, お兄ちゃん, お姉さん...).
        "お姉さん": "おねえさん", "兄ちゃん": "にいちゃん", "何時もの": "いつもの",
    ]

    // Readings that take precedence over a lone low-priority or conflicting
    // dictionary entry: common surnames the tokenizer already knows.
    private static let overrides: [String: String] = [
        "高木": "たかぎ", "山田": "やまだ", "田中": "たなか", "佐藤": "さとう", "鈴木": "すずき", "伊藤": "いとう",
    ]

    private struct Token {
        let range: NSRange
        let word: String
        let context: String?
    }

    static func annotate(_ text: String) -> String {
        if let cached = annotations.object(forKey: text as NSString) { return cached as String }
        let retry = applyingLyricReadings(text.replacing(missingRuby) { match in
            match.output.1.contains(han) ? String(match.output.1) : String(match.output.0)
        })
        var output = ""
        var index = retry.startIndex
        for match in retry.matches(of: existing) {
            output += annotatePlain(String(retry[index..<match.range.lowerBound]))
            output += retry[match.range]
            index = match.range.upperBound
        }
        output += annotatePlain(String(retry[index...]))
        annotations.setObject(output as NSString, forKey: text as NSString)
        return output
    }

    private static func applyingLyricReadings(_ text: String) -> String {
        let sung = applyPersonCounters(to: text)
        // Keep the kun reading when the tokenizer cannot split the verb from its kana suffix.
        return sung.replacing(/(^|[^\p{Script=Han}])誓(?=[ういっわえお])/) { match in
            String(match.output.1) + "誓《ちか》"
        }
    }

    private static func applyPersonCounters(to text: String) -> String {
        guard text.contains("人") else { return text }
        let counters = /([12１２])人/
        func annotate(_ chunk: Substring) -> String {
            let plain = String(chunk)
            return plain.replacing(counters) { match in
                if plain[..<match.range.lowerBound].last?.isNumber == true || plain[match.range.upperBound...].hasPrefix("称") {
                    return String(match.output.0)
                }
                let reading = "1１".contains(match.output.1) ? "ひとり" : "ふたり"
                return ruby(String(match.output.0), reading: reading)
            }
        }
        var output = ""
        var cursor = text.startIndex
        for reading in text.matches(of: existing) {
            output += annotate(text[cursor..<reading.range.lowerBound])
            output += text[reading.range]
            cursor = reading.range.upperBound
        }
        return output + annotate(text[cursor...])
    }

    private static func isLyricSpacing(_ character: Character) -> Bool {
        character.isWhitespace && !character.isNewline
    }

    private static func tokenize(_ text: String, source: NSString) -> [Token] {
        guard source.length > 0,
              let tokenizer = CFStringTokenizerCreate(
                  nil, text as CFString, CFRange(location: 0, length: source.length),
                  kCFStringTokenizerUnitWord, japanese
              ) else { return [] }

        var tokens: [Token] = []
        var position = 0
        while CFStringTokenizerAdvanceToNextToken(tokenizer).rawValue != 0 {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard range.location >= position, range.length > 0,
                  range.location + range.length <= source.length else { continue }
            let span = NSRange(location: range.location, length: range.length)
            let word = source.substring(with: span)
            var context: String?
            if word.contains(han) {
                let transcription = CFStringTokenizerCopyCurrentTokenAttribute(
                    tokenizer, kCFStringTokenizerAttributeLatinTranscription
                )
                if let romanized = transcription as? String {
                    context = contextualKana(romanized)
                }
            }
            tokens.append(Token(range: span, word: word, context: context))
            position = NSMaxRange(span)
        }
        return tokens
    }

    private static func annotatePlain(_ text: String) -> String {
        guard text.contains(han) else { return text }
        var output = ""
        var cursor = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            if let match = mixedMatch(in: text, at: index) {
                output += annotateTokens(String(text[cursor..<index]))
                output += ruby(match.surface, reading: match.reading)
                index = match.end
                cursor = index
            } else {
                index = text.index(after: index)
            }
        }
        return output + annotateTokens(String(text[cursor...]))
    }

    private static func annotateTokens(_ text: String) -> String {
        guard text.contains(han) else { return text }
        let source = text as NSString
        let tokens = tokenize(text, source: source)
        var output = ""
        var position = 0
        var index = 0
        func appendRuby(_ word: String, reading: String?) {
            let afterHan = output.last.map { String($0).contains(han) } ?? false
            output += ruby(word, reading: reading, afterHan: afterHan)
        }
        while index < tokens.count {
            let token = tokens[index]
            output += source.substring(with: NSRange(location: position, length: token.range.location - position))
            if let compound = joinedCompound(start: index, tokens: tokens) {
                appendRuby(compound.word, reading: compound.reading)
                index = compound.end + 1
                position = NSMaxRange(tokens[compound.end].range)
                continue
            }
            if token.word.contains(han) {
                let verified = reading(for: token, in: source)
                if let (left, right) = splitCompound(token, in: source, reading: verified) {
                    appendRuby(left.word, reading: left.reading)
                    appendRuby(right.word, reading: right.reading)
                } else {
                    appendRuby(token.word, reading: verified)
                }
            } else {
                output += token.word
            }
            index += 1
            position = NSMaxRange(token.range)
        }
        return output + source.substring(from: position)
    }

    private struct ReadWord {
        let word: String
        let reading: String
    }

    private static let mixedParticles: Set<Character> = Set("はがをにでのもへとやかねよなださ")

    /// Dictionary surfaces such as 何時までも, お兄ちゃん or いつの間にか contain
    /// kana next to kanji, so token-by-token annotation never sees the whole word.
    /// Longest-match them before tokenizing.
    private static func mixedMatch(in text: String, at start: String.Index) -> (surface: String, reading: String, end: String.Index)? {
        var end = start
        var length = 0
        var longest: (surface: String, reading: String, end: String.Index)?
        while end < text.endIndex, length < 12 {
            end = text.index(after: end)
            length += 1
            let surface = String(text[start..<end])
            guard surface.contains(han), surface.contains(kanaScript) else { continue }
            // Context rules resolve these homographs better than whole-word
            // entries: 咲いた is さいた (not わらいた), 瞬く間 is またたくま.
            if surface.hasPrefix("咲") || surface.hasPrefix("瞬く") { continue }
            if let last = surface.last, isKana(last),
               surface.dropLast().last.map({ String($0).contains(han) }) == true {
                let trailing = surface.reversed().prefix(while: isKana)
                // 今日は is 今日 + は, not the greeting こんにちは.
                if trailing.count == 1, mixedParticles.contains(last) { continue }
            }
            if let candidate = mixedCandidate(for: surface) {
                let hanCount = surface.count { String($0).contains(han) }
                // A lone low-priority han+okurigana entry such as 越え (ごえ) must
                // not replace a verified conjugated verb (越え = こえ).
                if candidate.priority == 0, hanCount == 1, let first = surface.first, String(first).contains(han) {
                    continue
                }
                longest = (surface, candidate.reading, end)
            }
        }
        return longest
    }

    private static func mixedCandidate(for surface: String) -> (reading: String, priority: Int)? {
        let entries = dictionary.mixedEntries(for: surface) ?? []
        if let usual = common[surface], entries.isEmpty || entries.contains(where: { $0.kana == usual }) {
            return (usual, 3)
        }
        guard !entries.isEmpty else { return nil }
        let topPriority = entries.map(\.priority).max() ?? 0
        guard let best = entries.first(where: { $0.priority == topPriority }) else { return nil }
        return (best.kana, topPriority)
    }

    private static func isKana(_ character: Character) -> Bool {
        String(character).contains(kanaScript)
    }

    private static func splitCompound(_ token: Token, in source: NSString, reading: String?) -> (ReadWord, ReadWord)? {
        guard let context = reading ?? token.context, token.word.count <= 12 else { return nil }
        var candidate: (ReadWord, ReadWord)?
        for boundary in token.word.indices.dropFirst() {
            let left = String(token.word[..<boundary])
            let right = String(token.word[boundary...])
            guard left.contains(han), left.contains(endKana),
                  right.first.map({ String($0).contains(han) }) == true,
                  let leftReading = exactReading(left, context: nil) ?? inflectedReading(left, context: nil),
                  context.hasPrefix(leftReading), context.count > leftReading.count else { continue }
            let remainder = String(context.dropFirst(leftReading.count))
            let offset = left.utf16.count
            let tail = Token(range: NSRange(location: token.range.location + offset, length: token.range.length - offset),
                             word: right, context: remainder)
            guard Self.reading(for: tail, in: source) == remainder else { continue }
            guard candidate == nil else { return nil }
            candidate = (ReadWord(word: left, reading: leftReading), ReadWord(word: right, reading: remainder))
        }
        return candidate
    }

    private static func reading(for token: Token, in source: NSString) -> String? {
        if let contextual = neighboringKanaReading(token, source: source) ?? windReading(token, source: source)
            ?? irregularStem(token, source: source)
            ?? nominalizedAdjectiveReading(token, in: source) { return contextual }

        let exact = exactReading(token.word, context: token.context)
        if let exact, exact == token.context { return exact }
        let inflected = inflectedReading(token.word, context: token.context)
        // An isolated written stem may have a noun entry (越え = ごえ),
        // even when the contextual reading identifies a verified verb (こえ).
        if let inflected, inflected == token.context { return inflected }
        return exact ?? inflected
            ?? inflectedReadingAcrossTokenBoundary(token, in: source)
            ?? readingAfterKanaPrefix(token, in: source)
    }

    // A trailing さ can turn an adjective into a noun: 弱さ uses よわ even though 弱 alone is じゃく.
    private static func nominalizedAdjectiveReading(_ token: Token, in source: NSString) -> String? {
        let end = NSMaxRange(token.range)
        guard let context = token.context, end < source.length,
              source.character(at: end) == 0x3055,
              dictionary.entries(for: token.word + "さ").contains(where: { $0.kana == context + "さ" }),
              dictionary.entries(for: token.word + "い").contains(where: { $0.kana == context + "い" }) else { return nil }
        return context
    }

    // The tokenizer occasionally attaches the last kana of a preceding word to a new word, e.g. き線 in 白き線.
    private static func readingAfterKanaPrefix(_ token: Token, in source: NSString) -> String? {
        guard let prefix = token.word.prefixMatch(of: startKana), let context = token.context else { return nil }
        let kana = hiragana(String(prefix.output))
        guard context.hasPrefix(kana) else { return nil }
        let rest = String(token.word[prefix.range.upperBound...])
        guard rest.contains(han) else { return nil }
        let length = prefix.output.utf16.count
        let remainder = Token(range: NSRange(location: token.range.location + length, length: token.range.length - length),
                              word: rest, context: String(context.dropFirst(kana.count)))
        return reading(for: remainder, in: source).map { kana + $0 }
    }

    private static func neighboringKanaReading(_ token: Token, source: NSString) -> String? {
        // The tokenizer merges 何 and に into a single token; keep the reading
        // instead of leaking the kanji when no whole-word entry exists (何にだって).
        if token.word == "何に" { return "なにに" }
        let end = NSMaxRange(token.range)
        let after = source.substring(with: NSRange(location: end, length: min(source.length - end, 3)))
        // 咲いた and 咲いて use the sound change of 咲く. The dictionary also contains the homograph 咲い (わらい).
        if token.word.wholeMatch(of: /咲(?:い[たて]?)?/) != nil,
           (String(token.word.dropFirst()) + after).prefixMatch(of: /い[たて]/) != nil,
           dictionary.entries(for: "咲く").contains(where: { $0.kana == "さく" }) {
            return "さ" + String(token.word.dropFirst())
        }
        if token.word == "瞬く", after.hasPrefix("間") { return "またたく" }
        if token.word == "間" {
            let before = source.substring(to: token.range.location)
            if before.hasSuffix("瞬く") || (before.hasSuffix("いつの") && after.hasPrefix("に")) { return "ま" }
        }
        guard token.word.wholeMatch(of: onlyHan) != nil else { return nil }
        // The tokenizer can split the honorific off an established word such as 父さん.
        if after.hasPrefix("さん"), let reading = exactReading(token.word + "さん", context: nil), reading.hasSuffix("さん") {
            return String(reading.dropLast(2))
        }
        // A stand-alone first-person pronoun uses the everyday reading in lyrics.
        if token.word == "私", !after.hasPrefix("ども"),
           after.first.map({ !String($0).contains(han) }) ?? true { return "わたし" }
        // A stand-alone second-person pronoun before a particle reads きみ.
        guard token.word == "君", let particle = after.first, "をがにはへのとも".contains(particle),
              source.substring(to: token.range.location).last.map({ !String($0).contains(han) }) ?? true else { return nil }
        return "きみ"
    }

    private static func windReading(_ token: Token, source: NSString) -> String? {
        guard token.word == "風" else { return nil }
        let before = source.substring(to: token.range.location)
        let after = source.substring(from: NSMaxRange(token.range))
        // Adjacent kanji and katakana can form a compound or a style suffix, such as 和風 or カフェ風.
        guard before.last.map({ !String($0).contains(/\p{Script=Han}|\p{Script=Katakana}/) }) ?? true,
              after.first.map({ !String($0).contains(/\p{Script=Han}|\p{Script=Katakana}/) }) ?? true else { return nil }
        let manner = ["こんな", "そんな", "あんな", "どんな", "こういう", "そういう", "ああいう", "どういう"]
        if manner.contains(where: before.hasSuffix),
           after.isEmpty || ["に", "な", "だ", "です", "で"].contains(where: after.hasPrefix) { return "ふう" }
        return "かぜ"
    }

    private static func joinedCompound(
        start: Int, tokens: [Token]
    ) -> (word: String, reading: String, end: Int)? {
        let first = tokens[start]
        guard first.word.wholeMatch(of: onlyHan) != nil else { return nil }
        var current = first.word
        var context = first.context
        var matching: (word: String, reading: String, end: Int)?
        for index in (start + 1)..<tokens.count {
            let next = tokens[index]
            guard NSMaxRange(tokens[index - 1].range) == next.range.location,
                  next.word.wholeMatch(of: onlyHan) != nil,
                  current.utf16.count + next.word.utf16.count <= 12 else { break }
            current += next.word
            if let left = context, let right = next.context {
                context = left + right
            } else {
                context = nil
            }
            if let reading = exactReading(current, context: context, joining: true) {
                matching = (current, reading, index)
            }
        }
        return matching
    }

    private static func exactReading(_ word: String, context: String?, joining: Bool = false) -> String? {
        if let forced = overrides[word], !joining { return forced }
        let entries = dictionary.entries(for: word)
        if let usual = common[word], entries.isEmpty || entries.contains(where: { $0.kana == usual }) {
            return usual
        }
        if let context, entries.contains(where: { $0.kana == context }) { return context }
        if entries.count == 1, let entry = entries.first, !joining || entry.priority > 0 {
            return entry.kana
        }
        // When tokens are joined into a whole compound, the tokenizer's
        // combined hint (よんにん for 四人) need not match any entry. Fall back
        // to the most common dictionary reading instead of dropping the word.
        guard joining, !entries.isEmpty else { return nil }
        let topPriority = entries.map(\.priority).max() ?? 0
        return entries.first(where: { $0.priority == topPriority })?.kana
    }

    private static func irregularStem(_ token: Token, source: NSString) -> String? {
        // Foundation sometimes separates 来 from ない or て and reads the
        // single character as らい. Resolve the verified verb before that prefix.
        guard token.word == "来", dictionary.entries(for: "来る").contains(where: { $0.kana == "くる" }) else { return nil }
        let end = NSMaxRange(token.range)
        let suffix = source.substring(with: NSRange(location: end, length: min(source.length - end, 8)))
        if ["ない", "なかっ", "なく", "なくて", "られ", "れな", "よう", "させ"].contains(where: suffix.hasPrefix) { return "こ" }
        if ["る", "れば"].contains(where: suffix.hasPrefix) { return "く" }
        if ["た", "て", "ま", "なさい"].contains(where: suffix.hasPrefix) { return "き" }
        return nil
    }

    private struct Conjugation {
        let lemma: String
        let surfaces: [String]
    }

    // Positions correspond to the source POS groups in build-readings.py.
    // Includes potential forms commonly used in lyrics, including colloquial ら-omission for 一段 verbs.
    private static let conjugations: [Conjugation] = [
        .init(lemma: "る", surfaces: ["", "た", "て", "ます", "ない", "れば", "よう", "られる", "させる", "れる"]),
        .init(lemma: "う", surfaces: ["わ", "い", "っ", "え", "お", "った", "って", "えば", "おう", "える"]),
        .init(lemma: "く", surfaces: ["か", "き", "い", "け", "こ", "いた", "いて", "けば", "こう", "ける"]),
        .init(lemma: "く", surfaces: ["か", "き", "っ", "け", "こ", "った", "って", "けば", "こう", "ける"]),
        .init(lemma: "ぐ", surfaces: ["が", "ぎ", "い", "げ", "ご", "いだ", "いで", "げば", "ごう", "げる"]),
        .init(lemma: "す", surfaces: ["さ", "し", "せ", "そ", "した", "して", "せば", "そう", "せる"]),
        .init(lemma: "つ", surfaces: ["た", "ち", "っ", "て", "と", "った", "って", "てば", "とう", "てる"]),
        .init(lemma: "ぬ", surfaces: ["な", "に", "ん", "ね", "の", "んだ", "んで", "ねば", "のう", "ねる"]),
        .init(lemma: "ぶ", surfaces: ["ば", "び", "ん", "べ", "ぼ", "んだ", "んで", "べば", "ぼう", "べる"]),
        .init(lemma: "む", surfaces: ["ま", "み", "ん", "め", "も", "んだ", "んで", "めば", "もう", "める"]),
        .init(lemma: "る", surfaces: ["ら", "り", "っ", "れ", "ろ", "った", "って", "れば", "ろう", "れる"]),
        .init(lemma: "い", surfaces: ["き", "く", "かっ", "かった", "けれ", "ければ", "くて", "くない", "さ"]),
        .init(lemma: "る", surfaces: ["た", "て", "ます", "ない", "れば", "よう", "られる"]),
    ]

    private static func inflectedReading(_ word: String, context: String?) -> String? {
        guard let tail = word.firstMatch(of: endKana) else { return nil }
        let okurigana = String(tail.output)
        var candidates: Set<String> = []
        for (index, conjugation) in conjugations.enumerated() {
            let mask = 1 << index
            for surface in conjugation.surfaces where okurigana.hasSuffix(surface) {
                let spelling = String(word.dropLast(surface.count)) + conjugation.lemma
                let entries = dictionary.entries(for: spelling)
                for entry in entries where entry.forms & mask != 0 && entry.kana.hasSuffix(conjugation.lemma) {
                    var stem = String(entry.kana.dropLast(conjugation.lemma.count))
                    if index == 12, stem.hasSuffix("く") {
                        stem.removeLast()
                        switch surface {
                        case "ない", "よう", "られる": stem += "こ"
                        case "れば": stem += "く"
                        default: stem += "き"
                        }
                    }
                    candidates.insert(stem + surface)
                }
            }
        }
        if let context, candidates.contains(context) { return context }
        return candidates.count == 1 ? candidates.first : nil
    }

    private static func inflectedReadingAcrossTokenBoundary(_ token: Token, in source: NSString) -> String? {
        let rest = source.substring(from: NSMaxRange(token.range))
        guard let following = rest.firstMatch(of: followingKana) else { return nil }
        let kana = following.output
        for length in (1...kana.count).reversed() {
            let extensionText = String(kana.prefix(length))
            let suffix = hiragana(extensionText)
            let context = token.context.map { $0 + suffix }
            if let inferred = inflectedReading(token.word + extensionText, context: context),
               inferred.hasSuffix(suffix), inferred.count > suffix.count {
                return String(inferred.dropLast(suffix.count))
            }
        }
        return nil
    }

    private static func contextualKana(_ transcription: String) -> String? {
        let input = transcription.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let hira = hiragana(input)
        if hira.wholeMatch(of: kanaOnly) != nil { return hira }
        let expanded = input.replacingOccurrences(of: "ō", with: "ou")
            .replacingOccurrences(of: "ū", with: "uu")
        guard let kana = expanded.applyingTransform(.latinToHiragana, reverse: false),
              kana.wholeMatch(of: kanaOnly) != nil else { return nil }
        return kana
    }

    private static func hiragana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            (0x30A1...0x30F6).contains(scalar.value) ? UnicodeScalar(scalar.value - 0x60)! : scalar
        }))
    }

    private static func ruby(_ word: String, reading: String?, afterHan: Bool = false) -> String {
        guard let reading else { return word }
        if word.wholeMatch(of: onlyHan) != nil {
            // An explicit opening delimiter keeps a preceding unread kanji outside this ruby.
            return afterHan ? "〔\(word)｜\(reading)〕" : "\(word)《\(reading)》"
        }
        if let prefix = word.prefixMatch(of: startKana), reading.hasPrefix(hiragana(String(prefix.output))) {
            return String(prefix.output) + ruby(String(word[prefix.range.upperBound...]), reading: String(reading.dropFirst(prefix.output.count)))
        }
        if let trailing = word.firstMatch(of: endKana) {
            let suffix = String(trailing.output)
            let stem = word[..<trailing.range.lowerBound]
            let kanaSuffix = hiragana(suffix)
            if stem.wholeMatch(of: onlyHan) != nil, reading.hasSuffix(kanaSuffix), reading.count > kanaSuffix.count {
                if afterHan { return "〔\(word)｜\(reading)〕" }
                return "\(stem)《\(reading.dropLast(kanaSuffix.count))》{\(suffix)}"
            }
        }
        return "〔\(word)｜\(reading)〕"
    }
}

private final class ReadingDictionary: @unchecked Sendable {
    struct Entry {
        let kana: String
        let priority: Int
        let forms: Int
    }

    private var connection: OpaquePointer?
    private var lookup: OpaquePointer?
    private let lock = NSLock()
    private var cache: [String: [Entry]] = [:]
    private var mixed: [String: [Entry]]?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init() {
        reload()
    }

    func reload() {
        lock.withLock {
            sqlite3_finalize(lookup)
            sqlite3_close(connection)
            lookup = nil
            connection = nil
            cache.removeAll()
            mixed = nil
            openDictionary()
        }
    }

    /// Surfaces that mix kanji and kana, loaded lazily on first use.
    func mixedEntries(for surface: String) -> [Entry]? {
        lock.withLock {
            if mixed == nil { mixed = loadMixedEntries() }
            return mixed?[surface]
        }
    }

    private func loadMixedEntries() -> [String: [Entry]] {
        var result: [String: [Entry]] = [:]
        guard let connection else { return result }
        var statement: OpaquePointer?
        let sql = "SELECT surface, kana, priority, forms FROM readings WHERE surface GLOB '*[ぁ-ゖァ-ヺ]*' AND surface GLOB '*[一-龯]*' AND length(surface) <= 12"
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { return result }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let surfaceText = sqlite3_column_text(statement, 0),
                  let kanaText = sqlite3_column_text(statement, 1) else { continue }
            let entry = Entry(kana: String(cString: kanaText),
                              priority: Int(sqlite3_column_int(statement, 2)),
                              forms: Int(sqlite3_column_int(statement, 3)))
            result[String(cString: surfaceText), default: []].append(entry)
        }
        return result
    }

    private func openDictionary() {
        var database: OpaquePointer?
        var query: OpaquePointer?
        if let url = JapaneseReading.dictionaryURL, sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
           sqlite3_prepare_v2(database, "SELECT kana, priority, forms FROM readings WHERE surface = ?", -1, &query, nil) == SQLITE_OK {
            connection = database
            lookup = query
        } else {
            sqlite3_finalize(query)
            sqlite3_close(database)
            connection = nil
            lookup = nil
        }
    }

    deinit {
        sqlite3_finalize(lookup)
        sqlite3_close(connection)
    }

    func entries(for surface: String) -> [Entry] {
        return lock.withLock {
            guard let lookup else { return [] }
            if let value = cache[surface] { return value }
            sqlite3_reset(lookup)
            sqlite3_bind_text(lookup, 1, surface, -1, transient)
            var result: [Entry] = []
            while sqlite3_step(lookup) == SQLITE_ROW {
                if let kana = sqlite3_column_text(lookup, 0) {
                    result.append(Entry(kana: String(cString: kana), priority: Int(sqlite3_column_int(lookup, 1)),
                                        forms: Int(sqlite3_column_int(lookup, 2))))
                }
            }
            if cache.count >= 8_192 { cache.removeAll(keepingCapacity: true) }
            cache[surface] = result
            return result
        }
    }
}
