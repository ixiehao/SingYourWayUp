import AppKit
import SingYourWayUpCore
import SwiftUI

struct WelcomeView<ImportControl: View>: View {
    let surface: Color
    let accent: Color
    let dropTarget: Bool
    let notice: LocalizedStringResource?
    @ViewBuilder let importControl: () -> ImportControl

    private let panel = RoundedRectangle(cornerRadius: 20)

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 690
            let inset: CGFloat = wide ? 32 : 24
            let artworkWidth = min(320, (geometry.size.width - 2 * inset) * 0.40)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Group {
                        if wide {
                            introduction(wide: true)
                                .padding(.trailing, artworkWidth)
                                .overlay(alignment: .trailing) {
                                    WelcomeArtwork(iconSize: 132).frame(width: artworkWidth)
                                }
                        } else {
                            VStack(spacing: 0) {
                                WelcomeArtwork(iconSize: 102).frame(height: 162)
                                introduction(wide: false)
                            }
                        }
                    }
                    .background(surface)
                    .clipShape(panel)
                    .overlay {
                        panel.strokeBorder(dropTarget ? accent : Color.primary.opacity(0.12),
                                           lineWidth: dropTarget ? 2 : 1)
                            .allowsHitTesting(false)
                    }

                    fileFormats

                    Text("本软件不提供音乐下载。请使用电脑中已有且有权使用的歌曲和歌词，仅用于个人学习练唱。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                }
                .frame(maxWidth: 820)
                .frame(maxWidth: .infinity, minHeight: max(0, geometry.size.height - 2 * inset))
                .padding(inset)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var fileFormats: some View {
        VStack(alignment: .leading, spacing: 7) {
            formatRow("歌曲格式", formats: AudioImport.extensions.map { $0.uppercased() })
            let lyrics = LyricImport.extensions.filter { $0 != "md" && $0 != "markdown" }
            formatRow("歌词格式", formats: lyrics.map { $0.uppercased() } + ["Markdown"])
            Text("已有歌词可与歌曲同目录保存，文件名保持一致，例如 Song.mp3 和 Song.lrc。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
        .padding(.horizontal, 6)
    }

    private func formatRow(_ title: LocalizedStringKey, formats: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .frame(minWidth: 76, alignment: .leading)
            Text(verbatim: formats.joined(separator: " · "))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func introduction(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("从喜欢的那句唱起。")
                .font(.system(size: wide ? 36 : 31, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text("听一句，唱一句。")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 9) {
                importControl()
                Text("只添加歌曲也可以。软件会查找同名歌词，你也可以在线搜索。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Text("也可以从 Finder 拖入歌曲或歌词。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 7)

            if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(wide ? 34 : 26)
        .frame(maxWidth: .infinity, minHeight: wide ? 320 : nil, alignment: .leading)
    }
}

private struct WelcomeArtwork: View {
    let iconSize: CGFloat

    var body: some View {
        Color(red: 0.14, green: 0.09, blue: 0.29)
            .overlay {
                LinearGradient(colors: [Color(red: 0.27, green: 0.16, blue: 0.50), .clear],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
            }
            .overlay { waveform }
            .overlay {
                if let url = Bundle.main.url(forResource: "SingYourWayUp", withExtension: "icns"),
                   let icon = NSImage(contentsOf: url) {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: iconSize, height: iconSize)
                        .shadow(color: .black.opacity(0.32), radius: 18, y: 9)
                }
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    private var waveform: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) * 0.47
            for scale in [0.76, 0.95, 1.14, 1.33] {
                let ring = radius * scale
                let bounds = CGRect(x: center.x - ring, y: center.y - ring, width: ring * 2, height: ring * 2)
                context.stroke(Path(ellipseIn: bounds), with: .color(.white.opacity(0.11)), lineWidth: 1)
            }

            var bars = Path()
            for index in 0..<43 {
                let fraction = CGFloat(index) / 42
                let x = size.width * fraction
                let pulse = abs(sin(fraction * 27)) * (0.45 + 0.55 * abs(cos(fraction * 9)))
                let height = 3 + min(size.height * 0.22, 54) * pulse
                bars.move(to: CGPoint(x: x, y: center.y - height / 2))
                bars.addLine(to: CGPoint(x: x, y: center.y + height / 2))
            }
            let mint = Color(red: 0.35, green: 0.96, blue: 0.78)
            context.stroke(bars, with: .color(mint.opacity(0.35)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
    }
}
