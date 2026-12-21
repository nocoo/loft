import AppKit
import LoftCore
import SwiftUI
import UniformTypeIdentifiers

struct SaveServiceSheetView: View {
    let group: ServiceGroup
    @Bindable var viewModel: LoftViewModel
    var onDirtyChange: ((Bool) -> Void)?
    var onClose: (() -> Void)?
    var onSaved: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var selectedTreeID: String
    @State private var serviceID: String
    @State private var displayName: String
    @State private var displayNameManuallyEdited = false
    @State private var workingDirectory: String
    @State private var commandLine: String
    @State private var portsText: String
    @State private var githubRepoText = ""
    @State private var fetchedIconPayload: HexlyIconPayload?
    @State private var localCustomIconPath: String?
    @State private var iconStatusText: String?
    @State private var isFetchingIcon = false
    @State private var iconFetchGeneration = 0
    @State private var localError: String?
    @State private var isSaving = false

    init(
        group: ServiceGroup,
        viewModel: LoftViewModel,
        onDirtyChange: ((Bool) -> Void)? = nil,
        onClose: (() -> Void)? = nil,
        onSaved: ((String) -> Void)? = nil
    ) {
        self.group = group
        self.viewModel = viewModel
        self.onDirtyChange = onDirtyChange
        self.onClose = onClose
        self.onSaved = onSaved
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

    private var fallbackLogo: LogoDescriptor {
        if let localCustomIconPath, !localCustomIconPath.isEmpty {
            return LogoEnricher.resolve(
                customLogoPath: localCustomIconPath,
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
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    formCard
                    if let err = localError {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(LoftPalette.caption)
                            .foregroundStyle(LoftPalette.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxHeight: 500)
            .scrollBounceBehavior(.basedOnSize)
            footerBar
        }
        .padding(22)
        .frame(width: 520)
        .background(LoftPalette.canvas)
        .tint(LoftPalette.action)
        .onAppear {
            localError = nil
            detectGitRepoAndMaybeFetch()
        }
        .onChange(of: serviceID) { _, _ in onDirtyChange?(true) }
        .onChange(of: displayName) { _, _ in onDirtyChange?(true) }
        .onChange(of: workingDirectory) { _, _ in onDirtyChange?(true) }
        .onChange(of: commandLine) { _, _ in onDirtyChange?(true) }
        .onChange(of: portsText) { _, _ in onDirtyChange?(true) }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 12) {
            PreviewIconView(imageData: fetchedIconPayload?.imageData, fallback: fallbackLogo, size: 42)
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
                VStack(alignment: .leading, spacing: 4) {
                    Text("Display Name")
                        .font(LoftPalette.micro)
                        .foregroundStyle(LoftPalette.detail)
                    TextField(group.title, text: Binding(
                        get: { displayName },
                        set: { val in
                            displayName = val
                            displayNameManuallyEdited = !val.trimmingCharacters(in: .whitespaces).isEmpty
                        }
                    ))
                    .loftField(height: 32)
                }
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
            HStack {
                Text("App Icon · hexly.ai (sends owner/repo)")
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                Spacer()
                if fetchedIconPayload != nil || localCustomIconPath != nil {
                    Button("Reset Icon") {
                        invalidatePendingIconFetch()
                        fetchedIconPayload = nil
                        localCustomIconPath = nil
                        iconStatusText = nil
                    }
                    .buttonStyle(.plain)
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.muted)
                }
            }
            HStack(spacing: 8) {
                TextField("owner/repo (e.g. nocoo/raven)", text: Binding(
                    get: { githubRepoText },
                    set: { val in
                        githubRepoText = val
                        invalidatePendingIconFetch()
                    }
                ))
                .loftField(height: 32)
                Button(isFetchingIcon ? "Fetching…" : "Fetch Icon") {
                    fetchIconPreviewFromHexly(autoApplyTitle: false)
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
                    invalidatePendingIconFetch()
                    fetchedIconPayload = nil
                    localCustomIconPath = nil
                    githubRepoText = ""
                    iconStatusText = nil
                    guard !newID.isEmpty, let tree = group.trees.first(where: { $0.id == newID }) else { return }
                    let draft = SaveServiceDraft.from(group: group, tree: tree)
                    workingDirectory = draft.cwd
                    commandLine = CommandTokenizer.format(draft.command)
                    portsText = draft.expectedPorts.map(String.init).joined(separator: ", ")
                    onDirtyChange?(true)
                    detectGitRepoAndMaybeFetch()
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
}

private extension SaveServiceSheetView {
    func invalidatePendingIconFetch() {
        iconFetchGeneration += 1
        isFetchingIcon = false
    }

    func detectGitRepoAndMaybeFetch() {
        let dir = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let repo = (!dir.isEmpty ? GitRemoteParser.parseGitHubOrigin(at: dir) : nil)
            ?? group.project.flatMap { GitRemoteParser.parseGitHubOrigin(at: $0.rootPath) }
        guard let repo else {
            githubRepoText = ""
            return
        }
        githubRepoText = repo.fullName
        if viewModel.config.ui.autoFetchHexlyIcons,
           fetchedIconPayload == nil,
           localCustomIconPath == nil,
           case .runtimeBadge = group.logo {
            fetchIconPreviewFromHexly(autoApplyTitle: true)
        } else {
            iconStatusText = "Detected GitHub repo \(repo.fullName). Click Fetch Icon to preview from hexly.ai."
        }
    }

    func fetchIconPreviewFromHexly(autoApplyTitle: Bool) {
        let repo = githubRepoText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repo.isEmpty else { return }
        iconFetchGeneration += 1
        let generation = iconFetchGeneration
        isFetchingIcon = true
        iconStatusText = "Looking up \(repo) on hexly.ai…"
        Task {
            let result = await viewModel.fetchHexlyIconPreview(ownerRepo: repo)
            guard iconFetchGeneration == generation else { return }
            isFetchingIcon = false
            switch result {
            case let .success(payload):
                fetchedIconPayload = payload
                localCustomIconPath = nil
                if autoApplyTitle,
                   !displayNameManuallyEdited,
                   displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !payload.identity.title.isEmpty {
                    displayName = payload.identity.title
                }
                iconStatusText = "Previewing '\(payload.identity.title)' icon from hexly.ai (saved on save)."
                onDirtyChange?(true)
            case let .failure(err):
                iconStatusText = err.message
            }
        }
    }

    func chooseLocalIconFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .icns]
        panel.prompt = "Choose Icon"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        invalidatePendingIconFetch()
        fetchedIconPayload = nil
        localCustomIconPath = url.path
        iconStatusText = "Using local icon: \(url.lastPathComponent)"
        onDirtyChange?(true)
    }

    func resolveLogoPathForSubmit(targetSlug: String) -> Result<String?, LoftError> {
        guard let payload = fetchedIconPayload else { return .success(localCustomIconPath) }
        switch viewModel.persistHexlyIcon(payload, targetSlug: targetSlug) {
        case let .success(saved): return .success(saved.localIconPath)
        case let .failure(err): return .failure(err)
        }
    }

    func submit() {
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
        case let .failure(err): localError = err.message; return
        }
        let persistedPath: String?
        switch resolveLogoPathForSubmit(targetSlug: trimmedID) {
        case let .success(path): persistedPath = path
        case let .failure(err): localError = err.message; return
        }
        let wroteNewHexlyFile = fetchedIconPayload != nil ? persistedPath : nil
        localError = nil
        isSaving = true
        let draft = SaveServiceDraft(
            id: trimmedID,
            name: displayName.isEmpty ? trimmedID : displayName,
            cwd: workingDirectory,
            command: args,
            expectedPorts: ports,
            logoPath: persistedPath
        )
        Task {
            let result = await viewModel.submitSaveDraft(draft)
            isSaving = false
            switch result {
            case .success:
                onDirtyChange?(false)
                onSaved?(trimmedID)
                closeForm()
            case let .failure(err):
                if let unused = wroteNewHexlyFile, !viewModel.services.contains(where: { $0.logoPath == unused }) {
                    try? FileManager.default.removeItem(atPath: unused)
                }
                localError = err.message
            }
        }
    }

    func closeForm() {
        if let onClose { onClose() } else { dismiss() }
    }
}
