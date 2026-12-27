import AppKit
import LoftCore
import SwiftUI

struct ServiceDetailInspector: View {
    @Bindable var viewModel: LoftViewModel
    let service: ServiceDefinition
    let matchedGroup: ServiceGroup?
    let onEdit: () -> Void

    @State private var showRemoveConfirm = false
    @State private var pendingTransition: ModeTransitionKind?
    @State private var copiedCommand = false
    @State private var isSyncingIcon = false

    private var iconDescriptor: LogoDescriptor {
        if let matchedGroup {
            return viewModel.resolvedLogo(for: matchedGroup)
        }
        return LogoEnricher.resolve(
            customLogoPath: service.logoPath ?? viewModel.hexlyMetadata(for: service)?.localIconPath,
            projectRoot: service.cwd,
            appBundlePath: nil,
            commandLine: service.command.joined(separator: " ")
        )
    }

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

    private var activeTransition: ServiceLifecycleAction? {
        viewModel.lifecycleTransition(forServiceID: service.id)
    }

    private func detailHeader(status: ServiceStatusStyle) -> some View {
        let meta = viewModel.hexlyMetadata(for: service)
        return HStack(alignment: .top, spacing: 12) {
            GroupIconView(descriptor: iconDescriptor, size: 40)
            VStack(alignment: .leading, spacing: 5) {
                LoftFlowLayout(horizontalSpacing: 7, verticalSpacing: 4) {
                    Text(service.name)
                        .font(.system(size: 18, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    StatusPill(
                        text: service.mode == .launchd ? "LaunchAgent" : "Mode A",
                        tint: service.mode == .launchd ? LoftPalette.sapphire : LoftPalette.accent
                    )
                    if let transition = activeTransition {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text(transition.progressLabel)
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(LoftPalette.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(LoftPalette.accent.opacity(0.14), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                    } else {
                        StatusPill(text: status.label, tint: status.tint)
                    }
                    if let category = meta?.identity.category, !category.isEmpty {
                        StatusPill(text: category, tint: LoftPalette.detail)
                    }
                }
                if let desc = meta?.identity.preferredDescription {
                    Text(desc)
                        .font(LoftPalette.caption)
                        .foregroundStyle(.primary.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("id:\(service.id)")
                    .font(LoftPalette.mono)
                    .foregroundStyle(LoftPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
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
                Button("Edit…", action: onEdit)
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                modeTransitionButton
                syncIconButton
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

    private var syncIconButton: some View {
        Button {
            syncIconFromHexly()
        } label: {
            Image(systemName: isSyncingIcon ? "arrow.triangle.2.circlepath" : "sparkles")
        }
        .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
        .disabled(isSyncingIcon)
        .help("Sync app icon from hexly.ai")
    }

    @ViewBuilder
    private func primaryLifecycleButton(status: ServiceStatusStyle) -> some View {
        if let transition = activeTransition {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(transition.progressLabel)
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(LoftPalette.accent)
            .padding(.horizontal, 12)
            .frame(height: LoftPalette.compactControlHeight)
            .background(LoftPalette.accent.opacity(0.14), in: .rect(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(LoftPalette.accent.opacity(0.32), lineWidth: 0.7)
            }
            .fixedSize(horizontal: true, vertical: false)
        } else if status.canStop, let group = matchedGroup {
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
        if activeTransition == nil {
            if status.canTakeover {
                Button("Takeover") { Task { await viewModel.restartService(id: service.id, takeover: true) } }
                    .buttonStyle(LoftButtonStyle(role: .caution, compact: true))
            } else if status.canRestart {
                Button("Restart") { Task { await viewModel.restartService(id: service.id) } }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
            }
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
            Button("Edit Service…", action: onEdit)
            if service.mode == .loft {
                Button("Promote to LaunchAgent…") { pendingTransition = .promote }
            } else {
                Button("Demote to Mode A…") { pendingTransition = .demote }
            }
            Button("Sync Icon from hexly.ai") { syncIconFromHexly() }
                .disabled(isSyncingIcon)
            Divider()
            Button("Remove Service…", role: .destructive) { showRemoveConfirm = true }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LoftPalette.detail)
                .frame(width: LoftPalette.compactControlHeight, height: LoftPalette.compactControlHeight)
                .background(LoftPalette.surface.opacity(0.86), in: Circle())
                .overlay {
                    Circle().strokeBorder(LoftPalette.edge, lineWidth: 0.8)
                }
                .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    private var metadataCard: some View {
        let formattedCmd = CommandTokenizer.format(service.command)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                Text("Directory")
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                    .frame(width: 66, alignment: .leading)
                    .padding(.top, 2)
                Text(service.cwd)
                    .font(LoftPalette.mono)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Button("Reveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: service.cwd)])
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
            }
            Divider()
            HStack(alignment: .top, spacing: 10) {
                Text("Command")
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                    .frame(width: 66, alignment: .leading)
                    .padding(.top, 2)
                Text(formattedCmd)
                    .font(LoftPalette.mono)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Button(copiedCommand ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(formattedCmd, forType: .string)
                    copiedCommand = true
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
            }
            if !service.expectedPorts.isEmpty || service.autoStartWithLoft || !service.launchd.label.isEmpty {
                Divider()
                specsRow
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .loftSurface()
    }

    private var specsRow: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("Specs")
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
                .frame(width: 66, alignment: .leading)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                if !service.expectedPorts.isEmpty || service.autoStartWithLoft {
                    LoftFlowLayout(horizontalSpacing: 6, verticalSpacing: 5) {
                        ForEach(service.expectedPorts, id: \.self) { port in
                            Text(verbatim: ":\(port)")
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(LoftPalette.inset.opacity(0.8), in: Capsule())
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if service.autoStartWithLoft {
                            StatusPill(text: "Auto-start", tint: LoftPalette.success)
                        }
                    }
                }
                if service.mode == .launchd, !service.launchd.label.isEmpty {
                    Text(service.launchd.label)
                        .font(LoftPalette.mono)
                        .foregroundStyle(LoftPalette.detail)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func syncIconFromHexly() {
        isSyncingIcon = true
        Task {
            _ = await viewModel.syncHexlyIcon(forServiceID: service.id)
            isSyncingIcon = false
        }
    }
}
