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

enum LoftTheme {
    // MARK: - Adaptive Surfaces (Atelier Slate)
    static let canvasTint = adaptive(
        dark: NSColor(srgbRed: 0.067, green: 0.082, blue: 0.118, alpha: 0.72),
        light: NSColor(srgbRed: 0.957, green: 0.965, blue: 0.980, alpha: 0.80)
    )
    static let cardSurface = adaptive(
        dark: NSColor(srgbRed: 0.102, green: 0.125, blue: 0.176, alpha: 0.82),
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.92)
    )
    static let wellSurface = adaptive(
        dark: NSColor(srgbRed: 0.051, green: 0.067, blue: 0.098, alpha: 0.85),
        light: NSColor(srgbRed: 0.922, green: 0.941, blue: 0.969, alpha: 0.92)
    )
    static let rowHoverSurface = adaptive(
        dark: NSColor(srgbRed: 0.137, green: 0.169, blue: 0.239, alpha: 0.82),
        light: NSColor(srgbRed: 0.933, green: 0.953, blue: 0.984, alpha: 0.96)
    )
    static let pillSurface = adaptive(
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.07),
        light: NSColor(srgbRed: 0.06, green: 0.10, blue: 0.18, alpha: 0.06)
    )

    // MARK: - Borders & Dividers
    static let cardBorder = adaptive(
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.085),
        light: NSColor(srgbRed: 0.06, green: 0.10, blue: 0.18, alpha: 0.08)
    )
    static let cardTopHighlight = adaptive(
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.09),
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.70)
    )
    static let dividerColor = adaptive(
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.07),
        light: NSColor(srgbRed: 0.06, green: 0.10, blue: 0.18, alpha: 0.07)
    )

    // MARK: - Text Hierarchy
    static let inkPrimary = adaptive(
        dark: NSColor(srgbRed: 0.945, green: 0.961, blue: 0.976, alpha: 1.0),
        light: NSColor(srgbRed: 0.059, green: 0.090, blue: 0.165, alpha: 1.0)
    )
    static let inkSecondary = adaptive(
        dark: NSColor(srgbRed: 0.620, green: 0.678, blue: 0.765, alpha: 1.0),
        light: NSColor(srgbRed: 0.278, green: 0.333, blue: 0.412, alpha: 1.0)
    )
    static let inkTertiary = adaptive(
        dark: NSColor(srgbRed: 0.435, green: 0.494, blue: 0.588, alpha: 1.0),
        light: NSColor(srgbRed: 0.420, green: 0.471, blue: 0.545, alpha: 1.0)
    )

    // MARK: - Arctic Cobalt Accents
    static let cobalt = adaptive(
        dark: NSColor(srgbRed: 0.220, green: 0.741, blue: 0.973, alpha: 1.0),
        light: NSColor(srgbRed: 0.008, green: 0.518, blue: 0.780, alpha: 1.0)
    )
    static let cyan = adaptive(
        dark: NSColor(srgbRed: 0.133, green: 0.827, blue: 0.933, alpha: 1.0),
        light: NSColor(srgbRed: 0.031, green: 0.569, blue: 0.698, alpha: 1.0)
    )
    static let indigo = adaptive(
        dark: NSColor(srgbRed: 0.506, green: 0.549, blue: 0.973, alpha: 1.0),
        light: NSColor(srgbRed: 0.310, green: 0.275, blue: 0.898, alpha: 1.0)
    )
    static let mint = adaptive(
        dark: NSColor(srgbRed: 0.176, green: 0.831, blue: 0.749, alpha: 1.0),
        light: NSColor(srgbRed: 0.051, green: 0.580, blue: 0.533, alpha: 1.0)
    )
    static let amber = adaptive(
        dark: NSColor(srgbRed: 0.961, green: 0.620, blue: 0.043, alpha: 1.0),
        light: NSColor(srgbRed: 0.851, green: 0.467, blue: 0.024, alpha: 1.0)
    )
    static let coral = adaptive(
        dark: NSColor(srgbRed: 0.984, green: 0.443, blue: 0.522, alpha: 1.0),
        light: NSColor(srgbRed: 0.882, green: 0.114, blue: 0.282, alpha: 1.0)
    )

    static let cardRadius: CGFloat = 14
    static let wellRadius: CGFloat = 10
    static let rowRadius: CGFloat = 9

    private static func adaptive(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        })
    }
}

struct LoftBentoCard<Content: View>: View {
    var padding: CGFloat = 12
    var cornerRadius: CGFloat = LoftTheme.cardRadius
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
