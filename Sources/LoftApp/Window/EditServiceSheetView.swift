import AppKit
import LoftCore
import SwiftUI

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
    @State private var iconState: ServiceIconPickerState
    @State private var localError: String?
    @State private var isSaving = false
    @FocusState private var cwdFocused: Bool

    init(service: ServiceDefinition, viewModel: LoftViewModel) {
        self.service = service
        self.viewModel = viewModel
        _displayName = State(initialValue: service.name)
        _workingDirectory = State(initialValue: service.cwd)
        _commandLine = State(initialValue: CommandTokenizer.format(service.command))
        _portsText = State(initialValue: service.expectedPorts.map(String.init).joined(separator: ", "))
        _urlText = State(initialValue: service.url ?? "")
        _autoStartWithLoft = State(initialValue: service.autoStartWithLoft)
        _iconState = State(initialValue: ServiceIconPickerState(initialLocalPath: service.logoPath))
    }

    private var fallbackLogo: LogoDescriptor {
        LogoEnricher.resolve(
            customLogoPath: iconState.localIconPath,
            projectRoot: workingDirectory.isEmpty ? nil : workingDirectory,
            appBundlePath: nil,
            commandLine: commandLine
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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
        .frame(width: 540)
        .background(LoftPalette.canvas)
        .tint(LoftPalette.accent)
        .onAppear {
            localError = nil
            refreshDirectoryMetadata(workingDirectory)
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 12) {
            PreviewIconView(imageData: iconState.fetchedPayload?.imageData, fallback: fallbackLogo, size: 42)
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
            ServiceLabeledField(label: "Display Name", placeholder: service.id, text: $displayName)
            folderPickerRow
            ServiceLabeledField(label: "Command", placeholder: "bun run start", text: $commandLine)
            if !scriptOptions.isEmpty {
                ServiceScriptPillsView(options: scriptOptions, currentCommandLine: commandLine) { option in
                    commandLine = CommandTokenizer.format(option.command)
                }
            }
            HStack(spacing: 10) {
                ServiceLabeledField(label: "Expected Ports", placeholder: "3000, 3001", text: $portsText)
                ServiceLabeledField(label: "URL (optional)", placeholder: "https://app.dev.hexly.ai", text: $urlText)
            }
            if service.mode == .loft {
                Toggle("Auto-start when Loft launches", isOn: $autoStartWithLoft)
                    .toggleStyle(LoftToggleStyle())
                    .font(LoftPalette.label)
            }
            Divider()
            ServiceIconPickerSection(
                title: "App Icon · hexly.ai / Local",
                placeholder: "GitHub owner/repo",
                state: iconState,
                resetStatus: "Reset to automatic project/runtime icon.",
                isDisabled: isSaving,
                onFetch: {
                    iconState.fetchPreview(
                        using: viewModel,
                        loadingMessage: "Fetching icon preview from hexly.ai…",
                        savedHint: "saved on Save Changes"
                    )
                },
                onChooseLocal: { iconState.chooseLocalIcon() }
            )
        }
        .padding(16)
        .loftSurface()
    }

    private var folderPickerRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Working Directory").font(LoftPalette.micro).foregroundStyle(LoftPalette.detail)
            HStack(spacing: 8) {
                TextField("/Users/.../project", text: $workingDirectory)
                    .focused($cwdFocused)
                    .loftField(height: LoftPalette.compactControlHeight, focused: cwdFocused)
                    .onSubmit { refreshDirectoryMetadata(workingDirectory) }
                Button("Choose…") {
                    if let path = ServiceFormPanels.chooseFolder(prompt: "Select Folder") {
                        workingDirectory = path
                        refreshDirectoryMetadata(path)
                    }
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                .disabled(isSaving)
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
}

private extension EditServiceSheetView {
    func refreshDirectoryMetadata(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let preview = viewModel.inspectProjectDirectory(trimmed)
        scriptOptions = preview.scriptOptions
        if let repo = preview.githubRepo {
            iconState.githubRepoText = repo.fullName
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
        let iconSubmission: PreparedIconSubmission
        switch iconState.prepareForSubmission(using: viewModel, targetSlug: service.id) {
        case let .success(prepared): iconSubmission = prepared
        case let .failure(err): localError = err.message; return
        }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated = service
        updated.name = trimmedName.isEmpty ? service.id : trimmedName
        updated.cwd = ServiceMatcher.canonicalPath(cwd)
        updated.command = args
        updated.expectedPorts = ports
        updated.url = trimmedURL.isEmpty ? nil : trimmedURL
        updated.logoPath = iconSubmission.persistedPath
        updated.autoStartWithLoft = autoStartWithLoft

        localError = nil
        isSaving = true
        Task {
            let result = await viewModel.updateService(updated)
            isSaving = false
            switch result {
            case .success:
                iconState.finishSubmission(iconSubmission, succeeded: true, viewModel: viewModel)
                dismiss()
            case let .failure(err):
                iconState.finishSubmission(iconSubmission, succeeded: false, viewModel: viewModel)
                localError = err.message
            }
        }
    }
}
