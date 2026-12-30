import SingYourWayUpCore
import XCTest

final class CantonesePronunciationTests: XCTestCase {
    func testContextDistinguishesReadingsAndQualityOfSingleCharacterSpeech() {
        let guide = CantonesePronunciation.guide(for: "銀行行路")
        XCTAssertEqual(guide.parts.map(\.text), ["銀", "行", "行", "路"])
        XCTAssertEqual(guide.parts.compactMap(\.romanized), ["ngan4", "hong4", "haang4", "lou6"])
        XCTAssertEqual(guide.parts[1].spokenWord, "航")
        XCTAssertEqual(guide.spokenSentence, "銀行行路")
    }

    func testSimplifiedLyricsKeepTheirDisplayedCharactersAndMixedText() {
        let guide = CantonesePronunciation.guide(for: "听音乐，Hello！")
        XCTAssertEqual(guide.parts.map(\.text).joined(), "听音乐，Hello！")
        XCTAssertEqual(guide.parts.compactMap(\.romanized), ["teng1", "jam1", "ngok6"])
        XCTAssertEqual(guide.spokenSentence, "聽音樂，Hello！")
        XCTAssertEqual(CantonesePronunciation.reading(for: "你好！"), "nei5 hou2！")
    }

    func testUnambiguousHintsAndNonCantoneseLyrics() {
        XCTAssertTrue(CantonesePronunciation.likelyCantonese(title: "測試", lyrics: "佢哋唔知"))
        XCTAssertTrue(CantonesePronunciation.likelyCantonese(title: "測試（粤语版）", lyrics: "今天回家"))
        XCTAssertFalse(CantonesePronunciation.likelyCantonese(title: "測試", lyrics: "今天回家"))
        let japanese = Phrase(sourceIDs: [], text: "星の光", span: nil, source: .estimated)
        XCTAssertFalse(CantonesePronunciation.applies(to: japanese))
        XCTAssertNil(CantonesePronunciation.guide(for: "Hello!").spokenSentence)
    }

    func testCodeSwitchingKeepsWordBoundariesAndExplicitNonChineseVoices() {
        XCTAssertEqual(CantonesePronunciation.reading(for: "你好Hello歌123"), "nei5 hou2 Hello go1 123")
        let guide = CantonesePronunciation.guide(for: "你好Hello歌123")
        XCTAssertEqual(guide.parts.map(\.text).joined(), "你好Hello歌123")
        XCTAssertEqual(guide.spokenSentence, "你好Hello歌123")

        var phrase = Phrase(sourceIDs: [], text: "你好Hello", span: nil, source: .estimated)
        XCTAssertTrue(CantonesePronunciation.applies(to: phrase))
        for language: SongLanguage in [.en, .ja, .ko] {
            phrase.language = language
            XCTAssertFalse(CantonesePronunciation.applies(to: phrase), language.rawValue)
        }
        phrase.language = .zh
        XCTAssertTrue(CantonesePronunciation.applies(to: phrase))
    }

    func testSimplifiedLocativeDoesNotUseTheDistanceReading() {
        let guide = CantonesePronunciation.guide(for: "眼眸里，三公里，三海里")
        XCTAssertEqual(guide.parts.filter { $0.text == "里" }.compactMap(\.romanized), ["leoi5", "lei5", "lei5"])
        XCTAssertEqual(guide.spokenSentence, "眼眸裡，三公里，三海里")
    }

    func testMusicCharacterSpeechFollowsTheDictionaryReading() {
        for (line, reading, spokenCharacter, spokenSentence) in [
            ("快乐与梦想", "lok6", "落", "快樂與夢想"),
            ("听音乐", "ngok6", "愕", "聽音樂"),
            ("快乐", "lok6", "落", "快樂")
        ] {
            let guide = CantonesePronunciation.guide(for: line)
            let part = guide.parts.first { $0.text == "乐" }
            XCTAssertEqual(part?.romanized, reading, line)
            XCTAssertEqual(part?.spokenWord, spokenCharacter, line)
            XCTAssertEqual(guide.spokenSentence, spokenSentence, line)
        }
    }
}
