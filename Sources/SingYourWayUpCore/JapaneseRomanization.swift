import Foundation
import NaturalLanguage

public enum JapaneseRomanization {
    package static func canGuide(_ phrase: Phrase, trackLanguage: SongLanguage?) -> Bool {
        if JapaneseReading.applies(to: phrase, trackLanguage: trackLanguage) { return phrase.text.contains(japaneseScript) }
        guard phrase.language == nil || phrase.language == .auto || phrase.language == .mixed else { return false }
        return phrase.text.contains(/[\p{Script=Hiragana}\p{Script=Katakana}]/)
    }

    /// Displays modified Hepburn using the same readings as the lyric's furigana.
    /// Unresolved kanji and other scripts are kept in place.
    public static func reading(for text: String) -> String? {
        var output = ""
        var converted = false
        var previousIsJapanese = false
        for group in groups(for: text) {
            if let last = output.last, let first = group.written.first,
               last.isLetterOrNumber, first.isLetterOrNumber,
               group.japanese || previousIsJapanese {
                output += " "
            }
            if group.japanese {
                let result = romanize(group, afterWord: endsInWord(output))
                output += result.text
                converted = converted || result.converted
            } else {
                output += group.written
            }
            previousIsJapanese = group.japanese
        }
        return converted ? output : nil
    }

    package static func guide(for text: String) -> LyricReadingGuide {
        var preceding = ""
        var spoken = ""
        var hasJapanese = false
        var hasUnconfirmedReading = false
        let parts = groups(for: text).map { group in
            let afterWord = endsInWord(preceding)
            preceding += group.written
            guard group.japanese else {
                spoken += group.written
                return LyricReadingGuide.Part(text: group.written, kana: nil, romanized: nil, spokenWord: nil)
            }
            let kana = spokenKana(group, afterWord: afterWord)
            guard !kana.contains(kanji) else {
                hasUnconfirmedReading = true
                return LyricReadingGuide.Part(text: group.written, kana: nil, romanized: nil, spokenWord: nil)
            }
            hasJapanese = true
            let word = speechSpelling(kana)
            spoken += word
            return LyricReadingGuide.Part(text: group.written, kana: kana,
                                         romanized: romanize(group, afterWord: afterWord).text, spokenWord: word)
        }
        return LyricReadingGuide(parts: parts, spokenSentence: hasJapanese && !hasUnconfirmedReading ? spoken : nil)
    }

    private static func groups(for text: String) -> [Group] {
        let parts = JapaneseReading.parts(text)
        let written = parts.map(\.text).joined()
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.japanese)
        tokenizer.string = written
        var starts: [Int: String] = [:]
        for range in tokenizer.tokens(for: written.startIndex..<written.endIndex) {
            let token = String(written[range])
            let location = NSRange(range, in: written).location
            if let pieces = splitAuxiliary[token] {
                // 食べてく / 食べてる: the auxiliary after the te-form starts a
                // new word so the output reads "tabete ku", not "tabe teku".
                var offset = location
                for piece in pieces {
                    starts[offset] = piece
                    offset += piece.utf16.count
                }
            } else {
                starts[location] = token
            }
        }

        var groups: [Group] = []
        var offset = 0
        for part in parts {
            let japanese = part.reading != nil || part.text.contains(japaneseScript)
            let token = starts[offset]
            if let previous = groups.last, previous.japanese == japanese,
               !japanese || token == nil || joins(previous, to: token ?? "") {
                groups[groups.count - 1].written += part.text
                groups[groups.count - 1].pronunciation += part.reading ?? part.text
                if part.reading != nil { groups[groups.count - 1].hasReading = true }
            } else {
                groups.append(Group(written: part.text, pronunciation: part.reading ?? part.text,
                                    japanese: japanese, hasReading: part.reading != nil))
            }
            offset += part.text.utf16.count
        }
        return groups
    }

    private struct Group {
        var written: String
        var pronunciation: String
        let japanese: Bool
        var hasReading: Bool
    }

    private static let japaneseScript = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}ー]/
    private static let kanji = /\p{Script=Han}/
    private static let katakana = /[\p{Script=Katakana}ー]/
    private static let hiraganaScript = /\p{Script=Hiragana}/
    private static let inflectionEndings: Set<String> = [
        "ない", "なかった", "たい", "たかった", "たら", "ず",
        "れ", "れた", "れて", "られ", "られる", "られた", "られて", "すぎた", "すぎる",
    ]

    private static let splitAuxiliary: [String: [String]] = [
        "てく": ["て", "く"], "てる": ["て", "る"], "てた": ["て", "た"],
        "でく": ["で", "く"], "でる": ["で", "る"], "でた": ["で", "た"],
    ]

    private static func joins(_ previous: Group, to token: String) -> Bool {
        if let first = token.first, "ーぁぃぅぇぉゃゅょァィゥェォャュョ".contains(first) { return true }
        if previous.pronunciation.last == "っ" || previous.pronunciation.last == "ッ" {
            return token.first.map { String($0).wholeMatch(of: japaneseScript) != nil } == true
        }
        // Nasal te/ta forms such as 読んで and 呼んだ can also be split.
        if (token == "で" || token == "だ"), previous.written.contains(/\p{Script=Han}ん$/) { return true }
        if let first = token.first, let last = previous.written.last,
           String(first).wholeMatch(of: katakana) != nil,
           String(last).wholeMatch(of: katakana) != nil { return true }
        // Apple can tokenize the suffix separately from a conjugated stem.
        // Require okurigana so particles and bare nouns keep their own cards.
        if previous.written.contains(kanji), let last = previous.written.last,
           String(last).wholeMatch(of: hiraganaScript) != nil,
           inflectionEndings.contains(token) || (token == "さ" && "なしらか".contains(last)) {
            return true
        }
        if token == "って", previous.written.hasSuffix("した") { return true }
        // Contracted progressive/causative endings stay attached: 食べちゃう → tabechau.
        if ["ちゃう", "じゃう", "ちゃった", "じゃった", "ちゃって", "じゃって"].contains(token) { return true }
        // でも is one word after a noun or stem: 何度でも → nando demo.
        if previous.written == "で", token == "も" { return true }
        // 君しかいない → kimi shika inai; 歌っていたい → utatte itai.
        if previous.written == "い", ["たい", "たく", "たかった", "ない", "なかった"].contains(token) { return true }
        return previous.written == "お" || ["て", "た", "さま"].contains(token)
    }

    private static func endsInWord(_ text: String) -> Bool {
        text.reversed().first { !$0.isWhitespace && !"」』）)]〉》】".contains($0) }?.isLetterOrNumber == true
    }

    private static func spokenKana(_ group: Group, afterWord: Bool) -> String {
        let kana = hiragana(group.pronunciation)
        // Explicit readings can specify a pronunciation different from the written particle.
        if afterWord, !group.hasReading, kana == group.written {
            if kana == "は" { return "わ" }
            if kana == "へ" { return "え" }
        }
        if kana == "こんにちは" { return "こんにちわ" }
        if kana == "こんばんは" { return "こんばんわ" }
        if kana == "を" { return "お" }
        return kana
    }

    private static func speechSpelling(_ kana: String) -> String {
        // Kyoko can shorten or split these vowels in an all-hiragana utterance.
        // The prolonged sound mark preserves the confirmed reading in speech only.
        switch kana {
        case "そうまとう": return "ソーマトー"
        case "とおい": return "トーイ"
        // Preserve the vowel onset after the nasal. Without a pause, Kyoko
        // can insert a consonant here, even if the input is written as 善悪.
        case "ぜんあく": return "ぜん、あく"
        default: return kana
        }
    }

    private static func romanize(_ group: Group, afterWord: Bool) -> (text: String, converted: Bool) {
        let kana = spokenKana(group, afterWord: afterWord)
        let endsInKanjiThenU = group.written.hasSuffix("う") && group.written.dropLast().last.map {
            String($0).contains(kanji)
        } == true
        let preserveFinalU = endsInKanjiThenU || uEndingVerbs.contains(kana)
        let letters = Array(kana)
        var index = 0
        var output = ""
        var converted = false
        var doubledConsonant = false
        while index < letters.count {
            let letter = letters[index]
            let next = index + 1 < letters.count ? letters[index + 1] : nil
            index += 1
            switch letter {
            case "っ":
                if doubledConsonant { output += "'" }
                doubledConsonant = true
                converted = true
                continue
            case "ー":
                if let last = output.last, let mark = longVowels[last] {
                    output.removeLast()
                    output.append(mark)
                } else if output.last.map({ !longVowels.values.contains($0) }) ?? true {
                    output += "ー"
                }
                continue
            default:
                break
            }

            let pair = next.map { String(letter) + String($0) }.flatMap { combinations[$0] }
            let syllable = pair ?? basic[letter]
            if doubledConsonant {
                output += syllable.map(double) ?? "'"
                doubledConsonant = false
            }
            guard let syllable else {
                output.append(letter)
                continue
            }
            converted = true
            if pair != nil { index += 1 }
            if letter == "ん", let next, "あいうえおぁぃぅぇぉやゆよゃゅょ".contains(next) {
                output += "n'"
            } else if let last = output.last, let long = longVowels[last],
                      !(preserveFinalU && index == letters.count && letter == "う"),
                      ((letter == "う" && last == "o") || (letter != "い" && syllable == String(last))) {
                output.removeLast()
                output.append(long)
            } else {
                output += syllable
            }
        }
        if doubledConsonant { output += "'" }
        return (output, converted)
    }

    private static func double(_ syllable: String) -> String {
        if syllable.hasPrefix("ch") { return "t" }
        guard let first = syllable.first, !"aeioun".contains(first) else { return "'" }
        return String(first)
    }

    private static func hiragana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.precomposedStringWithCompatibilityMapping.unicodeScalars.map { scalar in
            (0x30A1...0x30F6).contains(scalar.value) ? UnicodeScalar(scalar.value - 0x60)! : scalar
        }))
    }

    private static let longVowels: [Character: Character] = ["a": "ā", "i": "ī", "u": "ū", "e": "ē", "o": "ō"]
    private static let uEndingVerbs: Set<String> = ["おもう", "おおう", "せおう"]

    private static let basic: [Character: String] = [
        "あ": "a", "い": "i", "う": "u", "え": "e", "お": "o",
        "か": "ka", "き": "ki", "く": "ku", "け": "ke", "こ": "ko",
        "が": "ga", "ぎ": "gi", "ぐ": "gu", "げ": "ge", "ご": "go",
        "さ": "sa", "し": "shi", "す": "su", "せ": "se", "そ": "so",
        "ざ": "za", "じ": "ji", "ず": "zu", "ぜ": "ze", "ぞ": "zo",
        "た": "ta", "ち": "chi", "つ": "tsu", "て": "te", "と": "to",
        "だ": "da", "ぢ": "ji", "づ": "zu", "で": "de", "ど": "do",
        "な": "na", "に": "ni", "ぬ": "nu", "ね": "ne", "の": "no",
        "は": "ha", "ひ": "hi", "ふ": "fu", "へ": "he", "ほ": "ho",
        "ば": "ba", "び": "bi", "ぶ": "bu", "べ": "be", "ぼ": "bo",
        "ぱ": "pa", "ぴ": "pi", "ぷ": "pu", "ぺ": "pe", "ぽ": "po",
        "ま": "ma", "み": "mi", "む": "mu", "め": "me", "も": "mo",
        "や": "ya", "ゆ": "yu", "よ": "yo",
        "ら": "ra", "り": "ri", "る": "ru", "れ": "re", "ろ": "ro",
        "わ": "wa", "を": "o", "ん": "n", "ゔ": "vu", "ゐ": "i", "ゑ": "e",
        "ぁ": "a", "ぃ": "i", "ぅ": "u", "ぇ": "e", "ぉ": "o", "ゃ": "ya", "ゅ": "yu", "ょ": "yo", "ゎ": "wa",
    ]

    private static let combinations: [String: String] = {
        var result = [
            "いぇ": "ye", "うぃ": "wi", "うぇ": "we", "うぉ": "wo",
            "しぇ": "she", "じぇ": "je", "ちぇ": "che", "すぃ": "si", "ずぃ": "zi",
            "てぃ": "ti", "てゅ": "tyu", "でぃ": "di", "でゅ": "dyu", "とぅ": "tu", "どぅ": "du",
            "つぁ": "tsa", "つぃ": "tsi", "つぇ": "tse", "つぉ": "tso",
            "ふぁ": "fa", "ふぃ": "fi", "ふぇ": "fe", "ふぉ": "fo", "ふゅ": "fyu",
            "ゔぁ": "va", "ゔぃ": "vi", "ゔぇ": "ve", "ゔぉ": "vo", "ゔゅ": "vyu",
            "くぁ": "kwa", "くぃ": "kwi", "くぇ": "kwe", "くぉ": "kwo", "くゎ": "kwa", "ぐゎ": "gwa",
        ]
        let stems = ["き": "ky", "ぎ": "gy", "し": "sh", "じ": "j", "ち": "ch", "ぢ": "j",
                     "に": "ny", "ひ": "hy", "び": "by", "ぴ": "py", "み": "my", "り": "ry"]
        for (kana, stem) in stems {
            for (small, vowel) in [("ゃ", "a"), ("ゅ", "u"), ("ょ", "o")] {
                result[kana + small] = stem + vowel
            }
        }
        return result
    }()
}

private extension Character {
    var isLetterOrNumber: Bool { isLetter || isNumber }
}
