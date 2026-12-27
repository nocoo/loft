import AppKit
import LoftCore
import SwiftUI

enum LoftPalette {
    static let canvas = color(0xF2F5F8, 0x11151C)
    static let surface = color(0xFFFFFF, 0x1D232E)
    static let inset = color(0xE1E7EF, 0x283140)
    static let sidebar = color(0xDBE4EE, 0x151A24)
    static let console = color(0x141922, 0x0C1017)
    static let switchOff = color(0xC3CDD9, 0x465063)
    static let edge = color(0xFFFFFF, 0xFFFFFF, lightAlpha: 0.62, darkAlpha: 0.11)
    static let detail = color(0x485668, 0xB3C0D1)
    static let muted = color(0x697789, 0x8291A6)
    static let accent = color(0x0A7873, 0x4EE2C8)
    static let accentNSColor = dynamicNSColor(0x0A7873, 0x4EE2C8)
    static let sapphire = color(0x225AD6, 0x70ABFF)
    static let action = color(0x0C6E6A, 0x13807A)
    static let actionNSColor = dynamicNSColor(0x0C6E6A, 0x13807A)
    static let success = color(0x077850, 0x4ADEA6)
    static let caution = color(0x965006, 0xFFB85C)
    static let danger = color(0xBD2642, 0xFF7E93)

    static let title = Font.system(size: 26, weight: .bold)
    static let heading = Font.system(size: 15.5, weight: .semibold)
    static let label = Font.system(size: 13.5, weight: .medium)
    static let caption = Font.system(size: 12.5)
    static let micro = Font.system(size: 11, weight: .medium)
    static let mono = Font.system(size: 11.5, design: .monospaced)

    static let panelRadius: CGFloat = 28
    static let cardRadius: CGFloat = 20
    static let rowRadius: CGFloat = 10
    static let controlHeight: CGFloat = 38
    static let compactControlHeight: CGFloat = 34
    static let portColWidth: CGFloat = 96
    static let memColWidth: CGFloat = 64
    static let cpuColWidth: CGFloat = 50
    static let uptimeColWidth: CGFloat = 62

    private static func dynamicNSColor(
        _ light: UInt32,
        _ dark: UInt32,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        }
    }

    private static func color(
        _ light: UInt32,
        _ dark: UInt32,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> Color {
        Color(nsColor: dynamicNSColor(light, dark, lightAlpha: lightAlpha, darkAlpha: darkAlpha))
    }
}

@MainActor
enum BrandLogoImage {
    static let shared: NSImage? = load()

    private static func load() -> NSImage? {
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            return image
        }
        if Bundle.main.bundleURL.pathExtension == "app" {
            return NSApplication.shared.applicationIconImage
        }
        var dir = Bundle.main.bundleURL
        for _ in 0..<6 {
            let candidate = dir.appendingPathComponent("assets/brand/icon.png")
            if let image = NSImage(contentsOf: candidate) {
                return image
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { break }
            dir = parent
        }
        return nil
    }
}

struct BrandLogoView: View {
    let size: CGFloat

    var body: some View {
        Group {
            if let image = BrandLogoImage.shared {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
            } else {
                Image(systemName: "square.stack.3d.up.fill")
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.2)
                    .foregroundStyle(LoftPalette.accent)
                    .background(
                        LoftPalette.surface,
                        in: .rect(cornerRadius: size * 0.225, style: .continuous)
                    )
            }
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.18), radius: max(2, size * 0.07), y: max(1, size * 0.035))
        .accessibilityHidden(true)
    }
}

struct WindowMaterial: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    var radius: CGFloat = 0
    var alwaysActive = false

    func makeNSView(context: Context) -> NSVisualEffectView {
        let effect = NSVisualEffectView()
        effect.blendingMode = .behindWindow
        effect.wantsLayer = true
        effect.layer?.cornerCurve = .continuous
        effect.layer?.masksToBounds = true
        return effect
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.state = (alwaysActive || material == .popover || material == .hudWindow)
            ? .active
            : .followsWindowActiveState
        view.material = material
        view.layer?.cornerRadius = radius
    }
}

struct PressFeedback: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        configuration.label
            .brightness(pressed ? -0.07 : (enabled && hovered ? 0.025 : 0))
            .opacity(enabled ? 1 : 0.48)
            .scaleEffect(pressed && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: pressed)
            .onHover { hovered = $0 }
    }
}

struct ToolbarFeedback: Equatable {
    let symbol: String
    let color: Color
    var spins = false
}

struct ToolbarAction: View {
    let title: String
    let symbol: String
    var fill: Color = LoftPalette.surface.opacity(0.76)
    var tint: Color?
    var feedback: (() -> ToolbarFeedback)?
    let action: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var activeFeedback: ToolbarFeedback?
    @State private var spinDegrees = 0.0
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        let currentSymbol = activeFeedback?.symbol ?? symbol
        let currentColor = activeFeedback?.color ?? tint ?? LoftPalette.detail
        let ringColor = activeFeedback.map { $0.color.opacity(0.55) } ?? LoftPalette.edge
        Button {
            action()
            triggerFeedback()
        } label: {
            Label(title, systemImage: currentSymbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(currentColor)
                .rotationEffect(.degrees(spinDegrees))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 36, height: 36)
                .background {
                    Group {
                        Circle().fill(reduceTransparency ? LoftPalette.surface : fill)
                        #if compiler(>=6.2)
                        if #available(macOS 26, *), !reduceTransparency {
                            Color.clear.glassEffect(.regular.interactive(!reduceMotion), in: .circle)
                        }
                        #endif
                    }
                    .allowsHitTesting(false)
                }
                .overlay {
                    Circle()
                        .strokeBorder(ringColor, lineWidth: activeFeedback == nil ? 0.7 : 1.0)
                        .allowsHitTesting(false)
                }
                .contentShape(Circle())
        }
        .buttonStyle(PressFeedback())
        .help(title)
        .onDisappear { resetTask?.cancel() }
    }

    private func triggerFeedback() {
        guard let next = feedback?() else { return }
        resetTask?.cancel()
        if next.spins && !reduceMotion {
            withAnimation(.easeInOut(duration: 0.42)) { spinDegrees += 360 }
        }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) {
            activeFeedback = next
        }
        resetTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) {
                activeFeedback = nil
            }
        }
    }
}
