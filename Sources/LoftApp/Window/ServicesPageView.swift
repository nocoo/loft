import AppKit
import LoftCore
import SwiftUI

private enum ServiceListSort: String, CaseIterable {
    case priority
    case name
    case mode
    case memory

    var title: String {
        switch self {
        case .priority: "Priority"
        case .name: "Name"
        case .mode: "Mode"
        case .memory: "Memory"
        }
    }

    var defaultAscending: Bool {
        switch self {
        case .priority, .name, .mode: true
        case .memory: false
        }
    }
}

struct ServicesPageView: View {
    @Bindable var viewModel: LoftViewModel
    @Binding var selectedServiceID: String?
    @Binding var editingServiceID: String?
    @Binding var showAddSheet: Bool
    @Binding var showDiscoverSheet: Bool

    @State private var listSort: ServiceListSort = .priority
    @State private var sortAscending = true

    private var sortedServices: [ServiceDefinition] {
        viewModel.services.sorted { lhs, rhs in
            compareServices(lhs, rhs)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeader(
                "Managed Services",
                subtitle: "\(viewModel.managedRunningCount) running · \(viewModel.managedTotalCount) registered"
            ) {
                Button {
                    showDiscoverSheet = true
                } label: {
                    let count = viewModel.discoveredCandidates.count
                    let title = count > 0 ? "Discover (\(count))" : "Discover…"
                    Label(title, systemImage: "sparkle.magnifyingglass")
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))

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

            if !viewModel.discoveredCandidates.isEmpty && !viewModel.discoveryPromptDismissed {
                discoveryBanner
            }

            HStack(spacing: 14) {
                serviceListPane
                    .frame(width: 296)
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
        .sheet(isPresented: $showAddSheet) {
            AddServiceSheetView(viewModel: viewModel, selectedServiceID: $selectedServiceID)
        }
        .sheet(isPresented: $showDiscoverSheet) {
            DiscoverServicesSheetView(viewModel: viewModel, selectedServiceID: $selectedServiceID)
        }
        .sheet(item: Binding(
            get: { editingServiceID.flatMap { id in viewModel.services.first { $0.id == id } } },
            set: { editingServiceID = $0?.id }
        )) { svc in
            EditServiceSheetView(service: svc, viewModel: viewModel)
        }
        .onAppear { ensureValidSelection() }
        .onChange(of: viewModel.services) { _, _ in ensureValidSelection() }
    }
}

private extension ServicesPageView {
    var discoveryBanner: some View {
        let count = viewModel.discoveredCandidates.count
        let dir = viewModel.config.discovery.scanDirectories.first ?? "~/workspace/personal"
        return HStack(spacing: 10) {
            Image(systemName: "sparkle.magnifyingglass")
                .foregroundStyle(LoftPalette.accent)
            Text("Found \(count) unregistered service candidate\(count == 1 ? "" : "s") in \(dir).")
                .font(LoftPalette.label)
            Spacer()
            Button("Review & Register…") { showDiscoverSheet = true }
                .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
            Button("Dismiss") { viewModel.dismissDiscoveryPrompt() }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(LoftPalette.accent.opacity(0.11), in: .rect(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(LoftPalette.accent.opacity(0.28), lineWidth: 0.7)
        }
    }

    var serviceListPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !viewModel.services.isEmpty {
                serviceSortHeader
                Divider()
            }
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
                        ForEach(sortedServices) { svc in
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

    private var serviceSortHeader: some View {
        HStack(spacing: 6) {
            Text("Sort")
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
            LoftSelectMenu(
                title: "Sort Services",
                options: ServiceListSort.allCases.map { ($0, $0.title) },
                selection: Binding(
                    get: { listSort },
                    set: { next in
                        listSort = next
                        sortAscending = next.defaultAscending
                    }
                ),
                width: 112
            )
            Spacer(minLength: 4)
            Button {
                sortAscending.toggle()
            } label: {
                Image(systemName: sortAscending ? "arrow.up" : "arrow.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LoftPalette.detail)
                    .frame(width: 24, height: 24)
                    .background(LoftPalette.inset.opacity(0.75), in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(PressFeedback())
            .help(sortAscending ? "Ascending order" : "Descending order")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func serviceListRow(_ svc: ServiceDefinition) -> some View {
        let selected = selectedServiceID == svc.id
        let matched = matchedGroup(for: svc.id)
        let state = matched?.serviceState
        let isRunning = state == .runningManaged || state == .runningExternal
        let active = isRunning || state == .portConflict || state == .ambiguous
        let rowTint: Color = isRunning
            ? (state == .runningManaged ? LoftPalette.success : LoftPalette.caution)
            : (active ? LoftPalette.danger : LoftPalette.accent)
        let fillOpacity: Double = selected ? (isRunning ? 0.17 : 0.14) : (isRunning ? 0.08 : (active ? 0.09 : 0.0))
        let strokeOpacity: Double = selected ? 0.48 : (active ? 0.24 : 0.0)

        return Button {
            selectedServiceID = svc.id
        } label: {
            serviceListRowContent(svc: svc, matched: matched, rowTint: rowTint, active: active, isRunning: isRunning)
                .padding(.leading, 5)
                .padding(.trailing, 9)
                .padding(.vertical, 7)
                .background(rowTint.opacity(fillOpacity), in: .rect(cornerRadius: 11, style: .continuous))
                .overlay {
                    if strokeOpacity > 0 {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(rowTint.opacity(strokeOpacity), lineWidth: selected ? 1.0 : 0.7)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func serviceListRowContent(
        svc: ServiceDefinition,
        matched: ServiceGroup?,
        rowTint: Color,
        active: Bool,
        isRunning: Bool
    ) -> some View {
        let selected = selectedServiceID == svc.id
        let status = ServiceStatusStyle.resolve(state: matched?.serviceState, hasSnapshot: viewModel.snapshot != nil)
        let meta = viewModel.hexlyMetadata(for: svc)
        let prefix = meta?.identity.emoji.map { "\($0) " } ?? ""
        return HStack(alignment: .center, spacing: 9) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(active ? rowTint : Color.clear)
                .frame(width: 3, height: 34)
            GroupIconView(descriptor: resolvedIcon(for: svc, matched: matched), size: 28)
                .saturation(active ? 1.0 : 0.25)
                .opacity(active ? 1.0 : 0.58)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(prefix)\(svc.name)")
                    .font(.system(size: 13, weight: selected || isRunning ? .semibold : .medium))
                    .foregroundStyle(active || selected ? Color.primary : Color.primary.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                if let desc = meta?.identity.preferredDescription {
                    Text(desc)
                        .font(.system(size: 10.5))
                        .foregroundStyle(isRunning ? LoftPalette.detail : LoftPalette.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                serviceRowBadges(svc: svc, matched: matched, isRunning: isRunning)
            }
            Spacer(minLength: 4)
            serviceRowStatusIndicator(svc: svc, status: status, isRunning: isRunning)
        }
    }

    private func serviceRowStatusIndicator(
        svc: ServiceDefinition,
        status: ServiceStatusStyle,
        isRunning: Bool
    ) -> some View {
        let transition = viewModel.lifecycleTransition(forServiceID: svc.id)
        return HStack(spacing: 5) {
            if let transition {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.7)
                    .frame(width: 10, height: 10)
                Text(transition.progressLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LoftPalette.accent)
            } else {
                Circle()
                    .fill(status.tint)
                    .frame(width: 7, height: 7)
                    .shadow(color: isRunning ? status.tint.opacity(0.75) : .clear, radius: 4)
                Text(status.label)
                    .font(.system(size: 10, weight: isRunning ? .semibold : .medium))
                    .foregroundStyle(isRunning ? status.tint : LoftPalette.muted)
            }
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3.5)
        .background(
            (transition != nil ? LoftPalette.accent : (isRunning ? status.tint : LoftPalette.muted))
                .opacity(isRunning || transition != nil ? 0.16 : 0.10),
            in: Capsule()
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func serviceRowBadges(svc: ServiceDefinition, matched: ServiceGroup?, isRunning: Bool) -> some View {
        let port = matched?.listeningSockets.first?.port ?? svc.expectedPorts.first
        let memBytes = matched?.totalFootprintBytes ?? 0
        HStack(spacing: 5) {
            Text(svc.mode == .launchd ? "Launchd" : "Mode A")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(isRunning ? LoftPalette.detail : LoftPalette.muted)
            if let port {
                Text(verbatim: ":\(port)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(isRunning ? LoftPalette.accent : LoftPalette.muted)
            }
            if memBytes > 0 {
                Text(CLIJSON.formatBytes(memBytes))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(LoftPalette.detail)
            }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let id = selectedServiceID, let svc = viewModel.services.first(where: { $0.id == id }) {
            ServiceDetailInspector(
                viewModel: viewModel,
                service: svc,
                matchedGroup: matchedGroup(for: svc.id)
            ) {
                editingServiceID = svc.id
            }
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
        selectedServiceID = sortedServices.first?.id
    }

    private func matchedGroup(for serviceID: String) -> ServiceGroup? {
        viewModel.snapshot?.groups.first { $0.serviceDefinition?.id == serviceID }
    }

    private func resolvedIcon(for svc: ServiceDefinition, matched: ServiceGroup?) -> LogoDescriptor {
        if let matched {
            return viewModel.resolvedLogo(for: matched)
        }
        return LogoEnricher.resolve(
            customLogoPath: svc.logoPath ?? viewModel.hexlyMetadata(for: svc)?.localIconPath,
            projectRoot: svc.cwd,
            appBundlePath: nil,
            commandLine: svc.command.joined(separator: " ")
        )
    }

    private func compareServices(_ lhs: ServiceDefinition, _ rhs: ServiceDefinition) -> Bool {
        let cmp = rawServiceComparison(lhs, rhs)
        if cmp == .orderedSame {
            return lhs.id < rhs.id
        }
        return sortAscending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
    }

    private func rawServiceComparison(_ lhs: ServiceDefinition, _ rhs: ServiceDefinition) -> ComparisonResult {
        let lg = matchedGroup(for: lhs.id)
        let rg = matchedGroup(for: rhs.id)
        switch listSort {
        case .priority:
            let lr = priorityRank(for: lg)
            let rr = priorityRank(for: rg)
            if lr != rr { return lr < rr ? .orderedAscending : .orderedDescending }
            let lScore = LoftViewModel.resourcePressureScore(for: lg)
            let rScore = LoftViewModel.resourcePressureScore(for: rg)
            if lScore != rScore { return lScore > rScore ? .orderedAscending : .orderedDescending }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        case .name:
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        case .mode:
            let lr = lhs.mode == .launchd ? 0 : 1
            let rr = rhs.mode == .launchd ? 0 : 1
            if lr != rr { return lr < rr ? .orderedAscending : .orderedDescending }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        case .memory:
            let lm = lg?.totalFootprintBytes ?? 0
            let rm = rg?.totalFootprintBytes ?? 0
            if lm != rm { return lm < rm ? .orderedAscending : .orderedDescending }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        }
    }

    private func priorityRank(for group: ServiceGroup?) -> Int {
        if let severity = viewModel.activeAlertSeverity(for: group) {
            if severity == .critical { return 0 }
            if severity == .warning { return 1 }
        }
        switch group?.serviceState {
        case .portConflict, .ambiguous: return 2
        case .runningManaged: return 3
        case .runningExternal: return 4
        case .stopped, nil: return 5
        }
    }
}
