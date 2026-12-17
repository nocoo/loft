import LoftCore
import SwiftUI

struct LoftGroupIconView: View {
    let descriptor: LogoDescriptor
    var size: CGFloat = 26

    var body: some View {
        switch descriptor {
        case .customFile, .projectAsset, .appBundle:
            Image(nsImage: LogoImageCache.shared.image(for: descriptor))
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
        case let .runtimeBadge(kind):
            let style = badgeStyle(for: kind)
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(style.tint.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                            .strokeBorder(style.tint.opacity(0.32), lineWidth: 0.75)
                    )
                Image(systemName: style.symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(style.tint)
            }
            .frame(width: size, height: size)
        }
    }

    private func badgeStyle(for kind: RuntimeKind) -> (symbol: String, tint: Color) {
        switch kind {
        case .bun: return ("shippingbox.fill", LoftTheme.amber)
        case .node: return ("cube.fill", LoftTheme.mint)
        case .vite, .nextjs: return ("bolt.fill", LoftTheme.cobalt)
        case .cloudflare: return ("cloud.fill", LoftTheme.amber)
        case .python: return ("terminal.fill", LoftTheme.cobalt)
        case .go: return ("chevron.left.forwardslash.chevron.right", LoftTheme.cyan)
        case .rust: return ("gearshape.2.fill", LoftTheme.coral)
        case .caddy: return ("network", LoftTheme.mint)
        case .generic: return ("circle.hexagongrid.fill", LoftTheme.indigo)
        }
    }
}
