import LoftCore
import SwiftUI

struct PortsPageView: View {
    @Bindable var viewModel: LoftViewModel
    @Binding var inspectedGroup: ServiceGroup?
    let onOpenServiceLogs: (ServiceDefinition) -> Void
    let onEditService: (ServiceDefinition) -> Void
    let onOpenCaddy: () -> Void
    let onOpenAddService: () -> Void
    let onOpenDiscover: () -> Void
    let onSaveGroup: (ServiceGroup) -> Void

    @FocusState private var searchFocused: Bool
    @State private var heroHovered = false

    var body: some View {
        let display = viewModel.popoverDisplayData()
        VStack(alignment: .leading, spacing: 14) {
            headerSection(hiddenSystem: display.hiddenSystemCount)
            telemetryStrip
            discoveryBannerIfNeeded
            cleanBannerIfNeeded
            filterControls(display: display)
            processTable(items: display.groups)
        }
        .background(
            Button { searchFocused = true } label: { EmptyView() }
                .frame(width: 0, height: 0)
                .opacity(0)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityHidden(true)
        )
        .sheet(item: $inspectedGroup) { target in
            ProcessGroupDetailSheetView(
                initialGroup: target,
                viewModel: viewModel,
                onOpenLogs: onOpenServiceLogs,
                onEditService: onEditService,
                onSaveGroup: onSaveGroup
            )
        }
    }

    private func headerSection(hiddenSystem: Int) -> some View {
        PageHeader("Ports & Activity", subtitle: coverageSubtitle(hiddenSystem: hiddenSystem)) {
            Button {
                Task { await viewModel.previewCleanIdleAgents() }
            } label: {
                Label(viewModel.isCleaningIdle ? "Checking…" : "Clean Idle", systemImage: "sparkles")
            }
            .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
            .disabled(viewModel.isCleaningIdle || viewModel.cleanPreviewResult != nil)

            Button(action: onOpenAddService) {
                Label("Register Service", systemImage: "plus")
            }
            .buttonStyle(LoftButtonStyle(role: .primary, compact: true))

            ToolbarAction(
                title: "Refresh Telemetry (⌘R)",
                symbol: "arrow.clockwise",
                feedback: { ToolbarFeedback(symbol: "arrow.clockwise", color: LoftPalette.accent, spins: true) },
                action: { Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) } }
            )
        }
    }

    private var telemetryStrip: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) {
                healthSummaryCard
                    .frame(width: 286)
                    .frame(maxHeight: .infinity)
                TelemetryTrendsView(viewModel: viewModel, compact: false)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 15)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .loftSurface()
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 12) {
                healthSummaryCard
                TelemetryTrendsView(viewModel: viewModel, compact: false)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 15)
                    .loftSurface()
            }
        }
    }

    private var healthSummaryCard: some View {
        let scoreText = viewModel.healthScore.map(String.init) ?? "—"
        let load = min(1.0, CGFloat(viewModel.totalActiveCPUPercent / 60.0))
        let caddy = viewModel.snapshot?.caddyStatus ?? CaddyStatus()
        let caddyText = !viewModel.config.caddy.enabled
            ? "Caddy off"
            : (caddy.reachable ? "\(caddy.routeCount) routes" : "Caddy offline")
        let alertsCount = viewModel.allAlerts.count

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle()
                    .fill(healthDot)
                    .frame(width: 8, height: 8)
                    .shadow(color: healthDot.opacity(0.65), radius: 4, y: 1)
                Text(scoreText)
                    .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                Text(viewModel.healthLabel)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.88))
                Spacer()
            }
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                Button(action: onOpenCaddy) {
                    Label(caddyText, systemImage: "network")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(.white.opacity(0.16), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(PressFeedback())

                Text(alertsCount == 0 ? "0 alerts" : "\(alertsCount) alert\(alertsCount == 1 ? "" : "s")")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(
                        alertsCount == 0 ? Color.white.opacity(0.12) : Color.orange.opacity(0.30),
                        in: Capsule()
                    )
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { SignalFieldView(loadFactor: load, compact: false, hovered: heroHovered) }
        .clipShape(.rect(cornerRadius: LoftPalette.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LoftPalette.cardRadius, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 0.7)
        }
        .onHover { heroHovered = $0 }
    }

    @ViewBuilder
    private var discoveryBannerIfNeeded: some View {
        if !viewModel.discoveredCandidates.isEmpty && !viewModel.discoveryPromptDismissed {
            let count = viewModel.discoveredCandidates.count
            let dir = viewModel.config.discovery.scanDirectories.first ?? "~/workspace/personal"
            HStack(spacing: 10) {
                Image(systemName: "sparkle.magnifyingglass").foregroundStyle(LoftPalette.accent)
                Text("Found \(count) unregistered service candidate\(count == 1 ? "" : "s") in \(dir).")
                    .font(LoftPalette.label)
                Spacer()
                Button("Review & Register…", action: onOpenDiscover)
                    .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
                Button("Dismiss") { viewModel.dismissDiscoveryPrompt() }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(LoftPalette.accent.opacity(0.11), in: .rect(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(LoftPalette.accent.opacity(0.28), lineWidth: 0.7)
            }
        }
    }

    @ViewBuilder
    private var cleanBannerIfNeeded: some View {
        if let preview = viewModel.cleanPreviewResult, preview.totalCandidates > 0 {
            HStack(spacing: 10) {
                Image(systemName: "sparkles").foregroundStyle(LoftPalette.caution)
                Text("Stop \(preview.totalCandidates) agent process tree(s) idle for more than 4 hours?")
                    .font(LoftPalette.label)
                Spacer()
                Button("Cancel") { viewModel.dismissCleanPreview() }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                Button("Confirm Clean") { Task { await viewModel.cleanIdleAgents(dryRun: false) } }
                    .buttonStyle(LoftButtonStyle(role: .caution, compact: true))
                    .disabled(viewModel.isCleaningIdle)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(LoftPalette.caution.opacity(0.13), in: .rect(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(LoftPalette.caution.opacity(0.28), lineWidth: 0.7)
            }
        } else if let notice = viewModel.cleanStatusNotice {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(LoftPalette.success)
                Text(notice).font(LoftPalette.label)
                Spacer()
                Button("Dismiss") { viewModel.dismissCleanPreview() }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(LoftPalette.success.opacity(0.12), in: .rect(cornerRadius: 13, style: .continuous))
        }
    }

    private var sortOptions: [(value: SortOption, title: String)] {
        [
            (.importance, "Priority"),
            (.memoryDesc, "Memory"),
            (.cpuDesc, "CPU"),
            (.portAsc, "Port"),
            (.nameAsc, "Name A–Z"),
            (.uptimeDesc, "Uptime")
        ]
    }

    private func filterOptions(counts: [PopoverFilter: Int]) -> [LoftSegmentOption<PopoverFilter>] {
        PopoverFilter.allCases.map { filter in
            LoftSegmentOption(value: filter, title: filter.label, count: counts[filter] ?? 0)
        }
    }

    private func filterControls(display: PopoverDisplayData) -> some View {
        let segments = filterOptions(counts: display.counts)
        let sortBinding = Binding(
            get: { viewModel.sortOrder },
            set: { viewModel.applySortOption($0) }
        )
        return VStack(spacing: 8) {
            HStack(spacing: 10) {
                LoftSearchField(
                    placeholder: "Filter project, port, domain, PID… (⌘F)",
                    text: $viewModel.searchText,
                    height: LoftPalette.compactControlHeight,
                    isFocused: $searchFocused
                )
                LoftSelectMenu(
                    title: "Sort Order",
                    options: sortOptions,
                    selection: sortBinding,
                    width: 132,
                    compact: true
                )
                SortDirectionButton(ascending: viewModel.sortAscending) {
                    viewModel.toggleSort(by: viewModel.sortOrder)
                }
                systemToggleButton(hiddenCount: display.hiddenSystemCount)
            }
            LoftSegmentedPicker(options: segments, selection: $viewModel.selectedPopoverFilter, minHeight: 30)
        }
    }

    private func systemToggleButton(hiddenCount: Int) -> some View {
        let active = viewModel.showSystemProcesses
        let title = active ? "Hide System" : (hiddenCount > 0 ? "Show System (\(hiddenCount))" : "Show System")
        return Button {
            viewModel.setShowSystemProcesses(!viewModel.showSystemProcesses)
        } label: {
            Label(title, systemImage: active ? "eye.slash" : "eye")
                .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                .foregroundStyle(active ? LoftPalette.accent : LoftPalette.detail)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 13)
                .frame(height: LoftPalette.compactControlHeight)
                .background(
                    active ? LoftPalette.accent.opacity(0.14) : LoftPalette.surface.opacity(0.9),
                    in: .rect(cornerRadius: 12, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(active ? LoftPalette.accent.opacity(0.38) : LoftPalette.edge, lineWidth: 0.8)
                }
                .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
                .contentShape(.rect(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressFeedback())
    }

    private func processTable(items: [ServiceGroup]) -> some View {
        VStack(spacing: 0) {
            processTableHeader
            Divider()
            tableRows(items: items)
        }
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .loftSurface()
    }
}

private extension PortsPageView {
    var processTableHeader: some View {
        HStack(spacing: 7) {
            SortableColumnHeader(
                title: viewModel.sortOrder == .nameAsc ? "Name" : "Priority / Process",
                active: viewModel.sortOrder == .importance || viewModel.sortOrder == .nameAsc,
                ascending: viewModel.sortAscending,
                alignment: .leading
            ) { viewModel.toggleSort(by: viewModel.sortOrder == .nameAsc ? .nameAsc : .importance) }
                .frame(maxWidth: .infinity, alignment: .leading)

            SortableColumnHeader(
                title: "PORTS",
                active: viewModel.sortOrder == .portAsc,
                ascending: viewModel.sortAscending,
                alignment: .trailing
            ) { viewModel.toggleSort(by: .portAsc) }
                .frame(width: LoftPalette.portColWidth, alignment: .trailing)

            SortableColumnHeader(
                title: "MEM",
                active: viewModel.sortOrder == .memoryDesc,
                ascending: viewModel.sortAscending,
                alignment: .trailing
            ) { viewModel.toggleSort(by: .memoryDesc) }
                .frame(width: LoftPalette.memColWidth, alignment: .trailing)

            SortableColumnHeader(
                title: "CPU",
                active: viewModel.sortOrder == .cpuDesc,
                ascending: viewModel.sortAscending,
                alignment: .trailing
            ) { viewModel.toggleSort(by: .cpuDesc) }
                .frame(width: LoftPalette.cpuColWidth, alignment: .trailing)

            SortableColumnHeader(
                title: "UPTIME",
                active: viewModel.sortOrder == .uptimeDesc,
                ascending: viewModel.sortAscending,
                alignment: .trailing
            ) { viewModel.toggleSort(by: .uptimeDesc) }
                .frame(width: LoftPalette.uptimeColWidth, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    @ViewBuilder
    func tableRows(items: [ServiceGroup]) -> some View {
        if viewModel.telemetryReadiness == .loading {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Scanning ports & process trees…").font(LoftPalette.caption).foregroundStyle(LoftPalette.detail)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.telemetryReadiness == .failed {
            failedScanPlaceholder
        } else if items.isEmpty {
            let emptyMsg = viewModel.searchText.isEmpty
                ? "No matching processes in this scope."
                : "No matches for \"\(viewModel.searchText)\"."
            VStack(spacing: 8) {
                Image(systemName: "tray").font(.system(size: 22)).foregroundStyle(LoftPalette.muted)
                Text(emptyMsg).font(LoftPalette.label).foregroundStyle(LoftPalette.detail)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(items) { group in
                        ProcessGroupRowView(
                            group: group,
                            viewModel: viewModel,
                            showExtendedColumns: true,
                            onOpenLogs: onOpenServiceLogs,
                            onEditService: onEditService,
                            onInspectGroup: { inspectedGroup = $0 },
                            onSaveGroup: onSaveGroup
                        )
                    }
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 4)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    var failedScanPlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 24))
                .foregroundStyle(LoftPalette.danger)
            Text(viewModel.scanError ?? "Telemetry scan failed.")
                .font(LoftPalette.label)
            Button("Retry Scan") {
                Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) }
            }
            .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    func coverageSubtitle(hiddenSystem: Int) -> String {
        switch viewModel.telemetryReadiness {
        case .loading:
            return "Awaiting initial telemetry snapshot…"
        case .failed:
            return viewModel.scanError ?? "Telemetry scan failed"
        case .stale, .ready:
            let ports = viewModel.totalListeningPortCount
            let managed = "\(viewModel.managedRunningCount)/\(viewModel.managedTotalCount)"
            var parts = ["\(ports) listening ports", "\(managed) managed active"]
            if hiddenSystem > 0 && !viewModel.showSystemProcesses {
                parts.append("\(hiddenSystem) system hidden")
            }
            if let cov = viewModel.snapshot?.coverage, cov.inaccessiblePIDCount > 0 {
                parts.append("\(cov.inaccessiblePIDCount) restricted")
            }
            return parts.joined(separator: " · ")
        }
    }

    var healthDot: Color {
        guard let score = viewModel.healthScore, viewModel.telemetryReadiness != .failed else {
            return viewModel.telemetryReadiness == .failed ? .pink : .cyan
        }
        if score >= 90 && viewModel.telemetryReadiness == .ready { return .mint }
        return score >= 65 ? .orange : .pink
    }
}
