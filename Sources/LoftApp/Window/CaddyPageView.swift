import AppKit
import LoftCore
import SwiftUI

struct CaddyPageView: View {
    @Bindable var viewModel: LoftViewModel
    let onOpenSettings: () -> Void

    @State private var routeQuery = ""
    @State private var copiedURL: String?
    @FocusState private var searchFocused: Bool

    var body: some View {
        let caddy = viewModel.snapshot?.caddyStatus ?? CaddyStatus()
        let activePorts = Set((viewModel.snapshot?.groups ?? []).flatMap { $0.listeningSockets.map(\.port) })
        let filtered = filteredRoutes(caddy.routes)
        let badge = statusInfo(caddy: caddy)

        VStack(alignment: .leading, spacing: 14) {
            PageHeader(
                "Caddy Routes",
                subtitle: "\(caddy.adminURL) · Port 443 \(caddy.listening443 ? "listening" : "inactive")"
            ) {
                StatusPill(text: badge.label, symbol: "network", tint: badge.tint)
                Button("Caddy Settings", action: onOpenSettings)
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                ToolbarAction(
                    title: "Refresh Caddy Routes",
                    symbol: "arrow.clockwise",
                    feedback: { ToolbarFeedback(symbol: "arrow.clockwise", color: LoftPalette.accent, spins: true) },
                    action: { Task { await viewModel.refreshNow(forceCaddy: true) } }
                )
            }

            LoftSearchField(
                placeholder: "Filter domain or upstream port… (⌘F)",
                text: $routeQuery,
                height: 36,
                isFocused: $searchFocused
            )

            routesTable(caddy: caddy, routes: filtered, activePorts: activePorts)
        }
        .background(
            Button { searchFocused = true } label: { EmptyView() }
                .frame(width: 0, height: 0)
                .opacity(0)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityHidden(true)
        )
    }

    private func routesTable(caddy: CaddyStatus, routes: [CaddyRoute], activePorts: Set<Int>) -> some View {
        VStack(spacing: 0) {
            if !viewModel.config.caddy.enabled {
                emptyState(
                    symbol: "network.slash",
                    title: "Caddy discovery is disabled",
                    detail: "Enable read-only Caddy Admin discovery in Settings."
                ) {
                    Button("Enable in Settings", action: onOpenSettings)
                        .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
                }
            } else if viewModel.telemetryReadiness == .loading {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Querying Caddy Admin API…")
                        .font(LoftPalette.caption)
                        .foregroundStyle(LoftPalette.detail)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !caddy.reachable {
                emptyState(
                    symbol: "network.slash",
                    title: "Caddy Admin API is unreachable",
                    detail: caddy.errorMessage ?? "Start Caddy or verify the Admin API URL in Settings."
                ) {
                    Button("Retry") { Task { await viewModel.refreshNow(forceCaddy: true) } }
                        .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
                }
            } else if routes.isEmpty {
                emptyState(
                    symbol: "magnifyingglass",
                    title: routeQuery.isEmpty ? "No Caddy routes configured" : "No routes match \"\(routeQuery)\"",
                    detail: "Routes exposed by local Caddy reverse_proxy handlers appear here."
                ) {
                    EmptyView()
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(routes, id: \.self) { route in
                            routeRow(route, activePorts: activePorts)
                        }
                    }
                    .padding(8)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .loftSurface()
    }

    private func emptyState<Action: View>(
        symbol: String,
        title: String,
        detail: String,
        @ViewBuilder action: () -> Action
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 26))
                .foregroundStyle(LoftPalette.muted)
            Text(title)
                .font(LoftPalette.heading)
            Text(detail)
                .font(LoftPalette.caption)
                .foregroundStyle(LoftPalette.detail)
            action()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func routeRow(_ route: CaddyRoute, activePorts: Set<Int>) -> some View {
        let state = upstreamState(for: route, activePorts: activePorts)
        let isCopied = copiedURL == route.clickableURL && route.clickableURL != nil
        return HStack(spacing: 10) {
            Circle()
                .fill(state.tint)
                .frame(width: 7, height: 7)
            if let urlStr = route.clickableURL, let url = URL(string: urlStr) {
                Link(route.host, destination: url)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LoftPalette.accent)
            } else {
                Text(route.host)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
            }
            Image(systemName: "arrow.right")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(LoftPalette.muted)
            Text(route.upstreamDial)
                .font(LoftPalette.mono)
                .foregroundStyle(LoftPalette.detail)
            Spacer()
            StatusPill(text: state.label, tint: state.tint)
            Text(route.routeProtocol.rawValue.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(LoftPalette.muted)
            if let urlStr = route.clickableURL {
                Button(isCopied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(urlStr, forType: .string)
                    copiedURL = urlStr
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func upstreamState(for route: CaddyRoute, activePorts: Set<Int>) -> (label: String, tint: Color) {
        guard let port = route.upstreamPort else { return ("Unparsed", LoftPalette.muted) }
        switch route.scope {
        case .remote:
            return ("Remote Upstream", LoftPalette.sapphire)
        case .local:
            return activePorts.contains(port)
                ? ("Local Listening", LoftPalette.success)
                : ("No Listener", LoftPalette.caution)
        }
    }

    private func statusInfo(caddy: CaddyStatus) -> (label: String, tint: Color) {
        guard viewModel.config.caddy.enabled else { return ("Disabled", LoftPalette.muted) }
        switch viewModel.telemetryReadiness {
        case .loading: return ("Checking…", LoftPalette.accent)
        case .failed: return ("Scan Failed", LoftPalette.danger)
        case .stale: return (caddy.reachable ? "Stale" : "Offline", LoftPalette.caution)
        case .ready:
            return caddy.reachable ? ("Admin API Online", LoftPalette.success) : ("Offline", LoftPalette.muted)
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
