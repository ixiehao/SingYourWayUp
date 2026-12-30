import AppKit
import SingYourWayUpCore
import SwiftUI

@main
struct SingYourWayUpApp: App {
    @NSApplicationDelegateAdaptor(PracticeWindowDelegate.self) private var windowDelegate
    @State private var model = PracticeModel()
    @AppStorage("interfaceLanguage") private var interfaceLanguage = "system"
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    private var locale: Locale { Locale(identifier: InterfaceLanguage.identifier(for: interfaceLanguage)) }
    private var appName: String { AppBrand.name(in: locale) }
    private var aboutTitle: String { menuTitle("关于 \(appName)") }
    private var privacyTitle: String { menuTitle("隐私与权限") }

    private func menuTitle(_ title: LocalizedStringResource) -> String { title.inLocale(locale) }

    var body: some Scene {
        Window(appName, id: "practice") {
            PracticeView(model: model)
                .ignoresSafeArea(.container, edges: .top)
                .environment(\.locale, locale)
                .navigationTitle(appName)
                // 880 keeps both the lyric card and the 300 pt practice console
                // usable; below that the lyric column collapsed to ~167 pt and
                // every toolbar row wrapped into a vertical stack.
                .frame(minWidth: 880, minHeight: 590)
                .background(PracticeWindowRegistration(delegate: windowDelegate).frame(width: 0, height: 0))
                .onAppear {
                    let opener = openWindow
                    windowDelegate.openPracticeWindow = { opener(id: "practice") }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.save() }
                .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name.AVAudioEngineConfigurationChange)) { event in
                    if model.audio.owns(event.object) { model.pause() }
                    if model.feedback.enabled { model.feedback.stop(status: "音频设备已变化。请确认输入后重新开启麦克风。") }
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1060, height: 760)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(aboutTitle) { openWindow(id: "about") }
            }
            CommandGroup(replacing: .newItem) {
                Button(menuTitle("添加歌曲…")) { model.chooseFiles() }.keyboardShortcut("o")
                    .disabled(model.batchProgress != nil || model.libraryAlignmentProgress != nil)
                Button(menuTitle("打开歌词…")) { model.chooseFiles(lyricsOnly: true) }.keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(model.libraryAlignmentProgress != nil)
                if model.missingAudio { Button(menuTitle("重新关联音频…")) { model.chooseFiles(relink: true) } }
            }
            CommandGroup(after: .help) {
                if ApplicationUpdates.hasOfficialSource {
                    Button(menuTitle("检查更新…")) {
                        openSettings()
                        model.checkUpdates()
                    }.disabled(model.checkingForUpdate)
                }
                Button(menuTitle("检查依赖…")) { model.showModels = true }
                Button(privacyTitle) { openWindow(id: "privacy") }
            }
            CommandMenu(menuTitle("语言")) {
                ForEach(InterfaceLanguage.options, id: \.id) { option in
                    Toggle(option.title.inLocale(locale), isOn: Binding(
                        get: { interfaceLanguage == option.id },
                        set: { if $0 { interfaceLanguage = option.id } }
                    ))
                    .id(locale.identifier + option.id)
                }
            }
            CommandMenu(menuTitle("练唱")) {
                Button(menuTitle("试唱示范")) {
                    openWindow(id: "practice")
                    model.openDemo(title: menuTitle("跟唱示范"))
                }
                .disabled(!model.canOpenDemo)
                Divider()
                Button(menuTitle(model.isPlaying ? "暂停" : "播放")) { model.togglePlayback() }
                    .keyboardShortcut(.space, modifiers: []).disabled(!model.playable)
                Button(menuTitle("下句")) {
                    guard model.viewMode == .practice, model.batchProgress == nil else { return }
                    if let phrase = model.selected ?? model.firstPlayablePhrase,
                       let next = model.nextPlayablePhrase(after: phrase.id) {
                        model.playPhrase(next)
                    }
                }
                .disabled(!model.playable || model.song == nil)
                if model.tracksPass {
                    Button(menuTitle("过关")) { model.markPhrasePassed() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!model.playable || model.phrases.isEmpty || model.viewMode != .practice)
                }
                Button(menuTitle("上一句")) { model.step(-1) }.keyboardShortcut(.upArrow, modifiers: .command)
                Button(menuTitle("下一句")) { model.step(1) }.keyboardShortcut(.downArrow, modifiers: .command)
                Toggle(menuTitle("循环当前句"), isOn: Binding(get: { model.settings.loop }, set: { value in
                    model.updateSettings({ $0.loop = value }, reschedule: true)
                }))
                .keyboardShortcut("l").disabled(model.song == nil)
                Button(menuTitle("编辑当前歌词…")) {
                    if let id = model.lyricInView ?? model.selected?.id { model.editPhrase(id) }
                }.keyboardShortcut("e").disabled(model.phrases.isEmpty)
                Button(menuTitle("校准当前句")) {
                    guard model.firstPlayablePhrase != nil else { return }
                    if let id = model.selected?.id ?? model.firstPlayablePhrase?.id { model.select(id, play: false) }
                    model.setViewMode(.calibrate)
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!model.playable || model.phrases.isEmpty || model.alignmentProgress != nil)
                Button(menuTitle("完成校准")) { model.setViewMode(.practice) }
                    .disabled(model.viewMode != .calibrate)
                Button(menuTitle("自动校准")) { model.startAlignment() }
                    .disabled(!model.playable || model.phrases.isEmpty || model.alignmentProgress != nil || model.libraryAlignmentProgress != nil)
                Button(menuTitle("全部歌曲自动校准")) { model.startLibraryAlignment() }
                    .disabled(!model.canStartLibraryAlignment)
                Button(menuTitle("重新校准全部歌曲")) { model.startLibraryAlignment(keepSaved: false) }
                    .disabled(!model.canStartLibraryAlignment)
                Button(menuTitle("预览自动校准…")) { model.startAlignment(applyWhenReady: false) }
                    .disabled(!model.playable || !model.phrases.contains { $0.span != nil } || model.alignmentProgress != nil || model.libraryAlignmentProgress != nil)
                Button(menuTitle("用独立人声辅助校准…")) { model.chooseVocalReference() }
                    .disabled(!model.playable || model.phrases.isEmpty || model.alignmentProgress != nil)
                if model.song?.vocalReferenceURL != nil {
                    Button(menuTitle("移除人声参考")) { model.clearVocalReference() }
                }
                Button(menuTitle("校准语言…")) { model.showCalibrationLanguage = true }
                    .disabled(!model.playable || model.phrases.isEmpty || model.alignmentProgress != nil)
                Button(menuTitle("对齐第一句…")) {
                    if let first = model.phrases.first { model.editPhrase(first.id, editText: false) }
                }.disabled(!model.playable || model.phrases.isEmpty)
                Button(menuTitle(model.canUndoMerge ? "撤销合并" : "撤销歌词与句界修改")) { model.undoEdit() }
                    .keyboardShortcut("z", modifiers: [.command, .option])
                    .disabled(!model.canUndoEdit)
            }
        }
        Settings {
            ApplicationSettings(model: model, interfaceLanguage: $interfaceLanguage)
                .environment(\.locale, locale)
        }
        Window(aboutTitle, id: "about") {
            AboutView().environment(\.locale, locale).navigationTitle(aboutTitle)
        }
        .windowResizability(.contentSize)
        Window(privacyTitle, id: "privacy") {
            PrivacyView().environment(\.locale, locale).navigationTitle(privacyTitle)
        }
        .windowResizability(.contentSize)
    }
}

extension SongLanguage {
    var title: LocalizedStringResource {
        switch self {
        case .auto: return "自动"
        case .zh: return "中文"
        case .ja: return "日本語"
        case .en: return "English"
        case .ko: return "한국어"
        case .mixed: return "混唱"
        }
    }
}

extension Phrase {
    var needsBoundaryReview: Bool {
        span == nil || source == .estimated || source == .uncertain || issue != nil
    }

    var badge: String? {
        if let issue { return issue }
        switch source {
        case .estimated: return "句尾估算"
        case .manual: return "已校准"
        case .uncertain: return "待校准"
        default: return nil
        }
    }
}

func clockLabel(_ time: Double, precise: Bool = false) -> String {
    let centis = Int((max(0, time) * 100).rounded(precise ? .toNearestOrAwayFromZero : .down))
    if precise { return String(format: "%d:%02d.%02d", centis / 6000, centis / 100 % 60, centis % 100) }
    return String(format: "%d:%02d", centis / 6000, centis / 100 % 60)
}

struct Tabler: View {
    let name: String
    var size: CGFloat = 18

    var body: some View {
        Group {
            if let svg = Self.resourceURL(name),
               let image = NSImage(contentsOf: svg) {
                Image(nsImage: image).renderingMode(.template).resizable().scaledToFit()
            } else {
                Rectangle().fill(.clear)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// Icon lookup, shared with the AppKit pop-up buttons so the menu chevrons
    /// resolve the same way. `SINGYOURWAYUP_TABLER_DIR` is a test-only override:
    /// the offscreen UI probe runs inside the test bundle, whose `Bundle.main`
    /// has no resources, and drawing the real icons keeps the snapshot honest.
    static func resourceURL(_ name: String) -> URL? {
        if let directory = ApplicationIdentity.environment["SINGYOURWAYUP_TABLER_DIR"] {
            let url = URL(fileURLWithPath: directory, isDirectory: true).appending(path: "\(name).svg")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "Tabler")
    }
}
