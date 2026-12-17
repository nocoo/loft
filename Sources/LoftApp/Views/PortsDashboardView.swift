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
            kpiRow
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
            .disabled(viewModel.isCleaningIdle)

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
        } else {
            Text("Waiting for initial telemetry snapshot…")
                .font(.system(size: 11.5))
                .foregroundStyle(LoftTheme.inkTertiary)
        }
    }

    private var kpiRow: some View {
        HStack(spacing: 12) {
            PopoverTelemetryGridView(viewModel: viewModel)
            caddyAndAlertsCard
        }
    }

    private var caddyAndAlertsCard: some View {
        let caddy = viewModel.snapshot?.caddyStatus ?? CaddyStatus()
        let online = viewModel.snapshot != nil && caddy.reachable
        let alertCount = viewModel.allAlerts.count
        return LoftBentoCard(padding: 11) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Ingress & Alerts", systemImage: "network")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkSecondary)
                    Spacer()
                    LoftStatusBadge(
                        text: online ? "Caddy Online" : "Caddy Offline",
                        tint: online ? LoftTheme.mint : LoftTheme.inkTertiary
                    )
                }
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Button(action: onOpenCaddy) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(online ? "\(caddy.routeCount)" : "—")
                                .font(.system(size: 22, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(LoftTheme.inkPrimary)
                            Text("routes")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(LoftTheme.inkSecondary)
                        }
                    }
                    .buttonStyle(.plain)

                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text("\(alertCount)")
                            .font(.system(size: 22, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(alertColor(count: alertCount))
                        Text("alerts")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LoftTheme.inkSecondary)
                    }
                }
                Text(viewModel.allAlerts.first?.message ?? "Port 443 \(caddy.listening443 ? "listening" : "inactive")")
                    .font(.system(size: 10.5))
                    .foregroundStyle(LoftTheme.inkTertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: 270)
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

                if items.isEmpty {
                    Text(viewModel.snapshot == nil ? "Scanning…" : "No matching processes.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(32)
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

    private func cleanConfirmBanner(candidates: Int) -> some View {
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

    private func noticeBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(LoftTheme.mint)
            Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(LoftTheme.inkPrimary)
            Spacer()
            Button("Dismiss") { viewModel.dismissCleanPreview() }.buttonStyle(.borderless)
        }
        .padding(10)
        .background(LoftTheme.mint.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func alertColor(count: Int) -> Color {
        if count == 0 { return LoftTheme.inkPrimary }
        return viewModel.hasCriticalAlert ? LoftTheme.coral : LoftTheme.amber
    }
}
