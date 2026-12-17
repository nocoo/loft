import LoftCore
import SwiftUI

struct SaveServiceSheetView: View {
    let group: ServiceGroup
    @Bindable var viewModel: LoftViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTreeID: String
    @State private var serviceID: String
    @State private var displayName: String
    @State private var workingDirectory: String
    @State private var commandLine: String
    @State private var portsText: String
    @State private var localError: String?
    @State private var isSaving = false

    init(group: ServiceGroup, viewModel: LoftViewModel) {
        self.group = group
        self.viewModel = viewModel
        let initialTree = group.trees.first
        let draft = initialTree.map { SaveServiceDraft.from(group: group, tree: $0) }
            ?? SaveServiceDraft(id: "", name: group.title, cwd: "", command: [], expectedPorts: [])
        _selectedTreeID = State(initialValue: initialTree?.id ?? "")
        _serviceID = State(initialValue: draft.id)
        _displayName = State(initialValue: draft.name)
        _workingDirectory = State(initialValue: draft.cwd)
        _commandLine = State(initialValue: draft.command.joined(separator: " "))
        _portsText = State(initialValue: draft.expectedPorts.map(String.init).joined(separator: ", "))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Process as Loft Service").font(.headline)
            if group.trees.count > 1 {
                Picker("Process Tree", selection: $selectedTreeID) {
                    ForEach(group.trees, id: \.id) { tree in
                        let ports = tree.listeningSockets.map { ":\($0.port)" }.joined(separator: ",")
                        Text("pid \(tree.root.pid) · \(tree.root.name) \(ports)")
                            .tag(tree.id)
                    }
                }
                .onChange(of: selectedTreeID) { _, newID in
                    if let tree = group.trees.first(where: { $0.id == newID }) {
                        let draft = SaveServiceDraft.from(group: group, tree: tree)
                        workingDirectory = draft.cwd
                        commandLine = draft.command.joined(separator: " ")
                        portsText = draft.expectedPorts.map(String.init).joined(separator: ", ")
                    }
                }
            }
            TextField("Service ID (e.g. raven)", text: $serviceID)
            TextField("Display Name", text: $displayName)
            TextField("Working Directory", text: $workingDirectory)
            TextField("Command", text: $commandLine)
            TextField("Expected Ports (comma separated)", text: $portsText)
            if let errorMsg = localError ?? viewModel.actionError {
                Text(errorMsg)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button(isSaving ? "Saving..." : "Save Service") { submit() }
                    .buttonStyle(.borderedProminent)
                    .disabled(isSaving)
            }
        }
        .padding(16)
        .frame(width: 420)
    }

    private func submit() {
        let trimmedID = serviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ServiceStore.isValidServiceID(trimmedID) else {
            localError = "Service ID must match ^[a-z0-9][a-z0-9-]*$"
            return
        }
        let args = commandLine.split(separator: " ").map(String.init)
        guard !workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !args.isEmpty else {
            localError = "Working directory and command are required."
            return
        }
        let ports = portsText.split(separator: ",")
            .compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { (1...65535).contains($0) }
        localError = nil
        isSaving = true
        let draft = SaveServiceDraft(
            id: trimmedID,
            name: displayName.isEmpty ? trimmedID : displayName,
            cwd: workingDirectory,
            command: args,
            expectedPorts: ports
        )
        Task {
            let ok = await viewModel.saveTreeAsService(draft: draft)
            isSaving = false
            if ok { dismiss() }
        }
    }
}
