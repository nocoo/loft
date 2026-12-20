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
    static let sapphire = color(0x225AD6, 0x70ABFF)
    static let action = color(0x0C6E6A, 0x13807A)
    static let success = color(0x077850, 0x4ADEA6)
    static let caution = color(0x965006, 0xFFB85C)
    static let danger = color(0xBD2642, 0xFF7E93)

    static let title = Font.system(size: 25, weight: .bold)
    static let heading = Font.system(size: 15, weight: .semibold)
    static let label = Font.system(size: 13, weight: .medium)
    static let caption = Font.system(size: 12)
    static let micro = Font.system(size: 11, weight: .medium)
    static let mono = Font.system(size: 11.5, design: .monospaced)

    static let panelRadius: CGFloat = 26
    static let cardRadius: CGFloat = 18
    static let rowRadius: CGFloat = 10
    static let controlHeight: CGFloat = 36
    static let compactControlHeight: CGFloat = 30
    static let portColWidth: CGFloat = 104
    static let memColWidth: CGFloat = 78
    static let cpuColWidth: CGFloat = 62
    static let uptimeColWidth: CGFloat = 70

    private static func color(
        _ light: UInt32,
        _ dark: UInt32,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        })
    }
}

struct BrandLogoView: View {
    let size: CGFloat

    private struct PlateSpec {
        let cy: CGFloat
        let top: Color
        let bottom: Color
    }

    var body: some View {
        let radius = size * 0.225
        Canvas { context, canvasSize in
            let rect = CGRect(origin: .zero, size: canvasSize)
            let bg = Gradient(colors: [
                Color(red: 0.09, green: 0.15, blue: 0.21),
                Color(red: 0.05, green: 0.08, blue: 0.11)
            ])
            context.fill(
                Path(roundedRect: rect, cornerRadius: radius),
                with: .linearGradient(bg, startPoint: .zero, endPoint: CGPoint(x: rect.maxX, y: rect.maxY))
            )
            let glow = Gradient(colors: [Color.teal.opacity(0.35), .clear])
            context.fill(
                Path(ellipseIn: rect.insetBy(dx: size * 0.06, dy: size * 0.06)),
                with: .radialGradient(
                    glow,
                    center: CGPoint(x: size * 0.5, y: size * 0.45),
                    startRadius: 0,
                    endRadius: size * 0.48
                )
            )
            let plates = [
                PlateSpec(
                    cy: 0.64,
                    top: Color(red: 0.08, green: 0.44, blue: 0.40),
                    bottom: Color(red: 0.06, green: 0.30, blue: 0.36)
                ),
                PlateSpec(
                    cy: 0.50,
                    top: Color(red: 0.18, green: 0.83, blue: 0.75),
                    bottom: Color(red: 0.05, green: 0.58, blue: 0.53)
                ),
                PlateSpec(
                    cy: 0.36,
                    top: Color(red: 0.62, green: 0.96, blue: 0.89),
                    bottom: Color(red: 0.36, green: 0.91, blue: 0.83)
                )
            ]
            for plate in plates {
                let path = diamond(in: canvasSize, cy: plate.cy)
                let fill = Gradient(colors: [plate.top, plate.bottom])
                context.fill(
                    path,
                    with: .linearGradient(
                        fill,
                        startPoint: CGPoint(x: size * 0.25, y: size * (plate.cy - 0.12)),
                        endPoint: CGPoint(x: size * 0.75, y: size * (plate.cy + 0.12))
                    )
                )
                context.stroke(path, with: .color(.white.opacity(0.34)), lineWidth: max(0.6, size * 0.018))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.7)
        }
        .shadow(color: .black.opacity(0.18), radius: max(2, size * 0.08), y: max(1, size * 0.04))
        .accessibilityHidden(true)
    }

    private func diamond(in canvas: CGSize, cy: CGFloat) -> Path {
        let midX = canvas.width * 0.5
        let midY = canvas.height * cy
        let halfW = canvas.width * 0.28
        let halfH = canvas.height * 0.14
        var path = Path()
        path.move(to: CGPoint(x: midX, y: midY - halfH))
        path.addLine(to: CGPoint(x: midX + halfW, y: midY))
        path.addLine(to: CGPoint(x: midX, y: midY + halfH))
        path.addLine(to: CGPoint(x: midX - halfW, y: midY))
        path.closeSubpath()
        return path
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
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(currentColor)
                .rotationEffect(.degrees(spinDegrees))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 34, height: 34)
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
