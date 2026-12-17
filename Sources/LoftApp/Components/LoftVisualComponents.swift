import SwiftUI

struct HealthRingEmblem: View {
    let color: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(color.opacity(0.24), lineWidth: 2.5)
                .frame(width: 24, height: 24)
            Circle()
                .trim(from: 0.08, to: 0.86)
                .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 24, height: 24)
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
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(tint.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.22), lineWidth: 0.5))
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
                        .fill(isHovered ? LoftTheme.rowHoverSurface : LoftTheme.pillSurface.opacity(0.6))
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
    var accent: Color = LoftTheme.cobalt

    var body: some View {
        let padded = normalizedSlots()
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(padded.enumerated()), id: \.offset) { idx, ratio in
                let isRecent = idx >= padded.count - 3
                if ratio <= 0.02 {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(LoftTheme.inkTertiary.opacity(0.32))
                        .frame(maxWidth: .infinity)
                        .frame(height: 2)
                } else {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(barColor(ratio: ratio, isRecent: isRecent))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(3, CGFloat(ratio) * 20))
                }
            }
        }
        .frame(height: 20, alignment: .bottom)
    }

    private func normalizedSlots() -> [Double] {
        let maxVal = max(peakHint, samples.max() ?? 0, 1.0)
        let tail = samples.suffix(slotCount).map { min(1.0, max(0.0, $0 / maxVal)) }
        let padCount = max(0, slotCount - tail.count)
        return Array(repeating: 0.0, count: padCount) + tail
    }

    private func barColor(ratio: Double, isRecent: Bool) -> Color {
        if ratio > 0.85 { return LoftTheme.amber }
        if isRecent { return LoftTheme.cyan }
        return accent.opacity(0.75)
    }
}

struct AreaLineSparkline: View {
    let samples: [Double]
    var maxValueHint: Double = 25.0
    var lineColor: Color = LoftTheme.cobalt

    var body: some View {
        Canvas { context, size in
            let pts = buildPoints(in: size)
            guard pts.count >= 2 else {
                var flat = Path()
                flat.move(to: CGPoint(x: 0, y: size.height - 2))
                flat.addLine(to: CGPoint(x: size.width, y: size.height - 2))
                context.stroke(flat, with: .color(lineColor.opacity(0.45)), lineWidth: 1.5)
                return
            }
            let strokePath = smoothPath(through: pts)
            var fillPath = strokePath
            if let last = pts.last, let first = pts.first {
                fillPath.addLine(to: CGPoint(x: last.x, y: size.height))
                fillPath.addLine(to: CGPoint(x: first.x, y: size.height))
                fillPath.closeSubpath()
                let gradient = Gradient(colors: [lineColor.opacity(0.28), lineColor.opacity(0.0)])
                context.fill(
                    fillPath,
                    with: .linearGradient(
                        gradient,
                        startPoint: .zero,
                        endPoint: CGPoint(x: 0, y: size.height)
                    )
                )
            }
            context.stroke(strokePath, with: .color(lineColor), style: StrokeStyle(lineWidth: 1.75, lineCap: .round))
            if let last = pts.last {
                let dotRect = CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: dotRect), with: .color(LoftTheme.cyan))
            }
        }
        .frame(height: 20)
    }

    private func buildPoints(in size: CGSize) -> [CGPoint] {
        let data = samples.isEmpty ? [0.0, 0.0] : (samples.count == 1 ? [samples[0], samples[0]] : samples)
        let ceiling = max(maxValueHint, (data.max() ?? 0) * 1.15, 10.0)
        let stepX = size.width / CGFloat(max(data.count - 1, 1))
        let usableH = max(size.height - 4, 4)
        return data.enumerated().map { idx, val in
            let ratio = min(1.0, max(0.0, val / ceiling))
            return CGPoint(x: CGFloat(idx) * stepX, y: size.height - 2 - (CGFloat(ratio) * usableH))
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
