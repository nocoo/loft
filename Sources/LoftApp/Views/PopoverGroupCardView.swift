import LoftCore
import SwiftUI

struct PopoverGroupCardView: View {
    let group: ServiceGroup
    let viewModel: LoftViewModel
    let onOpenLogs: (ServiceDefinition) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            headerRow
            routeAndPortsRow
            actionsRow
            if viewModel.expandedGroupKeys.contains(group.projectKey) {
                expandedTreeNodes
            }
            if let token = viewModel.pendingForceTokens[group.projectKey] {
                forceKillBanner(token: token)
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Image(nsImage: LogoImageCache.shared.image(for: group.logo))
                .resizable()
                .scaledToFit()
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            Text(group.title)
                .font(.headline)
                .lineLimit(1)
            badgePill
            Spacer()
            Text(CLIJSON.formatBytes(group.totalFootprintBytes))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(memoryColor)
        }
    }

    @ViewBuilder
    private var badgePill: some View {
        if let svc = group.serviceDefinition {
            let text = svc.mode == .loft ? "Loft" : "LaunchAgent"
            Text(group.serviceState == .stopped ? "\(text) · Stopped" : text)
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
        } else if let origin = group.trees.first?.origin, origin.kind != .unknown {
            Text(origin.label)
                .font(.caption2)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.15), in: Capsule())
        }
    }

    private var routeAndPortsRow: some View {
        HStack(spacing: 6) {
            ForEach(group.caddyRoutes, id: \.self) { route in
                if let urlStr = route.clickableURL, let url = URL(string: urlStr) {
                    Link(destination: url) {
                        Text(route.host).font(.caption).lineLimit(1)
                    }
                } else {
                    Text(route.host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            ForEach(group.listeningSockets.prefix(4), id: \.port) { sock in
                Text(sock.isLoopbackOnly ? ":\(sock.port)" : "*:\(sock.port)")
                    .font(.caption2.monospaced())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }
            Spacer()
        }
    }

    private var actionsRow: some View {
        let procCount = group.trees.flatMap(\.allNodes).count
        let cpuText = group.totalCPUPercent.map { String(format: "%.1f%% CPU", $0) } ?? "-- CPU"
        let isStopping = viewModel.stoppingTargets.contains(group.projectKey)
        return HStack(spacing: 8) {
            Text("\(procCount) procs · \(cpuText)")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Spacer()
            if !group.trees.isEmpty {
                Button(viewModel.expandedGroupKeys.contains(group.projectKey) ? "Hide" : "Tree") {
                    viewModel.toggleExpanded(groupKey: group.projectKey)
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
            actionButtons(isStopping: isStopping)
        }
    }

    @ViewBuilder
    private func actionButtons(isStopping: Bool) -> some View {
        if let svc = group.serviceDefinition {
            if group.serviceState == .stopped {
                Button("Start") { Task { await viewModel.startService(id: svc.id) } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
            } else {
                Button("Logs") { onOpenLogs(svc) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button(isStopping ? "Stopping..." : "Stop") {
                    Task { await viewModel.stopGroup(group) }
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(isStopping)
            }
        } else if group.section == .dev {
            Button("Save") {
                let rawId = group.title.lowercased()
                    .filter { $0.isLetter || $0.isNumber || $0 == "-" }
                let safeId = rawId.isEmpty ? "svc-\(group.trees.first?.root.pid ?? 1)" : rawId
                Task { await viewModel.saveGroupAsService(group, id: safeId) }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            Button(isStopping ? "Stopping..." : "Stop") {
                Task { await viewModel.stopGroup(group) }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(isStopping)
        }
    }

    private var expandedTreeNodes: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(group.trees, id: \.id) { tree in
                ForEach(tree.allNodes, id: \.id) { node in
                    HStack(spacing: 6) {
                        Text(node.pid == tree.root.pid ? "• \(node.name)" : "  └ \(node.name)")
                            .font(.caption2.monospaced())
                            .lineLimit(1)
                        Spacer()
                        Text(CLIJSON.formatBytes(node.footprintBytes))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if canKillSingleLeaf(node: node, tree: tree) {
                            Button("✕") {
                                Task { await viewModel.stopGroup(group, singlePid: node.pid) }
                            }
                            .buttonStyle(.borderless)
                            .font(.caption2)
                        }
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private func canKillSingleLeaf(node: ProcessNode, tree: ProcessTree) -> Bool {
        group.section == .dev
            && node.isLeaf
            && node.pid != tree.root.pid
            && node.role == .normal
    }

    private func forceKillBanner(token: ForceCloseToken) -> some View {
        HStack {
            Text("Did not exit gracefully")
                .font(.caption2)
                .foregroundStyle(.red)
            Spacer()
            Button("Force Kill (SIGKILL)") {
                Task { await viewModel.redeemForceToken(forGroupKey: group.projectKey) }
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .controlSize(.mini)
        }
    }

    private var memoryColor: Color {
        let mb = Double(group.totalFootprintBytes) / (1024 * 1024)
        if mb >= Double(viewModel.config.alerts.memoryCriticalMB) { return .red }
        if mb >= Double(viewModel.config.alerts.memoryWarnMB) { return .orange }
        return .primary
    }
}
