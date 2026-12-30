import SingYourWayUpCore
import SwiftUI

struct OnlineLyricsView: View {
    let song: Song
    let accent: Color
    let save: (OnlineLyric) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @FocusState private var titleFocused: Bool
    @State private var title: String
    @State private var artist: String
    @State private var results: OnlineLyrics.SearchResults?
    @State private var error: LocalizedStringResource?
    @State private var searchTask: Task<Void, Never>?
    @State private var loadingTags = true

    init(song: Song, accent: Color, save: @escaping (OnlineLyric) throws -> Void) {
        self.song = song
        self.accent = accent
        self.save = save
        var fields = song.title.components(separatedBy: " - ")
        let artist = fields.count > 1 ? fields.removeLast() : ""
        _title = State(initialValue: OnlineLyrics.searchTitle(fields.joined(separator: " - ")))
        _artist = State(initialValue: artist)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Tabler(name: "search", size: 17).foregroundStyle(accent)
                Text("在线搜索歌词")
                    .font(.system(size: 18, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { dismiss() } label: { Tabler(name: "x", size: 15) }
                    .buttonStyle(PracticeButtonStyle(symbolOnly: true, quiet: true, small: true))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("online-lyric-cancel")
            }
            HStack(alignment: .top, spacing: 16) {
                searchForm.frame(width: 182)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("搜索结果").font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    searchFeedback
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(height: 208)
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Text("歌词将保存到歌曲所在文件夹。")
                Text(privacyNotice)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(width: 600)
        .buttonStyle(PracticeButtonStyle())
        .defaultFocus($titleFocused, true)
        .task {
            let initialTitle = title
            let initialArtist = artist
            let tags = await OnlineLyrics.audioTags(at: song.audioURL)
            guard !Task.isCancelled else { return }
            if title == initialTitle, let taggedTitle = tags.title { title = OnlineLyrics.searchTitle(taggedTitle) }
            if artist == initialArtist, let taggedArtist = tags.artist { artist = taggedArtist }
            loadingTags = false
        }
        .onDisappear { searchTask?.cancel() }
    }

    private var searchForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                fieldLabel("歌名")
                TextField("歌名", text: $title)
                    .focused($titleFocused)
                    .accessibilityIdentifier("online-lyric-title")
            }
            VStack(alignment: .leading, spacing: 6) {
                fieldLabel("歌手")
                TextField("歌手", text: $artist)
                    .accessibilityIdentifier("online-lyric-artist")
            }
            Button(action: search) {
                Text("搜索").frame(maxWidth: .infinity)
            }
                .buttonStyle(PracticeButtonStyle(highlight: accent))
                .disabled(loadingTags || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || searchTask != nil)
                .accessibilityIdentifier("online-lyric-search")
        }
        .textFieldStyle(PhraseFieldStyle())
        .onSubmit(search)
    }

    private func fieldLabel(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.caption.weight(.medium)).foregroundStyle(.secondary).accessibilityHidden(true)
    }

    private var privacyNotice: AttributedString {
        let disclosure = LocalizedStringResource("在线搜索歌词时，仅向 LRCLIB 发送你填写的歌名和歌手。")
        var notice = AttributedString(disclosure.inLocale(locale))
        if let source = notice.range(of: "LRCLIB") { notice[source].link = OnlineLyrics.source }
        return notice
    }

    @ViewBuilder private var searchFeedback: some View {
        if let error {
            Text(error.inLocale(locale))
                .font(.callout)
                .foregroundStyle(scheme == .dark ? Color.orange : Color(red: 0.48, green: 0.30, blue: 0.10))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        if searchTask != nil {
            ProgressView().controlSize(.small).frame(height: 24)
        } else if let results {
            if results.matches.isEmpty {
                Text(results.instrumental ? "歌词来源将此录音标记为纯音乐。" : "没有找到歌词。可以修改歌名或歌手再试。")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(results.matches) { result in
                            resultRow(result)
                            if result.id != results.matches.last?.id { Divider() }
                        }
                    }
                }
            }
        } else if error == nil {
            Text("请选择与本地录音相符的版本。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func resultRow(_ result: OnlineLyric) -> some View {
        let hasTiming = result.file?.suffix == "lrc"
        let needsAlignment = hasTiming && result.usesDifferentTiming(duration: song.duration, localTitle: song.title)
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(result.trackName).font(.callout.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(1)
                let details = [result.artistName, result.albumName ?? "",
                               result.duration.flatMap { $0.isFinite && (0...86_400).contains($0) ? clockLabel($0) : nil } ?? ""]
                    .filter { !$0.isEmpty }
                Text(details.joined(separator: " · ")).lineLimit(1)
                HStack(spacing: 8) {
                    Text(result.recordingUnverified ? "录音版本未确认" : needsAlignment ? "需重新对齐" : hasTiming ? "含时间码" : "无时间码")
                    if let length = result.duration {
                        let difference = abs(length - song.duration)
                        if difference.isFinite, (5...86_400).contains(difference) {
                            Text("与本机相差 \(Int(difference.rounded())) 秒").foregroundStyle(accent)
                        }
                    }
                }
                .lineLimit(1)
            }
            .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button(needsAlignment ? "下载纯文本" : "下载并使用") {
                do {
                    try save(result)
                    dismiss()
                } catch {
                    self.error = error.presentationText
                }
            }
            .buttonStyle(PracticeButtonStyle(compact: true))
            .accessibilityIdentifier("online-lyric-use-\(result.id)")
        }
        .frame(height: 59)
    }

    private func search() {
        guard !loadingTags, searchTask == nil, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let title = title
        let artist = artist
        error = nil
        results = nil
        searchTask = Task {
            defer { searchTask = nil }
            do {
                let matches = try await OnlineLyrics.search(title: title, artist: artist, duration: song.duration, localTitle: song.title)
                if !Task.isCancelled { results = matches }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? OnlineLyricsError ?? .unavailable).presentationText
            }
        }
    }
}
