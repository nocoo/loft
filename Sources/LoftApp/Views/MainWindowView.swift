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

    var shortcutKey: KeyEquivalent {
        switch self {
        case .allPorts: return "1"
        case .services: return "2"
        case .caddy: return "3"
        case .settings: return "4"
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
        .background(keyboardShortcutsLayer)
        .frame(minWidth: 840, minHeight: 540)
    }

    private var keyboardShortcutsLayer: some View {
        Group {
            ForEach(MainWindowTab.allCases) { tab in
                Button { router.selectedTab = tab } label: { EmptyView() }
                    .keyboardShortcut(tab.shortcutKey, modifiers: .command)
            }
            Button { router.selectedTab = .settings } label: { EmptyView() }
                .keyboardShortcut(",", modifiers: .command)
            Button { Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) } } label: {
                EmptyView()
            }
            .keyboardShortcut("r", modifiers: .command)
            Button {
                router.selectedTab = .services
                router.showAddServiceSheet = true
            } label: { EmptyView() }
                .keyboardShortcut("n", modifiers: .command)
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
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
                    Text(readinessFooterLabel)
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(readinessFooterColor)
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
                    globalErrorBanner(actionErr, dismissable: true)
                }
                if let scanErr = viewModel.scanError, viewModel.telemetryReadiness == .stale {
                    staleBanner(scanErr)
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

    private func globalErrorBanner(_ message: String, dismissable: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(LoftTheme.coral)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LoftTheme.inkPrimary)
                .lineLimit(2)
            Spacer()
            if dismissable {
                Button("Dismiss") { viewModel.dismissActionError() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11.5, weight: .semibold))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(LoftTheme.coral.opacity(0.14))
    }

    private func staleBanner(_ message: String) -> some View {
        let timeStr = viewModel.lastSuccessfulScanAt.map {
            DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .medium)
        } ?? "unknown"
        return HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(LoftTheme.amber)
            Text("Scan stale (last updated \(timeStr)): \(message)")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(LoftTheme.inkPrimary)
                .lineLimit(1)
            Spacer()
            Button("Retry") {
                Task { await viewModel.refreshNow(forceLaunchd: true, forceCaddy: true) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(LoftTheme.amber.opacity(0.14))
    }

    private var readinessFooterLabel: String {
        switch viewModel.telemetryReadiness {
        case .loading: return "Initial scan…"
        case .failed: return "Scan failed"
        case .stale:
            let timeStr = viewModel.lastSuccessfulScanAt.map {
                DateFormatter.localizedString(from: $0, dateStyle: .none, timeStyle: .short)
            } ?? "?"
            return "Stale · \(timeStr)"
        case .ready: return "Gen #\(viewModel.latestGeneration)"
        }
    }

    private var readinessFooterColor: Color {
        switch viewModel.telemetryReadiness {
        case .failed: return LoftTheme.coral
        case .stale: return LoftTheme.amber
        case .loading, .ready: return LoftTheme.inkTertiary
        }
    }

    private func badgeText(for tab: MainWindowTab) -> String? {
        switch tab {
        case .allPorts: return viewModel.snapshot.map { "\($0.groups.count)" }
        case .services: return "\(viewModel.managedTotalCount)"
        case .caddy:
            guard let status = viewModel.snapshot?.caddyStatus,
                  viewModel.config.caddy.enabled,
                  status.reachable else { return nil }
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
