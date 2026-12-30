import Foundation

enum KoreanLyricReadings {
    // The stem keeps the underlying final consonant for liaison and assimilation with particles.
    // Sources and standard spoken forms are recorded in docs/korean-song-sources.md.
    private static let compoundStems: [(written: String, spoken: String)] = [
        ("꽃잎", "꼰닢"),
        ("풀잎", "풀맆"),
        ("솔잎", "솔맆"),
        ("나뭇잎", "나문닢"),
        ("깻잎", "깬닢"),
        ("반딧불", "반디뿔"),
        ("한여름", "한녀름"),
        ("늦여름", "는녀름"),
        // ㄴ insertion: 담요 [담뇨], 솜이불 [솜니불], 색연필 [생년필],
        // 맨입 [맨닙], 옛이야기 [옌니야기].
        ("담요", "담뇨"),
        ("솜이불", "솜니불"),
        ("색연필", "생년필"),
        ("맨입", "맨닙"),
        ("옛이야기", "옌니야기"),
    ]

    // These tokens end in the promise suffix -ㄹ게 or -을게, which is pronounced
    // [께]. Other uses of -게 stay plain (길게 [길게], 알게 [알게]), so the
    // suffix cannot be tensed by a surface rule alone.
    private static let promiseEndings = [
        "갈게": "갈께",
        "걸을게": "거를께",
        "기다릴게": "기다릴께",
        "기억할게": "기억할께",
        "꺼낼게": "꺼낼께",
        "놀게": "놀께",
        "놓을게": "노을께",
        "띄울게": "띄울께",
        "지킬게": "지킬께",
        "만들게": "만들께",
        "말할게": "말할께",
        "먹을게": "머글께",
        "믿을게": "믿을께",
        "보낼게": "보낼께",
        "보여줄게": "보여줄께",
        "볼게": "볼께",
        "사랑할게": "사랑할께",
        "살게": "살께",
        "시작할게": "시작할께",
        "안아줄게": "안아줄께",
        "약속할게": "약속할께",
        "울게": "울께",
        "웃을게": "우슬께",
        "읽을게": "일글께",
        "잊을게": "이즐께",
        "일할게": "일할께",
        "지울게": "지울께",
        "지켜줄게": "지켜줄께",
        "줄게": "줄께",
        "참을게": "차믈께",
        "해줄게": "해줄께",
        "할게": "할께",
        "도와줄게": "도와줄께",
        "들려줄게": "들려줄께",
    ]

    static func pronunciation(for text: String) -> String? {
        let word = text.precomposedStringWithCanonicalMapping
        if let stem = compoundStems.first(where: { word.hasPrefix($0.written) }) {
            return stem.spoken + word.dropFirst(stem.written.count)
        }
        if word.hasSuffix("게요"), let reading = promiseEndings[String(word.dropLast())] {
            return reading + "요"
        }
        return promiseEndings[word]
    }
}
