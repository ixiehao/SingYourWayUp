import SwiftUI

struct LyricTextSizes: RawRepresentable, Equatable {
    enum Layer: CaseIterable, Hashable {
        case lyrics, ruby, romanization, translation

        var title: LocalizedStringKey {
            switch self {
            case .lyrics: return "歌词"
            case .ruby: return "假名注音"
            case .romanization: return "罗马字"
            case .translation: return "译文"
            }
        }

        var pointSize: CGFloat {
            switch self {
            case .lyrics: return 17
            case .ruby: return 10
            case .romanization: return 13
            case .translation: return 12
            }
        }
    }

    static let range = 80...180
    static let step = 10
    private var scales: [Layer: Int] = [:]

    init() {}

    init?(rawValue: String) {
        let fields = rawValue.split(separator: ",", omittingEmptySubsequences: false)
        let values = fields.compactMap { Int($0) }
        guard values.count == Layer.allCases.count, values.count == fields.count,
              values.allSatisfy({ Self.range.contains($0) && $0.isMultiple(of: Self.step) }) else { return nil }
        for (layer, value) in zip(Layer.allCases, values) { self[layer] = value }
    }

    var rawValue: String { Layer.allCases.map { String(self[$0]) }.joined(separator: ",") }

    subscript(layer: Layer) -> Int {
        get { scales[layer] ?? 100 }
        set {
            let clamped = min(max(newValue, Self.range.lowerBound), Self.range.upperBound)
            scales[layer] = clamped == 100 ? nil : clamped
        }
    }

    var commonScale: Int? {
        let scale = self[.lyrics]
        return Layer.allCases.allSatisfy { self[$0] == scale } ? scale : nil
    }

    func points(for layer: Layer, base: CGFloat? = nil) -> CGFloat {
        (base ?? layer.pointSize) * CGFloat(self[layer]) / 100
    }

    func canAdjust(by increment: Int) -> Bool {
        Layer.allCases.contains { Self.range.contains(self[$0] + increment) }
    }

    mutating func adjust(by increment: Int) {
        for layer in Layer.allCases { self[layer] += increment }
    }
}

/// One 124×34 segmented group (34 | 56 | 34) instead of three separately
/// outlined buttons: same radius, same type size, same border around the whole
/// control, so the size stepper reads as a single tool in the card header.
struct LyricSizeControls: View {
    @Binding var sizes: LyricTextSizes
    var compact = false
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsDetails = false
    @State private var hoveredMiddle = false

    var body: some View {
        HStack(spacing: 0) {
            LyricSizeSegment(title: "缩小歌词字号", icon: "text-decrease",
                             increment: -LyricTextSizes.step, width: 33, sizes: $sizes)
            segmentRule
            Button { showsDetails.toggle() } label: {
                Group {
                    if let scale = sizes.commonScale {
                        Text(Double(scale) / 100, format: .percent)
                            .monospacedDigit()
                    } else if compact {
                        Tabler(name: "adjustments-horizontal", size: PhraseControl.icon)
                            .foregroundStyle(iconInk)
                    } else {
                        Text("自定字号")
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.primary.opacity(scheme == .dark ? 0.92 : 0.88))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 56, height: PhraseControl.height - 2)
                .background(.primary.opacity(hoveredMiddle ? (scheme == .dark ? 0.05 : 0.03) : 0))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hoveredMiddle = $0 }
            .help("分别调整歌词字号")
            .accessibilityLabel("分别调整歌词字号")
            .accessibilityValue(sizes.commonScale.map { Text(Double($0) / 100, format: .percent) } ?? Text("自定字号"))
            .accessibilityIdentifier("lyric-size-details")
            .popover(isPresented: $showsDetails, arrowEdge: .bottom) { details.environment(\.locale, locale) }
            segmentRule
            LyricSizeSegment(title: "放大歌词字号", icon: "text-increase",
                             increment: LyricTextSizes.step, width: 33, sizes: $sizes)
        }
        .frame(width: 124, height: PhraseControl.height)
        .background(.primary.opacity(scheme == .dark ? 0.08 : 0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(.primary.opacity(scheme == .dark ? 0.10 : 0.06), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .fixedSize()
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: sizes)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("歌词字号")
    }

    private var segmentRule: some View {
        Rectangle()
            .fill(.primary.opacity(scheme == .dark ? 0.10 : 0.07))
            .frame(width: 1, height: 20)
            .accessibilityHidden(true)
    }

    private var iconInk: Color {
        .primary.opacity(scheme == .dark ? 0.82 : 0.76)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("歌词字号").font(.headline)
            ForEach(LyricTextSizes.Layer.allCases, id: \.self) { layer in
                Stepper(value: Binding(get: { sizes[layer] }, set: { sizes[layer] = $0 }),
                        in: LyricTextSizes.range, step: LyricTextSizes.step) {
                    HStack {
                        Text(layer.title)
                        Spacer()
                        Text(Double(sizes[layer]) / 100, format: .percent)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel(layer.title)
                .accessibilityValue(Text(Double(sizes[layer]) / 100, format: .percent))
                .accessibilityIdentifier("lyric-size-\(layer)")
            }
            Divider()
            Button("恢复默认字号") { sizes = LyricTextSizes() }
                .buttonStyle(PracticeButtonStyle())
                .disabled(sizes == LyricTextSizes())
        }
        .padding(16)
        .frame(width: 278)
    }
}

private struct LyricSizeSegment: View {
    let title: LocalizedStringKey
    let icon: String
    let increment: Int
    let width: CGFloat
    @Binding var sizes: LyricTextSizes
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    var body: some View {
        let enabled = sizes.canAdjust(by: increment)
        let ink = enabled
            ? Color.primary.opacity(scheme == .dark ? 0.82 : 0.76)
            : Color.primary.opacity(scheme == .dark ? 0.28 : 0.26)
        Button { sizes.adjust(by: increment) } label: {
            Tabler(name: icon, size: PhraseControl.icon)
                .foregroundStyle(ink)
                .frame(width: width, height: PhraseControl.height - 2)
                .background(.primary.opacity(hovered && enabled ? (scheme == .dark ? 0.05 : 0.03) : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(title)
        .accessibilityLabel(title)
        .disabled(!enabled)
    }
}
