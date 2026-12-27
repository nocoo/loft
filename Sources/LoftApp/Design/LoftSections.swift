import LoftCore
import SwiftUI

struct PageHeader<Actions: View>: View {
    let title: String
    var subtitle: String?
    let actions: Actions

    init(_ title: String, subtitle: String? = nil, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.subtitle = subtitle
        self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(LoftPalette.title)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(LoftPalette.caption.monospacedDigit())
                        .foregroundStyle(LoftPalette.detail)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                actions
            }
        }
        .frame(minHeight: 38)
    }
}

struct PreferenceGroup<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title)
                .font(LoftPalette.heading)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .loftSurface()
        }
    }
}

struct PreferenceRow<Control: View>: View {
    let title: String
    let detail: String?
    let symbol: String?
    let control: Control

    init(_ title: String, detail: String? = nil, symbol: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(LoftPalette.accent)
                    .frame(width: 22)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(LoftPalette.label)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(LoftPalette.caption)
                        .foregroundStyle(LoftPalette.detail)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 10) {
                control
            }
            .frame(alignment: .trailing)
        }
        .frame(minHeight: 46)
        .padding(.vertical, 13)
        .accessibilityElement(children: .contain)
    }
}

struct StatusPill: View {
    let text: String
    var symbol: String?
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(tint.opacity(0.13), in: Capsule())
        .overlay {
            Capsule().strokeBorder(tint.opacity(0.24), lineWidth: 0.6)
        }
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct MicroBadge: View {
    let text: String
    var tint: Color = LoftPalette.detail
    var monospaced = false

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 10, weight: .medium, design: monospaced ? .monospaced : .default))
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(LoftPalette.inset.opacity(0.76), in: Capsule())
            .overlay {
                Capsule().strokeBorder(LoftPalette.edge, lineWidth: 0.5)
            }
    }
}

struct ServiceStatusStyle {
    let label: String
    let tint: Color
    let canStart: Bool
    let canStop: Bool
    let canRestart: Bool
    let canTakeover: Bool
    let needsAttention: Bool

    static func resolve(state: ServiceRuntimeState?, hasSnapshot: Bool) -> ServiceStatusStyle {
        switch state {
        case .runningManaged:
            return make("Running", LoftPalette.success, stop: true, restart: true)
        case .runningExternal:
            return make("External", LoftPalette.sapphire, stop: true, takeover: true)
        case .portConflict:
            return make("Port Conflict", LoftPalette.caution, attention: true)
        case .ambiguous:
            return make("Ambiguous", LoftPalette.caution, attention: true)
        case .stopped:
            return make("Stopped", LoftPalette.muted, start: true, restart: true)
        case .none:
            return make(
                hasSnapshot ? "Stopped" : "Scanning…",
                LoftPalette.muted,
                start: hasSnapshot,
                restart: hasSnapshot
            )
        }
    }

    private static func make(
        _ label: String,
        _ tint: Color,
        start: Bool = false,
        stop: Bool = false,
        restart: Bool = false,
        takeover: Bool = false,
        attention: Bool = false
    ) -> ServiceStatusStyle {
        ServiceStatusStyle(
            label: label,
            tint: tint,
            canStart: start,
            canStop: stop,
            canRestart: restart,
            canTakeover: takeover,
            needsAttention: attention
        )
    }
}

struct GroupIconView: View {
    let descriptor: LogoDescriptor
    var size: CGFloat = 28
    var infoMetadata: HexlyProjectMetadata?

    @State private var showingInfo = false

    var body: some View {
        iconContent
            .overlay(alignment: .bottomTrailing) {
                if let meta = infoMetadata, hasHoverContent(meta) {
                    infoBadge(meta)
                }
            }
    }

    @ViewBuilder
    private var iconContent: some View {
        let radius = size * 0.25
        switch descriptor {
        case .customFile, .projectAsset, .appBundle:
            Image(nsImage: LogoImageCache.shared.image(for: descriptor))
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .clipShape(.rect(cornerRadius: radius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(LoftPalette.edge, lineWidth: 0.6)
                }
        case let .runtimeBadge(kind):
            let style = badgeStyle(for: kind)
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(style.tint.opacity(0.14))
                    .overlay {
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(style.tint.opacity(0.28), lineWidth: 0.7)
                    }
                Image(systemName: style.symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(style.tint)
            }
            .frame(width: size, height: size)
        }
    }

    private func hasHoverContent(_ meta: HexlyProjectMetadata) -> Bool {
        meta.identity.preferredDescription != nil || !(meta.identity.category ?? "").isEmpty
    }

    private func infoBadge(_ meta: HexlyProjectMetadata) -> some View {
        let badgeSide: CGFloat = size >= 36 ? 14 : 12
        return Image(systemName: "info.circle.fill")
            .font(.system(size: badgeSide, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(LoftPalette.accent, LoftPalette.surface)
            .background(Circle().fill(LoftPalette.surface))
            .overlay { Circle().strokeBorder(LoftPalette.edge, lineWidth: 0.5) }
            .offset(x: 3, y: 3)
            .onHover { hovering in
                showingInfo = hovering
            }
            .popover(isPresented: $showingInfo, arrowEdge: .trailing) {
                infoPopoverContent(meta)
            }
    }

    private func infoPopoverContent(_ meta: HexlyProjectMetadata) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(meta.identity.title)
                    .font(.system(size: 12.5, weight: .semibold))
                if let category = meta.identity.category, !category.isEmpty {
                    StatusPill(text: category, tint: LoftPalette.sapphire)
                }
            }
            if let desc = meta.identity.preferredDescription {
                Text(desc)
                    .font(.system(size: 11.5))
                    .foregroundStyle(LoftPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(verbatim: meta.identity.id)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(LoftPalette.muted)
        }
        .padding(12)
        .frame(width: 250, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func badgeStyle(for kind: RuntimeKind) -> (symbol: String, tint: Color) {
        switch kind {
        case .bun: ("shippingbox.fill", LoftPalette.caution)
        case .node: ("cube.fill", LoftPalette.success)
        case .vite, .nextjs: ("bolt.fill", LoftPalette.sapphire)
        case .cloudflare: ("cloud.fill", LoftPalette.caution)
        case .python: ("terminal.fill", LoftPalette.sapphire)
        case .go: ("chevron.left.forwardslash.chevron.right", LoftPalette.accent)
        case .rust: ("gearshape.2.fill", LoftPalette.danger)
        case .caddy: ("network", LoftPalette.accent)
        case .generic: ("square.stack.3d.up.fill", LoftPalette.detail)
        }
    }
}

private struct LoftSurfaceModifier: ViewModifier {
    var radius: CGFloat = LoftPalette.cardRadius
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(LoftPalette.surface.opacity(reduceTransparency ? 1 : 0.72))
                .overlay {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(LoftPalette.edge, lineWidth: 0.8)
                }
                .shadow(color: .black.opacity(0.055), radius: 10, y: 4)
        }
    }
}

extension View {
    func loftSurface(radius: CGFloat = LoftPalette.cardRadius) -> some View {
        modifier(LoftSurfaceModifier(radius: radius))
    }
}
