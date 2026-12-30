import Foundation

enum LRCPracticeLines {
    private enum Script: Equatable {
        case han, kana, hangul, latin, other
    }

    private static let copyright = /(?i)^\s*(?:©|copyright\b|.{1,20}(?:享有|拥有)(?:本|该)?翻[译譯]作品的著作[权權])/
    private static let rightsNotice = /^[【（(]?未经(?:著作)?权(?:人|利人)许可(?:不得|禁止|严禁)/
    private static let copyrightRestriction = /^[「『【（(《“"\s]*版权所有[，,。：:\s]*未经许可[，,。\s]*(?:请勿|不得|禁止|严禁)(?:使用|转载|翻唱|翻录)/
    private static let label = /^\s*([^:：]{1,64})\s*[:：]\s*/
    private static let accountNumber = /^[0-9]{5,16}$/
    private static let contactLabel = /(?i)(?:微信|公众号|weixin|wechat|qq|扣扣|粉丝群|歌迷群|后援会|微博|抖音|快手|小红书|bilibili|哔哩哔哩|网易云|投稿|合作|商务|联系|邮箱|e-?mail|网址|官网|telegram|instagram|youtube|facebook)/
    private static let fieldWithTranslation = /^([\p{Script=Han}\d]+)\s*[a-z][a-z ]*$/
    private static let staffHeading = /^(?:原|翻|原创|翻唱)\s*staff$|^[\p{Script=Han}]{3,28}(?:工作团队|工作人员)$/
    private static let performerSeparator = #/[&＆×/／_、│|｜]/#
    private static let rapHeading = /^rap\s*/
    private static let instrumentalNotice = /^(?:(?:此|本)(?:歌曲|曲目|曲)(?:为|是))?(?:(?:没有|无)(?:填词|歌词)的)?纯音乐(?:请(?:您)?欣赏)?$/
    private static let roleLabels: Set<String> = ["男", "女", "合", "齐", "男声", "女声", "念白"]
    private static let combinedCreditFields: Set<String> = ["项目", "念白"]
    private static let credits = Set("""
        词 曲 作词 填词 作曲 编曲 改编编曲 演唱 歌手 歌词 歌い手 原唱 lyric lyrics lyricist composer artist arrangement translation
        制作人 制作协力 制作总监 制作统筹 执行制作 制片 出品 出品人 统筹 监制 总监制 策划 总策划 企划 联合企划
        指挥 合唱团 合唱改编 配唱 和声 和声编写 和音 和音编配 字音指导 音乐总监 音乐设计 音响总监 乐队队长
        钢琴 键盘 弦乐 弦乐监制 吉他 吉他1 吉他2 吉他实录 大提琴 小号 长号 萨克斯 长笛 琵琶 贝斯 鼓 打击乐
        录音 录音室 录音师 录音棚 录音出品 混音 混音室 混音师 混音工程师 母带 母带工程师 合成 后期 音编 音频编辑
        人声录音 人声录音师 人声录音室 人声编辑 弦乐录音室 弦乐录音师 op sp pgm pv mv团队
        发行 音乐发行 发行推广 推广 版权 音乐版权顾问 版权统筹 词曲提供 营销推广 营销协力 宣传 联合宣推
        短视频平台统筹 短视频平台宣推 视觉统筹 项目总统筹 项目统筹 项目总监 项目策划 艺人协力 艺人统筹
        特别鸣谢 总导演 导演 摄影 摄影指导 平面摄影师 花絮拍摄 策略行销 技术支持 宣发合作伙伴 平面设计 海报设计团队
        宣传物料及黑胶设计 视频编导 灯光师 道具师 妆发 服装 剪辑 调色 绘图 题字 海报 视频 首席运营官
        承制 资产管理 创意顾问 独家短视频平台 宣传营销 运营 媒介 助理 执行 支持 翻译
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func classify(_ source: [SourceLine], title: String) -> ([SourceLine], [UUID: SourceLine]) {
        let titleParts = songTitleParts(title)
        let performers = Set(titleParts.flatMap { section -> [String] in
            let names = section.split(separator: performerSeparator).map { metadataKey(String($0)) }
            return names.count > 1 ? names : []
        })
        let instrumental = ["纯音乐请欣赏", "纯音乐", "无人声", "instrumental", "instrumentalonly", "novocals"]
        let creditLines = source.filter(isCredit)
        let creditIDs = Set(creditLines.map(\.id))
        // Opening credit blocks can list several unlabelled names or studios between two labelled entries.
        let openingCreditRanges = zip(creditLines, creditLines.dropFirst()).compactMap { first, last -> (Range<Int>, ClosedRange<Double>)? in
            guard let start = first.start, let end = last.start, end <= 18, end >= start, end - start <= 2,
                  first.paragraph == last.paragraph, first.number < last.number else { return nil }
            return (first.number..<last.number, start...end)
        }
        let firstCreditNumber = creditLines.map(\.number).min()
        let firstContentNumber = source.first?.number
        let lines = source.compactMap { line -> SourceLine? in
            if creditIDs.contains(line.id) || line.text.wholeMatch(of: /[\p{P}\s]+/) != nil { return nil }
            if let start = line.start, line.words.isEmpty, line.end == nil,
               openingCreditRanges.contains(where: { $0.0.contains(line.number) && $0.1.contains(start) }) { return nil }
            if line.number == firstContentNumber, (line.start ?? 0) < 2,
               titleParts.count > 1, songTitleParts(line.text) == titleParts { return nil }
            if let firstCreditNumber, line.number < firstCreditNumber, (line.start ?? 0) < 2,
               line.text.contains(" - ") || line.text.contains(" — ") { return nil }
            let heading = metadataKey(line.text).replacing(rapHeading, with: "")
            if performers.contains(heading) || (!performers.isEmpty && roleLabels.contains(heading)) { return nil }
            guard let prefix = line.text.firstMatch(of: label) else { return line }
            let speaker = metadataKey(String(prefix.1)).replacing(rapHeading, with: "")
            guard roleLabels.contains(speaker) || performers.contains(speaker) else { return line }
            let spoken = line.text[prefix.range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !spoken.isEmpty else { return nil }
            var lyric = line
            lyric.text = spoken
            return lyric
        }
        if lines.allSatisfy({ line in
            let key = metadataKey(line.text.replacing(/[\p{P}\s]+/, with: ""))
            return instrumental.contains(key) || key.wholeMatch(of: instrumentalNotice) != nil
        }) { return ([], [:]) }

        let ordered = lines.sorted { ($0.number, $0.start ?? .infinity) < ($1.number, $1.start ?? .infinity) }
        let tagged = ordered.map { ($0, script(of: $0.text)) }.filter { $0.0.start != nil && $0.1 != .other }
        guard let beginning = tagged.first?.1 else { return (lines, [:]) }
        // Kana unambiguously marks Japanese lyrics, which stay the sung line even
        // when a file lists its translation first. Other language pairs follow the
        // file order: the script that appears first is the original and other
        // scripts sharing its timing are translations.
        let primary: Script = tagged.contains(where: { $0.1 == .kana }) ? .kana : beginning
        let main = tagged.filter { $0.1 == primary }.map { $0.0 }
        let translated = tagged.filter { $0.1 != primary }.map { $0.0 }
        guard main.count >= 2, translated.count >= 2,
              Double(min(main.count, translated.count)) / Double(max(main.count, translated.count)) >= 0.60
        else { return (lines, [:]) }

        let duplicateTimes = translated.filter { translation in
            main.contains { primary in
                abs((translation.start ?? 0) - (primary.start ?? 0)) <= 0.5 + 1e-6 &&
                abs(translation.number - primary.number) <= 2
            }
        }
        guard Double(duplicateTimes.count) / Double(translated.count) >= 0.65 else { return (lines, [:]) }
        let translationAfterOriginal = beginning == primary
        var byPrimary: [UUID: SourceLine] = [:]
        var removed: Set<UUID> = []
        for text in translated {
            let matches = main.filter { line in
                let distance = translationAfterOriginal ? text.number - line.number : line.number - text.number
                let closeTiming = abs((line.start ?? 0) - (text.start ?? 0)) < 20
                return (distance == 1 || (distance == 2 && closeTiming)) && byPrimary[line.id] == nil
            }
            if let primary = matches.min(by: {
                (abs($0.number - text.number), abs(($0.start ?? 0) - (text.start ?? 0))) <
                (abs($1.number - text.number), abs(($1.start ?? 0) - (text.start ?? 0)))
            }) {
                byPrimary[primary.id] = text
                removed.insert(text.id)
            }
        }
        guard Double(removed.count) / Double(translated.count) >= 0.65 else { return (lines, [:]) }
        return (lines.filter { !removed.contains($0.id) }, byPrimary)
    }

    private static func isCredit(_ line: SourceLine) -> Bool {
        let key = metadataKey(line.text)
        if key.wholeMatch(of: staffHeading) != nil || matchesRightsNotice(key) { return true }
        if (line.start ?? 0) < 12, key.firstMatch(of: copyright) != nil { return true }
        guard let prefix = key.firstMatch(of: label) else { return false }
        let name = prefix.1.trimmingCharacters(in: .whitespaces)
        let value = key[prefix.range.upperBound...].trimmingCharacters(in: .whitespaces)
        // Uploader watermarks and contact lines ("示例用户：000000000",
        // "关注微信公众号：…") are not part of the sung text.
        if !value.isEmpty,
           (value.wholeMatch(of: accountNumber) != nil || (name.firstMatch(of: contactLabel) != nil && value.count <= 24)) {
            return true
        }
        let fields = prefix.1.split(separator: "/")
        return !fields.isEmpty && fields.allSatisfy { field in
            let name = field.trimmingCharacters(in: .whitespaces)
            return credits.contains(name) || (fields.count > 1 && combinedCreditFields.contains(name)) ||
                name.wholeMatch(of: fieldWithTranslation).map { credits.contains(String($0.1)) } == true
        }
    }

    static func isRightsNotice(_ text: String) -> Bool {
        matchesRightsNotice(metadataKey(text))
    }

    private static func matchesRightsNotice(_ key: String) -> Bool {
        return key.firstMatch(of: rightsNotice) != nil || key.firstMatch(of: copyrightRestriction) != nil
    }

    private static func metadataKey(_ text: String) -> String {
        let key = text.trimmingCharacters(in: .whitespaces).folding(options: [.widthInsensitive, .caseInsensitive], locale: nil)
        return key.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? key
    }

    private static func songTitleParts(_ text: String) -> [String] {
        text.replacing(/\s+[–—-]\s+/, with: "—")
            .split(separator: "—")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .sorted()
    }

    private static func script(of text: String) -> Script {
        var han = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3041...0x30fa: return .kana
            case 0xac00...0xd7a3, 0x1100...0x11ff, 0x3130...0x318f: return .hangul
            case 0x4e00...0x9fff, 0x3400...0x4dbf: han += 1
            case 0x41...0x5a, 0x61...0x7a: latin += 1
            default: break
            }
        }
        if han >= 2 && latin <= 1 { return .han }
        return latin >= 3 ? .latin : .other
    }
}

public enum LyricTimeline {
    public static func overlappingFollowers(in rows: [Phrase]) -> Set<UUID> {
        var previous: Span?
        var result: Set<UUID> = []
        for row in rows {
            guard let span = row.span else { continue }
            if let previous,
               min(previous.end, span.end) - max(previous.start, span.start) > 0.03 {
                result.insert(row.id)
            }
            previous = span
        }
        return result
    }

    public static func at(_ position: Double, in rows: [Phrase]) -> Phrase? {
        rows.lazy.filter { row in
            guard let span = row.span else { return false }
            return span.start <= position && position < span.end
        }.max {
            let left = $0.span?.start ?? 0
            let right = $1.span?.start ?? 0
            if abs(left - right) > 0.005 { return left < right }
            return priority($0.source) < priority($1.source)
        }
    }

    public static func preceding(_ position: Double, in rows: [Phrase]) -> Phrase? {
        rows.lazy.filter { $0.span.map { $0.start <= position } ?? false }
            .max { ($0.span?.start ?? 0) < ($1.span?.start ?? 0) }
    }

    private static func priority(_ source: BoundarySource) -> Int {
        switch source {
        case .manual: return 4
        case .aligned: return 3
        case .supplied: return 2
        case .estimated: return 1
        case .uncertain: return 0
        }
    }
}
