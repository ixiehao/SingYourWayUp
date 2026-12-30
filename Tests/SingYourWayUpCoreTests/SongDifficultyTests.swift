import SingYourWayUpCore
import XCTest

final class SongDifficultyTests: XCTestCase {
    func testRepeatedShortLinesAtAnEasyPaceAreBeginnerMaterial() throws {
        let lyrics = ["空《そら》を見上《みあ》げて", "花《はな》が咲《さ》いた"]
        let result = try XCTUnwrap(SongDifficulty.assess(song(Array(repeating: lyrics, count: 6).flatMap { $0 },
                                                              lineLength: 4, gap: 0.8)))
        XCTAssertEqual(result.level, .beginner)
        XCTAssertTrue(result.reasons.contains(.repeats))
    }

    func testSustainedFastLongLinesWithLittleBreathingSpaceAreAdvanced() throws {
        let lyrics = [
            "まっすぐたどりつけるとしんじてこのさきをめざす",
            "なみだがとまらなくてもまたここにたちあがるんだ",
            "ゆめをわすれないようにとおくのそらにてをのばす",
            "きみといっしょにあたらしいせかいのとびらをあける",
        ]
        let moderate = try XCTUnwrap(SongDifficulty.assess(song(lyrics, lineLength: 5.6, gap: 0.8)))
        let fast = try XCTUnwrap(SongDifficulty.assess(song(lyrics, lineLength: 2.2, gap: 0.08)))
        XCTAssertEqual(moderate.level, .intermediate)
        XCTAssertEqual(fast.level, .advanced)
        XCTAssertTrue(fast.reasons.contains(.pace))
        XCTAssertTrue(fast.reasons.contains(.longLines))
        XCTAssertTrue(fast.reasons.contains(.tightPhrasing))
    }

    func testMissingOrDuplicatedTimestampsDoNotProduceAGuess() {
        let lyrics = Array(repeating: "あのそらへすすもう", count: 8)
        var track = song(lyrics, lineLength: 3, gap: 0.5)
        for index in track.phrases.indices { track.phrases[index].span = nil }
        XCTAssertNil(SongDifficulty.assess(track))
        for index in track.phrases.indices { track.phrases[index].span = Span(0.5, 3) }
        XCTAssertNil(SongDifficulty.assess(track))
    }

    func testRomanAlphabetLyricsUseSpokenUnitsAndIgnoreTranslations() throws {
        var track = song(["Shine a light", "Carry on", "Sing along", "Find your way"], lineLength: 2.8, gap: 0.7)
        track.detectedLanguage = .en
        let result = try XCTUnwrap(SongDifficulty.assess(track))
        XCTAssertEqual(result.level, .beginner)
        for index in track.phrases.indices { track.phrases[index].translation = String(repeating: "我", count: 60) }
        XCTAssertEqual(SongDifficulty.assess(track), result)
    }

    private func song(_ lyrics: [String], lineLength: Double, gap: Double) -> Song {
        var track = Song(id: "difficulty-fixture", audioURL: URL(fileURLWithPath: "/fixture.mp3"),
                         duration: Double(lyrics.count) * (lineLength + gap))
        track.detectedLanguage = .ja
        track.phrases = lyrics.enumerated().map { index, text in
            let start = Double(index) * (lineLength + gap)
            return Phrase(sourceIDs: [], text: text, span: Span(start, start + lineLength), source: .supplied)
        }
        return track
    }
}
