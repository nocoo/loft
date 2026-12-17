import LoftCore
import SwiftUI

enum MainWindowTab: String, Hashable, CaseIterable, Identifiable {
    case allPorts
    case services
    case caddy
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .allPorts: return "Ports & Activity"
        case .services: return "Managed Services"
        case .caddy: return "Caddy Routes"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .allPorts: return "dot.radiowaves.left.and.right"
        case .services: return "square.stack.3d.up"
        case .caddy: return "network"
        case .settings: return "gearshape"
        }
    }
}

@MainActor
@Observable
final class MainWindowRouter {
    var selectedTab: MainWindowTab = .allPorts
    var selectedServiceID: String?
    var showAddServiceSheet = false
}

struct MainWindowView: View {
    @Bindable var viewModel: LoftViewModel
    @Bindable var router: MainWindowRouter
    let onSaveGroup: (ServiceGroup) -> Void

    var body: some View {
        NavigationSplitView {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 205, ideal: 220, max: 250)
        } detail: {
            detailContainer
        }
        .frame(minWidth: 840, minHeight: 540)
    }

    private var sidebarContent: some View {
        ZStack {
            VisualEffectSurface(material: .sidebar, blendingMode: .behindWindow)
            LoftTheme.canvasTint.opacity(0.6)
            VStack(alignment: .leading, spacing: 14) {
                sidebarHeader
                VStack(spacing: 4) {
                    ForEach(MainWindowTab.allCases) { tab in
                        sidebarRow(for: tab)
                    }
                }
                Spacer()
                sidebarFooter
            }
            .padding(12)
        }
    }

    private var sidebarHeader: some View {
        HStack(spacing: 9) {
            HealthRingEmblem(
                color: sidebarHealthColor,
                progress: viewModel.healthScore.map { Double($0) / 100.0 }
            )
            VStack(alignment: .leading, spacing: 1) {
                Text("Loft")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(LoftTheme.inkPrimary)
                Text(viewModel.healthScore.map { "Health \($0) · \(viewModel.healthLabel)" } ?? viewModel.healthLabel)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(LoftTheme.inkSecondary)
            }
            Spacer()
        }
        .padding(.top, 10)
        .padding(.horizontal, 6)
    }

    private func sidebarRow(for tab: MainWindowTab) -> some View {
        let isSelected = router.selectedTab == tab
        let badge = badgeText(for: tab)
        return Button {
            router.selectedTab = tab
        } label: {
            HStack(spacing: 8) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(isSelected ? LoftTheme.cobalt : LoftTheme.inkSecondary)
                    .frame(width: 18)
                Text(tab.title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? LoftTheme.inkPrimary : LoftTheme.inkSecondary)
                Spacer()
                if let badge {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? LoftTheme.cobalt : LoftTheme.inkTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(LoftTheme.pillSurface, in: Capsule())
                }
            }
            .padding(.horizontal, 10)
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

    private var sidebarFooter: some View {
        LoftBentoCard(padding: 10, cornerRadius: 11) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Polling every \(viewModel.activePollingIntervalSec)s")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(LoftTheme.inkSecondary)
                    Text(viewModel.snapshot == nil ? "Initial scan…" : "Gen #\(viewModel.latestGeneration)")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(LoftTheme.inkTertiary)
                }
                Spacer()
                LoftGhostIconButton(systemImage: "arrow.clockwise", help: "Refresh Now (⌘R)") {
                    Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) }
                }
            }
        }
    }

    private var detailContainer: some View {
        ZStack {
            VisualEffectSurface(material: .underWindowBackground, blendingMode: .behindWindow)
            LoftTheme.canvasTint.opacity(0.55)
            VStack(spacing: 0) {
                if let actionErr = viewModel.actionError {
                    globalErrorBanner(actionErr)
                }
                activeDetailView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private var activeDetailView: some View {
        switch router.selectedTab {
        case .allPorts:
            PortsDashboardView(
                viewModel: viewModel,
                onOpenServiceLogs: { svc in
                    router.selectedServiceID = svc.id
                    router.selectedTab = .services
                },
                onOpenCaddy: { router.selectedTab = .caddy },
                onOpenAddService: {
                    router.showAddServiceSheet = true
                    router.selectedTab = .services
                },
                onSaveGroup: onSaveGroup
            )
        case .services:
            ServicesInspectorView(
                viewModel: viewModel,
                selectedServiceID: $router.selectedServiceID,
                showAddSheet: $router.showAddServiceSheet
            )
        case .caddy:
            CaddyRoutesView(viewModel: viewModel) {
                router.selectedTab = .settings
            }
        case .settings:
            SettingsView(viewModel: viewModel)
        }
    }

    private func globalErrorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(LoftTheme.coral)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LoftTheme.inkPrimary)
                .lineLimit(2)
            Spacer()
            Button("Dismiss") { viewModel.dismissActionError() }
                .buttonStyle(.borderless)
                .font(.system(size: 11.5, weight: .semibold))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(LoftTheme.coral.opacity(0.14))
    }

    private func badgeText(for tab: MainWindowTab) -> String? {
        switch tab {
        case .allPorts: return viewModel.snapshot.map { "\($0.groups.count)" }
        case .services: return "\(viewModel.managedTotalCount)"
        case .caddy:
            guard let status = viewModel.snapshot?.caddyStatus, status.reachable else { return nil }
            return "\(status.routeCount)"
        case .settings: return nil
        }
    }

    private var sidebarHealthColor: Color {
        guard let score = viewModel.healthScore, viewModel.telemetryReadiness != .failed else {
            return viewModel.telemetryReadiness == .failed ? LoftTheme.coral : LoftTheme.cobalt
        }
        if score >= 90 && viewModel.telemetryReadiness == .ready { return LoftTheme.mint }
        if score >= 65 { return LoftTheme.amber }
        return LoftTheme.coral
    }
}
