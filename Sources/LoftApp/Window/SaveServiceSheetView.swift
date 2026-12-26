import AppKit
import LoftCore
import SwiftUI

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
    @State private var iconState = ServiceIconPickerState()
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
        if let localPath = iconState.localIconPath, !localPath.isEmpty {
            return LogoEnricher.resolve(
                customLogoPath: localPath,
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
            PreviewIconView(imageData: iconState.fetchedPayload?.imageData, fallback: fallbackLogo, size: 42)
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
                ServiceLabeledField(label: "Service ID (slug)", placeholder: "e.g. raven", text: $serviceID, height: 32)
                ServiceLabeledField(
                    label: "Display Name",
                    placeholder: group.title,
                    text: Binding(
                        get: { displayName },
                        set: { val in
                            displayName = val
                            displayNameManuallyEdited = !val.trimmingCharacters(in: .whitespaces).isEmpty
                        }
                    ),
                    height: 32
                )
            }
            ServiceLabeledField(
                label: "Working Directory",
                placeholder: "/Users/...",
                text: $workingDirectory,
                height: 32
            )
            ServiceLabeledField(label: "Command", placeholder: "bun run start", text: $commandLine, height: 32)
            ServiceLabeledField(label: "Expected Ports", placeholder: "3000, 3001", text: $portsText, height: 32)
            Divider()
            ServiceIconPickerSection(
                title: "App Icon · hexly.ai (sends owner/repo)",
                placeholder: "owner/repo (e.g. nocoo/raven)",
                state: iconState,
                isDisabled: isSaving,
                onFetch: { fetchIconPreviewFromHexly(autoApplyTitle: false) },
                onChooseLocal: { iconState.chooseLocalIcon { onDirtyChange?(true) } }
            )
        }
        .padding(16)
        .loftSurface()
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
                    iconState.reset()
                    iconState.githubRepoText = ""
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
}

private extension SaveServiceSheetView {
    func detectGitRepoAndMaybeFetch() {
        let dir = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let repo = (!dir.isEmpty ? GitRemoteParser.parseGitHubOrigin(at: dir) : nil)
            ?? group.project.flatMap { GitRemoteParser.parseGitHubOrigin(at: $0.rootPath) }
        guard let repo else {
            iconState.githubRepoText = ""
            return
        }
        iconState.githubRepoText = repo.fullName
        if viewModel.config.ui.autoFetchHexlyIcons,
           !iconState.hasCustomSelection,
           case .runtimeBadge = group.logo {
            fetchIconPreviewFromHexly(autoApplyTitle: true)
        } else {
            iconState.statusText = "Detected GitHub repo \(repo.fullName). Click Fetch Icon to preview from hexly.ai."
        }
    }

    func fetchIconPreviewFromHexly(autoApplyTitle: Bool) {
        let repo = iconState.githubRepoText.trimmingCharacters(in: .whitespacesAndNewlines)
        iconState.fetchPreview(
            using: viewModel,
            loadingMessage: "Looking up \(repo) on hexly.ai…",
            savedHint: "saved on save"
        ) { payload in
            if autoApplyTitle,
               !displayNameManuallyEdited,
               displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !payload.identity.title.isEmpty {
                displayName = payload.identity.title
            }
            onDirtyChange?(true)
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
        let iconSubmission: PreparedIconSubmission
        switch iconState.prepareForSubmission(using: viewModel, targetSlug: trimmedID) {
        case let .success(prepared): iconSubmission = prepared
        case let .failure(err): localError = err.message; return
        }
        localError = nil
        isSaving = true
        let draft = SaveServiceDraft(
            id: trimmedID,
            name: displayName.isEmpty ? trimmedID : displayName,
            cwd: workingDirectory,
            command: args,
            expectedPorts: ports,
            logoPath: iconSubmission.persistedPath
        )
        Task {
            let result = await viewModel.submitSaveDraft(draft)
            isSaving = false
            switch result {
            case .success:
                iconState.finishSubmission(iconSubmission, succeeded: true, viewModel: viewModel)
                onDirtyChange?(false)
                onSaved?(trimmedID)
                closeForm()
            case let .failure(err):
                iconState.finishSubmission(iconSubmission, succeeded: false, viewModel: viewModel)
                localError = err.message
            }
        }
    }

    func closeForm() {
        if let onClose { onClose() } else { dismiss() }
    }
}
