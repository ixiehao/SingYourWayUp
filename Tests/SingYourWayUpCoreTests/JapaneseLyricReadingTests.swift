import XCTest
@testable import SingYourWayUpCore
@testable import SingYourWayUp

final class JapaneseLyricReadingTests: XCTestCase {
    func testSpellingTheSecondVerbInKanaRetainsTheReadingOfChikau() {
        let source = "誓いを立てる"
        XCTAssertEqual(JapaneseReading.parts(source).first?.reading, "ちか")
        XCTAssertEqual(JapaneseReading.parts(source).map(\.text).joined(), source)
        XCTAssertEqual(JapaneseReading.phonetic(source), "ちかいをたてる")
        XCTAssertEqual(JapaneseReading.annotatedLyric(source), "誓《ちか》いを立《た》てる")
        XCTAssertEqual(LyricPronunciation.romanized(source)?.replacingOccurrences(of: " ", with: ""), "chikaiotateru")
        XCTAssertEqual(JapaneseReading.parts("誓約").first?.reading, "せいやく")
    }

    func testAutomaticReadingSurvivesLRCRoundTripAndYieldsToExplicitRuby() throws {
        let source = "図書館へ行く"
        let explicit = "図書館《しょ》へ行く"
        XCTAssertEqual(JapaneseReading.parts(source).first?.reading, "としょかん")
        XCTAssertEqual(JapaneseReading.phonetic(source), "としょかんへいく")
        XCTAssertTrue(JapaneseReading.annotatedLyric(source).hasPrefix("図書館《としょかん》"))
        XCTAssertTrue(LyricPronunciation.romanized(source)?.hasPrefix("toshokan") == true)
        XCTAssertEqual(JapaneseReading.parts(explicit).first?.reading, "しょ")

        var song = Song(id: "reading-fixture", audioURL: URL(fileURLWithPath: "/fixtures/reading.wav"), duration: 8)
        song.detectedLanguage = .ja
        song.phrases = [
            Phrase(sourceIDs: [], text: source, span: Span(1, 3), source: .supplied),
            Phrase(sourceIDs: [], text: explicit, span: Span(4, 6), source: .manual),
        ]
        let exported = CalibratedLRC.data(for: song)
        let lyrics = try LyricImport.parse(exported, filename: "reading.lrc")
        let restored = LyricImport.phrases(from: lyrics, duration: song.duration)
        XCTAssertEqual(restored.map(\.span), song.phrases.map(\.span))
        XCTAssertEqual(restored.map { JapaneseReading.writtenForm($0.text) }, [source, source])
        XCTAssertEqual(restored.map { JapaneseReading.parts($0.text).first?.reading }, ["としょかん", "しょ"])
        let romanized = restored.compactMap { LyricPronunciation.romanized($0.text) }
        XCTAssertTrue(try XCTUnwrap(romanized.first).hasPrefix("toshokan"))
        XCTAssertTrue(try XCTUnwrap(romanized.last).hasPrefix("sho"))
    }

    func testManualRubyContributesOnlyTheSungReading() {
        let samples = [
            ("僕《きみ》は歌う", "僕は歌う", "きみはうたう"),
            ("〔明日｜アシタ〕を見て", "明日を見て", "あしたをみて"),
            ("越《こ》{えれ}ば進む", "越えれば進む", "こえればすすむ"),
            ("「風《かぜ》」を感じる", "「風」を感じる", "「かぜ」をかんじる"),
            ("君(きみ)の名（ナ）を叫(さけ)ぶ", "君の名を叫ぶ", "きみのなをさけぶ"),
            ("冬（ふゆ）の海(うみ)で", "冬の海で", "ふゆのうみで"),
        ]
        for (source, displayed, sung) in samples {
            XCTAssertEqual(JapaneseReading.parts(source).map(\.text).joined(), displayed, source)
            XCTAssertEqual(JapaneseReading.writtenForm(source), displayed, source)
            XCTAssertEqual(JapaneseReading.phonetic(source), sung, source)
        }
    }

    func testTheSameCharacterCanKeepDifferentSungReadings() {
        for (source, reading) in [("夜道の灯《ひ》がゆれる", "ひ"),
                                  ("窓辺の灯《ともしび》", "ともしび"),
                                  ("街の灯《あかり》", "あかり")] {
            let parts = JapaneseReading.parts(source)
            XCTAssertEqual(parts.first { $0.text == "灯" }?.reading, reading)
            XCTAssertEqual(parts.map(\.text).joined(), JapaneseReading.writtenForm(source))
            XCTAssertTrue(JapaneseReading.phonetic(source).contains(reading))
        }
    }

    func testKanaContextDistinguishesFamilyTermsAndTheSecondPersonPronoun() {
        let examples = [
            ("父さんが選んだ", "父", "とう"), ("母さんが作った", "母", "かあ"),
            ("父と母", "父", "ちち"), ("父と母", "母", "はは"),
            ("駅の前で 君を待つ", "君", "きみ"), ("本棚に君をかくし", "君", "きみ"),
        ]
        for (source, written, reading) in examples {
            XCTAssertEqual(JapaneseReading.parts(source).first { $0.text == written }?.reading, reading, source)
        }
        let name = JapaneseReading.parts("田中君が来る")
        XCTAssertEqual(name.first { $0.text == "君" }?.reading, "くん")
        XCTAssertFalse(name.contains { $0.text == "田中君" && $0.reading == "くん" })
        XCTAssertEqual(name.map(\.text).joined(), "田中君が来る")
        XCTAssertEqual(JapaneseReading.phonetic("花火が咲いた"), "はなびがさいた")
        XCTAssertEqual(JapaneseReading.phonetic("庭に咲いて"), "にわにさいて")
    }

    func testIdiomsAndEverydayFirstPersonReadings() {
        let samples = [
            ("いつの間にか", "間", "ま"), ("いつの間に雨が降った", "間", "ま"),
            ("瞬く間に", "瞬", "またた"), ("瞬く間もなく", "間", "ま"), ("夜の間に", "間", "あいだ"),
            ("私はここにいる", "私", "わたし"), ("今私も歌う", "私", "わたし"),
            ("私達は歩く", "私達", "わたしたち"), ("私自身は", "私自身", "わたしじしん"),
            ("私どもに", "私", "わたくし"), ("私《わたくし》は", "私", "わたくし"),
            ("私《あたし》の声", "私", "あたし"), ("私的な会話", "私的", "してき"),
        ]
        for (source, written, reading) in samples {
            XCTAssertEqual(JapaneseReading.parts(source).first { $0.text == written }?.reading, reading, source)
        }
        XCTAssertEqual(JapaneseReading.phonetic("いつの間にか"), "いつのまにか")
        XCTAssertEqual(JapaneseReading.phonetic("今私も歌う"), "いまわたしもうたう")
    }

    func testVerifiedVerbReadingWinsOverAnUnrelatedNounStem() {
        let samples = [
            ("夜を越えた", "越", "こ"), ("空を越えて", "越", "こ"), ("冬を越えない", "越", "こ"),
            ("峠を越えられる", "越", "こ"), ("速度を超えた", "超", "こ"),
            ("ろうそくを灯した", "灯", "とも"), ("明かりを灯して", "灯", "とも"),
            ("山越えが続く", "山越", "やまご"), ("越後へ行く", "越後", "えちご"),
        ]
        for (source, written, reading) in samples {
            XCTAssertEqual(JapaneseReading.parts(source).first { $0.text == written }?.reading, reading, source)
        }
        XCTAssertEqual(JapaneseReading.phonetic("夜を越えた"), "よるをこえた")
        XCTAssertEqual(JapaneseReading.phonetic("ろうそくを灯した"), "ろうそくをともした")
    }

    func testVerifiedReadingsSurviveTokenizerBoundariesAndPotentialForms() {
        let samples = [
            ("痛みとか弱さじゃない", "弱", "よわ", "いたみとかよわさじゃない"),
            ("白き線", "線", "せん", "しろきせん"),
            ("聞かれ答えれる", "答", "こた", "きかれこたえれる"),
            ("乗りきれる", "乗", "の", "のりきれる"),
        ]
        for (source, kanji, kana, phonetic) in samples {
            let parts = JapaneseReading.parts(source)
            XCTAssertEqual(parts.first { $0.text == kanji }?.reading, kana, source)
            XCTAssertEqual(parts.map(\.text).joined(), source, source)
            XCTAssertEqual(JapaneseReading.phonetic(source), phonetic, source)
        }
        XCTAssertEqual(JapaneseReading.phonetic("今なら言い切れる"), "いまならいいきれる")
        XCTAssertEqual(JapaneseReading.phonetic("弱点を知る"), "じゃくてんをしる")
    }

    func testAutomaticRubyLeavesPunctuationOutsideTheKanji() throws {
        let phrase = "「風」を感じる"
        let parts = JapaneseReading.parts(phrase)
        XCTAssertEqual(parts.map(\.text).joined(), phrase)
        XCTAssertEqual(parts.first?.text, "「")
        XCTAssertNil(parts.first?.reading)
        let wind = try XCTUnwrap(parts.first { $0.text == "風" })
        XCTAssertEqual(wind.reading, "かぜ")
        XCTAssertEqual(JapaneseReading.phonetic("夢 (ああ)"), "ゆめ (ああ)")
    }

    func testMixedJapaneseLyricsKeepTheirFuriganaAndOtherLanguagesRemainUnannotated() throws {
        var row = Phrase(sourceIDs: [], text: "blue sky 青い空へ", span: Span(1, 2), source: .manual)
        XCTAssertEqual(LyricAligner.suggestLanguage(for: row.text), .mixed)
        XCTAssertTrue(JapaneseReading.applies(to: row, trackLanguage: .mixed))
        XCTAssertTrue(JapaneseReading.applies(to: row, trackLanguage: .ja))
        XCTAssertTrue(JapaneseRomanization.reading(for: row.text)?.contains("sora") == true)
        var song = Song(id: "mixed", audioURL: URL(fileURLWithPath: "/mixed.wav"), duration: 5)
        song.language = .ja
        song.phrases = [row]
        let saved = try LyricImport.parse(CalibratedLRC.data(for: song), filename: "mixed.lrc")
        let written = try XCTUnwrap(saved.lines.first?.text)
        XCTAssertEqual(JapaneseReading.writtenForm(written), row.text)
        XCTAssertTrue(JapaneseReading.parts(written).contains { $0.text == "空" && $0.reading == "そら" })

        row.language = .zh
        XCTAssertFalse(JapaneseReading.applies(to: row, trackLanguage: .ja))
        row.language = nil
        row.text = "每天写字 and learn"
        XCTAssertFalse(JapaneseReading.applies(to: row, trackLanguage: .mixed))
    }

    func testMissingReadingsAcrossCompoundTokensLiteraryFormsAndCounters() {
        let samples: [(String, [(String, String)], String)] = [
            ("踏み出そう", [("踏", "ふ"), ("出", "だ")], "ふみだそう"),
            ("巡り巡る", [("巡", "めぐ"), ("巡", "めぐ")], "めぐりめぐる"),
            ("思い変わらず", [("思", "おも"), ("変", "か")], "おもいかわらず"),
            ("遠き山", [("遠", "とお"), ("山", "やま")], "とおきやま"),
            ("2人", [("2人", "ふたり")], "ふたり"),
            ("何十《なんじゅう》年", [("年", "ねん")], "なんじゅうねん")
        ]
        for (text, readings, phonetic) in samples {
            let parts = JapaneseReading.parts(text)
            XCTAssertEqual(parts.map(\.text).joined(), JapaneseReading.writtenForm(text))
            for (word, kana) in readings {
                XCTAssertTrue(parts.contains { $0.text == word && $0.reading == kana }, text)
            }
            XCTAssertEqual(JapaneseReading.phonetic(text), phonetic, text)
        }
        XCTAssertTrue(JapaneseRomanization.reading(for: "2人")?.contains("futari") == true)
        XCTAssertFalse(JapaneseReading.annotatedLyric("12人").contains("ふたり"))
        XCTAssertTrue(JapaneseReading.annotatedLyric("〔2人｜ににん〕").contains("ににん"))
    }

    func testManualReadingCanAlignTheWholeSungPhrase() throws {
        let source = Phrase(sourceIDs: [], text: "僕《きみ》は歌う", span: nil, source: .uncertain)
        let interval = Span(2, 5)
        let heard = SpeechAnchor("きみはうたう", interval)
        let matches = try LyricAligner.align(phrases: [source], anchors: [heard], duration: 8, japaneseReadings: true)
        let aligned = try XCTUnwrap(matches.first)
        XCTAssertEqual(aligned.source, .aligned)
        XCTAssertEqual(aligned.span, interval)
        XCTAssertEqual(aligned.text, source.text)
    }

    func testExplicitReadingWinsOverAnExactWrittenMatchInTheCalibrationPath() throws {
        let written = Span(1, 3)
        let sung = Span(6, 8)
        let anchors = [SpeechAnchor("僕は歌う", written), SpeechAnchor("きみはうたう", sung)]
        let marked = Phrase(sourceIDs: [], text: "僕(きみ)は歌う", span: written, source: .aligned)
        let plain = Phrase(sourceIDs: [], text: "僕は歌う", span: nil, source: .uncertain)

        let direct = try XCTUnwrap(LyricAligner.align(phrases: [marked], anchors: anchors, duration: 10).first)
        XCTAssertEqual(direct.source, .aligned)
        XCTAssertEqual(direct.span, written)

        for language in [SongLanguage.ja, .mixed] {
            let preferred = try XCTUnwrap(LocalAnalysis.matchLyrics([marked], anchors: anchors, duration: 10,
                                                                   language: language).first)
            XCTAssertEqual(preferred.source, .aligned)
            XCTAssertEqual(preferred.text, marked.text)
            let span = try XCTUnwrap(preferred.span)
            XCTAssertEqual(span.start, sung.start, accuracy: 0.000_001)
            XCTAssertEqual(span.end, sung.end, accuracy: 0.000_001)
        }
        let unmarked = try XCTUnwrap(LocalAnalysis.matchLyrics([plain], anchors: anchors, duration: 10, language: .ja).first)
        XCTAssertEqual(unmarked.span, written)

        var manuallyTimed = marked
        manuallyTimed.source = .manual
        let manualReview = try XCTUnwrap(LocalAnalysis.matchLyrics([manuallyTimed], anchors: anchors, duration: 10,
                                                                  language: .ja).first)
        XCTAssertEqual(manualReview.span, written)
    }

    func testKanaMixedWholeWordsCompoundFallbacksAndSurnames() {
        let samples = [
            ("何時までも", "いつまでも"), ("何時でも", "いつでも"), ("何時の間にか", "いつのまにか"),
            ("何時まで", "いつまで"), ("何時もの", "いつもの"),
            ("お兄ちゃん", "おにいちゃん"), ("お姉ちゃん", "おねえちゃん"),
            ("お兄さん", "おにいさん"), ("お姉さん", "おねえさん"), ("兄ちゃん", "にいちゃん"),
            ("一昨日", "おととい"), ("一昨日の", "おとといの"), ("四月", "しがつ"), ("四人", "よにん"),
            ("二十歳", "はたち"), ("一日中", "いちにちじゅう"), ("今日中", "きょうじゅう"),
            ("何にも", "なんにも"), ("何にでも", "なににでも"), ("何にだって", "なににだって"),
            ("何になる", "なんになる"), ("何にしても", "なんにしても"),
            ("高木さん", "たかぎさん"), ("山田", "やまだ"), ("田中", "たなか"),
        ]
        for (source, phonetic) in samples {
            XCTAssertEqual(JapaneseReading.phonetic(source), phonetic, source)
            for part in JapaneseReading.parts(source) where part.text.contains(where: { scalar in
                (0x4E00...0x9FFF).contains(scalar.unicodeScalars.first?.value ?? 0)
            }) {
                XCTAssertNotNil(part.reading, "\(source): \(part.text) was left without a reading")
            }
        }
        // 今日は + particle must stay きょうは, not the greeting こんにちは.
        XCTAssertEqual(JapaneseReading.phonetic("今日は雨"), "きょうはあめ")
        XCTAssertEqual(JapaneseReading.phonetic("夜を越えた"), "よるをこえた")
        XCTAssertEqual(JapaneseReading.phonetic("食べてく"), "たべてく")
        XCTAssertEqual(JapaneseReading.phonetic("何度でも"), "なんどでも")
    }

    func testOnsetRecoveryUsesTheExplicitSungReading() {
        let phrase = "僕《きみ》は歌う"
        let anchors = [SpeechAnchor("きみは", Span(1, 2)), SpeechAnchor("うたう", Span(6, 7))]
        XCTAssertNil(LyricAligner.matchedOnset(phrase, anchors: anchors, startingIn: Span(0, 3), endingIn: Span(4, 8)))
        XCTAssertEqual(LyricAligner.matchedOnset(phrase, anchors: anchors, startingIn: Span(0, 3), endingIn: Span(4, 8),
                                                 japaneseReadings: true), 1)
    }
}
