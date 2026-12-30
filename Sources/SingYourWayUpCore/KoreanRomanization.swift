import Foundation

public enum KoreanRomanization {
    package static func canGuide(_ phrase: Phrase) -> Bool {
        switch phrase.language {
        case nil, .auto, .ko, .mixed:
            return phrase.text.contains { Syllable($0) != nil }
        default:
            return false
        }
    }

    package static func guide(for text: String) -> LyricReadingGuide {
        let written = JapaneseReading.writtenForm(text)
        var parts: [LyricReadingGuide.Part] = []
        var hasReading = false
        var cursor = written.startIndex
        for match in written.matches(of: /\p{Script=Hangul}+/) {
            if cursor < match.range.lowerBound {
                parts.append(.init(text: String(written[cursor..<match.range.lowerBound]), kana: nil,
                                   romanized: nil, spokenWord: nil))
            }
            let word = String(match.output)
            let romanized = reading(for: word)
            hasReading = hasReading || romanized != nil
            parts.append(.init(text: word, kana: nil, romanized: romanized,
                               spokenWord: romanized.map { _ in word }))
            cursor = match.range.upperBound
        }
        if cursor < written.endIndex {
            parts.append(.init(text: String(written[cursor...]), kana: nil, romanized: nil, spokenWord: nil))
        }
        return .init(parts: parts, spokenSentence: hasReading ? written : nil)
    }

    /// Uses Revised Romanization letter values for a pronunciation guide, including audible tensing.
    public static func reading(for text: String) -> String? {
        let pronunciation = text.replacing(/\p{Script=Hangul}+/) { match in
            let word = String(match.output)
            return KoreanLyricReadings.pronunciation(for: word) ?? word
        }
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var pending: Syllable?
        var previousCoda: Coda = .none
        var found = false

        for character in resolvingBalp(pronunciation) {
            guard var next = Syllable(character) else {
                if let pending { result += pending.spelling(after: previousCoda) }
                result.append(character)
                pending = nil
                previousCoda = .none
                continue
            }
            if var current = pending {
                connect(&current, to: &next)
                result += current.spelling(after: previousCoda)
                previousCoda = current.coda
            }
            pending = next
            found = true
        }
        if let pending { result += pending.spelling(after: previousCoda) }
        return found ? result : nil
    }

    /// 밟 is pronounced [밥] before a consonant (밟다 [밥따], 밟고 [밥꼬],
    /// 밟지 [밥찌]) but releases both consonants before a vowel (밟아 [발바]).
    private static func resolvingBalp(_ text: String) -> String {
        let characters = Array(text)
        guard characters.contains("밟") else { return text }
        var result = ""
        result.reserveCapacity(characters.count)
        for (index, character) in characters.enumerated() {
            guard character == "밟" else {
                result.append(character)
                continue
            }
            let releasesIntoVowel = index + 1 < characters.count
                && Syllable(characters[index + 1])?.onset == .silent
            result.append(releasesIntoVowel ? "밟" : "밥")
        }
        return result
    }

    private enum Onset: Int {
        case g, kk, n, d, tt, r, m, b, pp, s, ss, silent, j, jj, ch, k, t, p, h

        private static let spellings = ["g", "kk", "n", "d", "tt", "r", "m", "b", "pp", "s", "ss", "", "j", "jj", "ch", "k", "t", "p", "h"]

        var spelling: String { Self.spellings[rawValue] }

        var tensed: Onset {
            switch self {
            case .g: return .kk
            case .d: return .tt
            case .b: return .pp
            case .s: return .ss
            case .j: return .jj
            default: return self
            }
        }

        var aspirated: Onset? {
            switch self {
            case .g, .kk, .k: return .k
            case .d, .s, .ss, .t: return .t
            case .b, .p: return .p
            case .j, .ch: return .ch
            default: return nil
            }
        }
    }

    private enum CodaSound: String {
        case none = "", k, n, t, l, m, p, ng
    }

    private enum Coda: Int {
        case none, g, kk, gs, n, nj, nh, d, l, lg, lm, lb, ls, lt, lp, lh, m, b, bs, s, ss, ng, j, ch, k, t, p, h

        // Hangul has seven distinct word-final consonant sounds.
        var sound: CodaSound {
            switch self {
            case .none: return .none
            case .g, .kk, .gs, .lg, .k: return .k
            case .n, .nj, .nh: return .n
            case .d, .s, .ss, .j, .ch, .t, .h: return .t
            case .l, .lb, .ls, .lt, .lh: return .l
            case .lm, .m: return .m
            case .b, .bs, .lp, .p: return .p
            case .ng: return .ng
            }
        }

        /// Obstruent codas tense a following plain consonant. ㄼ, ㄾ and ㄻ do
        /// too when they are not released into a vowel: 넓다 [널따], 핥다
        /// [할따], 젊다 [점따], while 넓어 [널버], 핥아 [할타], 젊어 [절머].
        var requiresTensing: Bool {
            switch self {
            case .g, .kk, .gs, .lg, .k,
                 .d, .s, .ss, .j, .ch, .t, .h,
                 .b, .bs, .lp, .p,
                 .lb, .lt, .lm:
                return true
            default:
                return false
            }
        }

        var release: (remaining: Coda, onset: Onset)? {
            switch self {
            case .none, .ng: return nil
            case .g: return (.none, .g)
            case .kk: return (.none, .kk)
            case .gs: return (.g, .s)
            case .n, .nh: return (.none, .n)
            case .nj: return (.n, .j)
            case .d: return (.none, .d)
            case .l, .lh: return (.none, .r)
            case .lg: return (.l, .g)
            case .lm: return (.l, .m)
            case .lb: return (.l, .b)
            case .ls: return (.l, .s)
            case .lt: return (.l, .t)
            case .lp: return (.l, .p)
            case .m: return (.none, .m)
            case .b: return (.none, .b)
            case .bs: return (.b, .s)
            case .s: return (.none, .s)
            case .ss: return (.none, .ss)
            case .j: return (.none, .j)
            case .ch: return (.none, .ch)
            case .k: return (.none, .k)
            case .t: return (.none, .t)
            case .p: return (.none, .p)
            case .h: return (.none, .silent)
            }
        }

        var withoutH: Coda? {
            switch self {
            case .h: return Coda.none
            case .nh: return .n
            case .lh: return .l
            default: return nil
            }
        }
    }

    private struct Syllable {
        private static let vowels = ["a", "ae", "ya", "yae", "eo", "e", "yeo", "ye", "o", "wa", "wae", "oe", "yo", "u", "wo", "we", "wi", "yu", "eu", "ui", "i"]

        var onset: Onset
        private let vowel: String
        var coda: Coda

        init?(_ character: Character) {
            let value: UInt32
            if character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first {
                value = scalar.value
            } else {
                let composed = String(character).precomposedStringWithCanonicalMapping.unicodeScalars
                guard composed.count == 1, let scalar = composed.first else { return nil }
                value = scalar.value
            }
            guard (0xAC00...0xD7A3).contains(value) else { return nil }
            let offset = Int(value - 0xAC00)
            guard let initial = Onset(rawValue: offset / (21 * 28)),
                  let final = Coda(rawValue: offset % 28) else { return nil }
            onset = initial
            let writtenVowel = Self.vowels[offset / 28 % 21]
            vowel = writtenVowel == "ui" && initial != .silent ? "i" : writtenVowel
            coda = final
        }

        var vowelIsI: Bool { vowel == "i" }

        func spelling(after last: Coda) -> String {
            let initial = onset == .r && last.sound == .l ? "l" : onset.spelling
            let spokenVowel = vowel == "yeo" && [.j, .jj, .ch].contains(onset) ? "eo" : vowel
            return initial + spokenVowel + coda.sound.rawValue
        }
    }

    private static func connect(_ left: inout Syllable, to right: inout Syllable) {
        if right.onset == .silent, let link = left.coda.release {
            // A following vowel takes the released consonant, with ㄷ/ㅌ palatalized before ㅣ.
            left.coda = link.remaining
            switch (link.onset, right.vowelIsI) {
            case (.d, true): right.onset = .j
            case (.t, true): right.onset = .ch
            case (.s, _) where link.remaining != .none: right.onset = .ss
            default: right.onset = link.onset
            }
            return
        }

        if let remainder = left.coda.withoutH, [.g, .d, .j, .s].contains(right.onset) {
            left.coda = remainder
            right.onset = right.onset == .s ? .ss : right.onset.aspirated ?? right.onset
            return
        }
        if right.onset == .h, let ending = left.coda.release, let aspirated = ending.onset.aspirated {
            left.coda = ending.remaining
            right.onset = aspirated == .t && right.vowelIsI ? .ch : aspirated
            return
        }

        // A stop coda makes a following plain obstruent tense within the word.
        if left.coda.requiresTensing { right.onset = right.onset.tensed }

        // Lateral and nasal assimilation, including stops before ㄹ that becomes ㄴ.
        if right.onset == .r, left.coda != .none {
            switch left.coda.sound {
            case .n: left.coda = .l
            case .l: break
            default: right.onset = .n
            }
        } else if right.onset == .n, left.coda.sound == .l {
            right.onset = .r
        }
        if right.onset == .n || right.onset == .m {
            switch left.coda.sound {
            case .k: left.coda = .ng
            case .t: left.coda = .n
            case .p: left.coda = .m
            default: break
            }
        }
    }
}
