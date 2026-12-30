import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class LyricSpeech: NSObject, AVSpeechSynthesizerDelegate {
    enum Language {
        case japanese, korean, cantonese, english, mandarin

        func voice() -> AVSpeechSynthesisVoice? {
            let preferredCode: String
            switch self {
            case .japanese: preferredCode = "ja-JP"
            case .korean: preferredCode = "ko-KR"
            case .english: preferredCode = "en-US"
            case .mandarin: preferredCode = "zh-CN"
            case .cantonese: preferredCode = "zh-HK"
            }
            if let voice = AVSpeechSynthesisVoice(language: preferredCode), acceptsVoiceCode(voice.language) {
                return voice
            }
            return AVSpeechSynthesisVoice.speechVoices().first { acceptsVoiceCode($0.language) }
        }

        func acceptsVoiceCode(_ input: String) -> Bool {
            let code = input.lowercased().replacingOccurrences(of: "_", with: "-")
            let base = code.split(separator: "-", maxSplits: 1).first
            switch self {
            case .japanese: return base == "ja"
            case .korean: return base == "ko"
            case .english: return base == "en"
            case .mandarin: return base == "cmn" || (base == "zh" && !code.hasSuffix("-hk") && !code.hasSuffix("-mo"))
            case .cantonese: return base == "yue" || code == "zh-hk" || code == "zh-hant-hk"
            }
        }
    }

    struct Target: Equatable {
        let phraseID: UUID
        let wordIndex: Int?
    }

    private(set) var speaking: Target?
    private(set) var speakingLanguage: Language?
    private(set) var unavailableVoice: Language?
    @ObservationIgnored private var currentUtterance: AVSpeechUtterance?
    @ObservationIgnored private lazy var synthesizer: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        return synthesizer
    }()

    func read(_ text: String, language: Language = .japanese, target: Target, beforeSpeaking: () -> Void) {
        if speaking == target, speakingLanguage == language {
            stop()
            return
        }
        stop()
        guard let voice = language.voice() else {
            unavailableVoice = language
            return
        }
        beforeSpeaking()
        unavailableVoice = nil
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.85
        speaking = target
        speakingLanguage = language
        currentUtterance = utterance
        synthesizer.speak(utterance)
    }

    func stop() {
        guard speaking != nil else { return }
        speaking = nil
        speakingLanguage = nil
        currentUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        clearWhenCurrent(utterance)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        clearWhenCurrent(utterance)
    }

    private nonisolated func clearWhenCurrent(_ utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, self.currentUtterance === utterance else { return }
            self.speaking = nil
            self.speakingLanguage = nil
            self.currentUtterance = nil
        }
    }
}
