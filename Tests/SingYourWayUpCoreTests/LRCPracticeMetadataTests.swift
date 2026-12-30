import Foundation
import SingYourWayUpCore
import XCTest

final class LRCPracticeMetadataTests: XCTestCase {
    func testTimedProductionCreditsDoNotBecomePracticeLyrics() throws {
        let text = """
        [00:00.00]作詞：作者
        [00:01.88]製作人 Produced：作者
        [00:05.00]合唱改編：工作室
        [00:09.00]錄音／混音：工程師
        [00:12.90]翻staff
        [00:25.00]看着远方的灯
        [00:30.00]我终于走回故乡
        [00:49.00]人聲錄音師：录音师
        [00:50.00]OP：版权公司
        """
        let lyrics = try LyricImport.parse(Data(text.utf8), filename: "合唱团 - 回家.lrc")
        let rows = LyricImport.phrases(from: lyrics, duration: 60)
        XCTAssertEqual(lyrics.original, text)
        XCTAssertEqual(lyrics.lines.count, 9)
        XCTAssertEqual(rows.map(\.text), ["看着远方的灯", "我终于走回故乡"])
        XCTAssertEqual(rows.compactMap { $0.span?.start }, [25, 30])
    }

    func testDuetSpeakerCuesKeepSungWordsSourceIDsAndTiming() throws {
        let text = """
        [00:05.00]合：
        [00:08.00]甲歌手
        [00:09.25]灯火又亮了
        [00:12.00]乙歌手：终于等到你
        [00:15.00]rap甲歌手
        [00:16.50]念白：请听我的故事
        [00:24.00]请听我的故事
        """
        let lyrics = try LyricImport.parse(Data(text.utf8), filename: "甲歌手 & 乙歌手 - 等你.lrc")
        let rows = LyricImport.phrases(from: lyrics, duration: 40)
        XCTAssertEqual(rows.map(\.text), ["灯火又亮了", "终于等到你", "请听我的故事", "请听我的故事"])
        XCTAssertEqual(rows.compactMap { $0.span?.start }, [9.25, 12, 16.5, 24])
        XCTAssertEqual(rows.map(\.sourceIDs), [2, 3, 5, 6].map { [lyrics.lines[$0].id] })
    }

    func testAnInstrumentalNoticeRemainsNonSungWhenCreditsArePresent() throws {
        let lyrics = try LyricImport.parse(Data("[00:00.00]作曲：作者\n[00:08.00]純音樂，請欣賞".utf8), filename: "配乐.lrc")
        XCTAssertTrue(LyricImport.phrases(from: lyrics, duration: 20).isEmpty)
    }

    func testUploaderWatermarksAndContactLinesAreNotPracticeLyrics() throws {
        let lrc = """
        [00:00.00]示例用户：000000000
        [00:05.00]清早的阳光照进窗
        [00:09.00]微风吹过安静街道
        [00:14.00]关注微信公众号：每日好歌
        [00:18.00]她说：今天会下雨
        """
        let timed = try LyricImport.parse(Data(lrc.utf8), filename: "示例歌手 - 示例歌曲.lrc")
        let timedRows = LyricImport.phrases(from: timed, duration: 30)
        XCTAssertEqual(timedRows.map(\.text), ["清早的阳光照进窗", "微风吹过安静街道", "她说：今天会下雨"])
        XCTAssertEqual(timedRows.compactMap { $0.span?.start }, [5, 9, 18])

        let txt = """
        示例用户：000000000
        词：示例作者
        曲：示例作者
        清早的阳光照进窗
        她说：今天会下雨
        """
        let plain = try LyricImport.parse(Data(txt.utf8), filename: "示例歌手 - 示例歌曲.txt")
        let plainRows = LyricImport.phrases(from: plain, duration: 30)
        XCTAssertEqual(plainRows.map(\.text), ["清早的阳光照进窗", "她说：今天会下雨"])
    }

    func testAnOpeningCreditBlockKeepsLyricsOutsideItsLabelledEntries() throws {
        let text = """
        [00:01.00]字音指導／念白：演员
        [00:04.00]项目／艺人统筹：工作人员
        [00:09.20]宣传营销：工作室
        [00:09.30]东城音乐工作室
        [00:09.40]联合出品
        [00:09.50]乐团甲 乐团乙 乐团丙
        [00:10.30]技术支持：工作室
        [00:11.20]念白：请听我的故事
        [00:19.60]长夜送来第一束光
        """
        let lyrics = try LyricImport.parse(Data(text.utf8), filename: "歌曲.lrc")
        let rows = LyricImport.phrases(from: lyrics, duration: 30)
        XCTAssertEqual(rows.map(\.text), ["请听我的故事", "长夜送来第一束光"])
        XCTAssertEqual(rows.compactMap { $0.span?.start }, [11.20, 19.60])
    }
}
