import AppKit
import LoftCore
import SwiftUI

struct PopoverGroupCardView: View {
    let group: ServiceGroup
    let viewModel: LoftViewModel
    let onOpenLogs: (ServiceDefinition) -> Void
    let onSaveGroup: (ServiceGroup) -> Void

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            mainRow
            if isExpanded {
                PopoverGroupExpandedView(group: group, viewModel: viewModel)
            }
            if let token = viewModel.pendingForceTokens[group.projectKey],
               group.serviceState != .stopped,
               !group.trees.isEmpty {
                PopoverGroupForceBannerView(group: group, token: token, viewModel: viewModel)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: LoftMetrics.rowRadius, style: .continuous)
                .fill(isHovered ? LoftTheme.rowHoverSurface : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if reduceMotion { isHovered = hovering } else {
                withAnimation(.easeOut(duration: 0.14)) { isHovered = hovering }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilitySummary)
    }

    private var mainRow: some View {
        HStack(spacing: LoftMetrics.rowSpacing) {
            LoftGroupIconView(descriptor: group.logo, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(group.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(group.title)
                    modeOrOriginPill
                }
                subtitleRouteAndPorts
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            trailingControls
            Text(CLIJSON.formatBytes(group.totalFootprintBytes))
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(memoryColor)
                .frame(width: LoftMetrics.memColWidth, alignment: .trailing)
            Text(cpuFormatted)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .foregroundStyle(cpuColor)
                .frame(width: LoftMetrics.cpuColWidth, alignment: .trailing)
        }
    }

    private var trailingControls: some View {
        let isStopping = viewModel.stoppingTargets.contains(group.projectKey)
        return HStack(spacing: 2) {
            if let primary = primaryQuickAction(isStopping: isStopping) {
                Button {
                    primary.action()
                } label: {
                    Image(systemName: primary.symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(primary.tint)
                        .frame(width: 22, height: 22)
                        .background(LoftTheme.pillSurface, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .disabled(isStopping)
                .help(primary.help)
                .accessibilityLabel("\(primary.help) \(group.title)")
            }
            actionMenu(isStopping: isStopping)
        }
    }

    private struct QuickActionSpec {
        let symbol: String
        let tint: Color
        let help: String
        let action: () -> Void
    }

    private func primaryQuickAction(isStopping: Bool) -> QuickActionSpec? {
        if let svc = group.serviceDefinition {
            let status = ServiceStatusPresentation.resolve(
                state: group.serviceState,
                hasSnapshot: viewModel.snapshot != nil
            )
            if status.canStart {
                return QuickActionSpec(symbol: "play.fill", tint: LoftTheme.cobalt, help: "Start") {
                    Task { await viewModel.startService(id: svc.id) }
                }
            }
            if status.canStop {
                return QuickActionSpec(
                    symbol: isStopping ? "hourglass" : "stop.fill",
                    tint: LoftTheme.coral,
                    help: isStopping ? "Stopping…" : "Stop"
                ) {
                    Task { await viewModel.stopGroup(group) }
                }
            }
            return nil
        }
        if group.section == .dev {
            return QuickActionSpec(
                symbol: isStopping ? "hourglass" : "stop.fill",
                tint: LoftTheme.coral,
                help: isStopping ? "Stopping…" : "Stop"
            ) {
                Task { await viewModel.stopGroup(group) }
            }
        }
        return nil
    }

    private func actionMenu(isStopping: Bool) -> some View {
        let status = ServiceStatusPresentation.resolve(
            state: group.serviceState,
            hasSnapshot: viewModel.snapshot != nil
        )
        return Menu {
            if let svc = group.serviceDefinition {
                if status.canStart {
                    Button("Start Service") { Task { await viewModel.startService(id: svc.id) } }
                } else if status.canStop {
                    Button("View Logs") { onOpenLogs(svc) }
                    if status.canTakeover {
                        Button("Takeover & Restart") {
                            Task { await viewModel.restartService(id: svc.id, takeover: true) }
                        }
                    } else if status.canRestart {
                        Button("Restart Service") { Task { await viewModel.restartService(id: svc.id) } }
                    }
                    Button("Stop Service") { Task { await viewModel.stopGroup(group) } }
                        .disabled(isStopping)
                } else {
                    Button("Inspect in Main Window") { onOpenLogs(svc) }
                }
            } else if group.section == .dev {
                Button("Save as Loft Service…") { onSaveGroup(group) }
                Button("Stop Process Tree") { Task { await viewModel.stopGroup(group) } }
                    .disabled(isStopping)
            }
            if !group.trees.isEmpty {
                Divider()
                Button(isExpanded ? "Hide Process Tree" : "Inspect Process Tree") {
                    viewModel.toggleExpanded(groupKey: group.projectKey)
                }
            }
            routeAndPortMenuItems
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isHovered ? LoftTheme.inkPrimary : LoftTheme.inkSecondary)
                .frame(width: 22, height: 22)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Actions for \(group.title)")
        .accessibilityLabel("Actions for \(group.title)")
    }

    @ViewBuilder
    private var routeAndPortMenuItems: some View {
        if !group.caddyRoutes.isEmpty || !group.listeningSockets.isEmpty {
            Divider()
        }
        ForEach(group.caddyRoutes, id: \.self) { route in
            if let urlStr = route.clickableURL, let url = URL(string: urlStr) {
                Button("Open \(route.host)") { NSWorkspace.shared.open(url) }
                Button("Copy \(urlStr)") { copyToClipboard(urlStr) }
            }
        }
        ForEach(group.listeningSockets, id: \.port) { sock in
            Button("Copy Port :\(sock.port)") { copyToClipboard(":\(sock.port)") }
        }
        if let cwd = group.project?.rootPath ?? group.trees.first?.root.cwd {
            Button("Reveal Folder in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
            }
        }
    }

    @ViewBuilder
    private var modeOrOriginPill: some View {
        if let svc = group.serviceDefinition {
            let isLaunchd = svc.mode == .launchd
            let baseTint = isLaunchd ? LoftTheme.indigo : LoftTheme.cobalt
            let base = isLaunchd ? "Launchd" : "Loft"
            let status = ServiceStatusPresentation.resolve(
                state: group.serviceState,
                hasSnapshot: viewModel.snapshot != nil
            )
            let suffix = status.needsAttention ? " · \(status.label)"
                : (group.serviceState == .stopped ? " · Off" : "")
            let pillTint = status.needsAttention ? status.tint
                : (group.serviceState == .stopped ? LoftTheme.inkTertiary : baseTint)
            LoftStatusBadge(text: "\(base)\(suffix)", tint: pillTint)
        } else if let origin = group.trees.first?.origin, origin.kind != .unknown {
            Text(origin.label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(LoftTheme.inkSecondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(LoftTheme.pillSurface, in: Capsule())
        }
    }

    private var subtitleRouteAndPorts: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                routeBadge(compact: false)
                portBadges(limit: 3)
            }
            HStack(spacing: 4) {
                routeBadge(compact: true)
                portBadges(limit: 1)
            }
            Text(compactSummaryText)
                .font(.system(size: 10.5))
                .foregroundStyle(LoftTheme.inkTertiary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func routeBadge(compact: Bool) -> some View {
        if let route = group.caddyRoutes.first {
            let extra = group.caddyRoutes.count > 1 ? " +\(group.caddyRoutes.count - 1)" : ""
            if let urlStr = route.clickableURL, let url = URL(string: urlStr) {
                Link(destination: url) {
                    Text("\(route.host)\(compact ? "" : extra)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LoftTheme.mint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } else {
                Text("\(route.host)\(extra)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(LoftTheme.inkTertiary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func portBadges(limit: Int) -> some View {
        ForEach(group.listeningSockets.prefix(limit), id: \.port) { sock in
            Text(sock.isLoopbackOnly ? ":\(sock.port)" : "*:\(sock.port)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(LoftTheme.inkSecondary)
                .lineLimit(1)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(LoftTheme.wellSurface, in: Capsule())
        }
        if group.listeningSockets.count > limit {
            Text("+\(group.listeningSockets.count - limit)")
                .font(.system(size: 10, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(LoftTheme.inkTertiary)
        }
    }

    private var compactSummaryText: String {
        var parts: [String] = []
        if !group.caddyRoutes.isEmpty {
            parts.append("\(group.caddyRoutes.count) route\(group.caddyRoutes.count == 1 ? "" : "s")")
        }
        if !group.listeningSockets.isEmpty {
            parts.append("\(group.listeningSockets.count) port\(group.listeningSockets.count == 1 ? "" : "s")")
        }
        return parts.isEmpty ? "\(group.trees.flatMap(\.allNodes).count) procs" : parts.joined(separator: " · ")
    }

    private var isExpanded: Bool {
        viewModel.expandedGroupKeys.contains(group.projectKey)
    }

    private var cpuFormatted: String {
        guard let cpu = group.totalCPUPercent else { return "—" }
        return String(format: "%.1f%%", cpu)
    }

    private var accessibilitySummary: String {
        let mem = CLIJSON.formatBytes(group.totalFootprintBytes)
        return "\(group.title), \(mem), CPU \(cpuFormatted)"
    }

    private var memoryColor: Color {
        let mb = Double(group.totalFootprintBytes) / (1024 * 1024)
        if mb >= Double(viewModel.config.alerts.memoryCriticalMB) { return LoftTheme.coral }
        if mb >= Double(viewModel.config.alerts.memoryWarnMB) { return LoftTheme.amber }
        return LoftTheme.inkPrimary
    }

    private var cpuColor: Color {
        guard let cpu = group.totalCPUPercent else { return LoftTheme.inkTertiary }
        if cpu >= Double(viewModel.config.alerts.cpuWarnPercent) { return LoftTheme.coral }
        if cpu >= 15.0 { return LoftTheme.amber }
        return LoftTheme.inkSecondary
    }

    private func copyToClipboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}
