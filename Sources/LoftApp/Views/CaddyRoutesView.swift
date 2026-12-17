import AppKit
import LoftCore
import SwiftUI

struct CaddyRoutesView: View {
    @Bindable var viewModel: LoftViewModel
    let onOpenSettings: () -> Void

    @State private var routeQuery = ""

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
    }

    private func headerCard(caddy: CaddyStatus) -> some View {
        let online = viewModel.snapshot != nil && caddy.reachable
        return LoftBentoCard(padding: 14) {
            HStack(spacing: 12) {
                LoftGroupIconView(descriptor: .runtimeBadge(.caddy), size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Caddy Reverse Proxy")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(LoftTheme.inkPrimary)
                        LoftStatusBadge(
                            text: online ? "Admin API Online" : "Offline",
                            tint: online ? LoftTheme.mint : LoftTheme.inkTertiary
                        )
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
            if !routeQuery.isEmpty {
                Button { routeQuery = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(LoftTheme.inkTertiary)
                }
                .buttonStyle(.plain)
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
            if !caddy.reachable {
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
            } else if routes.isEmpty {
                Text(routeQuery.isEmpty ? "No Caddy routes configured." : "No routes match \"\(routeQuery)\".")
                    .font(.system(size: 12.5))
                    .foregroundStyle(LoftTheme.inkTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(routes, id: \.self) { route in
                            routeRow(route, isLive: route.upstreamPort.map { activePorts.contains($0) } ?? false)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func routeRow(_ route: CaddyRoute, isLive: Bool) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(isLive ? LoftTheme.mint : LoftTheme.inkTertiary.opacity(0.5))
                .frame(width: 7, height: 7)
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
            Text(route.upstreamDial)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(LoftTheme.inkSecondary)
            Spacer()
            LoftStatusBadge(
                text: isLive ? "Upstream Live" : "Idle",
                tint: isLive ? LoftTheme.mint : LoftTheme.inkTertiary
            )
            Text(route.routeProtocol.rawValue.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(LoftTheme.inkTertiary)
            if let urlStr = route.clickableURL {
                LoftGhostIconButton(systemImage: "doc.on.doc", help: "Copy URL") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(urlStr, forType: .string)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func filteredRoutes(_ routes: [CaddyRoute]) -> [CaddyRoute] {
        let query = routeQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return routes }
        return routes.filter {
            $0.host.lowercased().contains(query) || $0.upstreamDial.lowercased().contains(query)
        }
    }
}
