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
    ]

    // These tokens end in the promise suffix -ㄹ게 or -을게. Other uses of -게 may stay plain.
    private static let promiseEndings = [
        "기다릴게": "기다릴께",
        "기억할게": "기억할께",
        "띄울게": "띄울께",
        "믿을게": "믿을께",
        "보낼게": "보낼께",
        "보여줄게": "보여줄께",
        "사랑할게": "사랑할께",
        "지울게": "지울께",
        "할게": "할께",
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
