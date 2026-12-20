import AppKit
import LoftCore
import SwiftUI

struct LoftFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var lineWidth: CGFloat = 0
        var lineHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var widest: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            let spacing = lineWidth > 0 ? horizontalSpacing : 0
            if lineWidth > 0 && lineWidth + spacing + size.width > maxWidth {
                totalHeight += lineHeight + verticalSpacing
                widest = max(widest, lineWidth)
                lineWidth = size.width
                lineHeight = size.height
            } else {
                lineWidth += spacing + size.width
                lineHeight = max(lineHeight, size.height)
            }
        }
        totalHeight += lineHeight
        widest = max(widest, lineWidth)
        return CGSize(width: maxWidth.isFinite ? min(widest, maxWidth) : widest, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var cursorX = bounds.minX
        var cursorY = bounds.minY
        var lineHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if cursorX > bounds.minX && cursorX + size.width > bounds.maxX {
                cursorX = bounds.minX
                cursorY += lineHeight + verticalSpacing
                lineHeight = 0
            }
            view.place(
                at: CGPoint(x: cursorX, y: cursorY),
                proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            )
            cursorX += size.width + horizontalSpacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

struct PreviewIconView: View {
    let imageData: Data?
    let fallback: LogoDescriptor
    var size: CGFloat = 42

    var body: some View {
        let radius = size * 0.25
        if let imageData, let nsImage = NSImage(data: imageData) {
            Image(nsImage: nsImage)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(.rect(cornerRadius: radius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(LoftPalette.edge, lineWidth: 0.6)
                }
        } else {
            GroupIconView(descriptor: fallback, size: size)
        }
    }
}
