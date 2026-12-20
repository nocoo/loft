import AppKit
import LoftCore
import SwiftUI

struct ServicesPageView: View {
    @Bindable var viewModel: LoftViewModel
    @Binding var selectedServiceID: String?
    @Binding var showAddSheet: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(
                "Managed Services",
                subtitle: "\(viewModel.managedRunningCount) running · \(viewModel.managedTotalCount) registered"
            ) {
                Button {
                    showAddSheet = true
                } label: {
                    Label("Register Service", systemImage: "plus")
                }
                .buttonStyle(LoftButtonStyle(role: .primary, compact: true))

                ToolbarAction(
                    title: "Refresh Services",
                    symbol: "arrow.clockwise",
                    feedback: { ToolbarFeedback(symbol: "arrow.clockwise", color: LoftPalette.accent, spins: true) },
                    action: { Task { await viewModel.refreshNow(forceLaunchd: true) } }
                )
            }

            HStack(spacing: 14) {
                serviceListPane
                    .frame(width: 256)
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .sheet(isPresented: $showAddSheet) {
            AddServiceSheetView(viewModel: viewModel, selectedServiceID: $selectedServiceID)
        }
        .onAppear { ensureValidSelection() }
        .onChange(of: viewModel.services) { _, _ in ensureValidSelection() }
    }

    private var serviceListPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            if viewModel.services.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 24))
                        .foregroundStyle(LoftPalette.muted)
                    Text("No registered services")
                        .font(LoftPalette.label)
                        .foregroundStyle(LoftPalette.detail)
                    Button("Register Service") { showAddSheet = true }
                        .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(16)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(viewModel.services) { svc in
                            serviceListRow(svc)
                        }
                    }
                    .padding(8)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxHeight: .infinity)
        .loftSurface()
    }

    private func serviceListRow(_ svc: ServiceDefinition) -> some View {
        let selected = selectedServiceID == svc.id
        let matched = matchedGroup(for: svc.id)
        let status = ServiceStatusStyle.resolve(state: matched?.serviceState, hasSnapshot: viewModel.snapshot != nil)
        let iconDesc: LogoDescriptor = matched?.logo ?? .runtimeBadge(.generic)
        return Button {
            selectedServiceID = svc.id
        } label: {
            HStack(spacing: 9) {
                GroupIconView(descriptor: iconDesc, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(svc.name)
                        .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                    Text(svc.id)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(LoftPalette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Circle()
                    .fill(status.tint)
                    .frame(width: 7, height: 7)
                StatusPill(
                    text: svc.mode == .launchd ? "Launchd" : "Loft",
                    tint: svc.mode == .launchd ? LoftPalette.sapphire : LoftPalette.accent
                )
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                selected ? LoftPalette.accent.opacity(0.14) : Color.clear,
                in: .rect(cornerRadius: 11, style: .continuous)
            )
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(LoftPalette.accent.opacity(0.35), lineWidth: 0.8)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var detailPane: some View {
        if let id = selectedServiceID, let svc = viewModel.services.first(where: { $0.id == id }) {
            ServiceDetailInspector(
                viewModel: viewModel,
                service: svc,
                matchedGroup: matchedGroup(for: svc.id)
            )
        } else {
            VStack(spacing: 10) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 26))
                    .foregroundStyle(LoftPalette.muted)
                Text("Select a service to inspect lifecycle, configuration, and live logs.")
                    .font(LoftPalette.label)
                    .foregroundStyle(LoftPalette.detail)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .loftSurface()
        }
    }

    private func ensureValidSelection() {
        if let current = selectedServiceID, viewModel.services.contains(where: { $0.id == current }) {
            return
        }
        selectedServiceID = viewModel.services.first?.id
    }

    private func matchedGroup(for serviceID: String) -> ServiceGroup? {
        viewModel.snapshot?.groups.first { $0.serviceDefinition?.id == serviceID }
    }
}

private struct ServiceDetailInspector: View {
    @Bindable var viewModel: LoftViewModel
    let service: ServiceDefinition
    let matchedGroup: ServiceGroup?

    @State private var showRemoveConfirm = false
    @State private var pendingTransition: ModeTransitionKind?
    @State private var copiedCommand = false

    var body: some View {
        let status = ServiceStatusStyle.resolve(
            state: matchedGroup?.serviceState,
            hasSnapshot: viewModel.snapshot != nil
        )
        VStack(alignment: .leading, spacing: 12) {
            detailHeader(status: status)
            metadataCard
            ServiceLogConsoleView(service: service)
        }
        .confirmationDialog(
            "Remove \(service.name)?",
            isPresented: $showRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button("Stop & Remove", role: .destructive) {
                Task { await viewModel.removeService(id: service.id, unload: true, deletePlist: false) }
            }
            if service.mode == .launchd, service.launchd.ownedByLoft, service.launchd.plistPath != nil {
                Button("Stop, Remove & Delete Plist", role: .destructive) {
                    Task { await viewModel.removeService(id: service.id, unload: true, deletePlist: true) }
                }
            }
            Button("Remove Registration Only", role: .destructive) {
                Task { await viewModel.removeService(id: service.id, unload: false, deletePlist: false) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Stop & Remove halts active processes before removing '\(service.id)'.")
        }
        .sheet(item: $pendingTransition) { kind in
            ModeTransitionSheetView(
                kind: kind,
                service: service,
                isExternalRunning: matchedGroup?.serviceState == .runningExternal,
                viewModel: viewModel
            )
        }
        .onChange(of: service.id) { _, _ in copiedCommand = false }
    }

    private func detailHeader(status: ServiceStatusStyle) -> some View {
        HStack(spacing: 12) {
            GroupIconView(descriptor: matchedGroup?.logo ?? .runtimeBadge(.generic), size: 38)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(service.name)
                        .font(.system(size: 18, weight: .bold))
                        .lineLimit(1)
                    StatusPill(
                        text: service.mode == .launchd ? "LaunchAgent" : "Mode A",
                        tint: service.mode == .launchd ? LoftPalette.sapphire : LoftPalette.accent
                    )
                    StatusPill(text: status.label, tint: status.tint)
                }
                Text("id:\(service.id)")
                    .font(LoftPalette.mono)
                    .foregroundStyle(LoftPalette.detail)
            }
            Spacer(minLength: 8)
            actionButtons(status: status)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .loftSurface()
    }

    private func actionButtons(status: ServiceStatusStyle) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 7) {
                primaryLifecycleButton(status: status)
                secondaryRestartButton(status: status)
                modeTransitionButton
                Button {
                    showRemoveConfirm = true
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(LoftButtonStyle(role: .destructive, compact: true, horizontalPadding: 10))
                .help("Remove Service")
            }
            HStack(spacing: 7) {
                primaryLifecycleButton(status: status)
                overflowActionsMenu(status: status)
            }
        }
    }

    @ViewBuilder
    private func primaryLifecycleButton(status: ServiceStatusStyle) -> some View {
        if status.canStop, let group = matchedGroup {
            Button("Stop") { Task { await viewModel.stopGroup(group) } }
                .buttonStyle(LoftButtonStyle(role: .destructive, compact: true))
        } else if status.needsAttention {
            Button("Refresh") { Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) } }
                .buttonStyle(LoftButtonStyle(role: .caution, compact: true))
        } else {
            Button("Start") { Task { await viewModel.startService(id: service.id) } }
                .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
                .disabled(!status.canStart)
        }
    }

    @ViewBuilder
    private func secondaryRestartButton(status: ServiceStatusStyle) -> some View {
        if status.canTakeover {
            Button("Takeover") { Task { await viewModel.restartService(id: service.id, takeover: true) } }
                .buttonStyle(LoftButtonStyle(role: .caution, compact: true))
        } else if status.canRestart {
            Button("Restart") { Task { await viewModel.restartService(id: service.id) } }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
        }
    }

    private var modeTransitionButton: some View {
        let isLoft = service.mode == .loft
        return Button(isLoft ? "Promote…" : "Demote…") {
            pendingTransition = isLoft ? .promote : .demote
        }
        .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
        .help(isLoft ? "Promote to LaunchAgent (Mode B)" : "Demote to Loft Managed (Mode A)")
    }

    private func overflowActionsMenu(status: ServiceStatusStyle) -> some View {
        Menu {
            if status.canTakeover {
                Button("Takeover & Restart") {
                    Task { await viewModel.restartService(id: service.id, takeover: true) }
                }
            } else if status.canRestart {
                Button("Restart") { Task { await viewModel.restartService(id: service.id) } }
            }
            if service.mode == .loft {
                Button("Promote to LaunchAgent…") { pendingTransition = .promote }
            } else {
                Button("Demote to Mode A…") { pendingTransition = .demote }
            }
            Divider()
            Button("Remove Service…", role: .destructive) { showRemoveConfirm = true }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(LoftPalette.inset.opacity(0.8), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var metadataCard: some View {
        let formattedCmd = CommandTokenizer.format(service.command)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text("Directory")
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                    .frame(width: 66, alignment: .leading)
                Text(service.cwd)
                    .font(LoftPalette.mono)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: service.cwd)])
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
            }
            Divider()
            HStack(spacing: 10) {
                Text("Command")
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                    .frame(width: 66, alignment: .leading)
                Text(formattedCmd)
                    .font(LoftPalette.mono)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button(copiedCommand ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(formattedCmd, forType: .string)
                    copiedCommand = true
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
            }
            if !service.expectedPorts.isEmpty || service.autoStartWithLoft || !service.launchd.label.isEmpty {
                Divider()
                HStack(spacing: 8) {
                    Text("Specs")
                        .font(LoftPalette.micro)
                        .foregroundStyle(LoftPalette.detail)
                        .frame(width: 66, alignment: .leading)
                    ForEach(service.expectedPorts.prefix(4), id: \.self) { port in
                        Text(":\(port)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(LoftPalette.inset.opacity(0.8), in: Capsule())
                    }
                    if service.autoStartWithLoft {
                        StatusPill(text: "Auto-start", tint: LoftPalette.success)
                    }
                    if service.mode == .launchd, !service.launchd.label.isEmpty {
                        Text(service.launchd.label)
                            .font(LoftPalette.mono)
                            .foregroundStyle(LoftPalette.detail)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .loftSurface()
    }
}
