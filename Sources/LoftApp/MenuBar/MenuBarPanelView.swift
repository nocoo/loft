import LoftCore
import SwiftUI

enum MenuPanelAction {
    case openWorkspace(WorkspaceTab)
    case openAddService
    case openServiceLogs(ServiceDefinition)
    case editService(ServiceDefinition)
    case inspectGroup(ServiceGroup)
    case saveGroup(ServiceGroup)
    case quit
}

struct MenuBarPanelView: View {
    static let width: CGFloat = 548

    @Bindable var viewModel: LoftViewModel
    let perform: (MenuPanelAction) -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @State private var presented = false
    @State private var heroHovered = false

    var body: some View {
        let display = viewModel.popoverDisplayData()
        VStack(spacing: 8) {
            topHeader
            heroBanner
            TelemetryTrendsView(viewModel: viewModel, compact: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .loftSurface(radius: 14)
            statusBanners
            controlsSection(display: display)
            groupListSection(items: display.groups)
            Divider()
            footerBar
        }
        .padding(12)
        .frame(width: Self.width)
        .background {
            if reduceTransparency {
                LoftPalette.canvas
            } else {
                WindowMaterial(material: .underWindowBackground, radius: LoftPalette.panelRadius, alwaysActive: true)
                LoftPalette.canvas.opacity(0.48)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: LoftPalette.panelRadius, style: .continuous)
                .strokeBorder(LoftPalette.edge.opacity(0.85), lineWidth: 0.8)
        }
        .clipShape(.rect(cornerRadius: LoftPalette.panelRadius, style: .continuous))
        .tint(LoftPalette.accent)
        .scaleEffect(presented || reduceMotion ? 1 : 0.97, anchor: .topTrailing)
        .opacity(presented || reduceMotion ? 1 : 0)
        .background(shortcutsLayer)
        .onAppear {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.16)) { presented = true }
        }
    }

    private var topHeader: some View {
        HStack(spacing: 9) {
            BrandLogoView(size: 28)
            Text("Loft")
                .font(.system(size: 17.5, weight: .bold))
            Text(readinessSummary)
                .font(LoftPalette.caption.monospacedDigit())
                .foregroundStyle(LoftPalette.detail)
                .fixedSize(horizontal: true, vertical: false)
            Spacer()
            ToolbarAction(title: "Register Service (⌘N)", symbol: "plus") { perform(.openAddService) }
            ToolbarAction(
                title: "Refresh Telemetry (⌘R)",
                symbol: "arrow.clockwise",
                feedback: { ToolbarFeedback(symbol: "arrow.clockwise", color: LoftPalette.accent, spins: true) },
                action: { Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) } }
            )
            ToolbarAction(title: "Open Workspace", symbol: "macwindow") { perform(.openWorkspace(.ports)) }
        }
        .padding(.horizontal, 3)
    }

    private var heroBanner: some View {
        let scoreText = viewModel.healthScore.map(String.init) ?? "—"
        let load = min(1.0, CGFloat(viewModel.totalActiveCPUPercent / 60.0))
        return Button {
            perform(.openWorkspace(.ports))
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Circle()
                            .fill(healthDotColor)
                            .frame(width: 8, height: 8)
                            .shadow(color: healthDotColor.opacity(0.7), radius: 4, y: 1)
                        Text("Health \(scoreText)")
                            .font(.system(size: 18, weight: .bold, design: .rounded).monospacedDigit())
                        Text("· \(viewModel.healthLabel)")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.86))
                    }
                    Text(heroSubtitle)
                        .font(LoftPalette.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.82))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background { SignalFieldView(loadFactor: load, compact: true, hovered: heroHovered) }
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(.white.opacity(0.14), lineWidth: 0.7)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
        .onHover { heroHovered = $0 }
    }

    @ViewBuilder
    private var statusBanners: some View {
        if let err = viewModel.actionError {
            inlineBanner(text: err, symbol: "xmark.octagon.fill", tint: LoftPalette.danger) {
                viewModel.dismissActionError()
            }
        } else if let preview = viewModel.cleanPreviewResult, preview.totalCandidates > 0 {
            cleanConfirmRow(candidates: preview.totalCandidates)
        } else if let alert = viewModel.featuredAlert, alert.severity != .info {
            let tint = alert.severity == .critical ? LoftPalette.danger : LoftPalette.caution
            alertBannerButton(alert: alert, tint: tint)
        } else if let notice = viewModel.actionNotice {
            inlineBanner(text: notice, symbol: "checkmark.circle.fill", tint: LoftPalette.success) {
                viewModel.dismissActionNotice()
            }
        } else if let notice = viewModel.cleanStatusNotice {
            inlineBanner(text: notice, symbol: "checkmark.circle.fill", tint: LoftPalette.success) {
                viewModel.dismissCleanPreview()
            }
        } else if let alert = viewModel.featuredAlert {
            alertBannerButton(alert: alert, tint: LoftPalette.caution)
        }
    }

    private func controlsSection(display: PopoverDisplayData) -> some View {
        let sortBinding = Binding(
            get: { viewModel.sortOrder },
            set: { viewModel.applySortOption($0) }
        )
        return VStack(spacing: 7) {
            HStack(spacing: 7) {
                LoftSearchField(
                    placeholder: "Filter project, port, domain, PID…",
                    text: $viewModel.searchText,
                    height: 30,
                    isFocused: $searchFocused
                )
                LoftSelectMenu(
                    title: "Sort Order",
                    options: [
                        (.importance, "Priority"),
                        (.memoryDesc, "Memory"),
                        (.cpuDesc, "CPU"),
                        (.portAsc, "Port"),
                        (.nameAsc, "Name"),
                        (.uptimeDesc, "Uptime")
                    ],
                    selection: sortBinding,
                    width: 112,
                    compact: true,
                    height: 30
                )
                SortDirectionButton(ascending: viewModel.sortAscending, height: 30) {
                    viewModel.toggleSort(by: viewModel.sortOrder)
                }
                systemFilterButton(hiddenCount: display.hiddenSystemCount)
            }
            LoftSegmentedPicker(
                options: PopoverFilter.allCases.map { filter in
                    LoftSegmentOption(
                        value: filter,
                        title: filter.label,
                        count: display.counts[filter] ?? 0
                    )
                },
                selection: $viewModel.selectedPopoverFilter,
                minHeight: 27
            )
        }
    }

    private func systemFilterButton(hiddenCount: Int) -> some View {
        let active = viewModel.showSystemProcesses
        let title = active ? "System On" : (hiddenCount > 0 ? "System (\(hiddenCount))" : "System")
        return Button {
            viewModel.setShowSystemProcesses(!viewModel.showSystemProcesses)
        } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(active ? LoftPalette.accent : LoftPalette.detail)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(
                    active ? LoftPalette.accent.opacity(0.14) : LoftPalette.surface.opacity(0.9),
                    in: .rect(cornerRadius: 10, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(active ? LoftPalette.accent.opacity(0.38) : LoftPalette.edge, lineWidth: 0.8)
                }
                .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
                .contentShape(.rect(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressFeedback())
        .help(active ? "Hide macOS system daemons" : "Show hidden macOS system daemons")
    }

    private func groupListSection(items: [ServiceGroup]) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                SortableColumnHeader(
                    title: viewModel.sortOrder == .nameAsc ? "Name" : "Priority / Process",
                    active: viewModel.sortOrder == .importance || viewModel.sortOrder == .nameAsc,
                    ascending: viewModel.sortAscending,
                    alignment: .leading
                ) { viewModel.toggleSort(by: viewModel.sortOrder == .nameAsc ? .nameAsc : .importance) }
                    .frame(maxWidth: .infinity, alignment: .leading)

                SortableColumnHeader(
                    title: "MEM",
                    active: viewModel.sortOrder == .memoryDesc,
                    ascending: viewModel.sortAscending,
                    alignment: .trailing
                ) { viewModel.toggleSort(by: .memoryDesc) }
                    .frame(width: LoftPalette.memColWidth, alignment: .trailing)

                SortableColumnHeader(
                    title: "CPU",
                    active: viewModel.sortOrder == .cpuDesc,
                    ascending: viewModel.sortAscending,
                    alignment: .trailing
                ) { viewModel.toggleSort(by: .cpuDesc) }
                    .frame(width: LoftPalette.cpuColWidth, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            Divider()
            tableContent(items: items)
        }
        .padding(5)
        .loftSurface(radius: 15)
    }

    @ViewBuilder
    private func tableContent(items: [ServiceGroup]) -> some View {
        if viewModel.telemetryReadiness == .loading {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Scanning ports & process trees…")
                    .font(LoftPalette.caption)
                    .foregroundStyle(LoftPalette.detail)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 200)
        } else if items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "tray")
                    .font(.system(size: 20))
                    .foregroundStyle(LoftPalette.muted)
                let emptyText = viewModel.searchText.isEmpty
                    ? "No processes in this scope"
                    : "No matches for \"\(viewModel.searchText)\""
                Text(emptyText)
                    .font(LoftPalette.caption)
                    .foregroundStyle(LoftPalette.detail)
                if !viewModel.searchText.isEmpty || viewModel.selectedPopoverFilter != .all {
                    Button("Reset Filter") {
                        viewModel.searchText = ""
                        viewModel.selectedPopoverFilter = .all
                    }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 200)
        } else {
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(items) { group in
                        ProcessGroupRowView(
                            group: group,
                            viewModel: viewModel,
                            onOpenLogs: { perform(.openServiceLogs($0)) },
                            onEditService: { perform(.editService($0)) },
                            onInspectGroup: { perform(.inspectGroup($0)) },
                            onSaveGroup: { perform(.saveGroup($0)) }
                        )
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(minHeight: 220, maxHeight: 370)
        }
    }
}

private extension MenuBarPanelView {
    var footerBar: some View {
        let caddy = caddyStatusSummary
        return HStack(spacing: 12) {
            Button {
                perform(.openWorkspace(.caddy))
            } label: {
                HStack(spacing: 5) {
                    Circle().fill(caddy.color).frame(width: 6.5, height: 6.5)
                    Text(caddy.text).monospacedDigit()
                }
            }
            .buttonStyle(.borderless)
            .help("Inspect Caddy Routes")

            Button {
                Task { await viewModel.previewCleanIdleAgents() }
            } label: {
                Label(viewModel.isCleaningIdle ? "Checking…" : "Clean Idle", systemImage: "sparkles")
            }
            .buttonStyle(.borderless)
            .disabled(viewModel.isCleaningIdle || viewModel.cleanPreviewResult != nil)

            Spacer()

            Button { perform(.openWorkspace(.about)) } label: {
                Text("v\(LoftCoreInfo.version)").monospacedDigit()
            }
            .buttonStyle(.borderless)
            .foregroundStyle(LoftPalette.detail)

            Button { perform(.openWorkspace(.settings)) } label: {
                Label("Settings", systemImage: "gearshape")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help("Settings (⌘,)")

            Button { perform(.quit) } label: {
                Label("Quit", systemImage: "power")
            }
            .buttonStyle(.borderless)
        }
        .font(LoftPalette.caption)
        .padding(.horizontal, 4)
    }

    var shortcutsLayer: some View {
        Group {
            Button { searchFocused = true } label: { EmptyView() }
                .keyboardShortcut("f", modifiers: .command)
            Button { Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) } } label: {
                EmptyView()
            }
            .keyboardShortcut("r", modifiers: .command)
            Button { perform(.openAddService) } label: { EmptyView() }
                .keyboardShortcut("n", modifiers: .command)
            Button { perform(.openWorkspace(.settings)) } label: { EmptyView() }
                .keyboardShortcut(",", modifiers: .command)
            Button { perform(.quit) } label: { EmptyView() }
                .keyboardShortcut("q", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    func cleanConfirmRow(candidates: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").foregroundStyle(LoftPalette.caution)
            Text("Stop \(candidates) agent tree(s) idle >4h?")
                .font(LoftPalette.caption)
            Spacer()
            Button("Cancel") { viewModel.dismissCleanPreview() }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
            Button("Confirm") { Task { await viewModel.cleanIdleAgents(dryRun: false) } }
                .buttonStyle(LoftButtonStyle(role: .caution, compact: true, horizontalPadding: 10))
                .disabled(viewModel.isCleaningIdle)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(LoftPalette.caution.opacity(0.13), in: .rect(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(LoftPalette.caution.opacity(0.28), lineWidth: 0.7)
        }
    }

    func alertBannerButton(alert: AlertItem, tint: Color) -> some View {
        Button {
            if alert.type == .caddyUnreachable {
                perform(.openWorkspace(.caddy))
            } else if !viewModel.focusAlert(alert) {
                perform(.openWorkspace(.ports))
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(tint)
                Text("\(viewModel.allAlerts.count) alert(s) · \(alert.message)")
                    .font(LoftPalette.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LoftPalette.detail)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(tint.opacity(0.13), in: .rect(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(tint.opacity(0.26), lineWidth: 0.7)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFeedback())
    }

    func inlineBanner(text: String, symbol: String, tint: Color, onDismiss: (() -> Void)?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text)
                .font(LoftPalette.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LoftPalette.detail)
                        .frame(width: 20, height: 20)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(tint.opacity(0.13), in: .rect(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(tint.opacity(0.26), lineWidth: 0.7)
        }
    }

    var readinessSummary: String {
        switch viewModel.telemetryReadiness {
        case .loading: "Scanning…"
        case .failed: "Scan Failed"
        case .stale: "Stale"
        case .ready: "Gen #\(viewModel.latestGeneration)"
        }
    }

    var heroSubtitle: String {
        let ports = viewModel.snapshot == nil ? "—" : "\(viewModel.totalListeningPortCount)"
        let managed = "\(viewModel.managedRunningCount)/\(viewModel.managedTotalCount)"
        return "\(ports) listening ports  ·  \(managed) managed active"
    }

    var healthDotColor: Color {
        guard let score = viewModel.healthScore, viewModel.telemetryReadiness != .failed else {
            return viewModel.telemetryReadiness == .failed ? LoftPalette.danger : .cyan
        }
        if score >= 90 && viewModel.telemetryReadiness == .ready { return .mint }
        return score >= 65 ? .orange : .pink
    }

    var caddyStatusSummary: (text: String, color: Color) {
        let caddy = viewModel.snapshot?.caddyStatus ?? CaddyStatus()
        guard viewModel.config.caddy.enabled else { return ("Caddy off", LoftPalette.muted) }
        guard viewModel.telemetryReadiness == .ready || viewModel.telemetryReadiness == .stale else {
            return ("Caddy …", LoftPalette.muted)
        }
        return caddy.reachable
            ? ("Caddy · \(caddy.routeCount)", LoftPalette.success)
            : ("Caddy offline", LoftPalette.muted)
    }
}
