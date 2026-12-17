import LoftCore
import SwiftUI

struct PopoverView: View {
    @Bindable var viewModel: LoftViewModel
    let onOpenMainWindow: (MainWindowTab) -> Void
    let onOpenServiceLogs: (ServiceDefinition) -> Void

    var body: some View {
        ZStack {
            VisualEffectSurface(material: .popover, blendingMode: .behindWindow)
            LoftTheme.canvasTint
            VStack(spacing: 10) {
                PopoverHeroHeaderView(viewModel: viewModel, onOpenMainWindow: onOpenMainWindow)
                PopoverTelemetryGridView(viewModel: viewModel)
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
                PopoverControlsBarView(viewModel: viewModel)
                processTableCard
                footerDock
            }
            .padding(14)
        }
        .frame(width: 420, height: 640)
    }

    private var processTableCard: some View {
        let items = viewModel.filteredAllGroups
        return LoftBentoCard(padding: 6) {
            VStack(spacing: 0) {
                HStack {
                    Text("Processes & Ports")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkSecondary)
                    Spacer()
                    Text("MEM")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(width: 64, alignment: .trailing)
                    Text("CPU")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LoftTheme.inkTertiary)
                        .frame(width: 48, alignment: .trailing)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)

                Divider().overlay(LoftTheme.dividerColor)

                if viewModel.snapshot == nil {
                    loadingState
                } else if items.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(items) { group in
                                PopoverGroupCardView(
                                    group: group,
                                    viewModel: viewModel,
                                    onOpenLogs: onOpenServiceLogs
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

    private func bannerRow(text: String, tint: Color, icon: String, dismissable: Bool) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(LoftTheme.inkPrimary)
                .lineLimit(2)
            Spacer()
            if dismissable {
                Button { viewModel.dismissActionError() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(LoftTheme.inkSecondary)
                }
                .buttonStyle(.plain)
                .help("Dismiss Error")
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
        let caddy = viewModel.snapshot?.caddyStatus ?? CaddyStatus()
        return LoftBentoCard(padding: 9, cornerRadius: 12) {
            HStack(spacing: 8) {
                Button { onOpenMainWindow(.caddy) } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(caddy.reachable ? LoftTheme.mint : LoftTheme.inkTertiary)
                            .frame(width: 7, height: 7)
                        Text(caddy.reachable ? "Caddy · \(caddy.routeCount) routes" : "Caddy offline")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(LoftTheme.inkSecondary)
                            .monospacedDigit()
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                Button {
                    Task { await viewModel.cleanIdleAgents(dryRun: false) }
                } label: {
                    Label("Clean Idle", systemImage: "sparkles")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Clean idle coding-agent processes")

                Button { onOpenMainWindow(.allPorts) } label: {
                    Label("Dashboard", systemImage: "macwindow")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .tint(LoftTheme.cobalt)
                .controlSize(.small)
            }
        }
    }
}
