import LoftCore
import SwiftUI

struct TelemetryTrendsView: View {
    let viewModel: LoftViewModel
    var compact = false

    var body: some View {
        let hasSnap = viewModel.snapshot != nil
        let memParts = hasSnap ? formatBytesPair(viewModel.activeTotalFootprintBytes) : (value: "—", unit: "")
        let cpuVal = viewModel.telemetryCPUPercent
        let cpuText = cpuVal.map { String(format: "%.1f", $0) } ?? "—"
        let memSamples = viewModel.memoryHistoryBytes.map { Double($0) / (1024 * 1024) }
        let peakText = hasSnap ? CLIJSON.formatBytes(viewModel.peakFootprintBytes) : "—"

        HStack(alignment: .top, spacing: compact ? 12 : 22) {
            TelemetryCurveMetric(
                name: compact ? "Dev/Svc Mem" : "Dev & Service Memory",
                annotation: hasSnap ? "Peak \(peakText)" : nil,
                valueText: memParts.value,
                unitText: memParts.unit,
                samples: memSamples,
                sampleUnit: "MB",
                caption: memoryCaption,
                tint: memoryTint(hasSnap: hasSnap),
                compact: compact
            )
            Divider()
            TelemetryCurveMetric(
                name: compact ? "Dev/Svc CPU" : "Dev & Service CPU",
                annotation: cpuAnnotation,
                valueText: cpuText,
                unitText: cpuVal == nil ? "" : "%",
                samples: viewModel.cpuHistoryPercent,
                sampleUnit: "%",
                caption: cpuCaption(hasCPU: cpuVal != nil),
                tint: cpuTint(percent: cpuVal),
                compact: compact
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var memoryCaption: String {
        let count = viewModel.telemetryTreeCount
        return "\(count) active process tree\(count == 1 ? "" : "s")"
    }

    private var cpuAnnotation: String? {
        switch viewModel.telemetryCPUCoverage {
        case .unavailable: return "Sampling"
        case let .partial(sampled, total): return "\(sampled)/\(total) sampled"
        case .complete:
            guard let pct = viewModel.telemetryCPUPercent else { return "Sampling" }
            if pct >= Double(viewModel.config.alerts.cpuWarnPercent) { return "High Load" }
            return pct >= 5 ? "Active" : "Calm"
        }
    }

    private func cpuCaption(hasCPU: Bool) -> String {
        if let top = viewModel.topCPUGroup, let pct = top.totalCPUPercent {
            return "Top: \(top.title) · \(String(format: "%.1f%%", pct))"
        }
        return hasCPU ? "Idle across monitored trees" : "Awaiting second sample…"
    }

    private func memoryTint(hasSnap: Bool) -> Color {
        guard hasSnap else { return LoftPalette.accent }
        if viewModel.hasActiveCriticalMemoryAlert { return LoftPalette.danger }
        if viewModel.hasActiveMemoryAlert { return LoftPalette.caution }
        return LoftPalette.accent
    }

    private func cpuTint(percent: Double?) -> Color {
        guard let percent else { return LoftPalette.sapphire }
        if percent >= Double(viewModel.config.alerts.cpuWarnPercent) { return LoftPalette.danger }
        return LoftPalette.sapphire
    }

    private func formatBytesPair(_ bytes: UInt64) -> (value: String, unit: String) {
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= 1024 {
            return (String(format: "%.2f", mb / 1024), "GB")
        }
        return (String(format: "%.0f", mb), "MB")
    }
}

private struct TelemetryCurveMetric: View {
    let name: String
    let annotation: String?
    let valueText: String
    let unitText: String
    let samples: [Double]
    let sampleUnit: String
    let caption: String
    let tint: Color
    let compact: Bool
    @State private var hoveredIndex: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shownValue: String {
        guard let hoveredIndex, samples.indices.contains(hoveredIndex) else { return valueText }
        let sample = samples[hoveredIndex]
        return sample >= 100 ? String(format: "%.0f", sample) : String(format: "%.1f", sample)
    }

    private var shownUnit: String {
        if hoveredIndex != nil, !samples.isEmpty { return sampleUnit }
        return unitText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            HStack {
                Text(name).font(LoftPalette.label)
                Spacer(minLength: 0)
                if let annotation {
                    Text(annotation)
                        .font(LoftPalette.micro.monospacedDigit())
                        .foregroundStyle(LoftPalette.detail)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(shownValue)
                        .font(.system(size: compact ? 20 : 26, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: valueText)
                    if !shownUnit.isEmpty {
                        Text(shownUnit)
                            .font(LoftPalette.micro)
                            .foregroundStyle(LoftPalette.detail)
                    }
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: compact ? 68 : 90, alignment: .leading)
                curveCanvas
            }
            Text(hoveredIndex.map { "Sample \($0 + 1) / \(samples.count)" } ?? caption)
                .font(LoftPalette.micro.monospacedDigit())
                .foregroundStyle(LoftPalette.detail)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(caption)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .onChange(of: samples.count) { hoveredIndex = nil }
    }

    private var curveCanvas: some View {
        let radius: CGFloat = compact ? 8 : 10
        return GeometryReader { geometry in
            Canvas { context, size in
                drawScanlineBackdrop(in: context, size: size)
                drawCurve(in: context, size: size)
            }
            .onContinuousHover { phase in
                guard case let .active(location) = phase, !samples.isEmpty else {
                    hoveredIndex = nil
                    return
                }
                let fraction = (location.x - 6) / max(1, geometry.size.width - 12)
                hoveredIndex = Int((min(1, max(0, fraction)) * CGFloat(samples.count - 1)).rounded())
            }
        }
        .frame(height: compact ? 34 : 46)
        .background(LoftPalette.inset.opacity(0.45), in: .rect(cornerRadius: radius, style: .continuous))
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(LoftPalette.edge.opacity(0.65), lineWidth: 0.6)
        }
        .accessibilityHidden(true)
    }

    private func drawScanlineBackdrop(in context: GraphicsContext, size: CGSize) {
        var scanlines = Path()
        var yPos: CGFloat = 2
        while yPos < size.height {
            scanlines.move(to: CGPoint(x: 0, y: yPos))
            scanlines.addLine(to: CGPoint(x: size.width, y: yPos))
            yPos += 3
        }
        context.stroke(scanlines, with: .color(Color.primary.opacity(0.032)), lineWidth: 0.5)
        context.stroke(scanlines, with: .color(tint.opacity(0.045)), lineWidth: 0.5)

        var reticle = Path()
        for ratio in [0.25, 0.5, 0.75] as [CGFloat] {
            let yLine = size.height * ratio
            reticle.move(to: CGPoint(x: 0, y: yLine))
            reticle.addLine(to: CGPoint(x: size.width, y: yLine))
        }
        context.stroke(
            reticle,
            with: .color(Color.primary.opacity(0.075)),
            style: StrokeStyle(lineWidth: 0.5, dash: [2, 3])
        )

        var ticks = Path()
        for ratio in [0.25, 0.5, 0.75] as [CGFloat] {
            let xLine = size.width * ratio
            ticks.move(to: CGPoint(x: xLine, y: 0))
            ticks.addLine(to: CGPoint(x: xLine, y: size.height))
        }
        context.stroke(ticks, with: .color(Color.primary.opacity(0.045)), lineWidth: 0.5)
    }

    private func drawCurve(in context: GraphicsContext, size: CGSize) {
        let points = positions(in: size)
        guard let first = points.first, let last = points.last else {
            var dash = Path()
            dash.move(to: CGPoint(x: 4, y: size.height * 0.55))
            dash.addLine(to: CGPoint(x: size.width - 4, y: size.height * 0.55))
            context.stroke(dash, with: .color(tint.opacity(0.42)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            return
        }
        var path = Path()
        path.move(to: first)
        for (from, to) in zip(points, points.dropFirst()) {
            let midX = (from.x + to.x) * 0.5
            path.addCurve(to: to, control1: CGPoint(x: midX, y: from.y), control2: CGPoint(x: midX, y: to.y))
        }
        context.stroke(path, with: .color(tint), lineWidth: 1.7)
        path.addLine(to: CGPoint(x: last.x, y: size.height))
        path.addLine(to: CGPoint(x: first.x, y: size.height))
        let fill = Gradient(colors: [tint.opacity(0.28), tint.opacity(0.02)])
        context.fill(path, with: .linearGradient(fill, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))

        let dot = points[min(hoveredIndex ?? points.count - 1, points.count - 1)]
        if hoveredIndex != nil {
            var guide = Path()
            guide.move(to: CGPoint(x: dot.x, y: 0))
            guide.addLine(to: CGPoint(x: dot.x, y: size.height))
            context.stroke(guide, with: .color(tint.opacity(0.40)), lineWidth: 0.8)
        }
        let box = CGRect(x: dot.x - 2.5, y: dot.y - 2.5, width: 5, height: 5)
        context.fill(Path(ellipseIn: box.insetBy(dx: -3, dy: -3)), with: .color(tint.opacity(0.22)))
        context.fill(Path(ellipseIn: box), with: .color(tint))
    }

    private func positions(in size: CGSize) -> [CGPoint] {
        guard let high = samples.max(), let low = samples.min() else { return [] }
        return samples.indices.map { index in
            let ratio = high == low ? 0.5 : CGFloat((samples[index] - low) / (high - low))
            let pos = samples.count < 2 ? 0.5 : CGFloat(index) / CGFloat(samples.count - 1)
            return CGPoint(x: 6 + pos * (size.width - 12), y: 5 + (1 - ratio) * (size.height - 10))
        }
    }
}

struct SignalFieldView: View {
    let loadFactor: CGFloat
    let compact: Bool
    let hovered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var lift: CGFloat {
        if reduceMotion { return 0 }
        return min(1, max(hovered ? 0.45 : 0.12, loadFactor))
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            LinearGradient(
                colors: [Color(red: 0.05, green: 0.11, blue: 0.15), Color(red: 0.07, green: 0.21, blue: 0.24)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            GeometryReader { proxy in
                let width = proxy.size.width * (compact ? 0.52 : 0.64)
                let center = UnitPoint(x: compact ? 0.88 : 0.78, y: 0.52)
                RadialGradient(
                    colors: [Color.teal.opacity(0.65), Color.cyan.opacity(0.18), .clear],
                    center: center,
                    startRadius: 0,
                    endRadius: width * 0.62
                )
                SignalStrands(lift: lift)
                    .drawingGroup()
                    .frame(width: width, height: proxy.size.height)
                    .mask {
                        LinearGradient(
                            colors: [.clear, .black, .black],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                    .offset(x: proxy.size.width - width)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.42), value: lift)
            }
            .opacity(contrast == .increased ? 0.52 : 1)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SignalStrands: View, Animatable {
    var lift: CGFloat

    nonisolated var animatableData: CGFloat {
        get { lift }
        set { lift = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [.mint, .teal, .cyan, .blue]),
                startPoint: .zero,
                endPoint: CGPoint(x: size.width, y: 0)
            )
            context.blendMode = .plusLighter
            for strand in 0...12 {
                let spread = CGFloat(strand) / 12
                let path = wave(in: size, spread: spread)
                context.opacity = 0.14 + 0.48 * pow(1 - Double(spread), 3)
                context.stroke(path, with: shading, lineWidth: strand == 0 ? 1.6 : 0.75)
            }
        }
    }

    private func wave(in size: CGSize, spread: CGFloat) -> Path {
        func pt(_ rx: CGFloat, _ ry: CGFloat) -> CGPoint {
            CGPoint(x: size.width * rx, y: size.height * (0.54 + ry))
        }
        let peak = 0.24 + lift * 0.12
        let bend = 0.18 * spread
        var path = Path()
        path.move(to: pt(0, 0.08))
        path.addCurve(to: pt(0.36, -0.16 + bend), control1: pt(0.18, 0.24 - bend), control2: pt(0.22, -0.32 + bend))
        path.addCurve(
            to: pt(0.70, peak - bend),
            control1: pt(0.48, -0.02 + bend),
            control2: pt(0.56, peak + 0.08 - bend)
        )
        path.addCurve(to: pt(1.08, -0.14 + bend), control1: pt(0.84, peak - 0.06), control2: pt(0.92, -0.44 + bend))
        return path
    }
}
