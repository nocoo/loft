import AppKit
import LoftCore
import SwiftUI

struct AddServiceSheetView: View {
    @Bindable var viewModel: LoftViewModel
    @Binding var selectedServiceID: String?
    @Environment(\.dismiss) private var dismiss

    @State private var serviceID = ""
    @State private var displayName = ""
    @State private var displayNameManuallyEdited = false
    @State private var workingDirectory = ""
    @State private var commandLine = "bun run start"
    @State private var portsText = ""
    @State private var portsManuallyEdited = false
    @State private var fallbackPorts: [Int] = []
    @State private var mode: ServiceMode = .loft
    @State private var scriptOptions: [ProjectScriptOption] = []
    @State private var iconState = ServiceIconPickerState()
    @State private var detectedLocalLogo: LogoDescriptor = .runtimeBadge(.generic)
    @State private var localError: String?
    @State private var isSaving = false
    @State private var multiTreeGroupToSave: ServiceGroup?
    @FocusState private var cwdFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !unregisteredDevGroups.isEmpty {
                        quickRunningDevStrip
                    }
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
        .frame(width: 550)
        .background(LoftPalette.canvas)
        .tint(LoftPalette.accent)
        .onAppear { localError = nil }
        .sheet(item: $multiTreeGroupToSave) { group in
            SaveServiceSheetView(
                group: group,
                viewModel: viewModel,
                onClose: { multiTreeGroupToSave = nil },
                onSaved: { id in selectedServiceID = id; multiTreeGroupToSave = nil; dismiss() }
            )
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 12) {
            PreviewIconView(imageData: iconState.fetchedPayload?.imageData, fallback: resolvedFallbackLogo, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text("Register Managed Service")
                    .font(.system(size: 16.5, weight: .bold))
                Text(
                    "Click a running dev project to register immediately, "
                        + "or choose a project folder to auto-fill and customize below."
                )
                .font(LoftPalette.caption)
                .foregroundStyle(LoftPalette.detail)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            folderPickerRow
            HStack(spacing: 10) {
                ServiceLabeledField(label: "Service ID (slug)", placeholder: "e.g. raven", text: $serviceID)
                ServiceLabeledField(
                    label: "Display Name",
                    placeholder: "Auto-filled from project",
                    text: Binding(
                        get: { displayName },
                        set: { val in
                            displayName = val
                            displayNameManuallyEdited = !val.trimmingCharacters(in: .whitespaces).isEmpty
                        }
                    )
                )
            }
            ServiceLabeledField(label: "Command", placeholder: "bun run start", text: $commandLine)
            if !scriptOptions.isEmpty {
                ServiceScriptPillsView(options: scriptOptions, currentCommandLine: commandLine) { option in
                    selectScriptOption(option)
                }
            }
            HStack(spacing: 10) {
                ServiceLabeledField(
                    label: "Expected Ports",
                    placeholder: "3000, 3001",
                    text: Binding(
                        get: { portsText },
                        set: { val in
                            portsText = val
                            portsManuallyEdited = true
                        }
                    )
                )
                modePicker
            }
            Divider()
            hexlyIconBar
        }
        .padding(16)
        .loftSurface()
    }

    private var footerBar: some View {
        HStack {
            Button("Cancel") { dismiss() }
                .buttonStyle(LoftButtonStyle(role: .secondary))
                .keyboardShortcut(.cancelAction)
                .disabled(isSaving)
            Spacer()
            Button(isSaving ? "Registering…" : "Register Service") { submit() }
                .buttonStyle(LoftButtonStyle(role: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving)
        }
    }
}

private extension AddServiceSheetView {
    var resolvedFallbackLogo: LogoDescriptor {
        if let localPath = iconState.localIconPath, !localPath.isEmpty {
            return LogoEnricher.resolve(
                customLogoPath: localPath,
                projectRoot: workingDirectory.isEmpty ? nil : workingDirectory,
                appBundlePath: nil,
                commandLine: commandLine
            )
        }
        return !workingDirectory.isEmpty
            ? detectedLocalLogo
            : .runtimeBadge(LogoEnricher.detectRuntime(from: commandLine))
    }

    var unregisteredDevGroups: [ServiceGroup] {
        (viewModel.snapshot?.groups ?? [])
            .filter { $0.section == .dev && $0.serviceDefinition == nil && !$0.trees.isEmpty }
            .sorted { lhs, rhs in
                if lhs.totalFootprintBytes != rhs.totalFootprintBytes {
                    return lhs.totalFootprintBytes > rhs.totalFootprintBytes
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    var quickRunningDevStrip: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("1-CLICK REGISTER RUNNING DEV PROJECTS")
                .font(LoftPalette.micro)
                .tracking(0.6)
                .foregroundStyle(LoftPalette.detail)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(unregisteredDevGroups) { group in runningDevChip(group) }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .loftSurface(radius: 13)
    }

    func runningDevChip(_ group: ServiceGroup) -> some View {
        let busy = isSaving || viewModel.registeringGroups.contains(group.projectKey)
        let multi = group.trees.count > 1
        return Button {
            if multi { multiTreeGroupToSave = group } else { quickRegister(group) }
        } label: {
            HStack(spacing: 7) {
                GroupIconView(descriptor: group.logo, size: 20)
                Text(group.title)
                    .font(.system(size: 12, weight: .semibold))
                    .fixedSize(horizontal: true, vertical: false)
                if let port = group.listeningSockets.first?.port {
                    Text(verbatim: ":\(port)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(LoftPalette.accent)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Image(systemName: multi ? "ellipsis.circle.fill" : "plus.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(LoftPalette.accent)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(LoftPalette.surface.opacity(0.9), in: Capsule())
            .overlay { Capsule().strokeBorder(LoftPalette.accent.opacity(0.32), lineWidth: 0.8) }
        }
        .buttonStyle(PressFeedback())
        .disabled(busy)
        .help(multi ? "Choose process tree to register \(group.title)" : "Register \(group.title) immediately")
    }

    var folderPickerRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Project Folder").font(LoftPalette.micro).foregroundStyle(LoftPalette.detail)
            HStack(spacing: 8) {
                TextField("/Users/.../project", text: $workingDirectory)
                    .focused($cwdFocused)
                    .loftField(height: LoftPalette.compactControlHeight, focused: cwdFocused)
                    .onSubmit {
                        if !workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            applyProjectInspection(workingDirectory)
                        }
                    }
                Button {
                    if let path = ServiceFormPanels.chooseFolder(prompt: "Select Project") {
                        applyProjectInspection(path)
                    }
                } label: {
                    Label("Choose Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
                .disabled(isSaving)
            }
        }
    }

    var modePicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Execution Mode").font(LoftPalette.micro).foregroundStyle(LoftPalette.detail)
            LoftSegmentedPicker(
                options: [
                    LoftSegmentOption(value: ServiceMode.loft, title: "Mode A (Loft)"),
                    LoftSegmentOption(value: ServiceMode.launchd, title: "LaunchAgent")
                ],
                selection: $mode,
                minHeight: LoftPalette.compactControlHeight
            )
        }
        .frame(width: 245)
    }

    var hexlyIconBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            ServiceIconPickerSection(
                title: "App Icon · hexly.ai (sends owner/repo)",
                placeholder: "GitHub owner/repo (e.g. nocoo/raven)",
                state: iconState,
                isDisabled: isSaving,
                onFetch: { triggerHexlyFetch(autoApplyTitle: false) },
                onChooseLocal: { iconState.chooseLocalIcon() }
            )
            Toggle("Auto-fetch hexly.ai icons on folder inspect & 1-click register", isOn: Binding(
                get: { viewModel.config.ui.autoFetchHexlyIcons },
                set: { enabled in
                    var next = viewModel.config
                    next.ui.autoFetchHexlyIcons = enabled
                    _ = viewModel.saveConfig(next)
                    if enabled && iconState.fetchedPayload == nil && !iconState.githubRepoText.isEmpty {
                        triggerHexlyFetch(autoApplyTitle: true)
                    }
                }
            ))
            .toggleStyle(LoftToggleStyle())
            .font(LoftPalette.micro)
            .foregroundStyle(LoftPalette.detail)
        }
    }

    func selectScriptOption(_ option: ProjectScriptOption) {
        commandLine = CommandTokenizer.format(option.command)
        guard !portsManuallyEdited else { return }
        let ports = option.detectedPort.map { [$0] } ?? fallbackPorts
        portsText = ports.map(String.init).joined(separator: ", ")
    }

    func applyProjectInspection(_ path: String) {
        iconState.reset()
        let preview = viewModel.inspectProjectDirectory(path)
        workingDirectory = preview.rootPath
        serviceID = preview.suggestedID
        displayName = preview.suggestedName
        displayNameManuallyEdited = false
        commandLine = CommandTokenizer.format(preview.suggestedCommand)
        fallbackPorts = preview.fallbackPorts
        portsText = preview.suggestedPorts.map(String.init).joined(separator: ", ")
        portsManuallyEdited = false
        scriptOptions = preview.scriptOptions
        detectedLocalLogo = preview.localLogo
        localError = nil
        if let repo = preview.githubRepo {
            iconState.githubRepoText = repo.fullName
            if viewModel.config.ui.autoFetchHexlyIcons {
                triggerHexlyFetch(autoApplyTitle: true)
            } else {
                iconState.statusText = "Detected GitHub repo \(repo.fullName). "
                    + "Click Fetch Icon to preview from hexly.ai."
            }
        } else {
            iconState.githubRepoText = ""
            iconState.statusText = "No GitHub origin remote detected; enter owner/repo or pick a local icon."
        }
    }

    func triggerHexlyFetch(autoApplyTitle: Bool) {
        iconState.fetchPreview(using: viewModel, savedHint: "saved on register") { payload in
            if autoApplyTitle,
               !displayNameManuallyEdited,
               displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               !payload.identity.title.isEmpty {
                displayName = payload.identity.title
            }
        }
    }

    func quickRegister(_ group: ServiceGroup) {
        localError = nil
        isSaving = true
        Task {
            let result = await viewModel.quickRegisterGroup(group)
            isSaving = false
            switch result {
            case let .success(svc):
                selectedServiceID = svc.id
                dismiss()
            case let .failure(err):
                localError = err.message
            }
        }
    }

    func submit() {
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
        case let .failure(err): localError = err.message; return
        }
        let iconSubmission: PreparedIconSubmission
        switch iconState.prepareForSubmission(using: viewModel, targetSlug: trimmedID) {
        case let .success(prepared): iconSubmission = prepared
        case let .failure(err): localError = err.message; return
        }
        localError = nil
        isSaving = true
        let svc = ServiceDefinition(
            id: trimmedID,
            name: displayName.isEmpty ? trimmedID : displayName,
            mode: mode,
            cwd: ServiceMatcher.canonicalPath(cwd),
            command: args,
            expectedPorts: ports,
            logoPath: iconSubmission.persistedPath
        )
        Task {
            let result = await viewModel.submitService(svc)
            isSaving = false
            switch result {
            case .success:
                iconState.finishSubmission(iconSubmission, succeeded: true, viewModel: viewModel)
                selectedServiceID = svc.id
                dismiss()
            case let .failure(err):
                iconState.finishSubmission(iconSubmission, succeeded: false, viewModel: viewModel)
                localError = err.message
            }
        }
    }
}
