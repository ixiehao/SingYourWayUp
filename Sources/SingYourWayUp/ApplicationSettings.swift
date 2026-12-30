import SwiftUI

struct ApplicationSettings: View {
    let model: PracticeModel
    @Binding var interfaceLanguage: String
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var scheme
    @AppStorage("followLyricsDuringPlayback") private var followsPlayback = true
    @AppStorage("showLyricRomanization") private var showsRomanization = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                general
                practice
                DependencyPanel(model: model, title: "本机组件")
                updates
            }
            .padding(22)
        }
        .frame(width: 540, height: 640)
        .background(SettingsPalette.backdrop(scheme))
        .tint(SettingsPalette.accent(scheme))
        .buttonStyle(PracticeButtonStyle())
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("通用").font(.headline).accessibilityAddTraits(.isHeader)
            SettingsCard {
                settingsRow {
                    Text("界面语言")
                    Spacer(minLength: 12)
                    PhraseChoice(title: "界面语言", selection: $interfaceLanguage,
                                 options: InterfaceLanguage.options.map(\.id), width: PhraseControl.settingWidth) { id in
                        (InterfaceLanguage.options.first(where: { $0.id == id })?.title ?? "跟随系统").inLocale(locale)
                    }
                }
                rowDivider
                settingsRow {
                    Text("全曲播放时跟随歌词").accessibilityHidden(true)
                    Spacer(minLength: 12)
                    Toggle("全曲播放时跟随歌词", isOn: $followsPlayback)
                        .labelsHidden().toggleStyle(.switch)
                }
                rowDivider
                settingsRow {
                    Text("显示罗马字发音").accessibilityHidden(true)
                    Spacer(minLength: 12)
                    Toggle("显示罗马字发音", isOn: $showsRomanization)
                        .labelsHidden().toggleStyle(.switch)
                }
            }
        }
    }

    /// Opt-in practice features. "学习过关" stays off by default; enabling it
    /// brings back the per-line 在练/已过关 marks, the Pass button, the
    /// 未过关 filter and ⌘↩ — existing marks are kept while it is off.
    private var practice: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("练唱").font(.headline).accessibilityAddTraits(.isHeader)
            SettingsCard {
                settingsRow {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("学习过关").accessibilityHidden(true)
                        Text("在歌词行逐句标记在练、已过关，显示过关按钮与进度")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Toggle("学习过关", isOn: Binding(get: { model.tracksPass },
                                                      set: { model.setTracksPass($0) }))
                        .labelsHidden().toggleStyle(.switch)
                        .accessibilityIdentifier("setting-tracks-pass")
                }
            }
        }
    }

    private var updates: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("版本与更新").font(.headline).accessibilityAddTraits(.isHeader)
            SettingsCard {
                settingsRow {
                    Text("当前版本")
                    Text(ApplicationVersion.display).monospacedDigit().foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    if model.checkingForUpdate { ProgressView().controlSize(.small).accessibilityLabel("正在检查更新") }
                    Button("检查更新", action: model.checkUpdates).disabled(model.checkingForUpdate)
                }
                if let updateResult = model.updateResult {
                    rowDivider
                    settingsRow {
                        updateMessage(updateResult)
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        if case .available(_, let page) = updateResult {
                            PhraseTextLink(title: "查看发布页") { openURL(page) }
                                .accessibilityAddTraits(.isLink)
                        }
                    }
                }
            }
        }
    }

    private func updateMessage(_ result: ApplicationUpdates.Result) -> Text {
        switch result {
        case .localPreview: Text("本地预览版，请通过原交付渠道获取更新。")
        case .current: Text("当前已是最新版。")
        case .unpublished: Text("暂未找到公开版本。")
        case .unavailable: Text("无法检查更新，请稍后重试。")
        case .rateLimited: Text("更新服务暂时限流，请稍后重试。")
        case .available(let tag, _): Text("发现新版 \(tag)")
        }
    }

    private func settingsRow<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8, content: content)
            .font(PhraseControl.font)
            .padding(.horizontal, 13)
            .frame(minHeight: 48)
    }
}

private enum SettingsPalette {
    static func backdrop(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.09, green: 0.10, blue: 0.13) : Color(red: 0.963, green: 0.967, blue: 0.975)
    }

    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 1.0, green: 0.44, blue: 0.48) : Color(red: 0.87, green: 0.16, blue: 0.24)
    }
}

private struct SettingsCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background(scheme == .dark ? Color(red: 0.125, green: 0.141, blue: 0.196) : .white,
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)).allowsHitTesting(false) }
    }
}

private var rowDivider: some View { Divider().padding(.horizontal, 13) }

enum InterfaceLanguage {
    static let options: [(title: LocalizedStringResource, id: String)] = [
        ("跟随系统", "system"), (LocalizedStringResource("English"), "en"), (LocalizedStringResource("简体中文"), "zh-Hans"),
        (LocalizedStringResource("日本語"), "ja"), (LocalizedStringResource("한국어"), "ko")
    ]

    static var currentLocale: Locale {
        let preference = UserDefaults.standard.string(forKey: "interfaceLanguage") ?? "system"
        return Locale(identifier: identifier(for: preference))
    }

    static func identifier(for preference: String, preferred: [String] = Locale.preferredLanguages) -> String {
        let supported = options.dropFirst().map(\.id)
        if supported.contains(preference) { return preference }
        for candidate in preferred {
            let language = Locale(identifier: candidate).language.languageCode?.identifier
            if let match = supported.first(where: { Locale(identifier: $0).language.languageCode?.identifier == language }) {
                return match
            }
        }
        return "zh-Hans"
    }
}

enum AppBrand {
    static func name(in locale: Locale) -> String {
        let language = InterfaceLanguage.identifier(for: "system", preferred: [locale.identifier])
        return Bundle.main.url(forResource: language, withExtension: "lproj")
            .flatMap(Bundle.init(url:))?
            .localizedString(forKey: "CFBundleDisplayName", value: "歌王练成记", table: "InfoPlist") ?? "歌王练成记"
    }
}

struct DependencyPanel: View {
    let model: PracticeModel
    var title: LocalizedStringKey = "本机依赖与对齐模型"
    var showsDone = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL

    private var accent: Color { SettingsPalette.accent(scheme) }

    var body: some View {
        let profile = model.storeURL.deletingLastPathComponent()
        let coreReady = Dependencies.ready("JMdict-readings.sqlite", in: profile) && model.whisper.hasHelper
        let vocalReady = VocalModelDownload.installedModel(in: profile) != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    if showsDone {
                        Text("安装后在本机处理歌曲和歌词。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                sourcesMenu
            }
            SettingsCard {
                dependencyCard("基础组件", subtitle: "日语注音词典与对齐程序", icon: "language", ready: coreReady) {
                    Button("下载并安装") { model.downloadDependencies(vocal: false) }
                        .disabled(model.downloadProgress != nil)
                }
                rowDivider
                dependencyCard("语音识别模型", subtitle: "Whisper small-q5_1 · 190 MB", icon: "waveform", ready: model.whisper.hasModel) {
                    Button("下载并安装") { model.downloadModel() }
                        .disabled(model.downloadProgress != nil)
                }
                rowDivider
                dependencyCard("人声分离模型", subtitle: "Spleeter 2stems · 约 39 MB · MIT", icon: "microphone", ready: vocalReady) {
                    Button("下载并安装") { model.downloadDependencies(vocal: true) }
                        .disabled(model.downloadProgress != nil)
                }
            }
            if let progress = model.downloadProgress {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(model.downloadStage).font(.caption).lineLimit(1)
                        Spacer()
                        Button("取消安装") { model.cancelDownload() }
                    }
                    ProgressView(value: progress).tint(accent)
                }
            }
            if let error = model.downloadError {
                VStack(alignment: .leading, spacing: 3) {
                    Text("安装失败").font(.callout.weight(.semibold)).foregroundStyle(accent)
                    Text(error).font(.caption).textSelection(.enabled)
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            if showsDone {
                HStack {
                    Spacer()
                    Button("完成") { model.showModels = false }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .tint(accent)
        .buttonStyle(PracticeButtonStyle())
    }

    private var sourcesMenu: some View {
        PhraseMenu(title: "组件来源", items: [
            .init("对齐程序") { openURL(URL(string: "https://github.com/sjoerdteunisse/whisper.cpp/releases/tag/v1.0.0")!) },
            .init("日语词典") { openURL(URL(string: "https://github.com/ixiehao/Yomigoyomi")!) },
            .init("语音识别模型") { openURL(URL(string: "https://huggingface.co/ggerganov/whisper.cpp")!) },
            .init("人声分离模型") { openURL(VocalModelDownload.source) },
            .init("人声模型许可说明") { openURL(VocalModelDownload.license) }
        ])
    }

    private func dependencyCard<Content: View>(_ name: LocalizedStringKey, subtitle: LocalizedStringKey,
                                                icon: String, ready: Bool, @ViewBuilder action: () -> Content) -> some View {
        HStack(spacing: 12) {
            Tabler(name: icon, size: 17).foregroundStyle(accent)
                .frame(width: 32, height: 32).background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 13, weight: .semibold))
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if ready {
                Label { Text("已安装") } icon: { Tabler(name: "check", size: 14) }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(scheme == .dark ? Color(red: 0.49, green: 0.84, blue: 0.60)
                                                     : Color(red: 0.10, green: 0.40, blue: 0.24))
                    .fixedSize()
            } else {
                action().fixedSize()
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
        .frame(minHeight: 54)
    }

}
