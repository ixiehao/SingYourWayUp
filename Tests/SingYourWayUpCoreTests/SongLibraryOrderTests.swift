import Foundation
import SingYourWayUpCore
import XCTest
@testable import SingYourWayUp

final class SongLibraryOrderTests: XCTestCase {
    private let locale = Locale(identifier: "en_US")

    func testNameUsesNaturalNumberOrderWithoutChangingLibraryOrder() {
        let songs = [song("Song 10"), song("Song 2"), song("Alpha")]
        let groups = SongLibraryOrder.name.groups(for: songs, levels: [:], locale: locale)
        XCTAssertEqual(groups.map(\.id), [.titles])
        XCTAssertEqual(groups[0].songs.map(\.title), ["Alpha", "Song 2", "Song 10"])
        XCTAssertEqual(songs.map(\.title), ["Song 10", "Song 2", "Alpha"])
        XCTAssertEqual(SongLibraryOrder.allCases, [.name, .language, .difficulty])
    }

    func testLanguageUsesTheOverrideAndKeepsUnknownSongsVisible() {
        var corrected = song("First", detected: .en)
        corrected.language = .ja
        var cantonese = song("Second", detected: .zh)
        cantonese.cantonesePronunciation = true
        let songs = [song("No Lyrics"), song("Last", detected: .en), corrected, cantonese]
        let groups = SongLibraryOrder.language.groups(for: songs, levels: [:], locale: locale)
        XCTAssertEqual(groups.map(\.id), [.language(.cantonese), .language(.japanese), .language(.english), .language(.unknown)])
        XCTAssertEqual(groups.flatMap(\.songs).map(\.title), ["Second", "First", "Last", "No Lyrics"])
    }

    func testDifficultyPlacesUnratedSongsAfterAllThreeLevels() {
        let songs = ["No Rating", "Z Song", "Pro", "A Song", "Intermediate"].map { song($0) }
        let groups = SongLibraryOrder.difficulty.groups(for: songs,
            levels: ["A Song": .beginner, "Z Song": .beginner, "Intermediate": .intermediate, "Pro": .advanced], locale: locale)
        XCTAssertEqual(groups.map(\.id), [.difficulty(.beginner), .difficulty(.intermediate), .difficulty(.advanced), .difficulty(nil)])
        XCTAssertEqual(groups.flatMap(\.songs).map(\.title), ["A Song", "Z Song", "Intermediate", "Pro", "No Rating"])
    }

    private func song(_ title: String, detected: SongLanguage? = nil) -> Song {
        var result = Song(id: title, audioURL: URL(fileURLWithPath: "/\(title).mp3"), duration: 20)
        result.detectedLanguage = detected
        return result
    }
}
