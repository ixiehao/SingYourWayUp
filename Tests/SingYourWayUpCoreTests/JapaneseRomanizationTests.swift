import SingYourWayUpCore
import XCTest

final class JapaneseRomanizationTests: XCTestCase {
    func testPronunciationGuideIsAvailableForLinesWithJapaneseAndEnglish() {
        var phrase = Phrase(sourceIDs: [], text: "Hello さようなら", span: nil, source: .supplied)
        XCTAssertTrue(JapaneseRomanization.canGuide(phrase, trackLanguage: .mixed))
        XCTAssertEqual(JapaneseRomanization.guide(for: phrase.text).spokenSentence, "Hello さようなら")
        phrase.text = "Hello again"
        XCTAssertFalse(JapaneseRomanization.canGuide(phrase, trackLanguage: .mixed))
    }

    func testPronunciationGuideReusesExplicitReadings() throws {
        let guide = JapaneseRomanization.guide(for: "風《ふう》を感《かん》じる。")
        XCTAssertEqual(guide.parts.map(\.text).joined(), "風を感じる。")
        XCTAssertEqual(guide.spokenSentence, "ふうおかんじる。")
        let first = try XCTUnwrap(guide.parts.first)
        XCTAssertEqual(first.kana, "ふう")
        XCTAssertEqual(first.romanized, "fū")
    }

    func testPronunciationGuideKeepsUnconfirmedWordsVisibleAndSkipsReadingThem() throws {
        let guide = JapaneseRomanization.guide(for: "さよなら、𰻞")
        XCTAssertNil(guide.spokenSentence)
        XCTAssertEqual(guide.parts.map(\.text).joined(), "さよなら、𰻞")
        XCTAssertEqual(guide.parts.first?.kana, "さよなら")
        let unresolved = try XCTUnwrap(guide.parts.last)
        XCTAssertNil(unresolved.kana)
        XCTAssertNil(unresolved.romanized)
    }

    func testSpeechKeepsZenakuVowelOnsetWithoutChangingTheLyricReading() throws {
        let guide = JapaneseRomanization.guide(for: "絡《から》まる善悪《ぜんあく》")
        let word = try XCTUnwrap(guide.parts.last)
        XCTAssertEqual(word.text, "善悪")
        XCTAssertEqual(word.kana, "ぜんあく")
        XCTAssertEqual(word.romanized, "zen'aku")
        XCTAssertEqual(word.spokenWord, "ぜん、あく")
        XCTAssertEqual(guide.spokenSentence, "からまるぜん、あく")
        XCTAssertEqual(JapaneseRomanization.guide(for: "全額《ぜんがく》").spokenSentence, "ぜんがく")
    }

    func testExplicitSungContractionKeepsThePrintedWord() throws {
        let annotated = "〔変わっていく｜かわってく〕"
        let guide = JapaneseRomanization.guide(for: annotated)
        XCTAssertEqual(guide.parts.first?.text, "変わっていく")
        XCTAssertEqual(guide.parts.first?.kana, "かわってく")
        XCTAssertEqual(guide.parts.first?.romanized, "kawatteku")
        XCTAssertEqual(guide.spokenSentence, "かわってく")
        var song = Song(id: "fixture", audioURL: URL(fileURLWithPath: "/fixture.mp3"), duration: 5)
        song.detectedLanguage = .ja
        song.phrases = [Phrase(sourceIDs: [], text: annotated, span: Span(1, 3), source: .supplied)]
        let restored = try LyricImport.parse(CalibratedLRC.data(for: song), filename: "fixture.lrc")
        XCTAssertEqual(restored.lines.first?.text, annotated)
        XCTAssertEqual(JapaneseRomanization.guide(for: "変《か》わっていく").spokenSentence, "かわっていく")
    }

    func testSongPronunciationKeepsKatakanaWordsAndInflectedVerbsIntact() throws {
        for (lyric, word, kana, romanized) in [
            ("シアワセの階段", "シアワセ", "しあわせ", "shiawase"),
            ("戻《もど》らないと言って", "戻らない", "もどらない", "modoranai"),
            ("覚《おぼ》えられず", "覚えられず", "おぼえられず", "oboerarezu"),
            ("打《う》ちのめされて", "打ちのめされて", "うちのめされて", "uchinomesarete"),
            ("〔突き抜け｜つきぬけ〕たら", "突き抜けたら", "つきぬけたら", "tsukinuketara"),
            ("悲《かな》しさは今", "悲しさ", "かなしさ", "kanashisa"),
        ] {
            let guide = JapaneseRomanization.guide(for: lyric)
            let card = try XCTUnwrap(guide.parts.first { $0.text == word }, lyric)
            XCTAssertEqual(card.kana, kana, lyric)
            XCTAssertEqual(card.romanized, romanized, lyric)
            XCTAssertTrue(guide.spokenSentence?.contains(kana) == true, lyric)
        }
        XCTAssertEqual(JapaneseRomanization.reading(for: "お金がない"), "okane ga nai")
        XCTAssertEqual(JapaneseRomanization.reading(for: "海でコーヒーを飲む"), "umi de kōhī o nomu")
    }

    func testConfirmedSongReadingsMatchWholeLineAndWordPlayback() {
        let tokyo = JapaneseRomanization.guide(for: "東京《とうきょう》に酔《よ》う")
        XCTAssertEqual(tokyo.parts.first?.romanized, "tōkyō")
        XCTAssertEqual(tokyo.parts.first?.kana, "とうきょう")
        XCTAssertEqual(tokyo.parts.first?.spokenWord, "とうきょう")
        XCTAssertEqual(tokyo.spokenSentence, "とうきょうによう")

        let voice = JapaneseRomanization.guide(for: "声を共鳴《あず》けて")
        XCTAssertEqual(voice.parts.last?.kana, "あずけて")
        XCTAssertEqual(voice.parts.last?.romanized, "azukete")
        XCTAssertEqual(voice.spokenSentence, "こえおあずけて")

        let distant = JapaneseRomanization.guide(for: "遠《とお》い 遠《とお》い")
        XCTAssertEqual(distant.parts.first?.kana, "とおい")
        XCTAssertEqual(distant.parts.first?.romanized, "tōi")
        XCTAssertEqual(distant.parts.first?.spokenWord, "トーイ")
        XCTAssertEqual(distant.spokenSentence, "トーイ トーイ")
    }

    func testNasalVerbEndingsStayOnOneCardAndParticlesStaySeparate() throws {
        let wall = JapaneseRomanization.guide(for: "壁《かべ》睨《にら》んでも")
        XCTAssertEqual(wall.parts.map(\.text), ["壁", "睨んで", "も"])
        let verb = try XCTUnwrap(wall.parts.first { $0.text == "睨んで" })
        XCTAssertEqual(verb.spokenWord, "にらんで")
        XCTAssertEqual(verb.romanized, "nirande")
        XCTAssertEqual(wall.spokenSentence, "かべにらんでも")
        XCTAssertEqual(JapaneseRomanization.reading(for: "飛《と》んでいく"), "tonde iku")
        XCTAssertEqual(JapaneseRomanization.reading(for: "本《ほん》を読《よ》んだ"), "hon o yonda")

        for lyric in ["本《ほん》で見《み》た", "水面下《すいめんか》で絡《から》まる", "店員《てんいん》さんで探《さが》す"] {
            XCTAssertTrue(JapaneseRomanization.guide(for: lyric).parts.contains { $0.text == "で" }, lyric)
        }
    }

    func testReadsKanaAndSmallKanaInModifiedHepburn() {
        XCTAssertEqual(JapaneseRomanization.reading(for: "つ し しょ ほ ば さ よ な ら り"), "tsu shi sho ho ba sa yo na ra ri")
        XCTAssertEqual(JapaneseRomanization.reading(for: "さよなら"), "sayonara")
        XCTAssertEqual(JapaneseRomanization.reading(for: "しゃしん、チェロ、ファン"), "shashin、chero、fan")
        XCTAssertEqual(JapaneseRomanization.reading(for: "ﾌｧﾝ、か\u{3099}"), "fan、ga")
    }

    func testGeminationAndLongVowels() {
        XCTAssertEqual(JapaneseRomanization.reading(for: "がっこう、まっちゃ、きっぷ、コーヒー"), "gakkō、matcha、kippu、kōhī")
        XCTAssertEqual(JapaneseRomanization.reading(for: "おおきい、そう、思《おも》う"), "ōkii、sō、omou")
        XCTAssertEqual(JapaneseRomanization.reading(for: "歌《うた》おう"), "utaō")
        XCTAssertEqual(JapaneseRomanization.reading(for: "知《し》った、信用《しんよう》"), "shitta、shin'yō")
    }

    func testParticlePronunciationAndExplicitRuby() {
        XCTAssertEqual(JapaneseRomanization.reading(for: "わたしはきょうがっこうへいく"), "watashi wa kyō gakkō e iku")
        XCTAssertEqual(JapaneseRomanization.reading(for: "本《ほん》を読《よ》む"), "hon o yomu")
        XCTAssertEqual(JapaneseRomanization.reading(for: "は、へ、こんにちは、こんばんは"), "ha、he、konnichiwa、konbanwa")
        XCTAssertEqual(JapaneseRomanization.reading(for: "小宇宙《コスモ》、東京(とうきょう)、〔走る｜はしる〕"), "kosumo、tōkyō、hashiru")
        XCTAssertEqual(JapaneseRomanization.reading(for: "本《ほん》〔は｜は〕"), "hon ha")
    }

    func testMixedScriptsAndUnresolvedKanjiStayInPlace() {
        XCTAssertEqual(JapaneseRomanization.reading(for: "Baby, 風《かぜ》！ 안녕"), "Baby, kaze！ 안녕")
        XCTAssertEqual(JapaneseRomanization.reading(for: "Babyはここへ"), "Baby wa koko e")
        XCTAssertEqual(JapaneseRomanization.reading(for: "さよなら안녕"), "sayonara 안녕")
        XCTAssertEqual(JapaneseRomanization.reading(for: "さよなら、𰻞"), "sayonara、𰻞")
        XCTAssertNil(JapaneseRomanization.reading(for: "𰻞 / Hello 안녕"))
        XCTAssertNil(JapaneseRomanization.reading(for: ""))
    }

    func testAuxiliaryVerbsAndCompoundParticlesKeepTheirOwnCards() {
        let samples = [
            ("食べてく", "tabete ku"), ("見てく", "mite ku"),
            ("君しかいない", "kimi shika inai"), ("歌っていたい", "utatte itai"),
            ("好きでいたい", "suki de itai"), ("飲んじゃう", "nonjau"),
            ("食べちゃう", "tabechau"), ("何度でも", "nando demo"),
            ("食べてる", "tabete ru"), ("歌ってる", "utatte ru"), ("知っていた", "shitte ita"),
            ("飛《と》んでいく", "tonde iku"),
        ]
        for (text, expected) in samples {
            XCTAssertEqual(JapaneseRomanization.reading(for: text), expected, text)
        }
    }

    func testContextualLyricReadingsFlowIntoRomanization() {
        XCTAssertEqual(JapaneseRomanization.reading(for: "いつの間にか"), "itsu no ma ni ka")
        XCTAssertEqual(JapaneseRomanization.reading(for: "夜を越えた"), "yoru o koeta")
        XCTAssertEqual(JapaneseRomanization.reading(for: "灯した"), "tomoshita")
        XCTAssertEqual(JapaneseRomanization.reading(for: "私は"), "watashi wa")
        XCTAssertEqual(JapaneseRomanization.reading(for: "私《わたくし》は"), "watakushi wa")
    }
}
