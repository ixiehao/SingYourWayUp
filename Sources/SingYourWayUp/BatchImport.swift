import Foundation

/// Pairs explicit lyric files by name. A same-folder match always wins;
/// a cross-folder match is allowed only when both names are unambiguous.
struct BatchImportPlan {
    struct Item {
        let track: URL
        let lyrics: URL?
        let maySearchNearby: Bool
    }

    let items: [Item]
    let unmatchedLyrics: [URL]

    init(tracks: [URL], lyrics: [URL]) {
        var available = Set(lyrics)
        var assigned: [URL: URL] = [:]
        let lyricsByName = Dictionary(grouping: lyrics, by: Self.name)
        let tracksByName = Dictionary(grouping: tracks, by: Self.name)

        for track in tracks {
            let candidates = lyricsByName[Self.name(track), default: []].filter {
                available.contains($0) && $0.deletingLastPathComponent() == track.deletingLastPathComponent()
            }
            if candidates.count == 1, let candidate = candidates.first {
                // When two different recordings share one filename stem in a folder, do not guess.
                let competingTracks = tracksByName[Self.name(track), default: []].filter {
                    $0.deletingLastPathComponent() == track.deletingLastPathComponent()
                }
                if competingTracks.count == 1 {
                    assigned[track] = candidate
                    available.remove(candidate)
                }
            }
        }
        for track in tracks where assigned[track] == nil && tracksByName[Self.name(track)]?.count == 1 {
            let candidates = lyricsByName[Self.name(track), default: []].filter { available.contains($0) }
            if candidates.count == 1, let candidate = candidates.first {
                assigned[track] = candidate
                available.remove(candidate)
            }
        }
        items = tracks.map { track in
            let name = Self.name(track)
            let folder = track.deletingLastPathComponent()
            let nearbyTracks = tracksByName[name, default: []].filter { $0.deletingLastPathComponent() == folder }
            let nearbyLyrics = lyricsByName[name, default: []].filter { $0.deletingLastPathComponent() == folder }
            return Item(track: track, lyrics: assigned[track],
                        maySearchNearby: nearbyTracks.count == 1 && nearbyLyrics.isEmpty)
        }
        unmatchedLyrics = lyrics.filter { available.contains($0) }
    }

    static func name(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
            .precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}

struct BatchImportProgress {
    let completed: Int
    let total: Int
}

struct BatchImportResult {
    var added = 0
    var paired = 0
    var existing = 0
    var cancelled = false
    var unreadable: [String] = []
    var unmatched: [String] = []
    var missingLyrics: [String] = []
    var existingLyrics: [String] = []
}
