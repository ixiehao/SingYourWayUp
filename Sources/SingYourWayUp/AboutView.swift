import AppKit
import SwiftUI

struct AboutView: View {
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @State private var showLicenses = false
    @State private var copied = false

    var body: some View {
        VStack(spacing: 11) {
            if let url = Bundle.main.url(forResource: "SingYourWayUp", withExtension: "icns"),
               let icon = NSImage(contentsOf: url) {
                Image(nsImage: icon).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
            }
            Text(AppBrand.name(in: locale)).font(.system(.title, weight: .semibold))
            Text("一句一句练好歌。")
                .font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
            HStack(spacing: 7) {
                Text(ApplicationVersion.display).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Button(copied ? "已复制" : "复制版本") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString("\(AppBrand.name(in: locale)) \(ApplicationVersion.display)", forType: .string)
                }.buttonStyle(.borderless)
            }
            Text("免费开源的逐句练唱工具。")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button("许可与致谢…") { showLicenses = true }
                .buttonStyle(PracticeButtonStyle())
            HStack(spacing: 4) {
                Text("开发者").foregroundStyle(.secondary)
                PhraseTextLink(title: "ixiehao", compact: true) { openURL(URL(string: "https://github.com/ixiehao")!) }
                    .accessibilityAddTraits(.isLink)
            }.font(.caption)
        }
        .padding(24)
        .frame(width: 410)
        .onChange(of: locale) { copied = false }
        .sheet(isPresented: $showLicenses) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("许可与致谢").font(.headline)
                    Spacer()
                    Button("完成") { showLicenses = false }
                        .buttonStyle(PracticeButtonStyle()).keyboardShortcut(.defaultAction)
                }
                if let license = Bundle.main.url(forResource: "JMdict-LICENSE", withExtension: "html", subdirectory: "Licenses"),
                   let documentation = Bundle.main.url(forResource: "JMdict-DOCUMENTATION", withExtension: "html", subdirectory: "Licenses") {
                    HStack {
                        Button("JMdict 许可") { NSWorkspace.shared.open(license) }
                        Button("JMdict 文档") { NSWorkspace.shared.open(documentation) }
                    }.buttonStyle(PracticeButtonStyle())
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(licenses, id: \.path) { file in
                            if let text = try? String(contentsOf: file, encoding: .utf8) {
                                Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(18).frame(width: 580, height: 420)
            .environment(\.locale, locale)
        }
    }

    private var licenses: [URL] {
        let bundle = Bundle.main
        let bundled = [
            bundle.url(forResource: "NOTICE", withExtension: nil),
            bundle.url(forResource: "LICENSE", withExtension: nil),
            bundle.url(forResource: "LICENSE", withExtension: nil, subdirectory: "Tabler")
        ].compactMap { $0 }
        return bundled + (bundle.urls(forResourcesWithExtension: "txt", subdirectory: "Licenses") ?? []).sorted { $0.path < $1.path }
    }
}

struct PrivacyView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("隐私与权限").font(.title2.weight(.semibold))
            Text("本软件不提供音乐下载。请使用电脑中已有且有权使用的歌曲和歌词，仅用于个人学习练唱。")
            Text("歌曲、歌词和练唱记录保存在这台 Mac 上。安装组件或查询可用更新时会联网。")
            Text("重校时可复用本机识别缓存。缓存保存识别词和时间，上限为 128 MiB。")
            Text("在线搜索歌词时，仅向 LRCLIB 发送你填写的歌名和歌手。")
            Text("开启音准反馈时才会请求麦克风权限。麦克风音频用于本机音高分析。")
        }
        .padding(24)
        .frame(width: 420, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
