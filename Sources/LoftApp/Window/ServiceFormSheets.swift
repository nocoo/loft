import AppKit
import LoftCore
import SwiftUI
import UniformTypeIdentifiers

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
    @State private var githubRepoText = ""
    @State private var fetchedIconPayload: HexlyIconPayload?
    @State private var localCustomIconPath: String?
    @State private var detectedLocalLogo: LogoDescriptor = .runtimeBadge(.generic)
    @State private var iconStatusText: String?
    @State private var isFetchingIcon = false
    @State private var iconFetchGeneration = 0
    @State private var localError: String?
    @State private var isSaving = false
    @State private var multiTreeGroupToSave: ServiceGroup?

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
        .tint(LoftPalette.action)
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
            PreviewIconView(imageData: fetchedIconPayload?.imageData, fallback: resolvedFallbackLogo, size: 44)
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
                formField("Service ID (slug)", placeholder: "e.g. raven", text: $serviceID)
                formField("Display Name", placeholder: "Auto-filled from project", text: Binding(
                    get: { displayName },
                    set: { val in
                        displayName = val
                        displayNameManuallyEdited = !val.trimmingCharacters(in: .whitespaces).isEmpty
                    }
                ))
            }
            formField("Command", placeholder: "bun run start", text: $commandLine)
            if !scriptOptions.isEmpty {
                scriptQuickPills
            }
            HStack(spacing: 10) {
                formField("Expected Ports", placeholder: "3000, 3001", text: Binding(
                    get: { portsText },
                    set: { val in
                        portsText = val
                        portsManuallyEdited = true
                    }
                ))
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

    private func formField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(LoftPalette.micro).foregroundStyle(LoftPalette.detail)
            TextField(placeholder, text: text).loftField(height: 33)
        }
    }
}

private extension AddServiceSheetView {
    var resolvedFallbackLogo: LogoDescriptor {
        if let localCustomIconPath, !localCustomIconPath.isEmpty {
            return LogoEnricher.resolve(
                customLogoPath: localCustomIconPath,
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
                    .loftField(height: 33)
                    .onSubmit {
                        if !workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            applyProjectInspection(workingDirectory)
                        }
                    }
                Button { chooseProjectFolder() } label: {
                    Label("Choose Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
                .disabled(isSaving)
            }
        }
    }

    var scriptQuickPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("Scripts:").font(LoftPalette.micro).foregroundStyle(LoftPalette.detail)
                ForEach(scriptOptions) { option in
                    let active = commandLine == CommandTokenizer.format(option.command)
                    Button { selectScriptOption(option) } label: {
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

    var modePicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Execution Mode").font(LoftPalette.micro).foregroundStyle(LoftPalette.detail)
            LoftSegmentedPicker(
                options: [
                    LoftSegmentOption(value: ServiceMode.loft, title: "Mode A (Loft)"),
                    LoftSegmentOption(value: ServiceMode.launchd, title: "LaunchAgent")
                ],
                selection: $mode,
                minHeight: 33
            )
        }
        .frame(width: 245)
    }

    var hexlyIconBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("App Icon · hexly.ai (sends owner/repo)")
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                Spacer()
                if fetchedIconPayload != nil || localCustomIconPath != nil {
                    Button("Reset Icon") { resetCustomIcon() }
                        .buttonStyle(.plain)
                        .font(LoftPalette.micro)
                        .foregroundStyle(LoftPalette.muted)
                }
            }
            HStack(spacing: 8) {
                TextField("GitHub owner/repo (e.g. nocoo/raven)", text: Binding(
                    get: { githubRepoText },
                    set: { val in
                        githubRepoText = val
                        invalidatePendingIconFetch()
                    }
                ))
                .loftField(height: 32)
                Button(isFetchingIcon ? "Fetching…" : "Fetch Icon") { triggerHexlyFetch(autoApplyTitle: false) }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                    .disabled(isFetchingIcon || githubRepoText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Local…") { chooseLocalIconFile() }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                    .disabled(isFetchingIcon)
            }
            Toggle("Auto-fetch hexly.ai icons on folder inspect & 1-click register", isOn: Binding(
                get: { viewModel.config.ui.autoFetchHexlyIcons },
                set: { enabled in
                    var next = viewModel.config
                    next.ui.autoFetchHexlyIcons = enabled
                    _ = viewModel.saveConfig(next)
                    if enabled && fetchedIconPayload == nil && !githubRepoText.isEmpty {
                        triggerHexlyFetch(autoApplyTitle: true)
                    }
                }
            ))
            .toggleStyle(LoftToggleStyle())
            .font(LoftPalette.micro)
            .foregroundStyle(LoftPalette.detail)
            if let status = iconStatusText {
                Text(status)
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func invalidatePendingIconFetch() {
        iconFetchGeneration += 1
        isFetchingIcon = false
    }

    func resetCustomIcon() {
        invalidatePendingIconFetch()
        fetchedIconPayload = nil
        localCustomIconPath = nil
        iconStatusText = nil
    }

    func selectScriptOption(_ option: ProjectScriptOption) {
        commandLine = CommandTokenizer.format(option.command)
        guard !portsManuallyEdited else { return }
        let ports = option.detectedPort.map { [$0] } ?? fallbackPorts
        portsText = ports.map(String.init).joined(separator: ", ")
    }

    func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false; panel.prompt = "Select Project"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        applyProjectInspection(url.path)
    }

    func applyProjectInspection(_ path: String) {
        invalidatePendingIconFetch()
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
        fetchedIconPayload = nil
        localCustomIconPath = nil
        localError = nil
        if let repo = preview.githubRepo {
            githubRepoText = repo.fullName
            if viewModel.config.ui.autoFetchHexlyIcons {
                triggerHexlyFetch(autoApplyTitle: true)
            } else {
                iconStatusText = "Detected GitHub repo \(repo.fullName). Click Fetch Icon to preview from hexly.ai."
            }
        } else {
            githubRepoText = ""
            iconStatusText = "No GitHub origin remote detected; enter owner/repo or pick a local icon."
        }
    }

    func triggerHexlyFetch(autoApplyTitle: Bool) {
        let repo = githubRepoText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repo.isEmpty else { return }
        iconFetchGeneration += 1
        let generation = iconFetchGeneration
        isFetchingIcon = true
        iconStatusText = "Fetching icon preview from hexly.ai for \(repo)…"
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
                iconStatusText = "Previewing '\(payload.identity.title)' icon from hexly.ai (saved on register)."
            case let .failure(err):
                iconStatusText = err.message
            }
        }
    }

    func chooseLocalIconFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.canChooseFiles = true; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .webP, .icns]; panel.prompt = "Choose Icon"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        invalidatePendingIconFetch(); fetchedIconPayload = nil; localCustomIconPath = url.path
        iconStatusText = "Using local icon: \(url.lastPathComponent)"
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

    func resolveLogoPathForSubmit(targetSlug: String) -> Result<String?, LoftError> {
        guard let payload = fetchedIconPayload else { return .success(localCustomIconPath) }
        switch viewModel.persistHexlyIcon(payload, targetSlug: targetSlug) {
        case let .success(saved): return .success(saved.localIconPath)
        case let .failure(err): return .failure(err)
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
        let persistedPath: String?
        switch resolveLogoPathForSubmit(targetSlug: trimmedID) {
        case let .success(path): persistedPath = path
        case let .failure(err): localError = err.message; return
        }
        let wroteNewHexlyFile = fetchedIconPayload != nil ? persistedPath : nil
        localError = nil
        isSaving = true
        let svc = ServiceDefinition(
            id: trimmedID,
            name: displayName.isEmpty ? trimmedID : displayName,
            mode: mode,
            cwd: ServiceMatcher.canonicalPath(cwd),
            command: args,
            expectedPorts: ports,
            logoPath: persistedPath
        )
        Task {
            let result = await viewModel.submitService(svc)
            isSaving = false
            switch result {
            case .success:
                selectedServiceID = svc.id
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
