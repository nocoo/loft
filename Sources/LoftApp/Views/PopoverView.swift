import LoftCore
import SwiftUI

struct PopoverView: View {
    @Bindable var viewModel: LoftViewModel
    let onOpenMainWindow: (MainWindowTab) -> Void
    let onOpenServiceLogs: (ServiceDefinition) -> Void

    @State private var showBackground = false
    @State private var showOtherPorts = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            searchBar
            if let actionErr = viewModel.actionError {
                errorBanner(actionErr, dismissable: true)
            } else if let scanErr = viewModel.scanError {
                errorBanner(scanErr, dismissable: false)
            }
            if !viewModel.allAlerts.isEmpty {
                alertBanner
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    sectionBlock(title: "SERVICES", section: .services, collapsed: .constant(false))
                    sectionBlock(
                        title: "MY PROJECTS & DEV",
                        section: .dev,
                        collapsed: .constant(false),
                        showClean: true
                    )
                    sectionBlock(title: "BACKGROUND · LAUNCHD", section: .background, collapsed: $showBackground)
                    sectionBlock(title: "OTHER PORTS", section: .otherPorts, collapsed: $showOtherPorts)
                }
                .padding(12)
            }
            Divider()
            caddyFooter
        }
        .frame(width: 420, height: 580)
    }

    private var headerBar: some View {
        HStack {
            Text("Loft")
                .font(.headline)
            let mem = CLIJSON.formatBytes(viewModel.activeTotalFootprintBytes)
            Text("\(viewModel.activeDevAndServiceCount) active · \(mem)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button { onOpenMainWindow(.services) } label: { Image(systemName: "plus") }
                .buttonStyle(.borderless)
            Button { onOpenMainWindow(.allPorts) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(.borderless)
            Button { onOpenMainWindow(.settings) } label: { Image(systemName: "gearshape") }
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var searchBar: some View {
        TextField("Search project, port, domain, PID, or command...", text: $viewModel.searchText)
            .textFieldStyle(.roundedBorder)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
    }

    private func errorBanner(_ message: String, dismissable: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .lineLimit(2)
            Spacer()
            if dismissable {
                Button { viewModel.dismissActionError() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .font(.caption2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.red.opacity(0.14))
    }

    private var alertBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(viewModel.hasCriticalAlert ? .red : .orange)
            Text("\(viewModel.allAlerts.count) alert(s): \(viewModel.allAlerts.first?.message ?? "")")
                .font(.caption)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background((viewModel.hasCriticalAlert ? Color.red : Color.orange).opacity(0.14))
    }

    private func sectionBlock(
        title: String,
        section: ServiceSection,
        collapsed: Binding<Bool>,
        showClean: Bool = false
    ) -> some View {
        let items = viewModel.filteredGroups(in: section)
        let isSearching = !viewModel.searchText.trimmingCharacters(in: .whitespaces).isEmpty
        let isCollapsible = section == .background || section == .otherPorts
        let isExpanded = !isCollapsible || isSearching || collapsed.wrappedValue
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                if isCollapsible {
                    Button { collapsed.wrappedValue.toggle() } label: {
                        Label("\(title) (\(items.count))", systemImage: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("\(title) (\(items.count))")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if showClean {
                    Button("Clean Idle Agents") {
                        Task { await viewModel.cleanIdleAgents(dryRun: false) }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption2)
                }
            }
            if isExpanded {
                ForEach(items) { group in
                    PopoverGroupCardView(group: group, viewModel: viewModel, onOpenLogs: onOpenServiceLogs)
                }
            }
        }
    }

    private var caddyFooter: some View {
        let caddy = viewModel.snapshot?.caddyStatus ?? CaddyStatus()
        return HStack(spacing: 6) {
            Circle()
                .fill(caddy.reachable ? Color.green : Color.secondary)
                .frame(width: 8, height: 8)
            Text(caddy.reachable ? "Caddy · \(caddy.routeCount) routes" : "Caddy offline")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Routes") { onOpenMainWindow(.caddy) }
                .buttonStyle(.borderless)
                .font(.caption)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
