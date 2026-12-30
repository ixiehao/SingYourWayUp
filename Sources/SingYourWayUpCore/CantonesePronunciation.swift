import Foundation

package enum CantonesePronunciation {
    private static let han = /\p{Script=Han}/
    private static let latinOrDigit = /[\p{Script=Latin}\p{Nd}]/
    private static let colloquial = /[嘅咗冇喺嗰咁啲哋佢喎畀嚟嘢啱唔]|(?:乜嘢|點解|点解)/
    private static let titleHint = /(?:粵語|粤语|廣東話|广东话|[Cc]antonese)/
    private static let commonLocativeHeads: Set<Character> = Set("心夢梦眼眸風风歌淚泪夜雨家手腦脑懷怀雲云霧雾")
    private static let detection: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 64
        return cache
    }()
    private static let lexicon = Lexicon()

    package static func likelyCantonese(title: String, lyrics: String) -> Bool {
        if title.contains(titleHint) { return true }
        if let cached = detection.object(forKey: lyrics as NSString) { return cached.boolValue }
        let result = lyrics.contains(colloquial)
        detection.setObject(NSNumber(value: result), forKey: lyrics as NSString)
        return result
    }

    package static func applies(to phrase: Phrase) -> Bool {
        switch phrase.language {
        case .ja, .ko, .en: return false
        default:
            return phrase.text.contains(han)
                && !phrase.text.contains(/[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/)
        }
    }

    package static func guide(for text: String) -> LyricReadingGuide {
        let written = JapaneseReading.writtenForm(text)
        let original = Array(written)
        let converted = Array(written.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) ?? written)
        var lookup = converted.count == original.count ? converted : original
        for index in original.indices.dropFirst() where original[index] == "里" && commonLocativeHeads.contains(original[index - 1]) {
            // Restore the locative graph for both dictionary lookup and contextual speech.
            lookup[index] = "裡"
        }
        var sentence = lookup
        var parts: [LyricReadingGuide.Part] = []
        var index = 0
        while index < original.count {
            guard String(original[index]).contains(han) else {
                let start = index
                repeat { index += 1 } while index < original.count && !String(original[index]).contains(han)
                parts.append(.init(text: String(original[start..<index]), kana: nil, romanized: nil, spokenWord: nil))
                continue
            }
            let readings = longestReading(in: lookup, original: original, from: index)
            guard let readings else {
                parts.append(.init(text: String(original[index]), kana: nil, romanized: nil, spokenWord: nil))
                index += 1
                continue
            }
            for reading in readings {
                let character = lookup[index]
                var spoken = character
                if character == "樂" && reading == "lok6" {
                    // The system's isolated reading of 樂 is ngok6. 落 supplies lok6.
                    spoken = "落"
                    if readings.count == 1 { sentence[index] = spoken }
                } else if lexicon.multipleReadings.contains(character) {
                    spoken = lexicon.examples[reading] ?? character
                }
                parts.append(.init(text: String(original[index]), kana: nil, romanized: reading, spokenWord: String(spoken)))
                index += 1
            }
        }
        return LyricReadingGuide(parts: parts, spokenSentence: written.contains(han) ? String(sentence) : nil)
    }

    package static func reading(for text: String) -> String? {
        let parts = guide(for: text).parts
        guard parts.contains(where: { $0.romanized != nil }) else { return nil }
        var reading = ""
        var previousWasJyutping = false
        for part in parts {
            if let jyutping = part.romanized {
                if let last = reading.last, !last.isWhitespace { reading += " " }
                reading += jyutping
            } else {
                if previousWasJyutping, part.text.prefixMatch(of: latinOrDigit) != nil { reading += " " }
                reading += part.text
            }
            previousWasJyutping = part.romanized != nil
        }
        return reading
    }

    private static func longestReading(in characters: [Character], original: [Character], from index: Int) -> [String]? {
        let longest = min(8, characters.count - index)
        for count in stride(from: longest, through: 1, by: -1) {
            let range = index..<(index + count)
            if let reading = lexicon.readings[String(characters[range])] ?? lexicon.readings[String(original[range])] {
                return reading.split(separator: " ").map(String.init)
            }
        }
        return nil
    }

    private struct Lexicon {
        var readings: [String: String] = [:]
        var examples: [String: Character] = [:]
        var multipleReadings: Set<Character> = []

        init() {
            guard let file = Bundle.main.url(forResource: "Cantonese", withExtension: "tsv")
                    ?? Bundle.module.url(forResource: "Cantonese", withExtension: "tsv"),
                  let text = try? String(contentsOf: file, encoding: .utf8) else { return }
            for line in text.split(separator: "\n") where !line.hasPrefix("#") {
                let fields = line.split(separator: "\t")
                guard fields.count >= 2 else { continue }
                let word = fields[0]
                if word.hasPrefix("@"), let example = fields[1].first {
                    examples[String(word.dropFirst())] = example
                } else {
                    readings[String(word)] = String(fields[1])
                    if fields.count == 3, let character = word.first { multipleReadings.insert(character) }
                }
            }
        }
    }
}
