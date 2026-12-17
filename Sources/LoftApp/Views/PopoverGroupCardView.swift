import AppKit
import LoftCore
import SwiftUI

struct PopoverGroupCardView: View {
    let group: ServiceGroup
    let viewModel: LoftViewModel
    let onOpenLogs: (ServiceDefinition) -> Void

    @State private var showSaveSheet = false
    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            mainRow
            if isHovered || isExpanded || hasPendingAction {
                hoverActionsBar
            }
            if isExpanded {
                expandedTreeNodes
            }
            if let token = viewModel.pendingForceTokens[group.projectKey] {
                forceKillBanner(token: token)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: LoftTheme.rowRadius, style: .continuous)
                .fill(isHovered ? LoftTheme.rowHoverSurface : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) { isHovered = hovering }
        }
        .sheet(isPresented: $showSaveSheet) {
            SaveServiceSheetView(group: group, viewModel: viewModel)
        }
    }

    private var mainRow: some View {
        HStack(spacing: 8) {
            LoftGroupIconView(descriptor: group.logo, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(group.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkPrimary)
                        .lineLimit(1)
                    modeOrOriginPill
                }
                subtitleRouteAndPorts
            }
            Spacer(minLength: 4)
            Text(CLIJSON.formatBytes(group.totalFootprintBytes))
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(memoryColor)
                .frame(width: 64, alignment: .trailing)
            Text(cpuFormatted)
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(cpuColor)
                .frame(width: 48, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var modeOrOriginPill: some View {
        if let svc = group.serviceDefinition {
            let isLaunchd = svc.mode == .launchd
            let tint = isLaunchd ? LoftTheme.indigo : LoftTheme.cobalt
            let base = isLaunchd ? "Launchd" : "Loft"
            let label = group.serviceState == .stopped ? "\(base) · Off" : base
            LoftStatusBadge(text: label, tint: group.serviceState == .stopped ? LoftTheme.inkTertiary : tint)
        } else if let origin = group.trees.first?.origin, origin.kind != .unknown {
            Text(origin.label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(LoftTheme.inkSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(LoftTheme.pillSurface, in: Capsule())
        }
    }

    private var subtitleRouteAndPorts: some View {
        HStack(spacing: 5) {
            if let route = group.caddyRoutes.first {
                if let urlStr = route.clickableURL, let url = URL(string: urlStr) {
                    Link(destination: url) {
                        HStack(spacing: 3) {
                            Image(systemName: "link").font(.system(size: 9))
                            Text(route.host).lineLimit(1)
                        }
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LoftTheme.mint)
                    }
                } else {
                    Text(route.host)
                        .font(.system(size: 10.5))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .lineLimit(1)
                }
            }
            ForEach(group.listeningSockets.prefix(3), id: \.port) { sock in
                Text(sock.isLoopbackOnly ? ":\(sock.port)" : "*:\(sock.port)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(LoftTheme.inkSecondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(LoftTheme.wellSurface, in: Capsule())
            }
            if group.listeningSockets.count > 3 {
                Text("+\(group.listeningSockets.count - 3)")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(LoftTheme.inkTertiary)
            }
        }
    }

    private var hoverActionsBar: some View {
        let procCount = group.trees.flatMap(\.allNodes).count
        let isStopping = viewModel.stoppingTargets.contains(group.projectKey)
        return HStack(spacing: 6) {
            Text("\(procCount) proc\(procCount == 1 ? "" : "s")")
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(LoftTheme.inkTertiary)
            Spacer()
            if !group.trees.isEmpty {
                Button(isExpanded ? "Hide Tree" : "Tree") {
                    viewModel.toggleExpanded(groupKey: group.projectKey)
                }
                .buttonStyle(.borderless)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LoftTheme.inkSecondary)
            }
            actionButtons(isStopping: isStopping)
            overflowMenu
        }
        .padding(.leading, 34)
        .transition(.opacity)
    }

    @ViewBuilder
    private func actionButtons(isStopping: Bool) -> some View {
        if let svc = group.serviceDefinition {
            if group.serviceState == .stopped {
                Button("Start") { Task { await viewModel.startService(id: svc.id) } }
                    .buttonStyle(.borderedProminent)
                    .tint(LoftTheme.cobalt)
                    .controlSize(.mini)
            } else {
                Button("Logs") { onOpenLogs(svc) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                stopButton(isStopping: isStopping)
            }
        } else if group.section == .dev {
            Button("Save") { showSaveSheet = true }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            stopButton(isStopping: isStopping)
        }
    }

    private func stopButton(isStopping: Bool) -> some View {
        Button(isStopping ? "Stopping…" : "Stop") {
            Task { await viewModel.stopGroup(group) }
        }
        .buttonStyle(.bordered)
        .tint(LoftTheme.coral)
        .controlSize(.mini)
        .disabled(isStopping)
    }

    private var overflowMenu: some View {
        Menu {
            if let port = group.listeningSockets.first?.port {
                Button("Copy Port :\(port)") { copyToClipboard(":\(port)") }
            }
            if let urlStr = group.caddyRoutes.first?.clickableURL {
                Button("Copy URL (\(urlStr))") { copyToClipboard(urlStr) }
            }
            if let cwd = group.project?.rootPath ?? group.trees.first?.root.cwd {
                Button("Reveal Folder in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: cwd)])
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LoftTheme.inkSecondary)
                .frame(width: 22, height: 18)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("More Actions")
    }

    private var expandedTreeNodes: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(group.trees, id: \.id) { tree in
                ForEach(tree.allNodes, id: \.id) { node in
                    HStack(spacing: 6) {
                        Text(node.pid == tree.root.pid ? "•" : "└")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(LoftTheme.inkTertiary)
                        Text(node.name)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(LoftTheme.inkSecondary)
                            .lineLimit(1)
                        Text("#\(node.pid)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(LoftTheme.inkTertiary)
                        Spacer()
                        Text(CLIJSON.formatBytes(node.footprintBytes))
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(LoftTheme.inkTertiary)
                        if canKillSingleLeaf(node: node, tree: tree) {
                            Button {
                                Task { await viewModel.stopGroup(group, singlePid: node.pid) }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(LoftTheme.coral)
                            }
                            .buttonStyle(.plain)
                            .help("Stop Leaf PID \(node.pid)")
                        }
                    }
                }
            }
        }
        .padding(.leading, 34)
        .padding(.top, 2)
    }

    private var isExpanded: Bool {
        viewModel.expandedGroupKeys.contains(group.projectKey)
    }

    private var hasPendingAction: Bool {
        viewModel.stoppingTargets.contains(group.projectKey)
            || viewModel.pendingForceTokens[group.projectKey] != nil
    }

    private var cpuFormatted: String {
        guard let cpu = group.totalCPUPercent else { return "—" }
        return String(format: "%.1f%%", cpu)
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

    private func canKillSingleLeaf(node: ProcessNode, tree: ProcessTree) -> Bool {
        group.section == .dev
            && node.isLeaf
            && node.pid != tree.root.pid
            && node.role == .normal
    }

    private func forceKillBanner(token: ForceCloseToken) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "bolt.trianglebadge.exclamationmark.fill")
                .font(.system(size: 11))
                .foregroundStyle(LoftTheme.coral)
            Text("Did not exit gracefully")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LoftTheme.coral)
            Spacer()
            Button("Force Kill") {
                Task { await viewModel.redeemForceToken(forGroupKey: group.projectKey) }
            }
            .buttonStyle(.borderedProminent)
            .tint(LoftTheme.coral)
            .controlSize(.mini)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(LoftTheme.coral.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .padding(.leading, 34)
    }

    private func copyToClipboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}
