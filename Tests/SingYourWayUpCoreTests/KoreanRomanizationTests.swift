import Foundation
import SingYourWayUpCore
import XCTest

final class KoreanRomanizationTests: XCTestCase {
    func testPracticeGuideKeepsOriginalWordsAndMixedLyricsForSpeech() {
        let line = " 곧 보낼게요, my love! 꽃잎이 🌙"
        let guide = KoreanRomanization.guide(for: line)
        XCTAssertEqual(guide.parts.map(\.text).joined(), line)
        XCTAssertEqual(guide.parts.compactMap(\.romanized), ["got", "bonaelkkeyo", "kkonnipi"])
        XCTAssertEqual(guide.parts.compactMap(\.spokenWord), ["곧", "보낼게요", "꽃잎이"])
        XCTAssertEqual(guide.spokenSentence, line)
        XCTAssertNil(KoreanRomanization.guide(for: "English 👋").spokenSentence)
    }

    func testPracticeGuideRespectsTheExplicitLineLanguage() {
        var phrase = Phrase(sourceIDs: [], text: "같이, hello", span: nil, source: .estimated)
        XCTAssertTrue(KoreanRomanization.canGuide(phrase))
        phrase.language = .mixed
        XCTAssertTrue(KoreanRomanization.canGuide(phrase))
        phrase.language = .en
        XCTAssertFalse(KoreanRomanization.canGuide(phrase))
        phrase.language = .ko
        phrase.text = "Hello"
        XCTAssertFalse(KoreanRomanization.canGuide(phrase))
        phrase.text = "같이".decomposedStringWithCanonicalMapping
        XCTAssertTrue(KoreanRomanization.canGuide(phrase))
        XCTAssertEqual(KoreanRomanization.guide(for: phrase.text).parts.first?.romanized, "gachi")
    }

    func testKeepsMixedLyricsAndTheirSpacing() {
        XCTAssertEqual(KoreanRomanization.reading(for: " 사랑해,  my love!\n같이—go 🎙️"),
                       " saranghae,  my love!\ngachi—go 🎙️")
        XCTAssertEqual(KoreanRomanization.reading(for: "네 곁에"), "ne gyeote")
        XCTAssertNil(KoreanRomanization.reading(for: "English  日本語、中文 👋"))
        XCTAssertNil(KoreanRomanization.reading(for: ""))
    }

    func testNormalizedAndDecomposedHangulHaveTheSameReading() {
        let lyric = "한국어! 꽃잎이 없어요"
        let reading = "hangugeo! kkonnipi eopsseoyo"
        XCTAssertEqual(KoreanRomanization.reading(for: lyric), reading)
        XCTAssertEqual(KoreanRomanization.reading(for: lyric.decomposedStringWithCanonicalMapping), reading)
    }

    func testCodaLiaisonAndPalatalization() {
        XCTAssertEqual(KoreanRomanization.reading(for: "앉아 꽃을 없어요 같이 해돋이"),
                       "anja kkocheul eopsseoyo gachi haedoji")
        XCTAssertEqual(KoreanRomanization.reading(for: "곧 꽃 끝 앞"), "got kkot kkeut ap")
    }

    func testNasalAndLateralAssimilation() {
        XCTAssertEqual(KoreanRomanization.reading(for: "국물 감사합니다 읽는 밥물"), "gungmul gamsahamnida ingneun bammul")
        XCTAssertEqual(KoreanRomanization.reading(for: "신라 별내 콜라 입력 왕십리"), "silla byeollae kolla imnyeok wangsimni")
    }

    func testHChangesAndDistinctVowels() {
        XCTAssertEqual(KoreanRomanization.reading(for: "좋아요 좋아하고 놓다 잡혀 맞히다 싫어"),
                       "joayo joahago nota japyeo machida sireo")
        XCTAssertEqual(KoreanRomanization.reading(for: "왜 위 의 애 에 있어"), "wae wi ui ae e isseo")
    }

    func testCompoundReadingsRetainLiaisonWithParticles() {
        let examples = [
            ("꽃잎", "kkonnip"), ("꽃잎이", "kkonnipi"), ("꽃잎을", "kkonnipeul"),
            ("풀잎이", "pullipi"), ("솔잎", "sollip"), ("나뭇잎", "namunnip"),
            ("깻잎만", "kkaennimman"), ("한여름", "hannyeoreum"), ("늦여름이", "neunnyeoreumi"),
            ("반딧불을", "bandippureul"),
            ("꽃이", "kkochi"), ("눈웃음", "nunuseum"),
        ]
        for (text, expected) in examples {
            XCTAssertEqual(KoreanRomanization.reading(for: text), expected, text)
        }
    }

    func testTensingAndContractionsUseTheSpokenForm() {
        let examples = [
            ("보고 싶다", "bogo siptta"), ("먹고", "meokkko"), ("없지만", "eopjjiman"),
            ("값이", "gapssi"), ("넋이", "neokssi"), ("좋소", "josso"),
            ("떨어져요", "tteoreojeoyo"), ("희망", "himang"), ("무늬", "muni"),
            ("붙잡고", "butjjapkko"), ("꽃 같아", "kkot gata"),
        ]
        for (text, expected) in examples {
            XCTAssertEqual(KoreanRomanization.reading(for: text), expected, text)
        }
    }

    func testCommonPromiseEndingsWithAndWithoutPolitenessMarker() {
        let examples = [
            ("기다릴게", "gidarilkke"), ("기억할게", "gieokalkke"), ("띄울게요", "ttiulkkeyo"),
            ("믿을게", "mideulkke"), ("보낼게요", "bonaelkkeyo"), ("보여줄게", "boyeojulkke"),
            ("사랑할게", "saranghalkke"), ("지울게", "jiulkke"), ("할게", "halkke"),
            ("길게", "gilge"), ("알게", "alge"),
        ]
        for (text, expected) in examples {
            XCTAssertEqual(KoreanRomanization.reading(for: text), expected, text)
        }
    }

    func testPromiseEndingsTenseBeyondTheOriginalWordList() {
        let examples = [
            ("줄게", "julkke"), ("줄게요", "julkkeyo"), ("갈게", "galkke"),
            ("해줄게", "haejulkke"), ("해줄게요", "haejulkkeyo"),
            ("먹을게", "meogeulkke"), ("일할게", "ilhalkke"), ("만들게", "mandeulkke"),
            ("걸을게", "georeulkke"), ("읽을게", "ilgeulkke"), ("울게", "ulkke"),
            ("길게", "gilge"), ("알게", "alge"), ("길게요", "gilgeyo"),
        ]
        for (text, expected) in examples {
            XCTAssertEqual(KoreanRomanization.reading(for: text), expected, text)
        }
    }

    func testClusterCodasTenseBeforeConsonantsAndReleaseBeforeVowels() {
        let examples = [
            ("넓게", "neolkke"), ("넓다", "neoltta"), ("넓지", "neoljji"), ("넓소", "neolsso"),
            ("밟다", "baptta"), ("밟고", "bapkko"), ("밟지", "bapjji"), ("밟소", "bapsso"),
            ("핥다", "haltta"), ("핥고", "halkko"), ("핥지", "haljji"),
            ("젊다", "jeomtta"), ("젊지", "jeomjji"),
            ("넓어", "neolbeo"), ("밟아", "balba"), ("밟으니", "balbeuni"),
            ("핥아", "halta"), ("젊어", "jeolmeo"),
        ]
        for (text, expected) in examples {
            XCTAssertEqual(KoreanRomanization.reading(for: text), expected, text)
        }
    }

    func testConsonantInsertionWords() {
        let examples = [
            ("담요", "damnyo"), ("솜이불", "somnibul"), ("색연필", "saengnyeonpil"),
            ("맨입", "maennip"), ("옛이야기", "yenniyagi"),
            ("꽃이", "kkochi"), ("나뭇잎", "namunnip"),
        ]
        for (text, expected) in examples {
            XCTAssertEqual(KoreanRomanization.reading(for: text), expected, text)
        }
    }
}
