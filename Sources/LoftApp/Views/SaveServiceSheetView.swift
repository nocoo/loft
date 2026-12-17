import LoftCore
import SwiftUI

struct SaveServiceSheetView: View {
    let group: ServiceGroup
    @Bindable var viewModel: LoftViewModel
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTreeID: String?
    @State private var serviceID: String
    @State private var displayName: String
    @State private var workingDirectory: String
    @State private var commandLine: String
    @State private var portsText: String
    @State private var localError: String?
    @State private var isSaving = false

    init(group: ServiceGroup, viewModel: LoftViewModel, onClose: (() -> Void)? = nil) {
        self.group = group
        self.viewModel = viewModel
        self.onClose = onClose
        let singleTree = group.trees.count == 1 ? group.trees.first : nil
        let draft = singleTree.map { SaveServiceDraft.from(group: group, tree: $0) }
        _selectedTreeID = State(initialValue: singleTree?.id)
        let defaultId = group.title.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
        _serviceID = State(initialValue: draft?.id ?? defaultId)
        _displayName = State(initialValue: draft?.name ?? group.title)
        _workingDirectory = State(initialValue: draft?.cwd ?? "")
        _commandLine = State(initialValue: CommandTokenizer.format(draft?.command ?? []))
        _portsText = State(initialValue: (draft?.expectedPorts ?? []).map(String.init).joined(separator: ", "))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                LoftGroupIconView(descriptor: group.logo, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Save Process as Loft Service")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(LoftTheme.inkPrimary)
                    Text("Promote this discovered tree to a persistent Mode A definition.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(LoftTheme.inkSecondary)
                }
            }

            LoftBentoCard(padding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    if group.trees.count > 1 {
                        treePicker
                    }
                    labeledField("Service ID (slug)", placeholder: "e.g. raven", text: $serviceID)
                    labeledField("Display Name", placeholder: group.title, text: $displayName)
                    labeledField("Working Directory", placeholder: "/Users/...", text: $workingDirectory)
                    labeledField("Command", placeholder: "bun run start", text: $commandLine)
                    labeledField("Expected Ports", placeholder: "3000, 3001", text: $portsText)
                }
            }

            if let errorMsg = localError ?? viewModel.actionError {
                Text(errorMsg)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(LoftTheme.coral)
            }

            HStack {
                Button("Cancel") { closeSheet() }
                Spacer()
                Button(isSaving ? "Saving…" : "Save Service") { submit() }
                    .buttonStyle(.borderedProminent)
                    .tint(LoftTheme.cobalt)
                    .disabled(isSaving || (group.trees.count > 1 && selectedTreeID == nil))
            }
        }
        .padding(18)
        .frame(width: 450)
        .onAppear {
            localError = nil
            viewModel.dismissActionError()
        }
    }

    private var treePicker: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Target Process Tree")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LoftTheme.inkSecondary)
            Picker("Process Tree", selection: $selectedTreeID) {
                Text("Select a process tree…").tag(nil as String?)
                ForEach(group.trees, id: \.id) { tree in
                    let ports = tree.listeningSockets.map { ":\($0.port)" }.joined(separator: ",")
                    Text("pid \(tree.root.pid) · \(tree.root.name) \(ports)")
                        .tag(tree.id as String?)
                }
            }
            .labelsHidden()
            .onChange(of: selectedTreeID) { _, newID in
                if let newID, let tree = group.trees.first(where: { $0.id == newID }) {
                    let draft = SaveServiceDraft.from(group: group, tree: tree)
                    workingDirectory = draft.cwd
                    commandLine = CommandTokenizer.format(draft.command)
                    portsText = draft.expectedPorts.map(String.init).joined(separator: ", ")
                }
            }
        }
    }

    private func labeledField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LoftTheme.inkSecondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func submit() {
        if group.trees.count > 1 && selectedTreeID == nil {
            localError = "Select which process tree to save."
            return
        }
        let trimmedID = serviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ServiceStore.isValidServiceID(trimmedID) else {
            localError = "Service ID must match ^[a-z0-9][a-z0-9-]*$"
            return
        }
        let args = CommandTokenizer.parse(commandLine)
        let cwd = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cwd.isEmpty, !args.isEmpty else {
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
            cwd: cwd,
            command: args,
            expectedPorts: ports
        )
        Task {
            let ok = await viewModel.saveTreeAsService(draft: draft)
            isSaving = false
            if ok { closeSheet() }
        }
    }

    private func closeSheet() {
        viewModel.dismissActionError()
        if let onClose { onClose() } else { dismiss() }
    }
}
