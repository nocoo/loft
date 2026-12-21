import AppKit
import LoftCore
import SwiftUI

struct ProcessGroupRowView: View {
    let group: ServiceGroup
    let viewModel: LoftViewModel
    var showExtendedColumns = false
    let onOpenLogs: (ServiceDefinition) -> Void
    let onSaveGroup: (ServiceGroup) -> Void

    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isRegistering: Bool {
        viewModel.registeringGroups.contains(group.projectKey)
    }

    private var isExpanded: Bool {
        viewModel.expandedGroupKeys.contains(group.projectKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            primaryRow
            if isExpanded {
                ProcessTreeNodesView(group: group, viewModel: viewModel)
            }
            if let token = viewModel.pendingForceTokens[group.projectKey],
               group.serviceState != .stopped,
               !group.trees.isEmpty {
                ForceKillCountdownView(group: group, token: token, viewModel: viewModel)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            LoftPalette.accent.opacity(hovered ? 0.08 : 0),
            in: .rect(cornerRadius: LoftPalette.rowRadius, style: .continuous)
        )
        .contentShape(Rectangle())
        .onHover { inside in
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                hovered = inside
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(group.title), \(CLIJSON.formatBytes(group.totalFootprintBytes)), CPU \(cpuFormatted)")
    }

    private var primaryRow: some View {
        HStack(alignment: .center, spacing: 7) {
            GroupIconView(descriptor: group.logo, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                LoftFlowLayout(horizontalSpacing: 5, verticalSpacing: 2) {
                    Text(group.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    serviceModeBadge
                    originBadge
                }
                subtitleStrip
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            quickActions

            if showExtendedColumns {
                portsColumn
                    .frame(width: LoftPalette.portColWidth, alignment: .trailing)
            }
            Text(CLIJSON.formatBytes(group.totalFootprintBytes))
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(memoryColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: LoftPalette.memColWidth, alignment: .trailing)
            Text(cpuFormatted)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(cpuColor)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: LoftPalette.cpuColWidth, alignment: .trailing)
            if showExtendedColumns {
                Text(viewModel.formattedUptime(for: group))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(LoftPalette.detail)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(width: LoftPalette.uptimeColWidth, alignment: .trailing)
            }
        }
    }

    private var activeTransition: ServiceLifecycleAction? {
        group.serviceDefinition.flatMap { viewModel.lifecycleTransition(forServiceID: $0.id) }
    }

    private var quickActions: some View {
        let isStopping = viewModel.stoppingTargets.contains(group.projectKey)
        let isBusy = isStopping || activeTransition != nil
        return HStack(spacing: 3) {
            if group.serviceDefinition == nil && group.section == .dev && !group.trees.isEmpty {
                let multiTree = group.trees.count > 1
                Button {
                    if multiTree {
                        onSaveGroup(group)
                    } else {
                        Task { _ = await viewModel.quickRegisterGroup(group) }
                    }
                } label: {
                    Image(systemName: isRegistering ? "hourglass" : "bookmark.fill")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(LoftPalette.accent)
                        .frame(width: 22, height: 22)
                        .background(LoftPalette.accent.opacity(0.12), in: Circle())
                        .overlay { Circle().strokeBorder(LoftPalette.accent.opacity(0.28), lineWidth: 0.6) }
                        .contentShape(Circle())
                }
                .buttonStyle(PressFeedback())
                .disabled(isRegistering)
                .help(multiTree ? "Choose Process Tree & Register Service…" : "1-Click Register as Managed Service")
                .accessibilityLabel("Quick Register \(group.title)")
            }
            if isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
                    .frame(width: 22, height: 22)
                    .background(LoftPalette.accent.opacity(0.12), in: Circle())
                    .overlay { Circle().strokeBorder(LoftPalette.accent.opacity(0.28), lineWidth: 0.6) }
                    .help(activeTransition?.progressLabel ?? "Stopping…")
            } else if let spec = primaryQuickAction(isStopping: isStopping) {
                Button(action: spec.action) {
                    Image(systemName: spec.symbol)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(spec.tint)
                        .frame(width: 22, height: 22)
                        .background(LoftPalette.inset.opacity(0.82), in: Circle())
                        .overlay { Circle().strokeBorder(LoftPalette.edge, lineWidth: 0.6) }
                        .contentShape(Circle())
                }
                .buttonStyle(PressFeedback())
                .help(spec.help)
                .accessibilityLabel("\(spec.help) \(group.title)")
            }
            rowOverflowMenu(isStopping: isBusy)
        }
    }

    private struct QuickAction {
        let symbol: String
        let tint: Color
        let help: String
        let action: () -> Void
    }

    private func primaryQuickAction(isStopping: Bool) -> QuickAction? {
        if let svc = group.serviceDefinition {
            let status = ServiceStatusStyle.resolve(state: group.serviceState, hasSnapshot: viewModel.snapshot != nil)
            if status.canStart {
                return QuickAction(symbol: "play.fill", tint: LoftPalette.accent, help: "Start") {
                    Task { await viewModel.startService(id: svc.id) }
                }
            }
            if status.canStop {
                return QuickAction(
                    symbol: isStopping ? "hourglass" : "stop.fill",
                    tint: LoftPalette.danger,
                    help: isStopping ? "Stopping…" : "Stop"
                ) {
                    Task { await viewModel.stopGroup(group) }
                }
            }
            return nil
        }
        guard group.section == .dev else { return nil }
        return QuickAction(
            symbol: isStopping ? "hourglass" : "stop.fill",
            tint: LoftPalette.danger,
            help: isStopping ? "Stopping…" : "Stop"
        ) {
            Task { await viewModel.stopGroup(group) }
        }
    }

    private func rowOverflowMenu(isStopping: Bool) -> some View {
        let status = ServiceStatusStyle.resolve(state: group.serviceState, hasSnapshot: viewModel.snapshot != nil)
        return Menu {
            if let svc = group.serviceDefinition {
                serviceMenuItems(svc: svc, status: status, isStopping: isStopping)
            } else if group.section == .dev {
                if group.trees.count == 1 {
                    Button("1-Click Register Service") {
                        Task { _ = await viewModel.quickRegisterGroup(group) }
                    }
                    .disabled(isRegistering)
                }
                Button("Register with Options…") { onSaveGroup(group) }
                    .disabled(isRegistering)
                Button("Stop Process Tree") { Task { await viewModel.stopGroup(group) } }
                    .disabled(isStopping)
            }
            if !group.trees.isEmpty {
                Divider()
                Button(isExpanded ? "Hide Process Tree" : "Inspect Process Tree") {
                    viewModel.toggleExpanded(groupKey: group.projectKey)
                }
            }
            utilityMenuItems
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(hovered ? Color.primary : LoftPalette.detail)
                .frame(width: 22, height: 22)
                .background(LoftPalette.inset.opacity(hovered ? 0.85 : 0.45), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Actions for \(group.title)")
        .accessibilityLabel("Actions for \(group.title)")
    }

    @ViewBuilder
    private func serviceMenuItems(svc: ServiceDefinition, status: ServiceStatusStyle, isStopping: Bool) -> some View {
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
            Button("Inspect in Workspace") { onOpenLogs(svc) }
        }
    }

    @ViewBuilder
    private var utilityMenuItems: some View {
        if !group.caddyRoutes.isEmpty || !group.listeningSockets.isEmpty {
            Divider()
        }
        ForEach(group.caddyRoutes, id: \.self) { route in
            if let urlStr = route.clickableURL, let url = URL(string: urlStr) {
                Button("Open \(route.host)") { NSWorkspace.shared.open(url) }
                Button("Copy \(urlStr)") { copyToPasteboard(urlStr) }
            }
        }
        ForEach(group.listeningSockets, id: \.port) { sock in
            Button("Copy Port :\(String(sock.port))") { copyToPasteboard(":\(sock.port)") }
        }
        if let cwd = group.project?.rootPath ?? group.trees.first?.root.cwd {
            Button("Reveal Folder in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
            }
        }
    }
}

private extension ProcessGroupRowView {
    @ViewBuilder
    var serviceModeBadge: some View {
        if let svc = group.serviceDefinition {
            let isLaunchd = svc.mode == .launchd
            let base = isLaunchd ? "Launchd" : "Loft"
            let baseTint = isLaunchd ? LoftPalette.sapphire : LoftPalette.accent
            if let transition = activeTransition {
                StatusPill(text: "\(base) · \(transition.progressLabel)", tint: LoftPalette.accent)
            } else {
                let status = ServiceStatusStyle.resolve(
                    state: group.serviceState,
                    hasSnapshot: viewModel.snapshot != nil
                )
                let suffix = status.needsAttention ? " · \(status.label)"
                    : (group.serviceState == .stopped ? " · Off" : "")
                let tint = status.needsAttention ? status.tint
                    : (group.serviceState == .stopped ? LoftPalette.muted : baseTint)
                StatusPill(text: "\(base)\(suffix)", tint: tint)
            }
        }
    }

    @ViewBuilder
    var originBadge: some View {
        if group.serviceDefinition == nil,
           let origin = group.trees.first?.origin,
           origin.kind != .unknown {
            Text(origin.label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(LoftPalette.detail)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(LoftPalette.inset.opacity(0.76), in: Capsule())
        }
    }

    @ViewBuilder
    var subtitleStrip: some View {
        let hasRoute = !group.caddyRoutes.isEmpty
        let hasPorts = !showExtendedColumns && !group.listeningSockets.isEmpty
        let showProcCount = showExtendedColumns && !hasRoute
        if hasRoute || hasPorts || showProcCount {
            LoftFlowLayout(horizontalSpacing: 5, verticalSpacing: 2) {
                if let route = group.caddyRoutes.first {
                    routeLink(route)
                }
                if !showExtendedColumns {
                    inlinePorts(limit: group.caddyRoutes.isEmpty ? 4 : 3)
                } else if !hasRoute {
                    let count = group.trees.flatMap(\.allNodes).count
                    Text("\(count) proc\(count == 1 ? "" : "s")")
                        .font(LoftPalette.micro)
                        .foregroundStyle(LoftPalette.muted)
                }
            }
        }
    }

    @ViewBuilder
    func routeLink(_ route: CaddyRoute) -> some View {
        let extra = group.caddyRoutes.count > 1 ? " +\(group.caddyRoutes.count - 1)" : ""
        if let urlStr = route.clickableURL, let url = URL(string: urlStr) {
            Link(destination: url) {
                Text("\(route.host)\(extra)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(LoftPalette.accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .help(urlStr)
        } else {
            Text("\(route.host)\(extra)")
                .font(.system(size: 11))
                .foregroundStyle(LoftPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
    }

    @ViewBuilder
    func inlinePorts(limit: Int) -> some View {
        ForEach(group.listeningSockets.prefix(limit), id: \.port) { sock in
            Text(verbatim: sock.isLoopbackOnly ? ":\(sock.port)" : "*:\(sock.port)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(LoftPalette.detail)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(LoftPalette.inset.opacity(0.75), in: Capsule())
        }
        if group.listeningSockets.count > limit {
            Text(verbatim: "+\(group.listeningSockets.count - limit)")
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(LoftPalette.muted)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    var portsColumn: some View {
        if group.listeningSockets.isEmpty {
            Text("—")
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.muted)
        } else {
            let first = group.listeningSockets[0]
            let firstLabel = first.isLoopbackOnly ? ":\(first.port)" : "*:\(first.port)"
            let extra = group.listeningSockets.count > 1 ? " +\(group.listeningSockets.count - 1)" : ""
            Text(verbatim: "\(firstLabel)\(extra)")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(LoftPalette.detail)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .help(group.listeningSockets.map { ":\($0.port)" }.joined(separator: ", "))
        }
    }

    var cpuFormatted: String {
        guard let cpu = group.totalCPUPercent else { return "—" }
        return String(format: "%.1f%%", cpu)
    }

    var memoryColor: Color {
        let mb = Double(group.totalFootprintBytes) / (1024 * 1024)
        if mb >= Double(viewModel.config.alerts.memoryCriticalMB) { return LoftPalette.danger }
        if mb >= Double(viewModel.config.alerts.memoryWarnMB) { return LoftPalette.caution }
        return .primary
    }

    var cpuColor: Color {
        guard let cpu = group.totalCPUPercent else { return LoftPalette.muted }
        if cpu >= Double(viewModel.config.alerts.cpuWarnPercent) { return LoftPalette.danger }
        if cpu >= 15.0 { return LoftPalette.caution }
        return LoftPalette.detail
    }

    func copyToPasteboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}

private struct ProcessTreeNodesView: View {
    let group: ServiceGroup
    let viewModel: LoftViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(group.trees, id: \.id) { tree in
                ForEach(tree.allNodes, id: \.id) { node in
                    HStack(spacing: 7) {
                        Text(node.pid == tree.root.pid ? "•" : "└")
                            .font(LoftPalette.mono)
                            .foregroundStyle(LoftPalette.muted)
                        Text(node.name)
                            .font(LoftPalette.mono)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: "#\(node.pid)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(LoftPalette.muted)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 4)
                        Text(CLIJSON.formatBytes(node.footprintBytes))
                            .font(LoftPalette.micro.monospacedDigit())
                            .foregroundStyle(LoftPalette.detail)
                            .fixedSize(horizontal: true, vertical: false)
                        if group.section == .dev && node.isLeaf && node.pid != tree.root.pid && node.role == .normal {
                            Button {
                                Task { await viewModel.stopGroup(group, singlePid: node.pid) }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(LoftPalette.danger)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(PressFeedback())
                            .help("Stop Leaf PID \(node.pid)")
                            .accessibilityLabel("Stop leaf process \(node.name) PID \(node.pid)")
                        }
                    }
                }
            }
        }
        .padding(.leading, 36)
        .padding(.top, 3)
    }
}

private struct ForceKillCountdownView: View {
    let group: ServiceGroup
    let token: ForceCloseToken
    let viewModel: LoftViewModel

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let remaining = max(0, Int(ceil(token.expiresAtEpochSec - context.date.timeIntervalSince1970)))
            let expired = remaining == 0 || viewModel.remainingSeconds(for: token) == nil
            let isStopping = viewModel.stoppingTargets.contains(group.projectKey)
            HStack(spacing: 8) {
                Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LoftPalette.danger)
                Text(expired ? "Force token expired" : "Graceful timeout · Force Kill (\(remaining)s)")
                    .font(LoftPalette.micro.monospacedDigit())
                    .foregroundStyle(LoftPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Dismiss") { viewModel.dismissForceToken(forGroupKey: group.projectKey) }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
                Button(isStopping ? "Killing…" : "Force Kill") {
                    Task { await viewModel.redeemForceToken(forGroupKey: group.projectKey) }
                }
                .buttonStyle(LoftButtonStyle(role: .destructive, compact: true, horizontalPadding: 10))
                .disabled(isStopping || expired)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(LoftPalette.danger.opacity(0.11), in: .rect(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(LoftPalette.danger.opacity(0.26), lineWidth: 0.7)
            }
            .padding(.leading, 36)
        }
    }
}
