import LoftCore
import SwiftUI

struct ServicesInspectorView: View {
    @Bindable var viewModel: LoftViewModel
    @Binding var selectedServiceID: String?

    @State private var logFilter = ""
    @State private var logLines: [String] = []
    @State private var showAddSheet = false
    @State private var newId = ""
    @State private var newCwd = ""
    @State private var newCmd = "bun run start"
    @State private var newPorts = ""

    var body: some View {
        HSplitView {
            serviceSidebar
            serviceDetail
        }
        .sheet(isPresented: $showAddSheet) {
            addServiceSheet
        }
    }

    private var serviceSidebar: some View {
        VStack(alignment: .leading) {
            List(viewModel.services, selection: $selectedServiceID) { svc in
                HStack {
                    VStack(alignment: .leading) {
                        Text(svc.name).font(.headline)
                        Text("\(svc.id) · \(svc.mode.rawValue)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .tag(svc.id)
            }
            HStack {
                Button("Add Service") { showAddSheet = true }
                Spacer()
            }
            .padding(8)
        }
        .frame(minWidth: 220, maxWidth: 260)
    }

    @ViewBuilder
    private var serviceDetail: some View {
        if let id = selectedServiceID, let svc = viewModel.services.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 10) {
                detailHeader(svc)
                Divider()
                HStack {
                    TextField("Filter log lines...", text: $logFilter)
                        .textFieldStyle(.roundedBorder)
                    Button("Reload Logs") { reloadLogs(for: svc) }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(filteredLogs.enumerated()), id: \.offset) { _, line in
                            Text(line).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }
            .padding(14)
            .onAppear { reloadLogs(for: svc) }
            .onChange(of: id) { _, _ in reloadLogs(for: svc) }
        } else {
            Text("Select a service to view logs, configuration, and mode controls.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailHeader(_ svc: ServiceDefinition) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(svc.name).font(.title3.bold())
                Text("\(svc.cwd) — \(svc.command.joined(separator: " "))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Start") { Task { await viewModel.startService(id: svc.id) } }
            Button("Restart") { Task { await viewModel.restartService(id: svc.id) } }
            if svc.mode == .loft {
                Button("Promote to LaunchAgent") { Task { await viewModel.promoteService(id: svc.id) } }
            } else {
                Button("Demote to Loft") { Task { await viewModel.demoteService(id: svc.id) } }
            }
        }
    }

    private var filteredLogs: [String] {
        let query = logFilter.trimmingCharacters(in: .whitespaces).lowercased()
        if query.isEmpty { return logLines }
        return logLines.filter { $0.lowercased().contains(query) }
    }

    private func reloadLogs(for svc: ServiceDefinition) {
        guard let paths = try? ConfigPaths.resolve() else { return }
        let logURL = svc.mode == .launchd ? paths.launchdLogURL(for: svc.id) : paths.modeALogURL(for: svc.id)
        logLines = (try? ManagedProcessRunner.readLogTail(logURL: logURL, maxLines: 500).lines) ?? []
    }

    private var addServiceSheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Register Managed Service").font(.headline)
            TextField("Service ID (e.g. raven)", text: $newId)
            TextField("Working Directory", text: $newCwd)
            TextField("Command", text: $newCmd)
            TextField("Expected Ports (comma separated)", text: $newPorts)
            HStack {
                Button("Cancel") { showAddSheet = false }
                Spacer()
                Button("Save") { submitNewService() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func submitNewService() {
        let ports = newPorts.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let args = newCmd.split(separator: " ").map(String.init)
        guard !newId.isEmpty, !newCwd.isEmpty, !args.isEmpty else { return }
        let svc = ServiceDefinition(
            id: newId,
            name: newId.capitalized,
            mode: .loft,
            cwd: newCwd,
            command: args,
            expectedPorts: ports
        )
        if let paths = try? ConfigPaths.resolve() {
            try? ServiceStore(paths: paths).upsert(svc)
            Task { await viewModel.refreshNow() }
        }
        showAddSheet = false
    }
}
