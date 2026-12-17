import LoftCore
import SwiftUI

struct PopoverHeroHeaderView: View {
    @Bindable var viewModel: LoftViewModel
    let onOpenAddService: () -> Void
    let onOpenDashboard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                HealthRingEmblem(
                    color: healthTint,
                    progress: viewModel.healthScore.map { Double($0) / 100.0 }
                )
                Text(viewModel.healthScore.map(String.init) ?? "—")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(LoftTheme.inkPrimary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(viewModel.healthLabel)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkPrimary)
                    if viewModel.telemetryReadiness == .stale {
                        let timeStr = viewModel.lastSuccessfulScanAt.map {
                            DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short)
                        } ?? "unknown"
                        Text("Stale · \(timeStr)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(LoftTheme.amber)
                    }
                }
                Spacer()
                toolbarButtons
            }
            metaPillsRow
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "System Health \(viewModel.healthScore.map(String.init) ?? "Unknown"), \(viewModel.healthLabel)"
        )
    }

    private var toolbarButtons: some View {
        HStack(spacing: 6) {
            LoftGhostIconButton(systemImage: "plus", help: "Add New Service", action: onOpenAddService)
            LoftGhostIconButton(systemImage: "arrow.clockwise", help: "Refresh Scan") {
                Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) }
            }
            LoftGhostIconButton(
                systemImage: "macwindow",
                help: "Open Full Dashboard",
                action: onOpenDashboard
            )
        }
    }

    private var metaPillsRow: some View {
        let portLabel = viewModel.snapshot == nil ? "— Ports" : "\(viewModel.totalListeningPortCount) Ports"
        let managedLabel = "\(viewModel.managedRunningCount)/\(viewModel.managedTotalCount) Managed"
        let alertCount = viewModel.allAlerts.count
        return HStack(spacing: 6) {
            LoftMetaPill(text: portLabel, icon: "dot.radiowaves.left.and.right")
            LoftMetaPill(text: managedLabel, icon: "square.stack.3d.up")
            if alertCount > 0 {
                LoftMetaPill(
                    text: "\(alertCount) Alert\(alertCount == 1 ? "" : "s")",
                    icon: "exclamationmark.triangle.fill",
                    tint: viewModel.hasCriticalAlert ? LoftTheme.coral : LoftTheme.amber
                )
            }
            Spacer()
        }
    }

    private var healthTint: Color {
        switch viewModel.telemetryReadiness {
        case .loading: return LoftTheme.cobalt
        case .failed: return LoftTheme.coral
        case .stale, .ready:
            guard let score = viewModel.healthScore else { return LoftTheme.inkTertiary }
            if score >= 90 && viewModel.telemetryReadiness == .ready { return LoftTheme.mint }
            if score >= 65 { return LoftTheme.amber }
            return LoftTheme.coral
        }
    }
}

struct PopoverTelemetryGridView: View {
    @Bindable var viewModel: LoftViewModel

    var body: some View {
        HStack(spacing: 10) {
            memoryCard
            cpuCard
        }
    }

    private var memoryCard: some View {
        let hasData = viewModel.snapshot != nil
        let activeBytes = viewModel.activeTotalFootprintBytes
        let parts = hasData ? splitByteDisplay(activeBytes) : (value: "—", unit: "")
        let status = memoryStatus(hasData: hasData)
        let peakText = hasData ? CLIJSON.formatBytes(viewModel.peakFootprintBytes) : "—"
        let trees = viewModel.telemetryTreeCount

        return LoftBentoCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Dev/Svc Mem", systemImage: "memorychip")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkSecondary)
                    Spacer()
                    LoftStatusBadge(text: status.label, tint: status.tint)
                }
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(parts.value)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(LoftTheme.inkPrimary)
                    if !parts.unit.isEmpty {
                        Text(parts.unit)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LoftTheme.inkSecondary)
                    }
                }
                SegmentedBarSparkline(
                    samples: viewModel.memoryHistoryBytes.map { Double($0) },
                    peakHint: Double(max(viewModel.peakFootprintBytes, 256 * 1024 * 1024)),
                    accent: status.chartColor
                )
                Text("Peak \(peakText) · \(trees) tree\(trees == 1 ? "" : "s")")
                    .font(.system(size: 10.5))
                    .foregroundStyle(LoftTheme.inkTertiary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    private var cpuCard: some View {
        let cpu = viewModel.telemetryCPUPercent
        let status = cpuStatus(percent: cpu)
        let cpuText = cpu.map { String(format: "%.1f", $0) } ?? "—"

        return LoftBentoCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Dev/Svc CPU", systemImage: "cpu")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkSecondary)
                    Spacer()
                    LoftStatusBadge(text: status.label, tint: status.tint)
                }
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(cpuText)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(LoftTheme.inkPrimary)
                    if cpu != nil {
                        Text("%")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LoftTheme.inkSecondary)
                    }
                }
                AreaLineSparkline(
                    samples: viewModel.cpuHistoryPercent,
                    maxValueHint: 50.0,
                    lineColor: status.chartColor
                )
                topCPUFooter(hasCPUSample: cpu != nil)
            }
        }
    }

    @ViewBuilder
    private func topCPUFooter(hasCPUSample: Bool) -> some View {
        if let top = viewModel.topCPUGroup, let pct = top.totalCPUPercent {
            HStack(spacing: 3) {
                Text("Top:")
                    .foregroundStyle(LoftTheme.inkTertiary)
                Text(top.title)
                    .foregroundStyle(LoftTheme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(String(format: "· %.1f%%", pct))
                    .foregroundStyle(LoftTheme.inkTertiary)
                    .monospacedDigit()
                    .fixedSize()
            }
            .font(.system(size: 10.5))
            .help("Highest CPU: \(top.title) (\(String(format: "%.1f%%", pct)))")
        } else {
            Text(hasCPUSample ? "No active CPU load" : "Sampling CPU…")
                .font(.system(size: 10.5))
                .foregroundStyle(LoftTheme.inkTertiary)
                .lineLimit(1)
        }
    }

    private func splitByteDisplay(_ bytes: UInt64) -> (value: String, unit: String) {
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= 1024 {
            return (String(format: "%.2f", mb / 1024), "GB")
        }
        return (String(format: "%.0f", mb), "MB")
    }

    private struct TelemetryBadgeStyle {
        let label: String
        let tint: Color
        let chartColor: Color
    }

    private func memoryStatus(hasData: Bool) -> TelemetryBadgeStyle {
        guard hasData else {
            return TelemetryBadgeStyle(label: "Pending", tint: LoftTheme.inkTertiary, chartColor: LoftTheme.cobaltChart)
        }
        if viewModel.hasActiveCriticalMemoryAlert {
            return TelemetryBadgeStyle(label: "Alert", tint: LoftTheme.coral, chartColor: LoftTheme.coral)
        }
        if viewModel.hasActiveMemoryAlert {
            return TelemetryBadgeStyle(label: "Warn", tint: LoftTheme.amber, chartColor: LoftTheme.amber)
        }
        return TelemetryBadgeStyle(label: "Normal", tint: LoftTheme.mint, chartColor: LoftTheme.cobaltChart)
    }

    private func cpuStatus(percent: Double?) -> TelemetryBadgeStyle {
        switch viewModel.telemetryCPUCoverage {
        case .unavailable:
            return TelemetryBadgeStyle(
                label: "Sampling",
                tint: LoftTheme.inkTertiary,
                chartColor: LoftTheme.cobaltChart
            )
        case let .partial(sampled, total):
            return TelemetryBadgeStyle(
                label: "Part \(sampled)/\(total)",
                tint: LoftTheme.amber,
                chartColor: LoftTheme.amber
            )
        case .complete:
            guard let percent else {
                return TelemetryBadgeStyle(
                    label: "Sampling",
                    tint: LoftTheme.inkTertiary,
                    chartColor: LoftTheme.cobaltChart
                )
            }
            if percent >= Double(viewModel.config.alerts.cpuWarnPercent) {
                return TelemetryBadgeStyle(label: "Spike", tint: LoftTheme.coral, chartColor: LoftTheme.coral)
            }
            if percent >= 5.0 {
                return TelemetryBadgeStyle(label: "Active", tint: LoftTheme.cobalt, chartColor: LoftTheme.cobaltChart)
            }
            return TelemetryBadgeStyle(label: "Calm", tint: LoftTheme.mint, chartColor: LoftTheme.cobaltChart)
        }
    }
}

struct PopoverControlsBarView: View {
    @Bindable var viewModel: LoftViewModel
    let counts: [PopoverFilter: Int]
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                searchWell
                sortMenu
                focusSearchShortcutButton
            }
            filterPills
        }
    }

    private var focusSearchShortcutButton: some View {
        Button { isSearchFocused = true } label: { EmptyView() }
            .frame(width: 0, height: 0)
            .opacity(0)
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityHidden(true)
    }

    private var searchWell: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(LoftTheme.inkTertiary)
            TextField("Filter project, port, domain, PID...", text: $viewModel.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(LoftTheme.inkPrimary)
                .focused($isSearchFocused)
                .onExitCommand {
                    if !viewModel.searchText.isEmpty { viewModel.searchText = "" }
                    isSearchFocused = false
                }
            if !viewModel.searchText.isEmpty {
                Button { viewModel.searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LoftTheme.inkTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear Search (Esc)")
                .accessibilityLabel("Clear Search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            LoftTheme.wellSurface,
            in: RoundedRectangle(cornerRadius: LoftMetrics.wellRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LoftMetrics.wellRadius, style: .continuous)
                .strokeBorder(LoftTheme.cardBorder, lineWidth: 1)
        )
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort Order", selection: $viewModel.sortOrder) {
                Text("Memory ↓").tag(SortOption.memoryDesc)
                Text("CPU ↓").tag(SortOption.cpuDesc)
                Text("Port ↑").tag(SortOption.portAsc)
                Text("Name A–Z").tag(SortOption.nameAsc)
                Text("Uptime ↓").tag(SortOption.uptimeDesc)
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(LoftTheme.inkSecondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: LoftMetrics.wellRadius, style: .continuous)
                        .fill(LoftTheme.wellSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: LoftMetrics.wellRadius, style: .continuous)
                        .strokeBorder(LoftTheme.cardBorder, lineWidth: 1)
                )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Sort Processes")
        .accessibilityLabel("Sort Processes")
    }

    private var filterPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(PopoverFilter.allCases, id: \.self) { filter in
                    let isSelected = viewModel.selectedPopoverFilter == filter
                    let count = counts[filter] ?? 0
                    Button { viewModel.selectedPopoverFilter = filter } label: {
                        HStack(spacing: 4) {
                            Text(filter.label)
                            Text("\(count)")
                                .monospacedDigit()
                                .foregroundStyle(isSelected ? LoftTheme.cobalt : LoftTheme.inkTertiary)
                        }
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? LoftTheme.cobalt : LoftTheme.inkSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(isSelected ? LoftTheme.cobalt.opacity(0.16) : LoftTheme.pillSurface)
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                isSelected ? LoftTheme.cobalt.opacity(0.35) : Color.clear,
                                lineWidth: 0.75
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(filter.label), \(count)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }
}
