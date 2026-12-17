import LoftCore
import SwiftUI

struct PortsDashboardView: View {
    @Bindable var viewModel: LoftViewModel
    let onOpenServiceLogs: (ServiceDefinition) -> Void
    let onOpenCaddy: () -> Void
    let onOpenAddService: () -> Void
    let onSaveGroup: (ServiceGroup) -> Void

    var body: some View {
        let display = viewModel.popoverDisplayData()
        VStack(alignment: .leading, spacing: 14) {
            dashboardHeader
            kpiGrid
            if let preview = viewModel.cleanPreviewResult, preview.totalCandidates > 0 {
                cleanConfirmBanner(candidates: preview.totalCandidates)
            } else if let notice = viewModel.cleanStatusNotice {
                noticeBanner(notice)
            }
            PopoverControlsBarView(viewModel: viewModel, counts: display.counts)
            groupsTableCard(items: display.groups)
        }
        .padding(18)
    }

    private var dashboardHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("Ports & Process Activity")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(LoftTheme.inkPrimary)
                coverageSubtitle
            }
            Spacer()
            Button {
                Task { await viewModel.previewCleanIdleAgents() }
            } label: {
                Label(viewModel.isCleaningIdle ? "Checking…" : "Clean Idle Agents", systemImage: "sparkles")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.isCleaningIdle || viewModel.cleanPreviewResult != nil)

            Button(action: onOpenAddService) {
                Label("Add Service", systemImage: "plus")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderedProminent)
            .tint(LoftTheme.cobalt)
        }
    }

    @ViewBuilder
    private var coverageSubtitle: some View {
        switch viewModel.telemetryReadiness {
        case .loading:
            Text("Waiting for initial telemetry snapshot…")
                .font(.system(size: 11.5))
                .foregroundStyle(LoftTheme.inkTertiary)
        case .failed:
            Text(viewModel.scanError ?? "Initial telemetry scan failed.")
                .font(.system(size: 11.5))
                .foregroundStyle(LoftTheme.coral)
                .lineLimit(1)
        case .stale, .ready:
            if let cov = viewModel.snapshot?.coverage {
                if cov.globalProcessListTruncated || cov.truncatedFDCount > 0 {
                    Text("Partial scan: kernel list or descriptor limit truncated some processes.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LoftTheme.amber)
                } else if cov.inaccessiblePIDCount > 0 {
                    Text(
                        "\(viewModel.totalListeningPortCount) listening ports · "
                            + "\(cov.inaccessiblePIDCount) system PIDs restricted"
                    )
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(LoftTheme.inkTertiary)
                } else {
                    Text("\(viewModel.totalListeningPortCount) listening ports · complete user-space scan")
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(LoftTheme.inkTertiary)
                }
            }
        }
    }

    private var kpiGrid: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                PopoverTelemetryGridView(viewModel: viewModel)
                caddyIngressCard
                alertsSummaryCard
            }
            VStack(spacing: 10) {
                PopoverTelemetryGridView(viewModel: viewModel)
                HStack(spacing: 10) {
                    caddyIngressCard
                    alertsSummaryCard
                }
            }
        }
    }

    private var caddyIngressCard: some View {
        let status = caddyBadgeInfo()
        let caddy = viewModel.snapshot?.caddyStatus ?? CaddyStatus()
        let readyOrStale = viewModel.telemetryReadiness == .ready || viewModel.telemetryReadiness == .stale
        let hasValidSnapshot = readyOrStale && viewModel.config.caddy.enabled
        let routeText = hasValidSnapshot && caddy.reachable ? "\(caddy.routeCount)" : "—"
        return LoftBentoCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Caddy Ingress", systemImage: "network")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkSecondary)
                    Spacer()
                    LoftStatusBadge(text: status.label, tint: status.tint)
                }
                Button(action: onOpenCaddy) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(routeText)
                            .font(.system(size: 22, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(LoftTheme.inkPrimary)
                        Text("routes")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LoftTheme.inkSecondary)
                    }
                }
                .buttonStyle(.plain)
                Text(caddyCardFooter(caddy: caddy))
                    .font(.system(size: 10.5))
                    .foregroundStyle(LoftTheme.inkTertiary)
                    .lineLimit(1)
            }
        }
    }

    private func caddyCardFooter(caddy: CaddyStatus) -> String {
        if !viewModel.config.caddy.enabled { return "Caddy discovery disabled" }
        switch viewModel.telemetryReadiness {
        case .loading: return "Checking Caddy Admin API…"
        case .failed: return "Scan failed — Caddy status unknown"
        case .stale: return "Stale · Port 443 \(caddy.listening443 ? "listening" : "inactive")"
        case .ready: return "Port 443 \(caddy.listening443 ? "listening" : "inactive")"
        }
    }

    private var alertsSummaryCard: some View {
        let info = alertCardPresentation()
        return LoftBentoCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Active Alerts", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkSecondary)
                    Spacer()
                    LoftStatusBadge(text: info.badge, tint: info.tint)
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(info.valueText)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(info.valueColor)
                    Text("active")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkSecondary)
                }
                Text(info.footer)
                    .font(.system(size: 10.5))
                    .foregroundStyle(LoftTheme.inkTertiary)
                    .lineLimit(1)
            }
        }
    }

    private struct AlertCardPresentation {
        let badge: String
        let tint: Color
        let valueText: String
        let valueColor: Color
        let footer: String
    }

    private func alertCardPresentation() -> AlertCardPresentation {
        let count = viewModel.allAlerts.count
        switch viewModel.telemetryReadiness {
        case .loading:
            return AlertCardPresentation(
                badge: "Checking…",
                tint: LoftTheme.cobalt,
                valueText: "—",
                valueColor: LoftTheme.inkPrimary,
                footer: "Waiting for initial telemetry scan"
            )
        case .failed:
            return AlertCardPresentation(
                badge: "Unavailable",
                tint: LoftTheme.coral,
                valueText: "—",
                valueColor: LoftTheme.inkPrimary,
                footer: "Telemetry scan failed"
            )
        case .stale:
            return AlertCardPresentation(
                badge: "Stale",
                tint: LoftTheme.amber,
                valueText: "\(count)",
                valueColor: count == 0 ? LoftTheme.inkPrimary : LoftTheme.amber,
                footer: viewModel.allAlerts.first?.message ?? "Showing last snapshot"
            )
        case .ready:
            let tint = count == 0 ? LoftTheme.mint : (viewModel.hasCriticalAlert ? LoftTheme.coral : LoftTheme.amber)
            let badge = count == 0 ? "Clear" : (viewModel.hasCriticalAlert ? "Critical" : "Warning")
            return AlertCardPresentation(
                badge: badge,
                tint: tint,
                valueText: "\(count)",
                valueColor: count == 0 ? LoftTheme.inkPrimary : tint,
                footer: viewModel.allAlerts.first?.message ?? "No threshold or conflict alerts"
            )
        }
    }

    private func caddyBadgeInfo() -> (label: String, tint: Color) {
        if !viewModel.config.caddy.enabled { return ("Disabled", LoftTheme.inkTertiary) }
        switch viewModel.telemetryReadiness {
        case .loading: return ("Checking…", LoftTheme.cobalt)
        case .failed: return ("Failed", LoftTheme.coral)
        case .stale:
            return ("Stale", LoftTheme.amber)
        case .ready:
            let reachable = viewModel.snapshot?.caddyStatus.reachable == true
            return reachable ? ("Online", LoftTheme.mint) : ("Offline", LoftTheme.inkTertiary)
        }
    }

    private func groupsTableCard(items: [ServiceGroup]) -> some View {
        LoftBentoCard(padding: 8) {
            VStack(spacing: 0) {
                HStack(spacing: LoftMetrics.rowSpacing) {
                    Text("Process / Service")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("MEM")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(width: LoftMetrics.memColWidth, alignment: .trailing)
                    Text("CPU")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(width: LoftMetrics.cpuColWidth, alignment: .trailing)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

                Divider().overlay(LoftTheme.dividerColor)

                if viewModel.telemetryReadiness == .loading {
                    loadingTableState
                } else if viewModel.telemetryReadiness == .failed {
                    failedTableState
                } else if items.isEmpty {
                    Text("No matching processes.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(items) { group in
                                PopoverGroupCardView(
                                    group: group,
                                    viewModel: viewModel,
                                    onOpenLogs: onOpenServiceLogs,
                                    onSaveGroup: onSaveGroup
                                )
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var loadingTableState: some View {
        VStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Scanning ports & process trees…")
                .font(.system(size: 12))
                .foregroundStyle(LoftTheme.inkTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var failedTableState: some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 22))
                .foregroundStyle(LoftTheme.coral)
            Text(viewModel.scanError ?? "Telemetry scan failed.")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(LoftTheme.inkPrimary)
            Button("Retry Scan") {
                Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) }
            }
            .buttonStyle(.borderedProminent)
            .tint(LoftTheme.cobalt)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension PortsDashboardView {
    func cleanConfirmBanner(candidates: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles").foregroundStyle(LoftTheme.amber)
            Text("Stop \(candidates) agent process tree(s) idle for more than 4 hours?")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LoftTheme.inkPrimary)
            Spacer()
            Button("Cancel") { viewModel.dismissCleanPreview() }.buttonStyle(.borderless)
            Button("Confirm Clean") { Task { await viewModel.cleanIdleAgents(dryRun: false) } }
                .buttonStyle(.borderedProminent)
                .tint(LoftTheme.amber)
                .controlSize(.small)
        }
        .padding(10)
        .background(LoftTheme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    func noticeBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(LoftTheme.mint)
            Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(LoftTheme.inkPrimary)
            Spacer()
            Button("Dismiss") { viewModel.dismissCleanPreview() }.buttonStyle(.borderless)
        }
        .padding(10)
        .background(LoftTheme.mint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
