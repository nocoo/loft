import AppKit
import LoftCore
import SwiftUI
import UniformTypeIdentifiers

struct EditServiceSheetView: View {
    let service: ServiceDefinition
    @Bindable var viewModel: LoftViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var displayName: String
    @State private var workingDirectory: String
    @State private var commandLine: String
    @State private var portsText: String
    @State private var urlText: String
    @State private var autoStartWithLoft: Bool
    @State private var scriptOptions: [ProjectScriptOption] = []
    @State private var githubRepoText = ""
    @State private var fetchedIconPayload: HexlyIconPayload?
    @State private var customLogoPath: String?
    @State private var iconStatusText: String?
    @State private var isFetchingIcon = false
    @State private var iconFetchGeneration = 0
    @State private var localError: String?
    @State private var isSaving = false

    init(service: ServiceDefinition, viewModel: LoftViewModel) {
        self.service = service
        self.viewModel = viewModel
        _displayName = State(initialValue: service.name)
        _workingDirectory = State(initialValue: service.cwd)
        _commandLine = State(initialValue: CommandTokenizer.format(service.command))
        _portsText = State(initialValue: service.expectedPorts.map(String.init).joined(separator: ", "))
        _urlText = State(initialValue: service.url ?? "")
        _autoStartWithLoft = State(initialValue: service.autoStartWithLoft)
        _customLogoPath = State(initialValue: service.logoPath)
    }

    private var fallbackLogo: LogoDescriptor {
        LogoEnricher.resolve(
            customLogoPath: customLogoPath,
            projectRoot: workingDirectory.isEmpty ? nil : workingDirectory,
            appBundlePath: nil,
            commandLine: commandLine
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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
            .frame(maxHeight: 520)
            .scrollBounceBehavior(.basedOnSize)
            footerBar
        }
        .padding(22)
        .frame(width: 540)
        .background(LoftPalette.canvas)
        .tint(LoftPalette.action)
        .onAppear {
            localError = nil
            refreshDirectoryMetadata(workingDirectory)
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 12) {
            PreviewIconView(imageData: fetchedIconPayload?.imageData, fallback: fallbackLogo, size: 42)
            VStack(alignment: .leading, spacing: 3) {
                Text("Edit Managed Service")
                    .font(.system(size: 16.5, weight: .bold))
                let modeText = service.mode == .launchd ? "LaunchAgent (Mode B)" : "Loft Managed (Mode A)"
                Text("id:\(service.id) · \(modeText)")
                    .font(LoftPalette.mono)
                    .foregroundStyle(LoftPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            formField("Display Name", placeholder: service.id, text: $displayName)
            folderPickerRow
            formField("Command", placeholder: "bun run start", text: $commandLine)
            if !scriptOptions.isEmpty {
                scriptQuickPills
            }
            HStack(spacing: 10) {
                formField("Expected Ports", placeholder: "3000, 3001", text: $portsText)
                formField("URL (optional)", placeholder: "https://app.dev.hexly.ai", text: $urlText)
            }
            Toggle("Auto-start when Loft launches", isOn: $autoStartWithLoft)
                .toggleStyle(LoftToggleStyle())
                .font(LoftPalette.label)
            Divider()
            iconSection
        }
        .padding(16)
        .loftSurface()
    }

    private var folderPickerRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Working Directory").font(LoftPalette.micro).foregroundStyle(LoftPalette.detail)
            HStack(spacing: 8) {
                TextField("/Users/.../project", text: $workingDirectory)
                    .loftField(height: 33)
                    .onSubmit { refreshDirectoryMetadata(workingDirectory) }
                Button("Choose…") { chooseProjectFolder() }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                    .disabled(isSaving)
            }
        }
    }

    private var scriptQuickPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("Scripts:").font(LoftPalette.micro).foregroundStyle(LoftPalette.detail)
                ForEach(scriptOptions) { option in
                    let formatted = CommandTokenizer.format(option.command)
                    let active = commandLine == formatted
                    Button {
                        commandLine = formatted
                    } label: {
                        HStack(spacing: 4) {
                            Text(option.name)
                                .font(.system(size: 11, weight: active ? .semibold : .medium, design: .monospaced))
                            if let port = option.detectedPort {
                                Text(verbatim: ":\(port)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(active ? Color.white.opacity(0.85) : LoftPalette.muted)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .foregroundStyle(active ? Color.white : Color.primary)
                        .background(active ? LoftPalette.accent : LoftPalette.inset.opacity(0.82), in: Capsule())
                    }
                    .buttonStyle(PressFeedback())
                }
            }
        }
    }

    private var iconSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("App Icon · hexly.ai / Local")
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                Spacer()
                if fetchedIconPayload != nil || customLogoPath != nil {
                    Button("Reset Icon") {
                        invalidatePendingIconFetch()
                        fetchedIconPayload = nil
                        customLogoPath = nil
                        iconStatusText = "Reset to automatic project/runtime icon."
                    }
                    .buttonStyle(.plain)
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.muted)
                }
            }
            HStack(spacing: 8) {
                TextField("GitHub owner/repo", text: Binding(
                    get: { githubRepoText },
                    set: { val in
                        githubRepoText = val
                        invalidatePendingIconFetch()
                    }
                ))
                .loftField(height: 32)
                Button(isFetchingIcon ? "Fetching…" : "Fetch Icon") { fetchIconPreview() }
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

    private var footerBar: some View {
        HStack {
            Button("Cancel") { dismiss() }
                .buttonStyle(LoftButtonStyle(role: .secondary))
                .keyboardShortcut(.cancelAction)
                .disabled(isSaving)
            Spacer()
            Button(isSaving ? "Saving…" : "Save Changes") { submit() }
                .buttonStyle(LoftButtonStyle(role: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving)
        }
    }

    private func formField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(LoftPalette.micro).foregroundStyle(LoftPalette.detail)
            TextField(placeholder, text: text).loftField(height: 33)
        }
    }
}

private extension EditServiceSheetView {
    func invalidatePendingIconFetch() {
        iconFetchGeneration += 1
        isFetchingIcon = false
    }

    func refreshDirectoryMetadata(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let preview = viewModel.inspectProjectDirectory(trimmed)
        scriptOptions = preview.scriptOptions
        if let repo = preview.githubRepo {
            githubRepoText = repo.fullName
        }
    }

    func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        workingDirectory = url.path
        refreshDirectoryMetadata(url.path)
    }

    func fetchIconPreview() {
        let repo = githubRepoText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repo.isEmpty else { return }
        iconFetchGeneration += 1
        let generation = iconFetchGeneration
        isFetchingIcon = true
        iconStatusText = "Fetching icon preview from hexly.ai…"
        Task {
            let result = await viewModel.fetchHexlyIconPreview(ownerRepo: repo)
            guard iconFetchGeneration == generation else { return }
            isFetchingIcon = false
            switch result {
            case let .success(payload):
                fetchedIconPayload = payload
                iconStatusText = "Previewing '\(payload.identity.title)' icon from hexly.ai (saved on Save Changes)."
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
        customLogoPath = url.path
        iconStatusText = "Using local icon: \(url.lastPathComponent)"
    }

    func resolveLogoPathForSubmit() -> Result<String?, LoftError> {
        guard let payload = fetchedIconPayload else { return .success(customLogoPath) }
        switch viewModel.persistHexlyIcon(payload, targetSlug: service.id) {
        case let .success(saved): return .success(saved.localIconPath)
        case let .failure(err): return .failure(err)
        }
    }

    func submit() {
        let args = CommandTokenizer.parse(commandLine)
        let cwd = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cwd.isEmpty, !args.isEmpty else {
            localError = "Working directory and command are required."
            return
        }
        let ports: [Int]
        switch ServiceFormValidator.parsePorts(portsText) {
        case let .success(parsed): ports = parsed
        case let .failure(err): localError = err.message; return
        }
        let persistedPath: String?
        switch resolveLogoPathForSubmit() {
        case let .success(path): persistedPath = path
        case let .failure(err): localError = err.message; return
        }
        let wroteNewHexlyFile = fetchedIconPayload != nil ? persistedPath : nil
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = service
        updated.name = trimmedName.isEmpty ? service.id : trimmedName
        updated.cwd = ServiceMatcher.canonicalPath(cwd)
        updated.command = args
        updated.expectedPorts = ports
        updated.url = trimmedURL.isEmpty ? nil : trimmedURL
        updated.logoPath = persistedPath
        updated.autoStartWithLoft = autoStartWithLoft

        localError = nil
        isSaving = true
        Task {
            let result = await viewModel.updateService(updated)
            isSaving = false
            switch result {
            case .success:
                dismiss()
            case let .failure(err):
                if let unused = wroteNewHexlyFile, !viewModel.services.contains(where: { $0.logoPath == unused }) {
                    try? FileManager.default.removeItem(atPath: unused)
                }
                localError = err.message
            }
        }
    }
}
