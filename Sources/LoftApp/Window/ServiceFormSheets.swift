import LoftCore
import SwiftUI

struct AddServiceSheetView: View {
    @Bindable var viewModel: LoftViewModel
    @Binding var selectedServiceID: String?
    @Environment(\.dismiss) private var dismiss

    @State private var serviceID = ""
    @State private var displayName = ""
    @State private var workingDirectory = ""
    @State private var commandLine = "bun run start"
    @State private var portsText = ""
    @State private var mode: ServiceMode = .loft
    @State private var localError: String?
    @State private var isSaving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 11) {
                GroupIconView(descriptor: .runtimeBadge(.generic), size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Register Managed Service")
                        .font(.system(size: 16.5, weight: .bold))
                    Text("Configure a dual-mode Loft (Mode A) or LaunchAgent (Mode B) definition.")
                        .font(LoftPalette.caption)
                        .foregroundStyle(LoftPalette.detail)
                }
            }

            VStack(alignment: .leading, spacing: 11) {
                formField("Service ID (slug)", placeholder: "e.g. raven", text: $serviceID)
                formField("Display Name", placeholder: "Optional", text: $displayName)
                formField("Working Directory", placeholder: "/Users/...", text: $workingDirectory)
                formField("Command", placeholder: "bun run start", text: $commandLine)
                formField("Expected Ports", placeholder: "3000, 3001", text: $portsText)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Execution Mode")
                        .font(LoftPalette.micro)
                        .foregroundStyle(LoftPalette.detail)
                    LoftSegmentedPicker(
                        options: [
                            LoftSegmentOption(value: ServiceMode.loft, title: "Loft Managed (Mode A)"),
                            LoftSegmentOption(value: ServiceMode.launchd, title: "LaunchAgent (Mode B)")
                        ],
                        selection: $mode,
                        minHeight: 30
                    )
                }
            }
            .padding(16)
            .loftSurface()

            if let err = localError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(LoftPalette.caption)
                    .foregroundStyle(LoftPalette.danger)
            }

            HStack {
                Button("Cancel") { dismiss() }
                    .buttonStyle(LoftButtonStyle(role: .secondary))
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Spacer()
                Button(isSaving ? "Saving…" : "Register Service") { submit() }
                    .buttonStyle(LoftButtonStyle(role: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving)
            }
        }
        .padding(22)
        .frame(width: 460)
        .background(LoftPalette.canvas)
        .tint(LoftPalette.action)
        .onAppear { localError = nil }
    }

    private func formField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
            TextField(placeholder, text: text)
                .loftField(height: 34)
        }
    }

    private func submit() {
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
        let ports: [Int]
        switch ServiceFormValidator.parsePorts(portsText) {
        case let .success(parsed): ports = parsed
        case let .failure(err):
            localError = err.message
            return
        }
        localError = nil
        isSaving = true
        let svc = ServiceDefinition(
            id: trimmedID,
            name: displayName.isEmpty ? trimmedID.capitalized : displayName,
            mode: mode,
            cwd: ServiceMatcher.canonicalPath(cwd),
            command: args,
            expectedPorts: ports
        )
        Task {
            let result = await viewModel.submitService(svc)
            isSaving = false
            switch result {
            case .success:
                selectedServiceID = svc.id
                dismiss()
            case let .failure(err):
                localError = err.message
            }
        }
    }
}

struct SaveServiceSheetView: View {
    let group: ServiceGroup
    @Bindable var viewModel: LoftViewModel
    var onDirtyChange: ((Bool) -> Void)?
    var onClose: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTreeID: String
    @State private var serviceID: String
    @State private var displayName: String
    @State private var workingDirectory: String
    @State private var commandLine: String
    @State private var portsText: String
    @State private var localError: String?
    @State private var isSaving = false

    init(
        group: ServiceGroup,
        viewModel: LoftViewModel,
        onDirtyChange: ((Bool) -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.group = group
        self.viewModel = viewModel
        self.onDirtyChange = onDirtyChange
        self.onClose = onClose
        let firstTree = group.trees.count == 1 ? group.trees.first : nil
        let draft = firstTree.map { SaveServiceDraft.from(group: group, tree: $0) }
        _selectedTreeID = State(initialValue: firstTree?.id ?? "")
        let fallbackID = group.title.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
        _serviceID = State(initialValue: draft?.id ?? fallbackID)
        _displayName = State(initialValue: draft?.name ?? group.title)
        _workingDirectory = State(initialValue: draft?.cwd ?? "")
        _commandLine = State(initialValue: CommandTokenizer.format(draft?.command ?? []))
        _portsText = State(initialValue: (draft?.expectedPorts ?? []).map(String.init).joined(separator: ", "))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 11) {
                GroupIconView(descriptor: group.logo, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Save Process as Loft Service")
                        .font(.system(size: 16.5, weight: .bold))
                    Text("Promote this discovered tree to a persistent Mode A definition.")
                        .font(LoftPalette.caption)
                        .foregroundStyle(LoftPalette.detail)
                }
            }

            VStack(alignment: .leading, spacing: 11) {
                if group.trees.count > 1 {
                    treeSelector
                }
                formField("Service ID (slug)", placeholder: "e.g. raven", text: $serviceID)
                formField("Display Name", placeholder: group.title, text: $displayName)
                formField("Working Directory", placeholder: "/Users/...", text: $workingDirectory)
                formField("Command", placeholder: "bun run start", text: $commandLine)
                formField("Expected Ports", placeholder: "3000, 3001", text: $portsText)
            }
            .padding(16)
            .loftSurface()

            if let err = localError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(LoftPalette.caption)
                    .foregroundStyle(LoftPalette.danger)
            }

            HStack {
                Button("Cancel") { closeForm() }
                    .buttonStyle(LoftButtonStyle(role: .secondary))
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Spacer()
                Button(isSaving ? "Saving…" : "Save Service") { submit() }
                    .buttonStyle(LoftButtonStyle(role: .primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || (group.trees.count > 1 && selectedTreeID.isEmpty))
            }
        }
        .padding(22)
        .frame(width: 470)
        .background(LoftPalette.canvas)
        .tint(LoftPalette.action)
        .onAppear { localError = nil }
        .onChange(of: serviceID) { _, _ in onDirtyChange?(true) }
        .onChange(of: displayName) { _, _ in onDirtyChange?(true) }
        .onChange(of: workingDirectory) { _, _ in onDirtyChange?(true) }
        .onChange(of: commandLine) { _, _ in onDirtyChange?(true) }
        .onChange(of: portsText) { _, _ in onDirtyChange?(true) }
    }

    private var treeSelector: some View {
        let options: [(value: String, title: String)] = [("", "Select a process tree…")]
            + group.trees.map { tree in
                let ports = tree.listeningSockets.map { ":\($0.port)" }.joined(separator: ",")
                return (tree.id, "pid \(tree.root.pid) · \(tree.root.name) \(ports)")
            }
        return VStack(alignment: .leading, spacing: 4) {
            Text("Target Process Tree")
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
            LoftSelectMenu(title: "Process Tree", options: options, selection: $selectedTreeID)
                .onChange(of: selectedTreeID) { _, newID in
                    guard !newID.isEmpty, let tree = group.trees.first(where: { $0.id == newID }) else { return }
                    let draft = SaveServiceDraft.from(group: group, tree: tree)
                    workingDirectory = draft.cwd
                    commandLine = CommandTokenizer.format(draft.command)
                    portsText = draft.expectedPorts.map(String.init).joined(separator: ", ")
                    onDirtyChange?(true)
                }
        }
    }

    private func formField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
            TextField(placeholder, text: text)
                .loftField(height: 34)
        }
    }

    private func submit() {
        if group.trees.count > 1 && selectedTreeID.isEmpty {
            localError = "Select which process tree to save."
            return
        }
        let trimmedID = serviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ServiceStore.isValidServiceID(trimmedID) else {
            localError = "Service ID must match ^[a-z0-9][a-z0-9-]*$"
            return
        }
        let args = CommandTokenizer.parse(commandLine)
        guard !workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !args.isEmpty else {
            localError = "Working directory and command are required."
            return
        }
        let ports: [Int]
        switch ServiceFormValidator.parsePorts(portsText) {
        case let .success(parsed): ports = parsed
        case let .failure(err):
            localError = err.message
            return
        }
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
            let result = await viewModel.submitSaveDraft(draft)
            isSaving = false
            switch result {
            case .success:
                onDirtyChange?(false)
                closeForm()
            case let .failure(err):
                localError = err.message
            }
        }
    }

    private func closeForm() {
        if let onClose { onClose() } else { dismiss() }
    }
}
