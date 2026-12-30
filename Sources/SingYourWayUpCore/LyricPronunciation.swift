package struct LyricReadingGuide {
    package struct Part {
        package let text: String
        package let kana: String?
        package let romanized: String?
        package let spokenWord: String?
    }

    package let parts: [Part]
    package let spokenSentence: String?
}

public enum LyricPronunciation {
    public static func romanized(_ text: String, language: SongLanguage? = nil,
                                 trackLanguage: SongLanguage? = nil) -> String? {
        switch language {
        case .en, .zh: return nil
        case .ja: return JapaneseRomanization.reading(for: text)
        case .ko: return KoreanRomanization.reading(for: JapaneseReading.writtenForm(text))
        default: break
        }
        let languageHint = language == nil || language == .auto ? trackLanguage : language
        let containsKana = text.firstMatch(of: /[\p{Script=Hiragana}\p{Script=Katakana}]/) != nil
        let japanese = languageHint == .ja || containsKana || JapaneseReading.hasExplicitReading(text)
            ? JapaneseRomanization.reading(for: text) : nil
        return KoreanRomanization.reading(for: japanese ?? text) ?? japanese
    }
}
