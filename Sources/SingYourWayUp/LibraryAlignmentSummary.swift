import SwiftUI

struct LibraryAlignmentSummary: View {
    let result: LibraryAlignmentReport
    let reviewCount: Int
    let supplementCount: Int
    let accent: Color
    let review: () -> Void
    let supplement: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            HStack(spacing: 8) {
                metric("已保存", value: result.saved)
                metric("已保留", value: result.reused)
                metric("待复核句数", value: result.reviewLines, color: result.reviewLines > 0 ? warningColor : .primary)
                metric("失败", value: result.failed, color: result.failed > 0 ? accent : .primary)
            }
            if !result.details.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(result.details.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { Divider() }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title).font(.callout.weight(.medium))
                                explanation(entry.outcome).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .frame(height: min(CGFloat(result.details.count) * 58, 232))
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            }
            Divider()
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("完成", action: dismiss)
                    .buttonStyle(PracticeButtonStyle())
                    .keyboardShortcut(.defaultAction)
                Button("复核 \(reviewCount) 首", action: review)
                    .buttonStyle(PracticeButtonStyle(highlight: reviewIsPrimary ? accent : nil, prominent: reviewIsPrimary))
                    .disabled(reviewCount == 0)
                    .accessibilityIdentifier("review-calibration")
                Button(action: supplement) {
                    Label {
                        Text("补测 \(supplementCount) 首")
                    } icon: {
                        Tabler(name: "wand", size: 15)
                    }
                }
                .buttonStyle(PracticeButtonStyle(highlight: accent, prominent: true))
                .disabled(supplementCount == 0)
                .accessibilityIdentifier("supplement-calibration")
            }
        }
        .padding(22)
        .frame(width: 510)
    }

    @Environment(\.colorScheme) private var colorScheme

    private var reviewIsPrimary: Bool { reviewCount > 0 && supplementCount == 0 }
    private var warningColor: Color { colorScheme == .dark ? Color(red: 0.91, green: 0.76, blue: 0.49) : Color(red: 0.48, green: 0.30, blue: 0.10) }

    private var title: LocalizedStringKey {
        switch result.scope {
        case .batch: result.stopped ? "批量校准已停止" : "批量校准完成"
        case .review: result.stopped ? "复核已停止" : "复核完成"
        case .supplement: result.stopped ? "补测已停止" : "补测完成"
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Tabler(name: result.stopped ? "player-pause" : "check", size: 21)
                .foregroundStyle(accent)
                .frame(width: 40, height: 40)
                .background(accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title2.weight(.semibold))
                HStack(spacing: 8) {
                    Text("已处理 \(result.finished) / \(result.total) 首").monospacedDigit()
                    if result.skipped > result.reused {
                        Text("另跳过 \(result.skipped - result.reused) 首")
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func metric(_ title: LocalizedStringKey, value: Int, color: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(value.formatted())
                .font(.system(size: 23, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 9)
        .padding(.horizontal, 11)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .combine)
    }

    private func explanation(_ outcome: LibraryAlignmentReport.Detail.Outcome) -> Text {
        switch outcome {
        case .noLyrics: Text("缺少可练唱的歌词")
        case .noAudio: Text("音频已移动或无法读取。请重新关联音频。")
        case .manual: Text("全部句界已手动校准")
        case .changed: Text("校准期间曲目有改动，可再次校准")
        case .sidecarChanged: Text("同名 LRC 已在外部修改，请先重新导入歌词")
        case .failed(let detail):
            Text(detail)
        case .libraryOnly: Text("已保存到曲库，无法写入同名 LRC")
        case .mixedFallback: Text("人声分离未完成，已保存混音校准结果")
        case .unconfirmedLyrics: Text("录音中未确认到歌词，已沿用原词时间。请核对音频与歌词版本")
        }
    }
}
