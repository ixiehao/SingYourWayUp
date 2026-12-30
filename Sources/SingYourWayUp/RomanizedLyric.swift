import SingYourWayUpCore
import SwiftUI

/// Reading aid under the lyric line: one type step down and one ink tier down
/// (ink2 ~ .62/.64) from the lyric itself, so reading line and meaning line
/// stay distinguishable when both are shown.
struct RomanizedLyric: View, Equatable {
    let text: String
    let language: SongLanguage?
    let trackLanguage: SongLanguage?
    let pointSize: CGFloat
    var cantonese = false
    @Environment(\.colorScheme) private var scheme

    private var ink: Color {
        .primary.opacity(scheme == .dark ? 0.64 : 0.62)
    }

    static func == (lhs: RomanizedLyric, rhs: RomanizedLyric) -> Bool {
        lhs.text == rhs.text && lhs.language == rhs.language && lhs.trackLanguage == rhs.trackLanguage
            && lhs.pointSize == rhs.pointSize && lhs.cantonese == rhs.cantonese
    }

    var body: some View {
        if let reading = cantonese ? CantonesePronunciation.reading(for: text)
            : LyricPronunciation.romanized(text, language: language, trackLanguage: trackLanguage) {
            Text(verbatim: reading)
                .font(.system(size: pointSize))
                .foregroundStyle(ink)
                .lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(cantonese ? Text("粤拼：\(reading)") : Text("罗马字发音：\(reading)"))
                .accessibilityIdentifier("lyric-romanization")
        }
    }
}
