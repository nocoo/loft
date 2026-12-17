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
                .frame(minWidth: 230, idealWidth: 250, maxWidth: 280)
            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        let state = serviceState(for: svc.id)
        let dotColor = stateColor(state)
        let iconDesc: LogoDescriptor = group(for: svc.id)?.logo ?? .runtimeBadge(.generic)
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
                Circle().fill(dotColor).frame(width: 7, height: 7)
                LoftStatusBadge(
                    text: svc.mode == .launchd ? "Launchd" : "Loft",
                    tint: svc.mode == .launchd ? LoftTheme.indigo : LoftTheme.cobalt
                )
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? LoftTheme.cobalt.opacity(0.16) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

    private func serviceState(for serviceID: String) -> ServiceRuntimeState? {
        group(for: serviceID)?.serviceState
    }

    private func stateColor(_ state: ServiceRuntimeState?) -> Color {
        switch state {
        case .runningManaged: return LoftTheme.mint
        case .runningExternal: return LoftTheme.cobalt
        case .portConflict, .ambiguous: return LoftTheme.amber
        case .stopped, .none: return LoftTheme.inkTertiary
        }
    }
}

private struct ServiceInspectorDetailView: View {
    @Bindable var viewModel: LoftViewModel
    let service: ServiceDefinition
    let matchedGroup: ServiceGroup?

    @State private var showRemoveConfirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            heroHeader
            configCard
            ServiceLogConsoleView(service: service)
        }
        .padding(18)
        .confirmationDialog(
            "Remove \(service.name)?",
            isPresented: $showRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button("Remove Service", role: .destructive) {
                Task { await viewModel.removeService(id: service.id, unload: true, deletePlist: false) }
            }
            if service.mode == .launchd {
                Button("Remove & Delete LaunchAgent Plist", role: .destructive) {
                    Task { await viewModel.removeService(id: service.id, unload: true, deletePlist: true) }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Unloads running process if active and removes '\(service.id)' from Loft.")
        }
    }

    private var heroHeader: some View {
        let isRunning = matchedGroup != nil && matchedGroup?.serviceState != .stopped
        return HStack(spacing: 12) {
            LoftGroupIconView(descriptor: matchedGroup?.logo ?? .runtimeBadge(.generic), size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(service.name)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(LoftTheme.inkPrimary)
                    LoftStatusBadge(
                        text: service.mode == .launchd ? "LaunchAgent" : "Loft Mode A",
                        tint: service.mode == .launchd ? LoftTheme.indigo : LoftTheme.cobalt
                    )
                    LoftStatusBadge(
                        text: stateLabel,
                        tint: isRunning ? LoftTheme.mint : LoftTheme.inkTertiary
                    )
                }
                Text("ID: \(service.id)")
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(LoftTheme.inkTertiary)
            }
            Spacer()
            actionButtons(isRunning: isRunning)
        }
    }

    @ViewBuilder
    private func actionButtons(isRunning: Bool) -> some View {
        HStack(spacing: 6) {
            if isRunning, let group = matchedGroup {
                Button("Stop") { Task { await viewModel.stopGroup(group) } }
                    .buttonStyle(.bordered)
                    .tint(LoftTheme.coral)
            } else {
                Button("Start") { Task { await viewModel.startService(id: service.id) } }
                    .buttonStyle(.borderedProminent)
                    .tint(LoftTheme.cobalt)
            }
            Button("Restart") { Task { await viewModel.restartService(id: service.id) } }
                .buttonStyle(.bordered)
            if service.mode == .loft {
                Button("Promote") { Task { await viewModel.promoteService(id: service.id) } }
                    .buttonStyle(.bordered)
                    .help("Promote to LaunchAgent (Mode B)")
            } else {
                Button("Demote") { Task { await viewModel.demoteService(id: service.id) } }
                    .buttonStyle(.bordered)
                    .help("Demote to Loft Managed (Mode A)")
            }
            Button(role: .destructive) { showRemoveConfirm = true } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.bordered)
            .help("Remove Service")
            .accessibilityLabel("Remove \(service.name)")
        }
    }

    private var configCard: some View {
        LoftBentoCard(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("CWD")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(width: 68, alignment: .leading)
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
                        .frame(width: 68, alignment: .leading)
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
                HStack(spacing: 8) {
                    Text("Details")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(width: 68, alignment: .leading)
                    ForEach(service.expectedPorts, id: \.self) { port in
                        Text(":\(port)")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(LoftTheme.wellSurface, in: Capsule())
                    }
                    if service.autoStartWithLoft {
                        LoftStatusBadge(text: "Auto-start", tint: LoftTheme.mint)
                    }
                    if service.mode == .launchd, !service.launchd.label.isEmpty {
                        Text(service.launchd.label)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(LoftTheme.inkSecondary)
                    }
                    Spacer()
                }
            }
        }
    }

    private var stateLabel: String {
        switch matchedGroup?.serviceState {
        case .runningManaged: return "Running"
        case .runningExternal: return "External"
        case .portConflict: return "Port Conflict"
        case .ambiguous: return "Ambiguous"
        case .stopped, .none: return "Stopped"
        }
    }
}

private struct ServiceLogConsoleView: View {
    let service: ServiceDefinition
    @State private var logFilter = ""
    @State private var logLines: [String] = []

    var body: some View {
        LoftBentoCard(padding: 10) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Log Tail")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkPrimary)
                    LoftMetaPill(text: "\(filteredLogs.count) lines")
                    Spacer()
                    TextField("Filter logs…", text: $logFilter)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 200)
                    Button("Copy All") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(filteredLogs.joined(separator: "\n"), forType: .string)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(filteredLogs.isEmpty)
                    Button("Reload") { reloadLogs() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }

                Group {
                    if filteredLogs.isEmpty {
                        Text(logLines.isEmpty ? "No log output captured yet." : "No lines match filter.")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Color(white: 0.65))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(filteredLogs.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(lineColor(line))
                                        .textSelection(.enabled)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                        }
                    }
                }
                .background(LoftTheme.consoleSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .frame(maxHeight: .infinity)
            }
        }
        .onAppear { reloadLogs() }
        .onChange(of: service.id) { _, _ in reloadLogs() }
        .onChange(of: service.mode) { _, _ in reloadLogs() }
    }

    private var filteredLogs: [String] {
        let query = logFilter.trimmingCharacters(in: .whitespaces).lowercased()
        if query.isEmpty { return logLines }
        return logLines.filter { $0.lowercased().contains(query) }
    }

    private func lineColor(_ line: String) -> Color {
        let lower = line.lowercased()
        if lower.contains("error") || lower.contains("fatal") || lower.contains("panic") {
            return Color(red: 0.99, green: 0.55, blue: 0.60)
        }
        if lower.contains("warn") {
            return Color(red: 0.98, green: 0.80, blue: 0.35)
        }
        return Color(white: 0.88)
    }

    private func reloadLogs() {
        guard let paths = try? ConfigPaths.resolve() else { return }
        let logURL = service.mode == .launchd
            ? paths.launchdLogURL(for: service.id)
            : paths.modeALogURL(for: service.id)
        logLines = (try? ManagedProcessRunner.readLogTail(logURL: logURL, maxLines: 500).lines) ?? []
    }
}
