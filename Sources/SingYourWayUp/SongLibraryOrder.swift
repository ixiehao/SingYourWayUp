import Foundation
import SingYourWayUpCore
import SwiftUI

enum SongLibraryOrder: String, CaseIterable {
    case name, language, difficulty

    var title: LocalizedStringKey {
        switch self {
        case .name: "按名称"
        case .language: "按语言"
        case .difficulty: "按难度"
        }
    }

    struct Group: Identifiable {
        enum ID: Hashable {
            case titles
            case language(SongLibraryLanguage)
            case difficulty(SongDifficulty.Level?)
        }

        let id: ID
        let songs: [Song]
    }

    func groups(for songs: [Song], levels: [String: SongDifficulty.Level], locale: Locale) -> [Group] {
        let byName = songs.sorted { first, second in
            first.title.compare(second.title, options: [.caseInsensitive, .widthInsensitive, .numeric], locale: locale) == .orderedAscending
        }
        switch self {
        case .name:
            return [Group(id: .titles, songs: byName)]
        case .language:
            let byLanguage = Dictionary(grouping: byName, by: SongLibraryLanguage.init)
            return SongLibraryLanguage.allCases.compactMap { key in
                byLanguage[key].map { Group(id: .language(key), songs: $0) }
            }
        case .difficulty:
            let byDifficulty = Dictionary(grouping: byName) { levels[$0.id] }
            let order: [SongDifficulty.Level?] = [.beginner, .intermediate, .advanced, nil]
            return order.compactMap { key in
                byDifficulty[key].map { Group(id: .difficulty(key), songs: $0) }
            }
        }
    }
}

enum SongLibraryLanguage: CaseIterable, Hashable {
    case chinese, cantonese, japanese, english, korean, mixed, unknown

    init(_ song: Song) {
        let language = song.language == .auto ? song.detectedLanguage ?? .auto : song.language
        switch language {
        case .zh:
            let cantonese = song.cantonesePronunciation
                ?? CantonesePronunciation.likelyCantonese(title: song.title, lyrics: song.lyrics?.original ?? "")
            self = cantonese ? .cantonese : .chinese
        case .ja: self = .japanese
        case .en: self = .english
        case .ko: self = .korean
        case .mixed: self = .mixed
        case .auto: self = .unknown
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .chinese: "中文"
        case .cantonese: "粤语"
        case .japanese: "日语"
        case .english: "英语"
        case .korean: "韩语"
        case .mixed: "混唱"
        case .unknown: "语言未确定"
        }
    }
}
