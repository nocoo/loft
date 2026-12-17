import AppKit
import LoftCore
import SwiftUI

struct CaddyRoutesView: View {
    @Bindable var viewModel: LoftViewModel
    let onOpenSettings: () -> Void

    @State private var routeQuery = ""
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        let caddy = viewModel.snapshot?.caddyStatus ?? CaddyStatus()
        let activePorts = Set((viewModel.snapshot?.groups ?? []).flatMap { $0.listeningSockets.map(\.port) })
        let filtered = filteredRoutes(caddy.routes)

        VStack(alignment: .leading, spacing: 14) {
            headerCard(caddy: caddy)
            searchBar
            routesListCard(caddy: caddy, routes: filtered, activePorts: activePorts)
        }
        .padding(18)
        .background(
            Button { isSearchFocused = true } label: { EmptyView() }
                .frame(width: 0, height: 0)
                .opacity(0)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityHidden(true)
        )
    }

    private func headerCard(caddy: CaddyStatus) -> some View {
        let badge = headerStatusBadge(caddy: caddy)
        return LoftBentoCard(padding: 14) {
            HStack(spacing: 12) {
                LoftGroupIconView(descriptor: .runtimeBadge(.caddy), size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Caddy Reverse Proxy")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(LoftTheme.inkPrimary)
                        LoftStatusBadge(text: badge.label, tint: badge.tint)
                    }
                    Text("\(caddy.adminURL) · Port 443 \(caddy.listening443 ? "listening" : "inactive")")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(LoftTheme.inkSecondary)
                }
                Spacer()
                Button("Caddy Settings") { onOpenSettings() }
                    .buttonStyle(.bordered)
                Button {
                    Task { await viewModel.refreshNow(forceCaddy: true) }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .tint(LoftTheme.cobalt)
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(LoftTheme.inkTertiary)
            TextField("Filter domain or upstream port...", text: $routeQuery)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($isSearchFocused)
                .onExitCommand {
                    if !routeQuery.isEmpty { routeQuery = "" }
                    isSearchFocused = false
                }
            if !routeQuery.isEmpty {
                Button { routeQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(LoftTheme.inkTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear Filter (Esc)")
                .accessibilityLabel("Clear Route Filter")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            LoftTheme.wellSurface,
            in: RoundedRectangle(cornerRadius: LoftMetrics.wellRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: LoftMetrics.wellRadius, style: .continuous)
                .strokeBorder(LoftTheme.cardBorder, lineWidth: 1)
        )
    }

    private func routesListCard(caddy: CaddyStatus, routes: [CaddyRoute], activePorts: Set<Int>) -> some View {
        LoftBentoCard(padding: 8) {
            if !viewModel.config.caddy.enabled {
                caddyDisabledView
            } else if viewModel.telemetryReadiness == .loading {
                ProgressView("Querying Caddy Admin API…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.telemetryReadiness == .failed {
                caddyFailedView
            } else if !caddy.reachable {
                caddyUnreachableView(caddy: caddy)
            } else if routes.isEmpty {
                Text(routeQuery.isEmpty ? "No Caddy routes configured." : "No routes match \"\(routeQuery)\".")
                    .font(.system(size: 12.5))
                    .foregroundStyle(LoftTheme.inkTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(routes, id: \.self) { route in
                            routeRow(route, activePorts: activePorts)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var caddyDisabledView: some View {
        VStack(spacing: 8) {
            Image(systemName: "network.slash")
                .font(.system(size: 22))
                .foregroundStyle(LoftTheme.inkTertiary)
            Text("Caddy discovery is disabled")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LoftTheme.inkSecondary)
            Button("Enable in Settings") { onOpenSettings() }
                .buttonStyle(.borderedProminent)
                .tint(LoftTheme.cobalt)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var caddyFailedView: some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 22))
                .foregroundStyle(LoftTheme.coral)
            Text(viewModel.scanError ?? "Telemetry scan failed.")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(LoftTheme.inkPrimary)
            Button("Retry") { Task { await viewModel.refreshNow(forceCaddy: true) } }
                .buttonStyle(.borderedProminent)
                .tint(LoftTheme.cobalt)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func caddyUnreachableView(caddy: CaddyStatus) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "network.slash")
                .font(.system(size: 22))
                .foregroundStyle(LoftTheme.inkTertiary)
            Text("Caddy Admin API is not reachable")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LoftTheme.inkSecondary)
            Text(caddy.errorMessage ?? "Start Caddy or verify the Admin API URL in Settings.")
                .font(.system(size: 11.5))
                .foregroundStyle(LoftTheme.inkTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func routeRow(_ route: CaddyRoute, activePorts: Set<Int>) -> some View {
        let status = upstreamStatus(for: route, activePorts: activePorts)
        return HStack(spacing: 10) {
            Circle()
                .fill(status.dotTint)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            if let urlStr = route.clickableURL, let url = URL(string: urlStr) {
                Link(route.host, destination: url)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LoftTheme.cobalt)
            } else {
                Text(route.host)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LoftTheme.inkPrimary)
            }
            Image(systemName: "arrow.right")
                .font(.system(size: 10))
                .foregroundStyle(LoftTheme.inkTertiary)
                .accessibilityHidden(true)
            Text(route.upstreamDial)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(LoftTheme.inkSecondary)
            Spacer()
            LoftStatusBadge(text: status.label, tint: status.badgeTint)
            Text(route.routeProtocol.rawValue.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(LoftTheme.inkTertiary)
            if let urlStr = route.clickableURL {
                LoftGhostIconButton(systemImage: "doc.on.doc", help: "Copy URL \(urlStr)") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(urlStr, forType: .string)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private struct RouteStatusStyle {
        let label: String
        let dotTint: Color
        let badgeTint: Color
    }

    private func upstreamStatus(for route: CaddyRoute, activePorts: Set<Int>) -> RouteStatusStyle {
        switch route.scope {
        case .remote:
            return RouteStatusStyle(label: "Remote Upstream", dotTint: LoftTheme.indigo, badgeTint: LoftTheme.indigo)
        case .local:
            guard let port = route.upstreamPort else {
                return RouteStatusStyle(
                    label: "Unparsed",
                    dotTint: LoftTheme.inkTertiary,
                    badgeTint: LoftTheme.inkTertiary
                )
            }
            if activePorts.contains(port) {
                return RouteStatusStyle(label: "Local Listening", dotTint: LoftTheme.mint, badgeTint: LoftTheme.mint)
            }
            return RouteStatusStyle(label: "No Listener", dotTint: LoftTheme.amber, badgeTint: LoftTheme.amber)
        }
    }

    private func headerStatusBadge(caddy: CaddyStatus) -> (label: String, tint: Color) {
        if !viewModel.config.caddy.enabled { return ("Disabled", LoftTheme.inkTertiary) }
        switch viewModel.telemetryReadiness {
        case .loading: return ("Checking…", LoftTheme.cobalt)
        case .failed: return ("Scan Failed", LoftTheme.coral)
        case .stale: return (caddy.reachable ? "Stale" : "Offline", LoftTheme.amber)
        case .ready:
            return caddy.reachable
                ? ("Admin API Online", LoftTheme.mint)
                : ("Offline", LoftTheme.inkTertiary)
        }
    }

    private func filteredRoutes(_ routes: [CaddyRoute]) -> [CaddyRoute] {
        let query = routeQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return routes }
        return routes.filter {
            $0.host.lowercased().contains(query) || $0.upstreamDial.lowercased().contains(query)
        }
    }
}
