import SingYourWayUpCore
import XCTest

final class LyricPronunciationTests: XCTestCase {
    func testOriginalTextGuideSpeaksWordsAndSentenceWithoutInventedReadings() {
        let english = "Don't go, my friend!"
        let englishGuide = SpokenLyric.guide(for: english, language: .en)
        XCTAssertEqual(englishGuide.parts.map(\.text).joined(), english)
        XCTAssertEqual(englishGuide.parts.compactMap(\.spokenWord), ["Don't", "go", "my", "friend"])
        XCTAssertEqual(englishGuide.spokenSentence, english)
        XCTAssertTrue(englishGuide.parts.compactMap(\.romanized).isEmpty)

        let mandarin = "🎶 一起唱吧，my friend！"
        let mandarinGuide = SpokenLyric.guide(for: mandarin, language: .zh)
        XCTAssertEqual(mandarinGuide.parts.map(\.text).joined(), mandarin)
        XCTAssertEqual(mandarinGuide.parts.compactMap(\.spokenWord).joined(), "一起唱吧")
        XCTAssertEqual(mandarinGuide.spokenSentence, mandarin)
        XCTAssertTrue(mandarinGuide.parts.compactMap(\.romanized).isEmpty)
        XCTAssertNil(SpokenLyric.guide(for: "?! 🎙️", language: .en).spokenSentence)
    }

    func testOriginalTextGuideAvoidsWrongVoicesInMultilingualTracks() {
        var phrase = Phrase(sourceIDs: [], text: "Sing it with me!", span: nil, source: .estimated)
        XCTAssertTrue(SpokenLyric.canGuide(phrase, language: .en, trackLanguage: .ko))
        XCTAssertFalse(SpokenLyric.canGuide(phrase, language: .zh, trackLanguage: .ko))

        phrase.text = "想念你，my love"
        XCTAssertTrue(SpokenLyric.canGuide(phrase, language: .zh, trackLanguage: .mixed))
        XCTAssertFalse(SpokenLyric.canGuide(phrase, language: .en, trackLanguage: .mixed))
        XCTAssertFalse(SpokenLyric.canGuide(phrase, language: .zh, trackLanguage: .ja))
        phrase.language = .en
        XCTAssertTrue(SpokenLyric.canGuide(phrase, language: .en, trackLanguage: .mixed))
        XCTAssertFalse(SpokenLyric.canGuide(phrase, language: .zh, trackLanguage: .mixed))
        phrase.language = .zh
        XCTAssertTrue(SpokenLyric.canGuide(phrase, language: .zh, trackLanguage: .ja))
        phrase.text = "さようなら"
        XCTAssertFalse(SpokenLyric.canGuide(phrase, language: .zh, trackLanguage: .mixed))
    }

    func testOnlyJapaneseAndKoreanRowsGetAReading() throws {
        XCTAssertNil(LyricPronunciation.romanized("清晨的微风", trackLanguage: .mixed))
        XCTAssertNil(LyricPronunciation.romanized("Let it go", trackLanguage: .ja))
        XCTAssertNil(LyricPronunciation.romanized("風", language: .zh, trackLanguage: .ja))
        XCTAssertEqual(LyricPronunciation.romanized("風《かぜ》", trackLanguage: .ja), "kaze")
        XCTAssertEqual(LyricPronunciation.romanized("같이"), "gachi")
    }

    func testCodeSwitchingKeepsEnglishAndReadsBothScripts() throws {
        let reading = try XCTUnwrap(LyricPronunciation.romanized("さよなら, 꽃잎, hello", trackLanguage: .mixed))
        XCTAssertTrue(reading.contains("sayonara"))
        XCTAssertTrue(reading.contains("kkonnip"))
        XCTAssertTrue(reading.contains("hello"))
    }

    func testExplicitLineLanguageControlsReadingAndVoiceInMixedLyrics() {
        var phrase = Phrase(sourceIDs: [], text: "Hello 風《かぜ》 같이", span: nil, source: .estimated)
        phrase.language = .en
        XCTAssertTrue(SpokenLyric.canGuide(phrase, language: .en, trackLanguage: .mixed))
        XCTAssertFalse(JapaneseRomanization.canGuide(phrase, trackLanguage: .ja))
        XCTAssertFalse(KoreanRomanization.canGuide(phrase))
        XCTAssertNil(LyricPronunciation.romanized(phrase.text, language: phrase.language, trackLanguage: .mixed))

        phrase.language = .ja
        XCTAssertTrue(JapaneseRomanization.canGuide(phrase, trackLanguage: .mixed))
        let japanese = LyricPronunciation.romanized(phrase.text, language: .ja, trackLanguage: .mixed)
        XCTAssertTrue(japanese?.contains("kaze") == true)
        XCTAssertTrue(japanese?.contains("같이") == true)

        var englishRefrain = Phrase(sourceIDs: [], text: "Love me forever", span: nil, source: .estimated)
        englishRefrain.language = .ja
        XCTAssertFalse(JapaneseRomanization.canGuide(englishRefrain, trackLanguage: .ja))

        phrase.language = .ko
        XCTAssertTrue(KoreanRomanization.canGuide(phrase))
        XCTAssertFalse(JapaneseRomanization.canGuide(phrase, trackLanguage: .ja))
        XCTAssertEqual(LyricPronunciation.romanized(phrase.text, language: .ko), "Hello 風 gachi")
    }

    func testEnglishSpeechSkipsConfidentFrenchAndSpanishWithoutBlockingShortRefrains() {
        for text in ["Bonjour mon amour, je pense à toi ce soir.", "Te quiero, por siempre estaré contigo."] {
            var phrase = Phrase(sourceIDs: [], text: text, span: nil, source: .estimated)
            XCTAssertFalse(SpokenLyric.canGuide(phrase, language: .en, trackLanguage: .en), text)
            phrase.language = .en
            XCTAssertTrue(SpokenLyric.canGuide(phrase, language: .en, trackLanguage: .en), text)
        }
        let refrain = Phrase(sourceIDs: [], text: "La la la", span: nil, source: .estimated)
        XCTAssertTrue(SpokenLyric.canGuide(refrain, language: .en, trackLanguage: .en))
    }

    func testKoreanReadingsRemainDerivedAfterLyricExportAndReimport() throws {
        var song = Song(id: "ko-reading", audioURL: URL(fileURLWithPath: "/fixtures/reading.wav"), duration: 8)
        song.detectedLanguage = .ko
        song.phrases = [Phrase(sourceIDs: [], text: "곧 보낼게요", span: Span(1, 3), source: .manual)]

        let exported = CalibratedLRC.data(for: song)
        let lyrics = try LyricImport.parse(exported, filename: "reading.lrc")
        let restored = try XCTUnwrap(LyricImport.phrases(from: lyrics, duration: song.duration).first)
        XCTAssertEqual(restored.text, "곧 보낼게요")
        XCTAssertEqual(restored.span, Span(1, 3))
        XCTAssertEqual(LyricPronunciation.romanized(restored.text, trackLanguage: .ko), "got bonaelkkeyo")
    }
}
