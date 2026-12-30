import XCTest
@testable import SingYourWayUp

final class LyricSpeechTests: XCTestCase {
    func testVoiceFallbackKeepsTheSelectedLanguage() {
        XCTAssertTrue(LyricSpeech.Language.english.acceptsVoiceCode("en-GB"))
        XCTAssertTrue(LyricSpeech.Language.korean.acceptsVoiceCode("ko_KR"))
        XCTAssertTrue(LyricSpeech.Language.japanese.acceptsVoiceCode("ja-JP"))
        XCTAssertFalse(LyricSpeech.Language.english.acceptsVoiceCode("es-US"))

        XCTAssertTrue(LyricSpeech.Language.cantonese.acceptsVoiceCode("yue-HK"))
        XCTAssertTrue(LyricSpeech.Language.cantonese.acceptsVoiceCode("zh-Hant-HK"))
        XCTAssertFalse(LyricSpeech.Language.cantonese.acceptsVoiceCode("zh-CN"))
        XCTAssertTrue(LyricSpeech.Language.mandarin.acceptsVoiceCode("zh-TW"))
        XCTAssertFalse(LyricSpeech.Language.mandarin.acceptsVoiceCode("zh-Hant-HK"))
        XCTAssertFalse(LyricSpeech.Language.mandarin.acceptsVoiceCode("yue-HK"))
    }
}
