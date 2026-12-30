import SingYourWayUpCore
import SwiftUI

struct RubyLyric: View {
    let text: String
    let emphasized: Bool
    let pointSize: CGFloat
    let readingSize: CGFloat
    /// Ruby sits one ink tier below the lyric (ink3 ~ .46); the main line keeps
    /// primary ink so the reading never competes with the words being sung.
    private let readingInk = Color.primary.opacity(0.46)

    var body: some View {
        let parts = JapaneseReading.parts(text)
        Group {
            if parts.contains(where: { $0.reading != nil }) {
                LyricWrap(verticalSpacing: 0) {
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        VStack(spacing: 0) {
                            Text(part.reading ?? " ")
                                .font(.system(size: readingSize))
                                .foregroundStyle(readingInk)
                                .lineSpacing(0)
                            Text(part.text)
                                .font(.system(size: pointSize, weight: emphasized ? .semibold : .regular))
                                .foregroundStyle(.primary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(parts.map(\.text).joined())
            } else {
                Text(parts.map(\.text).joined())
                    .font(.system(size: pointSize, weight: emphasized ? .semibold : .regular))
                    .foregroundStyle(.primary)
            }
        }
    }
}

struct LyricWrap: Layout {
    var horizontalSpacing: CGFloat = 0
    var verticalSpacing: CGFloat = 3

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        positions(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = positions(width: bounds.width, subviews: subviews)
        for (view, placement) in zip(subviews, result.placements) {
            view.place(at: CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y),
                       anchor: .topLeading, proposal: placement.proposal)
        }
    }

    private struct Placement {
        let origin: CGPoint
        let proposal: ProposedViewSize
    }

    private func positions(width: CGFloat, subviews: Subviews) -> (size: CGSize, placements: [Placement]) {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        var placements: [Placement] = []
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let proposal = ideal.width > width ? ProposedViewSize(width: width, height: nil) : .unspecified
            let size = proposal.width == nil ? ideal : subview.sizeThatFits(proposal)
            let spacing = x > 0 ? horizontalSpacing : 0
            if x > 0 && x + spacing + size.width > width {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            } else {
                x += spacing
            }
            placements.append(Placement(origin: CGPoint(x: x, y: y), proposal: proposal))
            rowHeight = max(rowHeight, size.height)
            x += size.width
            widest = max(widest, x)
        }
        return (CGSize(width: widest, height: y + rowHeight), placements)
    }
}
