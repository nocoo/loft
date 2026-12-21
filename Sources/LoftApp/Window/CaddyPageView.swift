import AppKit
import LoftCore
import SwiftUI

private enum CaddySortColumn: Hashable {
    case priority
    case host
    case upstream
    case proto
}

struct CaddyPageView: View {
    @Bindable var viewModel: LoftViewModel
    let onOpenSettings: () -> Void

    @State private var routeQuery = ""
    @State private var sortColumn: CaddySortColumn = .priority
    @State private var sortAscending = true
    @State private var copiedURL: String?
    @FocusState private var searchFocused: Bool

    var body: some View {
        let caddy = viewModel.snapshot?.caddyStatus ?? CaddyStatus()
        let activePorts = Set((viewModel.snapshot?.groups ?? []).flatMap { $0.listeningSockets.map(\.port) })
        let sorted = sortedRoutes(filteredRoutes(caddy.routes), activePorts: activePorts)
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

            HStack(spacing: 10) {
                LoftSearchField(
                    placeholder: "Filter domain or upstream port… (⌘F)",
                    text: $routeQuery,
                    height: LoftPalette.compactControlHeight,
                    isFocused: $searchFocused
                )
                LoftSelectMenu(
                    title: "Sort Routes",
                    options: [
                        (CaddySortColumn.priority, "Priority (Live First)"),
                        (.host, "Domain A–Z"),
                        (.upstream, "Upstream Port"),
                        (.proto, "Protocol")
                    ],
                    selection: Binding(
                        get: { sortColumn },
                        set: { col in
                            sortColumn = col
                            sortAscending = true
                        }
                    ),
                    width: 174,
                    compact: true
                )
            }

            routesTable(caddy: caddy, routes: sorted, activePorts: activePorts)
        }
        .background(
            Button { searchFocused = true } label: { EmptyView() }
                .frame(width: 0, height: 0)
                .opacity(0)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityHidden(true)
        )
    }

    private func toggleSort(_ column: CaddySortColumn) {
        if sortColumn == column {
            sortAscending.toggle()
        } else {
            sortColumn = column
            sortAscending = true
        }
    }

    private func routesTable(caddy: CaddyStatus, routes: [CaddyRoute], activePorts: Set<Int>) -> some View {
        VStack(spacing: 0) {
            if !viewModel.config.caddy.enabled {
                disabledCaddyView
            } else if viewModel.telemetryReadiness == .loading {
                loadingCaddyView
            } else if !caddy.reachable {
                unreachableCaddyView(caddy: caddy)
            } else if routes.isEmpty {
                emptyState(
                    symbol: "magnifyingglass",
                    title: routeQuery.isEmpty ? "No Caddy routes configured" : "No routes match \"\(routeQuery)\"",
                    detail: "Routes exposed by local Caddy reverse_proxy handlers appear here."
                ) {
                    EmptyView()
                }
            } else {
                tableHeader
                Divider()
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

    private var disabledCaddyView: some View {
        emptyState(
            symbol: "network.slash",
            title: "Caddy discovery is disabled",
            detail: "Enable read-only Caddy Admin discovery in Settings."
        ) {
            Button("Enable in Settings", action: onOpenSettings)
                .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
        }
    }

    private var loadingCaddyView: some View {
        VStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Querying Caddy Admin API…")
                .font(LoftPalette.caption)
                .foregroundStyle(LoftPalette.detail)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unreachableCaddyView(caddy: CaddyStatus) -> some View {
        emptyState(
            symbol: "network.slash",
            title: "Caddy Admin API is unreachable",
            detail: caddy.errorMessage ?? "Start Caddy or verify the Admin API URL in Settings."
        ) {
            Button("Retry") { Task { await viewModel.refreshNow(forceCaddy: true) } }
                .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
        }
    }

    private var tableHeader: some View {
        HStack(spacing: 12) {
            SortableColumnHeader(
                title: "DOMAIN",
                active: sortColumn == .host,
                ascending: sortAscending,
                alignment: .leading
            ) { toggleSort(.host) }
                .frame(maxWidth: .infinity, alignment: .leading)

            SortableColumnHeader(
                title: "UPSTREAM",
                active: sortColumn == .upstream,
                ascending: sortAscending,
                alignment: .leading
            ) { toggleSort(.upstream) }
                .frame(width: 170, alignment: .leading)

            SortableColumnHeader(
                title: "STATUS",
                active: sortColumn == .priority,
                ascending: sortAscending,
                alignment: .leading
            ) { toggleSort(.priority) }
                .frame(width: 124, alignment: .leading)

            SortableColumnHeader(
                title: "PROTO",
                active: sortColumn == .proto,
                ascending: sortAscending,
                alignment: .trailing
            ) { toggleSort(.proto) }
                .frame(width: 64, alignment: .trailing)

            Text("ACTION")
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.muted)
                .frame(width: 68, alignment: .trailing)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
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
                .multilineTextAlignment(.center)
            action()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    private func routeRow(_ route: CaddyRoute, activePorts: Set<Int>) -> some View {
        let state = upstreamState(for: route, activePorts: activePorts)
        return HStack(spacing: 12) {
            routeHostCell(route: route, tint: state.tint)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(route.upstreamDial)
                .font(LoftPalette.mono)
                .foregroundStyle(LoftPalette.detail)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 170, alignment: .leading)

            StatusPill(text: state.label, tint: state.tint)
                .frame(width: 124, alignment: .leading)

            Text(route.routeProtocol.rawValue.uppercased())
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(LoftPalette.muted)
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: 64, alignment: .trailing)

            routeCopyCell(for: route)
                .frame(width: 68, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func routeHostCell(route: CaddyRoute, tint: Color) -> some View {
        HStack(spacing: 8) {
            Circle().fill(tint).frame(width: 7, height: 7)
            if let urlStr = route.clickableURL, let url = URL(string: urlStr) {
                Link(route.host, destination: url)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(LoftPalette.accent)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(route.host)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func routeCopyCell(for route: CaddyRoute) -> some View {
        if let urlStr = route.clickableURL {
            let isCopied = copiedURL == urlStr
            Button(isCopied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(urlStr, forType: .string)
                copiedURL = urlStr
            }
            .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
        } else {
            Text("—")
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.muted)
        }
    }

    private func priorityRank(for route: CaddyRoute, activePorts: Set<Int>) -> Int {
        guard let port = route.upstreamPort else { return 3 }
        switch route.scope {
        case .local:
            return activePorts.contains(port) ? 0 : 1
        case .remote:
            return 2
        }
    }
}

private extension CaddyPageView {
    func sortedRoutes(_ routes: [CaddyRoute], activePorts: Set<Int>) -> [CaddyRoute] {
        routes.sorted { lhs, rhs in
            let asc = sortAscending
            switch sortColumn {
            case .priority:
                let lRank = priorityRank(for: lhs, activePorts: activePorts)
                let rRank = priorityRank(for: rhs, activePorts: activePorts)
                if lRank != rRank { return asc ? lRank < rRank : lRank > rRank }
                return stableRouteTieBreak(lhs, rhs)
            case .host:
                let cmp = lhs.host.localizedCaseInsensitiveCompare(rhs.host)
                if cmp != .orderedSame { return asc ? cmp == .orderedAscending : cmp == .orderedDescending }
                return stableRouteTieBreak(lhs, rhs)
            case .upstream:
                let lPort = lhs.upstreamPort ?? Int.max
                let rPort = rhs.upstreamPort ?? Int.max
                if lPort != rPort { return asc ? lPort < rPort : lPort > rPort }
                let cmp = lhs.upstreamDial.localizedCaseInsensitiveCompare(rhs.upstreamDial)
                if cmp != .orderedSame { return asc ? cmp == .orderedAscending : cmp == .orderedDescending }
                return stableRouteTieBreak(lhs, rhs)
            case .proto:
                let lProto = lhs.routeProtocol.rawValue
                let rProto = rhs.routeProtocol.rawValue
                if lProto != rProto { return asc ? lProto < rProto : lProto > rProto }
                return stableRouteTieBreak(lhs, rhs)
            }
        }
    }

    func stableRouteTieBreak(_ lhs: CaddyRoute, _ rhs: CaddyRoute) -> Bool {
        let hostCmp = lhs.host.localizedCaseInsensitiveCompare(rhs.host)
        if hostCmp != .orderedSame { return hostCmp == .orderedAscending }
        if lhs.upstreamDial != rhs.upstreamDial { return lhs.upstreamDial < rhs.upstreamDial }
        if lhs.routeProtocol.rawValue != rhs.routeProtocol.rawValue {
            return lhs.routeProtocol.rawValue < rhs.routeProtocol.rawValue
        }
        return lhs.serverName < rhs.serverName
    }

    func upstreamState(for route: CaddyRoute, activePorts: Set<Int>) -> (label: String, tint: Color) {
        guard let port = route.upstreamPort else { return ("Unparsed", LoftPalette.muted) }
        switch route.scope {
        case .remote:
            return ("Remote", LoftPalette.sapphire)
        case .local:
            return activePorts.contains(port)
                ? ("Listening", LoftPalette.success)
                : ("No Listener", LoftPalette.caution)
        }
    }

    func statusInfo(caddy: CaddyStatus) -> (label: String, tint: Color) {
        guard viewModel.config.caddy.enabled else { return ("Disabled", LoftPalette.muted) }
        switch viewModel.telemetryReadiness {
        case .loading: return ("Checking…", LoftPalette.accent)
        case .failed: return ("Scan Failed", LoftPalette.danger)
        case .stale: return (caddy.reachable ? "Stale" : "Offline", LoftPalette.caution)
        case .ready:
            return caddy.reachable ? ("Admin API Online", LoftPalette.success) : ("Offline", LoftPalette.muted)
        }
    }

    func filteredRoutes(_ routes: [CaddyRoute]) -> [CaddyRoute] {
        let query = routeQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return routes }
        return routes.filter {
            $0.host.lowercased().contains(query) || $0.upstreamDial.lowercased().contains(query)
        }
    }
}
