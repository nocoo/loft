import AppKit
import LoftCore
import SwiftUI

struct ServicesInspectorView: View {
    @Bindable var viewModel: LoftViewModel
    @Binding var selectedServiceID: String?
    @Binding var showAddSheet: Bool

    var body: some View {
        HSplitView {
            serviceSidebar
                .frame(minWidth: 220, idealWidth: 245, maxWidth: 270)
            detailPane
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(isPresented: $showAddSheet) {
            AddServiceSheetView(viewModel: viewModel, selectedServiceID: $selectedServiceID)
        }
        .onAppear { ensureValidSelection() }
        .onChange(of: viewModel.services) { _, _ in ensureValidSelection() }
    }

    private var serviceSidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Services")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(LoftTheme.inkPrimary)
                Spacer()
                Button {
                    showAddSheet = true
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Register New Managed Service (⌘N)")
            }
            .padding(.horizontal, 12)
            .padding(.top, 14)

            if viewModel.services.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.system(size: 22))
                        .foregroundStyle(LoftTheme.inkTertiary)
                    Text("No registered services")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(LoftTheme.inkSecondary)
                    Button("Register Service") { showAddSheet = true }
                        .buttonStyle(.borderedProminent)
                        .tint(LoftTheme.cobalt)
                        .controlSize(.small)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(viewModel.services) { svc in
                            serviceSidebarRow(svc)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 12)
                }
            }
        }
        .background(LoftTheme.wellSurface.opacity(0.45))
    }

    private func serviceSidebarRow(_ svc: ServiceDefinition) -> some View {
        let isSelected = selectedServiceID == svc.id
        let matched = group(for: svc.id)
        let status = ServiceStatusPresentation.resolve(
            state: matched?.serviceState,
            hasSnapshot: viewModel.snapshot != nil
        )
        let modeName = svc.mode == .launchd ? "LaunchAgent" : "Loft"
        let iconDesc: LogoDescriptor = matched?.logo ?? .runtimeBadge(.generic)
        return Button {
            selectedServiceID = svc.id
        } label: {
            HStack(spacing: 8) {
                LoftGroupIconView(descriptor: iconDesc, size: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(svc.name)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(LoftTheme.inkPrimary)
                        .lineLimit(1)
                    Text(svc.id)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .lineLimit(1)
                }
                Spacer()
                Circle()
                    .fill(status.tint)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                LoftStatusBadge(
                    text: svc.mode == .launchd ? "Launchd" : "Loft",
                    tint: svc.mode == .launchd ? LoftTheme.indigo : LoftTheme.cobalt
                )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? LoftTheme.rowHoverSurface : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? LoftTheme.cobalt.opacity(0.45) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(svc.name), \(modeName)")
        .accessibilityValue(status.label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var detailPane: some View {
        if let id = selectedServiceID, let svc = viewModel.services.first(where: { $0.id == id }) {
            ServiceInspectorDetailView(
                viewModel: viewModel,
                service: svc,
                matchedGroup: group(for: svc.id)
            )
        } else {
            VStack(spacing: 10) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 26))
                    .foregroundStyle(LoftTheme.inkTertiary)
                Text("Select a managed service to inspect config, lifecycle & logs.")
                    .font(.system(size: 13))
                    .foregroundStyle(LoftTheme.inkSecondary)
                if viewModel.services.isEmpty {
                    Button("Register Service") { showAddSheet = true }
                        .buttonStyle(.borderedProminent)
                        .tint(LoftTheme.cobalt)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func ensureValidSelection() {
        if let current = selectedServiceID, viewModel.services.contains(where: { $0.id == current }) {
            return
        }
        selectedServiceID = viewModel.services.first?.id
    }

    private func group(for serviceID: String) -> ServiceGroup? {
        viewModel.snapshot?.groups.first { $0.serviceDefinition?.id == serviceID }
    }
}

private struct ServiceInspectorDetailView: View {
    @Bindable var viewModel: LoftViewModel
    let service: ServiceDefinition
    let matchedGroup: ServiceGroup?

    @State private var showRemoveConfirm = false

    var body: some View {
        let status = ServiceStatusPresentation.resolve(
            state: matchedGroup?.serviceState,
            hasSnapshot: viewModel.snapshot != nil
        )
        VStack(alignment: .leading, spacing: 14) {
            heroHeader(status: status)
            configCard
            ServiceLogConsoleView(service: service)
        }
        .padding(18)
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
            let msg = "Stop & Remove halts active processes before removing '\(service.id)'; "
                + "registration stays intact if stopping fails."
            Text(msg)
        }
    }

    private func heroHeader(status: ServiceStatusPresentation) -> some View {
        HStack(spacing: 10) {
            LoftGroupIconView(descriptor: matchedGroup?.logo ?? .runtimeBadge(.generic), size: 34)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(service.name)
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(LoftTheme.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    LoftStatusBadge(
                        text: service.mode == .launchd ? "LaunchAgent" : "Mode A",
                        tint: service.mode == .launchd ? LoftTheme.indigo : LoftTheme.cobalt
                    )
                    LoftStatusBadge(text: status.label, tint: status.tint)
                }
                Text("ID: \(service.id)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(LoftTheme.inkTertiary)
            }
            Spacer(minLength: 8)
            responsiveActionBar(status: status)
        }
    }

    private func responsiveActionBar(status: ServiceStatusPresentation) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                primaryActionButton(status: status)
                secondaryRestartButton(status: status)
                modeSwitchButton
                removeButton
            }
            HStack(spacing: 6) {
                primaryActionButton(status: status)
                Menu {
                    if status.canTakeover {
                        Button("Takeover & Restart") {
                            Task { await viewModel.restartService(id: service.id, takeover: true) }
                        }
                    } else if status.canRestart {
                        Button("Restart") { Task { await viewModel.restartService(id: service.id) } }
                    }
                    if service.mode == .loft {
                        Button("Promote to LaunchAgent") { Task { await viewModel.promoteService(id: service.id) } }
                    } else {
                        Button("Demote to Loft") { Task { await viewModel.demoteService(id: service.id) } }
                    }
                    Divider()
                    Button("Remove Service…", role: .destructive) { showRemoveConfirm = true }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("More actions for \(service.name)")
            }
        }
    }

    @ViewBuilder
    private func primaryActionButton(status: ServiceStatusPresentation) -> some View {
        if status.canStop, let group = matchedGroup {
            Button("Stop") { Task { await viewModel.stopGroup(group) } }
                .buttonStyle(.bordered)
                .tint(LoftTheme.coral)
        } else if status.needsAttention {
            Button("Refresh") { Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) } }
                .buttonStyle(.borderedProminent)
                .tint(LoftTheme.amber)
        } else {
            Button("Start") { Task { await viewModel.startService(id: service.id) } }
                .buttonStyle(.borderedProminent)
                .tint(LoftTheme.cobalt)
                .disabled(!status.canStart)
        }
    }

    @ViewBuilder
    private func secondaryRestartButton(status: ServiceStatusPresentation) -> some View {
        if status.canTakeover {
            Button("Takeover & Restart") {
                Task { await viewModel.restartService(id: service.id, takeover: true) }
            }
            .buttonStyle(.bordered)
            .tint(LoftTheme.amber)
        } else if status.canRestart {
            Button("Restart") { Task { await viewModel.restartService(id: service.id) } }
                .buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    private var modeSwitchButton: some View {
        if service.mode == .loft {
            Button("Promote") { Task { await viewModel.promoteService(id: service.id) } }
                .buttonStyle(.bordered)
                .help("Promote to LaunchAgent (Mode B)")
        } else {
            Button("Demote") { Task { await viewModel.demoteService(id: service.id) } }
                .buttonStyle(.bordered)
                .help("Demote to Loft Managed (Mode A)")
        }
    }

    private var removeButton: some View {
        Button(role: .destructive) { showRemoveConfirm = true } label: {
            Image(systemName: "trash")
        }
        .buttonStyle(.bordered)
        .help("Remove Service")
        .accessibilityLabel("Remove \(service.name)")
    }

    private var configCard: some View {
        LoftBentoCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("CWD")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(width: 64, alignment: .leading)
                    Text(service.cwd)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(LoftTheme.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Reveal") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: service.cwd)])
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                }
                HStack(spacing: 8) {
                    Text("Command")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(width: 64, alignment: .leading)
                    Text(CommandTokenizer.format(service.command))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(LoftTheme.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(CommandTokenizer.format(service.command), forType: .string)
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
                }
                detailsRow
            }
        }
    }

    private var detailsRow: some View {
        HStack(spacing: 8) {
            Text("Details")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(LoftTheme.inkTertiary)
                .frame(width: 64, alignment: .leading)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    ForEach(service.expectedPorts, id: \.self) { portPill($0) }
                }
                HStack(spacing: 6) {
                    ForEach(service.expectedPorts.prefix(2), id: \.self) { portPill($0) }
                    if service.expectedPorts.count > 2 {
                        LoftMetaPill(text: "+\(service.expectedPorts.count - 2) ports")
                            .help(service.expectedPorts.map { ":\($0)" }.joined(separator: ", "))
                    }
                }
            }
            if service.autoStartWithLoft {
                LoftStatusBadge(text: "Auto-start", tint: LoftTheme.mint)
            }
            if service.mode == .launchd, !service.launchd.label.isEmpty {
                Text(service.launchd.label)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(LoftTheme.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
        }
    }

    private func portPill(_ port: Int) -> some View {
        Text(":\(port)")
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(LoftTheme.wellSurface, in: Capsule())
    }
}
