import AppKit
import LoftCore
import SwiftUI

struct ProcessGroupDetailSheetView: View {
    let initialGroup: ServiceGroup
    @Bindable var viewModel: LoftViewModel
    let onOpenLogs: (ServiceDefinition) -> Void
    let onEditService: (ServiceDefinition) -> Void
    let onSaveGroup: (ServiceGroup) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var copiedField: String?

    private var group: ServiceGroup {
        viewModel.snapshot?.groups.first { $0.projectKey == initialGroup.projectKey }
            ?? initialGroup
    }

    private var isLiveInSnapshot: Bool {
        viewModel.snapshot?.groups.contains { $0.projectKey == initialGroup.projectKey } == true
    }

    private var activeTransition: ServiceLifecycleAction? {
        group.serviceDefinition.flatMap { viewModel.lifecycleTransition(forServiceID: $0.id) }
    }

    private var isStopping: Bool {
        viewModel.stoppingTargets.contains(group.projectKey)
    }

    private var isBusy: Bool {
        isStopping || activeTransition != nil
    }

    private var totalNodeCount: Int {
        group.trees.reduce(0) { $0 + $1.allNodes.count }
    }

    private var preferredURL: URL? {
        if let raw = group.serviceDefinition?.url, let url = URL(string: raw) { return url }
        if let route = group.caddyRoutes.first {
            let scheme = route.routeProtocol == .http ? "http" : "https"
            return URL(string: "\(scheme)://\(route.host)")
        }
        return nil
    }

    private var preferredDirectory: String? {
        group.serviceDefinition?.cwd
            ?? group.project?.rootPath
            ?? group.trees.first?.root.cwd
    }

    private var primaryCommand: String? {
        if let svc = group.serviceDefinition, !svc.command.isEmpty {
            return svc.command.joined(separator: " ")
        }
        let cmd = group.trees.first?.root.commandLine ?? ""
        return cmd.isEmpty ? nil : cmd
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection
            metricsStrip
            if let token = viewModel.pendingForceTokens[group.projectKey],
               group.serviceState != .stopped,
               !group.trees.isEmpty {
                ForceKillCountdownView(group: group, token: token, viewModel: viewModel)
            }
            controlBar
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    metadataCard
                    if !group.trees.isEmpty {
                        processTreeCard
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(20)
        .frame(width: 640, height: 560)
        .background(LoftPalette.canvas)
        .tint(LoftPalette.action)
    }

    private var headerSection: some View {
        let meta = viewModel.hexlyMetadata(for: group)
        return HStack(alignment: .top, spacing: 12) {
            GroupIconView(descriptor: viewModel.resolvedLogo(for: group), size: 42)
            VStack(alignment: .leading, spacing: 5) {
                LoftFlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                    let prefix = meta?.identity.emoji.map { "\($0) " } ?? ""
                    Text("\(prefix)\(group.title)")
                        .font(.system(size: 17.5, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    sectionPill
                    statusPill
                    if let category = meta?.identity.category, !category.isEmpty {
                        StatusPill(text: category, tint: LoftPalette.sapphire)
                    }
                    if let origin = group.trees.first?.origin, origin.kind != .unknown {
                        StatusPill(text: origin.label, tint: LoftPalette.detail)
                    }
                }
                if let desc = meta?.identity.preferredDescription {
                    Text(desc)
                        .font(LoftPalette.caption)
                        .foregroundStyle(.primary.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let svc = group.serviceDefinition {
                    Text("id:\(svc.id) · \(svc.mode == .launchd ? "LaunchAgent (Mode B)" : "Loft Managed (Mode A)")")
                        .font(LoftPalette.mono)
                        .foregroundStyle(LoftPalette.detail)
                        .textSelection(.enabled)
                } else if let label = group.trees.first?.launchdLabel {
                    Text(label)
                        .font(LoftPalette.mono)
                        .foregroundStyle(LoftPalette.detail)
                        .textSelection(.enabled)
                } else if !isLiveInSnapshot {
                    Text("Process exited since inspector opened")
                        .font(LoftPalette.caption)
                        .foregroundStyle(LoftPalette.muted)
                }
            }
            Spacer(minLength: 8)
            Button("Close") { dismiss() }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                .keyboardShortcut(.cancelAction)
        }
    }

    private var metricsStrip: some View {
        let cpuText = group.totalCPUPercent.map { String(format: "%.1f%%", $0) } ?? "—"
        let portCount = group.listeningSockets.count
        return HStack(spacing: 10) {
            metricTile(
                title: "Memory",
                value: CLIJSON.formatBytes(group.totalFootprintBytes),
                detail: "\(totalNodeCount) process\(totalNodeCount == 1 ? "" : "es")",
                tint: LoftPalette.accent
            )
            let treeDetail = group.trees.isEmpty
                ? "Inactive"
                : "\(group.trees.count) tree\(group.trees.count == 1 ? "" : "s")"
            metricTile(
                title: "CPU",
                value: cpuText,
                detail: treeDetail,
                tint: LoftPalette.sapphire
            )
            metricTile(
                title: "Uptime",
                value: viewModel.formattedUptime(for: group),
                detail: portCount == 0 ? "No open ports" : "\(portCount) listening port\(portCount == 1 ? "" : "s")",
                tint: LoftPalette.success
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var controlBar: some View {
        LoftFlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
            if let svc = group.serviceDefinition {
                managedServiceControls(svc)
            } else {
                unmanagedProcessControls
            }
            if let url = preferredURL {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label("Open URL", systemImage: "safari")
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
            }
            if let dir = preferredDirectory, dir != "/" {
                Button {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: dir)
                } label: {
                    Label("Finder", systemImage: "folder")
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
            }
        }
    }
}

private extension ProcessGroupDetailSheetView {
    @ViewBuilder
    var sectionPill: some View {
        if let svc = group.serviceDefinition {
            StatusPill(
                text: svc.mode == .launchd ? "LaunchAgent" : "Mode A",
                tint: svc.mode == .launchd ? LoftPalette.sapphire : LoftPalette.accent
            )
        } else {
            let label: String = switch group.section {
            case .services: "Service"
            case .dev: "Dev Project"
            case .background: "Background"
            case .otherPorts: "Other Port"
            }
            StatusPill(text: label, tint: group.section == .dev ? LoftPalette.accent : LoftPalette.detail)
        }
    }

    @ViewBuilder
    var statusPill: some View {
        if let transition = activeTransition {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text(transition.progressLabel).font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(LoftPalette.accent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(LoftPalette.accent.opacity(0.14), in: Capsule())
        } else if let svcState = group.serviceState {
            let style = ServiceStatusStyle.resolve(state: svcState, hasSnapshot: viewModel.snapshot != nil)
            StatusPill(text: style.label, tint: style.tint)
        } else if !group.trees.isEmpty && isLiveInSnapshot {
            StatusPill(text: "Running", tint: LoftPalette.success)
        } else {
            StatusPill(text: "Inactive", tint: LoftPalette.muted)
        }
    }

    func metricTile(title: String, value: String, detail: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
            Text(verbatim: value)
                .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
            Text(detail)
                .font(LoftPalette.micro.monospacedDigit())
                .foregroundStyle(LoftPalette.muted)
                .lineLimit(1)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .loftSurface(radius: 13)
    }

    @ViewBuilder
    func managedServiceControls(_ svc: ServiceDefinition) -> some View {
        let status = ServiceStatusStyle.resolve(state: group.serviceState, hasSnapshot: viewModel.snapshot != nil)
        if status.canStart {
            Button {
                Task { await viewModel.startService(id: svc.id) }
            } label: {
                Label("Start", systemImage: "play.fill")
            }
            .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
            .disabled(isBusy)
        }
        if status.canRestart {
            Button {
                Task { await viewModel.restartService(id: svc.id) }
            } label: {
                Label("Restart", systemImage: "arrow.clockwise")
            }
            .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
            .disabled(isBusy)
        }
        if status.canStop {
            Button {
                Task { await viewModel.stopGroup(group) }
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(LoftButtonStyle(role: .destructive, compact: true))
            .disabled(isBusy)
        }
        Button {
            dismiss()
            onEditService(svc)
        } label: {
            Label("Edit…", systemImage: "pencil")
        }
        .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
        .disabled(isBusy)

        Button {
            dismiss()
            onOpenLogs(svc)
        } label: {
            Label("Logs", systemImage: "text.alignleft")
        }
        .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
    }

    @ViewBuilder
    var unmanagedProcessControls: some View {
        let isRegistering = viewModel.registeringGroups.contains(group.projectKey)
        if !group.trees.isEmpty {
            Button {
                if group.trees.count > 1 {
                    dismiss()
                    onSaveGroup(group)
                } else {
                    Task { _ = await viewModel.quickRegisterGroup(group) }
                }
            } label: {
                Label(
                    isRegistering ? "Registering…" : (group.trees.count > 1 ? "Register…" : "1-Click Register"),
                    systemImage: "bookmark.fill"
                )
            }
            .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
            .disabled(isRegistering || isBusy)

            Button {
                Task { await viewModel.stopGroup(group) }
            } label: {
                Label(isStopping ? "Stopping…" : "Stop Process", systemImage: "stop.fill")
            }
            .buttonStyle(LoftButtonStyle(role: .destructive, compact: true))
            .disabled(isBusy)
        }
    }

    var metadataCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Details & Network")
                .font(LoftPalette.heading)
            if !group.listeningSockets.isEmpty {
                detailRow(label: "Ports") {
                    LoftFlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                        ForEach(group.listeningSockets, id: \.port) { sock in
                            let addr = sock.addresses.first ?? "*"
                            Text(verbatim: "\(addr):\(sock.port)")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(LoftPalette.inset.opacity(0.85), in: Capsule())
                        }
                    }
                }
            }
            if let svc = group.serviceDefinition, !svc.expectedPorts.isEmpty {
                let text = svc.expectedPorts.map { ":\($0)" }.joined(separator: ", ")
                copyableTextRow(label: "Expected", value: text, copyKey: "expected")
            }
            if let url = preferredURL {
                copyableTextRow(label: "URL", value: url.absoluteString, copyKey: "url")
            }
            if let dir = preferredDirectory {
                let branch = group.project?.gitBranch.map { "  (\($0))" } ?? ""
                copyableTextRow(label: "Directory", value: "\(dir)\(branch)", copyKey: "dir", copyText: dir)
            }
            if let cmd = primaryCommand {
                copyableTextRow(label: "Command", value: cmd, copyKey: "cmd")
            }
            if let chain = group.trees.first?.origin.ancestorChain, !chain.isEmpty {
                copyableTextRow(label: "Ancestors", value: chain.joined(separator: " ← "), copyKey: "chain")
            }
            if let svc = group.serviceDefinition, svc.mode == .loft {
                detailRow(label: "Auto-Start") {
                    Text(svc.autoStartWithLoft ? "Enabled when Loft launches" : "Manual")
                        .font(LoftPalette.caption)
                        .foregroundStyle(LoftPalette.detail)
                }
            }
            if let meta = viewModel.hexlyMetadata(for: group) {
                copyableTextRow(
                    label: "hexly.ai",
                    value: "\(meta.identity.owner)/\(meta.identity.repo)",
                    copyKey: "hexly"
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .loftSurface(radius: 14)
    }

    var processTreeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Process Tree (\(totalNodeCount))")
                .font(LoftPalette.heading)
            ProcessTreeNodesView(group: group, viewModel: viewModel)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .loftSurface(radius: 14)
    }

    func detailRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.muted)
                .frame(width: 72, alignment: .leading)
                .padding(.top, 2)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func copyableTextRow(label: String, value: String, copyKey: String, copyText: String? = nil) -> some View {
        detailRow(label: label) {
            HStack(alignment: .top, spacing: 6) {
                Text(verbatim: value)
                    .font(LoftPalette.mono)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copyText ?? value, forType: .string)
                    copiedField = copyKey
                } label: {
                    Image(systemName: copiedField == copyKey ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(copiedField == copyKey ? LoftPalette.success : LoftPalette.muted)
                }
                .buttonStyle(.plain)
                .help("Copy \(label)")
            }
        }
    }
}
