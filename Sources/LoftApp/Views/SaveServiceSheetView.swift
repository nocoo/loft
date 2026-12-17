import LoftCore
import SwiftUI

private enum CommandTokenizer {
    static func format(_ args: [String]) -> String {
        args.map { arg in
            if arg.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) {
                let escaped = arg.replacingOccurrences(of: "\"", with: "\\\"")
                return "\"\(escaped)\""
            }
            return arg
        }.joined(separator: " ")
    }

    static func parse(_ input: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false

        for ch in input {
            if escaping {
                current.append(ch)
                escaping = false
            } else if ch == "\\" && quote != "'" {
                escaping = true
            } else if let activeQuote = quote {
                if ch == activeQuote { quote = nil } else { current.append(ch) }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}

struct SaveServiceSheetView: View {
    let group: ServiceGroup
    @Bindable var viewModel: LoftViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTreeID: String?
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
        VStack(alignment: .leading, spacing: 12) {
            Text("Save Process as Loft Service").font(.headline)
            if group.trees.count > 1 {
                Picker("Process Tree", selection: $selectedTreeID) {
                    Text("Select a process tree...").tag(nil as String?)
                    ForEach(group.trees, id: \.id) { tree in
                        let ports = tree.listeningSockets.map { ":\($0.port)" }.joined(separator: ",")
                        Text("pid \(tree.root.pid) · \(tree.root.name) \(ports)")
                            .tag(tree.id as String?)
                    }
                }
                .onChange(of: selectedTreeID) { _, newID in
                    if let newID, let tree = group.trees.first(where: { $0.id == newID }) {
                        let draft = SaveServiceDraft.from(group: group, tree: tree)
                        workingDirectory = draft.cwd
                        commandLine = CommandTokenizer.format(draft.command)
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
                    .disabled(isSaving || (group.trees.count > 1 && selectedTreeID == nil))
            }
        }
        .padding(16)
        .frame(width: 420)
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
