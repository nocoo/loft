import AppKit
import SwiftUI

struct VisualEffectSurface: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

enum LoftMetrics {
    static let memColWidth: CGFloat = 60
    static let cpuColWidth: CGFloat = 52
    static let rowSpacing: CGFloat = 6
    static let cardRadius: CGFloat = 14
    static let wellRadius: CGFloat = 10
    static let rowRadius: CGFloat = 9
}

enum LoftTheme {
    // MARK: - Adaptive Surfaces (Atelier Slate)
    static let canvasTint = adaptive(
        dark: NSColor(srgbRed: 0.067, green: 0.082, blue: 0.118, alpha: 0.72),
        light: NSColor(srgbRed: 0.957, green: 0.965, blue: 0.980, alpha: 0.80)
    )
    static let cardSurface = adaptive(
        dark: NSColor(srgbRed: 0.102, green: 0.125, blue: 0.176, alpha: 0.84),
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.94)
    )
    static let wellSurface = adaptive(
        dark: NSColor(srgbRed: 0.051, green: 0.067, blue: 0.098, alpha: 0.88),
        light: NSColor(srgbRed: 0.922, green: 0.941, blue: 0.969, alpha: 0.95)
    )
    static let rowHoverSurface = adaptive(
        dark: NSColor(srgbRed: 0.137, green: 0.169, blue: 0.239, alpha: 0.84),
        light: NSColor(srgbRed: 0.918, green: 0.941, blue: 0.980, alpha: 0.98)
    )
    static let pillSurface = adaptive(
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.08),
        light: NSColor(srgbRed: 0.06, green: 0.10, blue: 0.18, alpha: 0.065)
    )
    static let consoleSurface = adaptive(
        dark: NSColor(srgbRed: 0.043, green: 0.055, blue: 0.082, alpha: 0.95),
        light: NSColor(srgbRed: 0.075, green: 0.094, blue: 0.137, alpha: 0.96)
    )

    // MARK: - Borders & Dividers
    static let cardBorder = adaptive(
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.09),
        light: NSColor(srgbRed: 0.06, green: 0.10, blue: 0.18, alpha: 0.09)
    )
    static let cardTopHighlight = adaptive(
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.10),
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.80)
    )
    static let dividerColor = adaptive(
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.08),
        light: NSColor(srgbRed: 0.06, green: 0.10, blue: 0.18, alpha: 0.08)
    )

    // MARK: - Text Hierarchy (>= 4.5:1 Verified Light & Dark)
    static let inkPrimary = adaptive(
        dark: NSColor(srgbRed: 0.945, green: 0.961, blue: 0.976, alpha: 1.0),
        light: NSColor(srgbRed: 0.059, green: 0.090, blue: 0.165, alpha: 1.0)
    )
    static let inkSecondary = adaptive(
        dark: NSColor(srgbRed: 0.682, green: 0.725, blue: 0.788, alpha: 1.0),
        light: NSColor(srgbRed: 0.231, green: 0.275, blue: 0.341, alpha: 1.0)
    )
    static let inkTertiary = adaptive(
        dark: NSColor(srgbRed: 0.580, green: 0.639, blue: 0.722, alpha: 1.0),
        light: NSColor(srgbRed: 0.294, green: 0.333, blue: 0.396, alpha: 1.0)
    )

    // MARK: - Semantic Text Accents (>= 4.5:1 on both white/badge & dark card)
    static let cobalt = adaptive(
        dark: NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 1.0),
        light: NSColor(srgbRed: 0.012, green: 0.412, blue: 0.631, alpha: 1.0)
    )
    static let cyan = adaptive(
        dark: NSColor(srgbRed: 0.133, green: 0.827, blue: 0.933, alpha: 1.0),
        light: NSColor(srgbRed: 0.024, green: 0.435, blue: 0.541, alpha: 1.0)
    )
    static let indigo = adaptive(
        dark: NSColor(srgbRed: 0.647, green: 0.706, blue: 0.988, alpha: 1.0),
        light: NSColor(srgbRed: 0.263, green: 0.220, blue: 0.792, alpha: 1.0)
    )
    static let mint = adaptive(
        dark: NSColor(srgbRed: 0.176, green: 0.831, blue: 0.749, alpha: 1.0),
        light: NSColor(srgbRed: 0.051, green: 0.412, blue: 0.384, alpha: 1.0)
    )
    static let amber = adaptive(
        dark: NSColor(srgbRed: 0.984, green: 0.749, blue: 0.141, alpha: 1.0),
        light: NSColor(srgbRed: 0.631, green: 0.282, blue: 0.027, alpha: 1.0)
    )
    static let coral = adaptive(
        dark: NSColor(srgbRed: 0.984, green: 0.443, blue: 0.522, alpha: 1.0),
        light: NSColor(srgbRed: 0.745, green: 0.071, blue: 0.235, alpha: 1.0)
    )

    // MARK: - Chart & Graphic Fill Accents
    static let cobaltChart = adaptive(
        dark: NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 1.0),
        light: NSColor(srgbRed: 0.008, green: 0.518, blue: 0.780, alpha: 1.0)
    )
    static let cardRadius: CGFloat = LoftMetrics.cardRadius
    static let wellRadius: CGFloat = LoftMetrics.wellRadius
    static let rowRadius: CGFloat = LoftMetrics.rowRadius

    private static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        })
    }
}

struct LoftBentoCard<Content: View>: View {
    var padding: CGFloat = 12
    var cornerRadius: CGFloat = LoftMetrics.cardRadius
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(LoftTheme.cardSurface)
                    .overlay(alignment: .top) {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(
                                LinearGradient(
                                    colors: [LoftTheme.cardTopHighlight, LoftTheme.cardBorder],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                    }
            }
    }
}
