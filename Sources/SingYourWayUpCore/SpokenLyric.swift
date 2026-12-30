import Foundation
import NaturalLanguage

package enum SpokenLyric {
    private static let latin = /\p{Script=Latin}/
    private static let han = /\p{Script=Han}/
    private static let hanRun = /\p{Script=Han}+/
    private static let englishWord = /\p{Script=Latin}[\p{Script=Latin}\p{M}]*(?:[-'’]\p{Script=Latin}[\p{Script=Latin}\p{M}]*)*/
    private static let nonLatinLetter = /(?!\p{Script=Latin})\p{Letter}/
    private static let japaneseOrKorean = /[\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/
    private static let englishDetection: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 256
        return cache
    }()

    package static func canGuide(_ phrase: Phrase, language: SongLanguage, trackLanguage: SongLanguage?) -> Bool {
        let explicit = phrase.language.flatMap { $0 == .auto || $0 == .mixed ? nil : $0 }
        if let explicit, explicit != language { return false }
        let written = JapaneseReading.writtenForm(phrase.text)
        switch language {
        case .en:
            guard written.contains(latin) else { return false }
            if explicit == .en { return true }
            return !written.contains(nonLatinLetter) && !clearlyAnotherLatinLanguage(written)
        case .zh:
            if explicit == nil, trackLanguage == .ja || trackLanguage == .ko { return false }
            return written.contains(han) && !written.contains(japaneseOrKorean)
        default:
            return false
        }
    }

    private static func clearlyAnotherLatinLanguage(_ text: String) -> Bool {
        guard text.count >= 24 else { return false }
        if let cached = englishDetection.object(forKey: text as NSString) { return cached.boolValue }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let detected = recognizer.languageHypotheses(withMaximum: 1).first else { return false }
        let nonEnglish = detected.key != .english && detected.value >= 0.96
        englishDetection.setObject(NSNumber(value: nonEnglish), forKey: text as NSString)
        return nonEnglish
    }

    package static func guide(for text: String, language: SongLanguage) -> LyricReadingGuide {
        let written = JapaneseReading.writtenForm(text)
        let words = language == .zh ? mandarinWords(in: written) : written.ranges(of: englishWord)
        var parts: [LyricReadingGuide.Part] = []
        var cursor = written.startIndex
        for range in words {
            if cursor < range.lowerBound {
                parts.append(.init(text: String(written[cursor..<range.lowerBound]), kana: nil, romanized: nil, spokenWord: nil))
            }
            let word = String(written[range])
            parts.append(.init(text: word, kana: nil, romanized: nil, spokenWord: word))
            cursor = range.upperBound
        }
        if cursor < written.endIndex {
            parts.append(.init(text: String(written[cursor...]), kana: nil, romanized: nil, spokenWord: nil))
        }
        return .init(parts: parts, spokenSentence: words.isEmpty ? nil : written)
    }

    private static func mandarinWords(in text: String) -> [Range<String.Index>] {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.simplifiedChinese)
        // Keep adjacent Latin words and punctuation out of the Mandarin tokenizer.
        return text.ranges(of: hanRun).flatMap { span in
            let run = String(text[span])
            tokenizer.string = run
            let ranges = tokenizer.tokens(for: run.startIndex..<run.endIndex)
            guard ranges.reduce(0, { $0 + run[$1].utf16.count }) == run.utf16.count else { return [span] }
            let offset = span.lowerBound.utf16Offset(in: text)
            return ranges.map { range in
                let start = String.Index(utf16Offset: offset + range.lowerBound.utf16Offset(in: run), in: text)
                let end = String.Index(utf16Offset: offset + range.upperBound.utf16Offset(in: run), in: text)
                return start..<end
            }
        }
    }
}
