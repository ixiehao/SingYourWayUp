import SingYourWayUpCore
import SwiftUI

struct LyricPronunciationView: View {
    let phrase: Phrase
    let language: LyricSpeech.Language
    let speech: LyricSpeech
    let accent: Color
    let sizes: LyricTextSizes
    let pauseOriginal: () -> Void

    var body: some View {
        let sentence = LyricSpeech.Target(phraseID: phrase.id, wordIndex: nil)
        let readingLanguage = speech.speakingLanguage == language
        let readingSentence = readingLanguage && speech.speaking == sentence
        let guide = pronunciationGuide
        VStack(alignment: .leading, spacing: PhraseControl.spacing) {
            // The outer section header already names the block ("跟读发音");
            // repeating a language-specific title under it wasted a whole row,
            // so the sentence read action moves up beside the header.
            PracticeSectionHeader("跟读发音") {
                PhraseTextLink(title: readingSentence ? "停止朗读" : "朗读整句", compact: true) {
                    if let text = guide.spokenSentence {
                        speech.read(text, language: language, target: sentence, beforeSpeaking: pauseOriginal)
                    }
                }
                .disabled(guide.spokenSentence == nil)
                .help(voiceHelp)
                .accessibilityIdentifier("pronunciation-sentence")
            }

            LyricWrap(horizontalSpacing: 6, verticalSpacing: 4) {
                ForEach(PronunciationText.runs(for: guide)) { run in
                    let target = LyricSpeech.Target(phraseID: phrase.id, wordIndex: run.id)
                    let read = run.part.spokenWord.map { text in
                        { speech.read(text, language: language, target: target, beforeSpeaking: pauseOriginal) }
                    }
                    PronunciationSpan(run: run, sizes: sizes, accent: accent, showsKana: language == .japanese,
                                      showsRomanization: language != .english && language != .mandarin,
                                      active: readingLanguage && speech.speaking == target, read: read)
                }
            }

            if speech.unavailableVoice == language {
                Text(voiceUnavailable)
                    .font(.caption).foregroundStyle(.secondary)
            } else if language == .japanese, guide.spokenSentence == nil {
                Text("本句有未确认的读音。可编辑歌词补充假名。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: phrase.id) { oldID, _ in stopReadingPhrase(oldID) }
        .onChange(of: phrase.text) { stopReadingPhrase(phrase.id) }
        .onChange(of: language) { previous, _ in
            if speech.speakingLanguage == previous { stopReadingPhrase(phrase.id) }
        }
        .onDisappear { stopReadingPhrase(phrase.id) }
    }

    private var pronunciationGuide: LyricReadingGuide {
        switch language {
        case .japanese: JapaneseRomanization.guide(for: phrase.text)
        case .korean: KoreanRomanization.guide(for: phrase.text)
        case .cantonese: CantonesePronunciation.guide(for: phrase.text)
        case .english: SpokenLyric.guide(for: phrase.text, language: .en)
        case .mandarin: SpokenLyric.guide(for: phrase.text, language: .zh)
        }
    }

    private var voiceHelp: LocalizedStringKey {
        switch language {
        case .japanese: "系统日语朗读"
        case .korean: "系统韩语朗读"
        case .cantonese: "系统粤语朗读"
        case .english: "系统英语朗读"
        case .mandarin: "系统普通话朗读"
        }
    }

    private var voiceUnavailable: LocalizedStringKey {
        switch language {
        case .japanese: "日语系统语音不可用。可在系统设置中添加日语语音。"
        case .korean: "韩语系统语音不可用。可在系统设置中添加韩语语音。"
        case .cantonese: "粤语系统语音不可用。可在系统设置中添加粤语语音。"
        case .english: "英语系统语音不可用。可在系统设置中添加英语语音。"
        case .mandarin: "普通话系统语音不可用。可在系统设置中添加普通话语音。"
        }
    }

    private func stopReadingPhrase(_ id: UUID) {
        if speech.speaking?.phraseID == id { speech.stop() }
    }
}

private struct PronunciationText: Identifiable {
    let id: Int
    let part: LyricReadingGuide.Part
    var written: String

    static func runs(for guide: LyricReadingGuide) -> [Self] {
        var runs: [Self] = []
        for (index, part) in guide.parts.enumerated() {
            var written = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if part.kana == nil, let previous = runs.indices.last {
                let punctuation = written.prefix(while: attachesToPreviousWord)
                runs[previous].written += punctuation
                written = written.dropFirst(punctuation.count).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !written.isEmpty { runs.append(Self(id: index, part: part, written: written)) }
        }
        return runs
    }

    private static func attachesToPreviousWord(_ character: Character) -> Bool {
        "、。，．！？：；…‥,.!?:;".contains(character) || character.unicodeScalars.contains {
            $0.properties.generalCategory == .closePunctuation || $0.properties.generalCategory == .finalPunctuation
        }
    }
}

private struct PronunciationSpan: View {
    let run: PronunciationText
    let sizes: LyricTextSizes
    let accent: Color
    let showsKana: Bool
    let showsRomanization: Bool
    let active: Bool
    let read: (() -> Void)?
    @State private var hovered = false
    @FocusState private var focused: Bool
    private var part: LyricReadingGuide.Part { run.part }

    var body: some View {
        if let read {
            let shape = RoundedRectangle(cornerRadius: 6)
            Button(action: read) {
                text
                    .background(accent.opacity(active ? 0.20 : hovered ? 0.07 : 0), in: shape)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focused)
            .overlay { if focused { shape.strokeBorder(accent).allowsHitTesting(false) } }
            .onHover { hovered = $0 }
            .accessibilityLabel(Text(verbatim: [part.text, part.kana, part.romanized].compactMap { $0 }.joined(separator: ", ")))
            .accessibilityHint(active ? Text("停止朗读") : Text("朗读这个词"))
        } else {
            text
        }
    }

    private var text: some View {
        VStack(spacing: 0) {
            if showsKana {
                ZStack {
                    Text(verbatim: "あ").hidden().accessibilityHidden(true)
                    if let kana = part.kana, kana != part.text { Text(verbatim: kana) }
                }
                .font(.system(size: min(11, sizes.points(for: .ruby, base: 9))))
                .foregroundStyle(.secondary)
            }
            ZStack(alignment: Alignment(horizontal: .center, vertical: .firstTextBaseline)) {
                if showsRomanization {
                    Text(verbatim: showsKana ? "あ" : "字").hidden().accessibilityHidden(true)
                }
                Text(verbatim: run.written)
            }
            .font(.system(size: min(14, sizes.points(for: .lyrics, base: 12)), weight: .medium))
            if showsRomanization {
                Text(verbatim: part.romanized ?? " ")
                    .font(.system(size: min(12, sizes.points(for: .romanization, base: 10))))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(part.romanized == nil)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 3)
        .padding(.vertical, 2)
    }
}
