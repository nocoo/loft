import AppKit
import LoftCore
import SwiftUI
import UniformTypeIdentifiers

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
    @State private var githubRepoText = ""
    @State private var customLogoPath: String?
    @State private var iconStatusText: String?
    @State private var isFetchingIcon = false
    @State private var iconFetchGeneration = 0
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
        let fallbackID = ProjectRegistrationInspector.sanitizeSlug(group.title)
        _serviceID = State(initialValue: draft?.id ?? fallbackID)
        _displayName = State(initialValue: draft?.name ?? group.title)
        _workingDirectory = State(initialValue: draft?.cwd ?? group.project?.rootPath ?? "")
        _commandLine = State(initialValue: CommandTokenizer.format(draft?.command ?? []))
        _portsText = State(initialValue: (draft?.expectedPorts ?? []).map(String.init).joined(separator: ", "))
    }

    private var previewLogo: LogoDescriptor {
        if let customLogoPath, !customLogoPath.isEmpty {
            return LogoEnricher.resolve(
                customLogoPath: customLogoPath,
                projectRoot: workingDirectory.isEmpty ? nil : workingDirectory,
                appBundlePath: nil,
                commandLine: commandLine
            )
        }
        return group.logo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            headerSection
            formCard
            if let err = localError {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(LoftPalette.caption)
                    .foregroundStyle(LoftPalette.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            footerBar
        }
        .padding(22)
        .frame(width: 520)
        .background(LoftPalette.canvas)
        .tint(LoftPalette.action)
        .onAppear {
            localError = nil
            detectGitRepoAndAutoFetch()
        }
        .onChange(of: serviceID) { _, _ in onDirtyChange?(true) }
        .onChange(of: displayName) { _, _ in onDirtyChange?(true) }
        .onChange(of: workingDirectory) { _, _ in onDirtyChange?(true) }
        .onChange(of: commandLine) { _, _ in onDirtyChange?(true) }
        .onChange(of: portsText) { _, _ in onDirtyChange?(true) }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 12) {
            GroupIconView(descriptor: previewLogo, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text("Save Process as Loft Service")
                    .font(.system(size: 16.5, weight: .bold))
                Text("Promote this discovered tree to a persistent Mode A definition with optional hexly.ai app icon.")
                    .font(LoftPalette.caption)
                    .foregroundStyle(LoftPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            if group.trees.count > 1 {
                treeSelector
            }
            HStack(spacing: 10) {
                formField("Service ID (slug)", placeholder: "e.g. raven", text: $serviceID)
                formField("Display Name", placeholder: group.title, text: $displayName)
            }
            formField("Working Directory", placeholder: "/Users/...", text: $workingDirectory)
            formField("Command", placeholder: "bun run start", text: $commandLine)
            formField("Expected Ports", placeholder: "3000, 3001", text: $portsText)
            Divider()
            iconSection
        }
        .padding(16)
        .loftSurface()
    }

    private var iconSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("App Icon (hexly.ai / Local)")
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
            HStack(spacing: 8) {
                TextField("owner/repo (e.g. nocoo/raven)", text: $githubRepoText)
                    .loftField(height: 32)
                Button(isFetchingIcon ? "Fetching…" : "Fetch Icon") {
                    fetchIconFromHexly(autoApplyTitle: false)
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                .disabled(isFetchingIcon || githubRepoText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Local…") { chooseLocalIconFile() }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                    .disabled(isFetchingIcon)
            }
            if let status = iconStatusText {
                Text(status)
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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
                    detectGitRepoAndAutoFetch()
                }
        }
    }

    private var footerBar: some View {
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

    private func formField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
            TextField(placeholder, text: text)
                .loftField(height: 32)
        }
    }

    private func detectGitRepoAndAutoFetch() {
        let dir = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dir.isEmpty else { return }
        if let repo = GitRemoteParser.parseGitHubOrigin(at: dir) {
            githubRepoText = repo.fullName
            if customLogoPath == nil, case .runtimeBadge = group.logo {
                fetchIconFromHexly(autoApplyTitle: true)
            }
        }
    }

    private func fetchIconFromHexly(autoApplyTitle: Bool) {
        let repo = githubRepoText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repo.isEmpty else { return }
        iconFetchGeneration += 1
        let generation = iconFetchGeneration
        let targetSlug = serviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        isFetchingIcon = true
        iconStatusText = "Looking up \(repo) on hexly.ai…"
        Task {
            let result = await viewModel.fetchHexlyIcon(ownerRepo: repo, targetSlug: targetSlug)
            guard iconFetchGeneration == generation else { return }
            isFetchingIcon = false
            switch result {
            case let .success(fetched):
                customLogoPath = fetched.localIconPath
                if autoApplyTitle, !fetched.identity.title.isEmpty {
                    displayName = fetched.identity.title
                }
                iconStatusText = "Synced icon for \(fetched.identity.title) from hexly.ai."
                onDirtyChange?(true)
            case let .failure(err):
                iconStatusText = err.message
            }
        }
    }

    private func chooseLocalIconFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .icns]
        panel.prompt = "Choose Icon"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        customLogoPath = url.path
        iconStatusText = "Using local icon: \(url.lastPathComponent)"
        onDirtyChange?(true)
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
            expectedPorts: ports,
            logoPath: customLogoPath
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
