import LoftCore
import SwiftUI

struct PopoverView: View {
    @Bindable var viewModel: LoftViewModel
    let onOpenMainWindow: (MainWindowTab) -> Void
    let onOpenAddService: () -> Void
    let onOpenServiceLogs: (ServiceDefinition) -> Void
    let onSaveGroup: (ServiceGroup) -> Void

    var body: some View {
        let display = viewModel.popoverDisplayData()
        ZStack {
            VisualEffectSurface(material: .popover, blendingMode: .behindWindow)
            LoftTheme.canvasTint
            VStack(spacing: 10) {
                PopoverHeroHeaderView(viewModel: viewModel, onOpenAddService: onOpenAddService) {
                    onOpenMainWindow(.allPorts)
                }
                PopoverTelemetryGridView(viewModel: viewModel)
                alertBannerStack
                cleanActionBannerStack
                PopoverControlsBarView(viewModel: viewModel, counts: display.counts)
                processTableCard(items: display.groups)
                footerDock
            }
            .padding(14)
            keyboardShortcutsLayer
        }
        .frame(width: 420, height: 640)
    }

    private var keyboardShortcutsLayer: some View {
        Group {
            Button { Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) } } label: {
                EmptyView()
            }
            .keyboardShortcut("r", modifiers: .command)
            Button { onOpenAddService() } label: { EmptyView() }
                .keyboardShortcut("n", modifiers: .command)
            Button { onOpenMainWindow(.settings) } label: { EmptyView() }
                .keyboardShortcut(",", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var alertBannerStack: some View {
        if let actionErr = viewModel.actionError {
            bannerRow(text: actionErr, tint: LoftTheme.coral, icon: "xmark.octagon.fill", dismissable: true)
        } else if let scanErr = viewModel.scanError {
            bannerRow(text: scanErr, tint: LoftTheme.coral, icon: "xmark.octagon.fill", dismissable: false)
        } else if let firstAlert = viewModel.allAlerts.first {
            let tint = viewModel.hasCriticalAlert ? LoftTheme.coral : LoftTheme.amber
            bannerRow(
                text: "\(viewModel.allAlerts.count) alert(s): \(firstAlert.message)",
                tint: tint,
                icon: "exclamationmark.triangle.fill",
                dismissable: false
            )
        }
    }

    @ViewBuilder
    private var cleanActionBannerStack: some View {
        if let preview = viewModel.cleanPreviewResult, preview.totalCandidates > 0 {
            cleanConfirmBanner(candidates: preview.totalCandidates)
        } else if let notice = viewModel.cleanStatusNotice {
            bannerRow(
                text: notice,
                tint: LoftTheme.mint,
                icon: "checkmark.circle.fill",
                dismissable: false
            ) { viewModel.dismissCleanPreview() }
        }
    }

    private func cleanConfirmBanner(candidates: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 11.5))
                .foregroundStyle(LoftTheme.amber)
            Text("Stop \(candidates) agent tree(s) idle >4h?")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(LoftTheme.inkPrimary)
            Spacer()
            Button("Cancel") { viewModel.dismissCleanPreview() }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
            Button("Confirm") { Task { await viewModel.cleanIdleAgents(dryRun: false) } }
                .buttonStyle(.borderedProminent)
                .tint(LoftTheme.amber)
                .controlSize(.mini)
                .disabled(viewModel.isCleaningIdle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(LoftTheme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(LoftTheme.amber.opacity(0.30), lineWidth: 0.75)
        )
    }

    private func processTableCard(items: [ServiceGroup]) -> some View {
        LoftBentoCard(padding: 6) {
            VStack(spacing: 0) {
                HStack(spacing: LoftMetrics.rowSpacing) {
                    Text("Processes & Ports")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("MEM")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(width: LoftMetrics.memColWidth, alignment: .trailing)
                    Text("CPU")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(width: LoftMetrics.cpuColWidth, alignment: .trailing)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

                Divider().overlay(LoftTheme.dividerColor)

                if viewModel.telemetryReadiness == .loading {
                    loadingState
                } else if viewModel.telemetryReadiness == .failed {
                    failedState
                } else if items.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(items) { group in
                                PopoverGroupCardView(
                                    group: group,
                                    viewModel: viewModel,
                                    onOpenLogs: onOpenServiceLogs,
                                    onSaveGroup: onSaveGroup
                                )
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var loadingState: some View {
        VStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Scanning ports & process trees…")
                .font(.system(size: 12))
                .foregroundStyle(LoftTheme.inkTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 28)
    }

    private var failedState: some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 20))
                .foregroundStyle(LoftTheme.coral)
            Text("Scan failed")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(LoftTheme.inkPrimary)
            Button("Retry Scan") {
                Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) }
            }
            .buttonStyle(.borderedProminent)
            .tint(LoftTheme.cobalt)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 28)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 20))
                .foregroundStyle(LoftTheme.inkTertiary)
            let msg = viewModel.searchText.isEmpty
                ? "No processes in this scope"
                : "No matches for \"\(viewModel.searchText)\""
            Text(msg)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LoftTheme.inkSecondary)
            if !viewModel.searchText.isEmpty || viewModel.selectedPopoverFilter != .all {
                Button("Reset Filter") {
                    viewModel.searchText = ""
                    viewModel.selectedPopoverFilter = .all
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 28)
    }

    private func bannerRow(
        text: String,
        tint: Color,
        icon: String,
        dismissable: Bool,
        onDismissCustom: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(LoftTheme.inkPrimary)
                .lineLimit(2)
            Spacer()
            if dismissable || onDismissCustom != nil {
                Button {
                    if let onDismissCustom { onDismissCustom() } else { viewModel.dismissActionError() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkSecondary)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss Banner")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(tint.opacity(0.28), lineWidth: 0.75)
        )
    }

    private var footerDock: some View {
        let caddyInfo = footerCaddyStatus()
        return LoftBentoCard(padding: 9, cornerRadius: 12) {
            HStack(spacing: 8) {
                Button { onOpenMainWindow(.caddy) } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(caddyInfo.tint)
                            .frame(width: 7, height: 7)
                        Text(caddyInfo.label)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LoftTheme.inkSecondary)
                            .monospacedDigit()
                    }
                }
                .buttonStyle(.plain)
                .help("Inspect Caddy Routes")

                Spacer()
                Button {
                    Task { await viewModel.previewCleanIdleAgents() }
                } label: {
                    Label(viewModel.isCleaningIdle ? "Checking…" : "Clean Idle", systemImage: "sparkles")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.isCleaningIdle || viewModel.cleanPreviewResult != nil)
                .help("Preview and stop agent trees idle over 4 hours")

                LoftGhostIconButton(systemImage: "gearshape", help: "Settings (⌘,)") {
                    onOpenMainWindow(.settings)
                }
            }
        }
    }

    private func footerCaddyStatus() -> (label: String, tint: Color) {
        let caddy = viewModel.snapshot?.caddyStatus ?? CaddyStatus()
        if !viewModel.config.caddy.enabled {
            return ("Caddy off", LoftTheme.inkTertiary)
        }
        switch viewModel.telemetryReadiness {
        case .loading: return ("Caddy …", LoftTheme.cobalt)
        case .failed: return ("Scan failed", LoftTheme.coral)
        case .stale:
            return (caddy.reachable ? "Caddy · \(caddy.routeCount) (stale)" : "Caddy stale", LoftTheme.amber)
        case .ready:
            return caddy.reachable
                ? ("Caddy · \(caddy.routeCount) routes", LoftTheme.mint)
                : ("Caddy offline", LoftTheme.inkTertiary)
        }
    }
}
