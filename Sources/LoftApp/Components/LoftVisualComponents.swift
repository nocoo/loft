import LoftCore
import SwiftUI

struct ServiceStatusPresentation {
    let label: String
    let tint: Color
    let canStart: Bool
    let canStop: Bool
    let needsAttention: Bool

    static func resolve(state: ServiceRuntimeState?, hasSnapshot: Bool) -> ServiceStatusPresentation {
        switch state {
        case .runningManaged:
            return ServiceStatusPresentation(
                label: "Running",
                tint: LoftTheme.mint,
                canStart: false,
                canStop: true,
                needsAttention: false
            )
        case .runningExternal:
            return ServiceStatusPresentation(
                label: "External",
                tint: LoftTheme.cobalt,
                canStart: false,
                canStop: true,
                needsAttention: false
            )
        case .portConflict:
            return ServiceStatusPresentation(
                label: "Port Conflict",
                tint: LoftTheme.amber,
                canStart: false,
                canStop: false,
                needsAttention: true
            )
        case .ambiguous:
            return ServiceStatusPresentation(
                label: "Ambiguous",
                tint: LoftTheme.amber,
                canStart: false,
                canStop: false,
                needsAttention: true
            )
        case .stopped:
            return ServiceStatusPresentation(
                label: "Stopped",
                tint: LoftTheme.inkTertiary,
                canStart: true,
                canStop: false,
                needsAttention: false
            )
        case .none:
            return ServiceStatusPresentation(
                label: hasSnapshot ? "Stopped" : "Scanning…",
                tint: LoftTheme.inkTertiary,
                canStart: hasSnapshot,
                canStop: false,
                needsAttention: false
            )
        }
    }
}

struct HealthRingEmblem: View {
    let color: Color
    var progress: Double?

    var body: some View {
        let clamped = progress.map { min(1.0, max(0.0, $0)) }
        ZStack {
            Circle()
                .stroke(color.opacity(0.24), lineWidth: 2.5)
                .frame(width: 24, height: 24)
            if let clamped {
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .frame(width: 24, height: 24)
            }
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
        }
        .accessibilityHidden(true)
    }
}

struct LoftMetaPill: View {
    let text: String
    var icon: String?
    var tint: Color = LoftTheme.inkSecondary

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(LoftTheme.pillSurface, in: Capsule())
    }
}

struct LoftStatusBadge: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(tint.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.24), lineWidth: 0.5))
    }
}

struct LoftGhostIconButton: View {
    let systemImage: String
    let help: String
    var tint: Color = LoftTheme.inkSecondary
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered ? LoftTheme.inkPrimary : tint)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isHovered ? LoftTheme.rowHoverSurface : LoftTheme.pillSurface.opacity(0.75))
                )
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

struct SegmentedBarSparkline: View {
    let samples: [Double]
    var slotCount: Int = 16
    var peakHint: Double = 1.0
    var accent: Color = LoftTheme.cobaltChart
    var mutedAccent: Color = LoftTheme.cobaltChartMuted

    var body: some View {
        let padded = normalizedSlots()
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(padded.enumerated()), id: \.offset) { idx, ratio in
                let isRecent = idx >= padded.count - 3
                if ratio <= 0.02 {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(LoftTheme.inkTertiary.opacity(0.45))
                        .frame(maxWidth: .infinity)
                        .frame(height: 2)
                } else {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(isRecent ? accent : mutedAccent)
                        .frame(maxWidth: .infinity)
                        .frame(height: max(3, CGFloat(ratio) * 20))
                }
            }
        }
        .frame(height: 20, alignment: .bottom)
        .accessibilityHidden(true)
    }

    private func normalizedSlots() -> [Double] {
        guard !samples.isEmpty else { return Array(repeating: 0.0, count: slotCount) }
        let maxVal = max(peakHint, samples.max() ?? 0, 1.0)
        let tail = samples.suffix(slotCount).map { min(1.0, max(0.0, $0 / maxVal)) }
        let padCount = max(0, slotCount - tail.count)
        return Array(repeating: 0.0, count: padCount) + tail
    }
}

struct AreaLineSparkline: View {
    let samples: [Double]
    var maxValueHint: Double = 25.0
    var lineColor: Color = LoftTheme.cobaltChart

    var body: some View {
        Canvas { context, size in
            let inset: CGFloat = 3.5
            guard !samples.isEmpty else {
                var dash = Path()
                dash.move(to: CGPoint(x: inset, y: size.height - inset))
                dash.addLine(to: CGPoint(x: size.width - inset, y: size.height - inset))
                context.stroke(
                    dash,
                    with: .color(LoftTheme.inkTertiary.opacity(0.38)),
                    style: StrokeStyle(lineWidth: 1.25, dash: [3, 3])
                )
                return
            }
            let pts = buildPoints(in: size, inset: inset)
            let strokePath = smoothPath(through: pts)
            var fillPath = strokePath
            if let last = pts.last, let first = pts.first {
                fillPath.addLine(to: CGPoint(x: last.x, y: size.height - inset))
                fillPath.addLine(to: CGPoint(x: first.x, y: size.height - inset))
                fillPath.closeSubpath()
                let gradient = Gradient(colors: [lineColor.opacity(0.28), lineColor.opacity(0.0)])
                context.fill(
                    fillPath,
                    with: .linearGradient(
                        gradient,
                        startPoint: CGPoint(x: 0, y: inset),
                        endPoint: CGPoint(x: 0, y: size.height - inset)
                    )
                )
            }
            context.stroke(strokePath, with: .color(lineColor), style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
            if let last = pts.last {
                let dotRect = CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: dotRect), with: .color(LoftTheme.cyan))
            }
        }
        .frame(height: 22)
        .accessibilityHidden(true)
    }

    private func buildPoints(in size: CGSize, inset: CGFloat) -> [CGPoint] {
        let data = samples.count == 1 ? [samples[0], samples[0]] : samples
        let ceiling = max(maxValueHint, (data.max() ?? 0) * 1.15, 10.0)
        let usableW = max(size.width - (inset * 2), 4)
        let usableH = max(size.height - (inset * 2), 4)
        let stepX = usableW / CGFloat(max(data.count - 1, 1))
        return data.enumerated().map { idx, val in
            let ratio = min(1.0, max(0.0, val / ceiling))
            return CGPoint(
                x: inset + CGFloat(idx) * stepX,
                y: size.height - inset - (CGFloat(ratio) * usableH)
            )
        }
    }

    private func smoothPath(through points: [CGPoint]) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for idx in 1..<points.count {
            let prev = points[idx - 1]
            let curr = points[idx]
            let midX = (prev.x + curr.x) * 0.5
            path.addCurve(
                to: curr,
                control1: CGPoint(x: midX, y: prev.y),
                control2: CGPoint(x: midX, y: curr.y)
            )
        }
        return path
    }
}
