import LoftCore
import SwiftUI

enum MainWindowTab: Hashable {
    case allPorts
    case services
    case caddy
    case settings
}

struct MainWindowView: View {
    @Bindable var viewModel: LoftViewModel
    @Binding var selectedTab: MainWindowTab
    @Binding var selectedServiceID: String?

    var body: some View {
        VStack(spacing: 0) {
            if let actionErr = viewModel.actionError {
                HStack(spacing: 8) {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                    Text(actionErr).font(.caption).lineLimit(2)
                    Spacer()
                    Button("Dismiss") { viewModel.dismissActionError() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.14))
            }
            TabView(selection: $selectedTab) {
                allPortsTab
                    .tabItem { Label("All Ports", systemImage: "network") }
                    .tag(MainWindowTab.allPorts)
                ServicesInspectorView(viewModel: viewModel, selectedServiceID: $selectedServiceID)
                    .tabItem { Label("Services", systemImage: "server.rack") }
                    .tag(MainWindowTab.services)
                caddyRoutesTab
                    .tabItem { Label("Caddy", systemImage: "arrow.triangle.branch") }
                    .tag(MainWindowTab.caddy)
                SettingsView(viewModel: viewModel)
                    .tabItem { Label("Settings", systemImage: "gearshape") }
                    .tag(MainWindowTab.settings)
            }
        }
        .frame(minWidth: 780, minHeight: 520)
    }

    private var allPortsTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let cov = viewModel.snapshot?.coverage, !cov.isComplete {
                Text("Incomplete scan: \(cov.inaccessiblePIDCount) restricted PIDs, "
                    + "\(cov.uninspectedSocketPIDCount) uninspected socket PIDs.")
                    .font(.caption)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            }
            let allGroups = viewModel.snapshot?.groups ?? []
            List(allGroups) { group in
                HStack {
                    Text("[\(group.section.rawValue)]").font(.caption.monospaced()).foregroundStyle(.secondary)
                    Text(group.title).font(.headline)
                    Spacer()
                    Text(group.listeningSockets.map { ":\($0.port)" }.joined(separator: " "))
                        .font(.caption.monospaced())
                    Text(CLIJSON.formatBytes(group.totalFootprintBytes))
                        .font(.subheadline.monospacedDigit())
                        .frame(width: 80, alignment: .trailing)
                }
            }
        }
        .padding(12)
    }

    private var caddyRoutesTab: some View {
        let routes = viewModel.snapshot?.caddyStatus.routes ?? []
        return VStack(alignment: .leading, spacing: 8) {
            let reachable = viewModel.snapshot?.caddyStatus.reachable ?? false
            Text(reachable ? "Caddy Admin API Online (\(routes.count) routes)" : "Caddy Admin API Offline")
                .font(.headline)
            List(routes, id: \.self) { route in
                HStack {
                    Text(route.host).font(.body.monospaced())
                    Spacer()
                    Text(route.upstreamDial).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Text(route.routeProtocol.rawValue).font(.caption)
                }
            }
        }
        .padding(12)
    }
}
