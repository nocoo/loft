import LoftCore
import SwiftUI

struct PopoverHeroHeaderView: View {
    @Bindable var viewModel: LoftViewModel
    let onOpenMainWindow: (MainWindowTab) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                HealthRingEmblem(color: healthTint)
                Text("\(viewModel.healthScore)")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(LoftTheme.inkPrimary)
                Text(viewModel.healthLabel)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(LoftTheme.inkSecondary)
                Spacer()
                toolbarButtons
            }
            metaPillsRow
        }
    }

    private var toolbarButtons: some View {
        HStack(spacing: 6) {
            LoftGhostIconButton(systemImage: "plus", help: "Add Managed Service") {
                onOpenMainWindow(.services)
            }
            LoftGhostIconButton(systemImage: "arrow.clockwise", help: "Refresh Scan") {
                Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) }
            }
            LoftGhostIconButton(
                systemImage: "arrow.up.left.and.arrow.down.right",
                help: "Open Full Dashboard"
            ) {
                onOpenMainWindow(.allPorts)
            }
            LoftGhostIconButton(systemImage: "gearshape", help: "Settings") {
                onOpenMainWindow(.settings)
            }
        }
    }

    private var metaPillsRow: some View {
        let caddy = viewModel.snapshot?.caddyStatus ?? CaddyStatus()
        let memText = CLIJSON.formatBytes(viewModel.activeTotalFootprintBytes)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                LoftMetaPill(text: "\(viewModel.totalListeningPortCount) Ports", icon: "dot.radiowaves.left.and.right")
                LoftMetaPill(
                    text: "\(viewModel.managedRunningCount)/\(viewModel.managedTotalCount) Managed",
                    icon: "square.stack.3d.up"
                )
                LoftMetaPill(text: memText, icon: "memorychip")
                LoftMetaPill(
                    text: caddy.reachable ? "Caddy · \(caddy.routeCount)" : "Caddy Offline",
                    icon: "network",
                    tint: caddy.reachable ? LoftTheme.mint : LoftTheme.inkTertiary
                )
            }
        }
    }

    private var healthTint: Color {
        if viewModel.healthScore >= 90 { return LoftTheme.mint }
        if viewModel.healthScore >= 65 { return LoftTheme.amber }
        return LoftTheme.coral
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
        let activeBytes = viewModel.activeTotalFootprintBytes
        let parts = splitByteDisplay(activeBytes)
        let status = memoryStatus(bytes: activeBytes)
        let memSamples = viewModel.memoryHistoryBytes.map { Double($0) }
        let peakText = CLIJSON.formatBytes(viewModel.peakFootprintBytes)
        let treeCount = viewModel.snapshot?.groups.flatMap(\.trees).count ?? 0

        return LoftBentoCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Memory", systemImage: "memorychip")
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
                    Text(parts.unit)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkSecondary)
                }
                SegmentedBarSparkline(
                    samples: memSamples.isEmpty ? [Double(activeBytes)] : memSamples,
                    peakHint: Double(max(viewModel.peakFootprintBytes, 256 * 1024 * 1024)),
                    accent: status.tint == LoftTheme.mint ? LoftTheme.cobalt : status.tint
                )
                Text("Peak \(peakText) · \(treeCount) trees")
                    .font(.system(size: 10.5))
                    .foregroundStyle(LoftTheme.inkTertiary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    private var cpuCard: some View {
        let cpu = viewModel.totalActiveCPUPercent
        let status = cpuStatus(percent: cpu)
        let topText: String = if let top = viewModel.topCPUGroup {
            String(format: "Top: %@ · %.1f%%", top.title, top.totalCPUPercent ?? 0)
        } else {
            "No active CPU load"
        }

        return LoftBentoCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("CPU Load", systemImage: "cpu")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkSecondary)
                    Spacer()
                    LoftStatusBadge(text: status.label, tint: status.tint)
                }
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text(String(format: "%.1f", cpu))
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(LoftTheme.inkPrimary)
                    Text("%")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkSecondary)
                }
                AreaLineSparkline(
                    samples: viewModel.cpuHistoryPercent,
                    maxValueHint: 50.0,
                    lineColor: status.tint == LoftTheme.inkSecondary ? LoftTheme.cobalt : status.tint
                )
                Text(topText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(LoftTheme.inkTertiary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }

    private func splitByteDisplay(_ bytes: UInt64) -> (value: String, unit: String) {
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= 1024 {
            return (String(format: "%.2f", mb / 1024), "GB")
        }
        return (String(format: "%.0f", mb), "MB")
    }

    private func memoryStatus(bytes: UInt64) -> (label: String, tint: Color) {
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= Double(viewModel.config.alerts.memoryCriticalMB) { return ("Critical", LoftTheme.coral) }
        if mb >= Double(viewModel.config.alerts.memoryWarnMB) { return ("Elevated", LoftTheme.amber) }
        return ("Normal", LoftTheme.mint)
    }

    private func cpuStatus(percent: Double) -> (label: String, tint: Color) {
        if percent >= Double(viewModel.config.alerts.cpuWarnPercent) { return ("Spike", LoftTheme.coral) }
        if percent >= 5.0 { return ("Active", LoftTheme.cobalt) }
        return ("Calm", LoftTheme.mint)
    }
}

struct PopoverControlsBarView: View {
    @Bindable var viewModel: LoftViewModel

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                searchWell
                sortMenu
            }
            filterPills
        }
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
            if !viewModel.searchText.isEmpty {
                Button { viewModel.searchText = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LoftTheme.inkTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear Search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(LoftTheme.wellSurface, in: RoundedRectangle(cornerRadius: LoftTheme.wellRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LoftTheme.wellRadius, style: .continuous)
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
                    RoundedRectangle(cornerRadius: LoftTheme.wellRadius, style: .continuous)
                        .fill(LoftTheme.wellSurface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: LoftTheme.wellRadius, style: .continuous)
                        .strokeBorder(LoftTheme.cardBorder, lineWidth: 1)
                )
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Sort Processes")
    }

    private var filterPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(PopoverFilter.allCases, id: \.self) { filter in
                    let isSelected = viewModel.selectedPopoverFilter == filter
                    let count = viewModel.groupCount(for: filter)
                    Button { viewModel.selectedPopoverFilter = filter } label: {
                        HStack(spacing: 4) {
                            Text(filter.label)
                            Text("\(count)")
                                .monospacedDigit()
                                .opacity(isSelected ? 0.9 : 0.65)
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
                }
            }
        }
    }
}
