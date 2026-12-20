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
    @State private var workingDirectory = ""
    @State private var commandLine = "bun run start"
    @State private var portsText = ""
    @State private var mode: ServiceMode = .loft
    @State private var scriptOptions: [ProjectScriptOption] = []
    @State private var githubRepoText = ""
    @State private var customLogoPath: String?
    @State private var detectedLocalLogo: LogoDescriptor = .runtimeBadge(.generic)
    @State private var iconStatusText: String?
    @State private var isFetchingIcon = false
    @State private var iconFetchGeneration = 0
    @State private var localError: String?
    @State private var isSaving = false

    private var resolvedPreviewLogo: LogoDescriptor {
        if let customLogoPath, !customLogoPath.isEmpty {
            return LogoEnricher.resolve(
                customLogoPath: customLogoPath,
                projectRoot: workingDirectory.isEmpty ? nil : workingDirectory,
                appBundlePath: nil,
                commandLine: commandLine
            )
        }
        if !workingDirectory.isEmpty {
            return detectedLocalLogo
        }
        return .runtimeBadge(LogoEnricher.detectRuntime(from: commandLine))
    }

    private var unregisteredDevGroups: [ServiceGroup] {
        guard let groups = viewModel.snapshot?.groups else { return [] }
        return groups
            .filter { $0.section == .dev && $0.serviceDefinition == nil && !$0.trees.isEmpty }
            .sorted { lhs, rhs in
                if lhs.totalFootprintBytes != rhs.totalFootprintBytes {
                    return lhs.totalFootprintBytes > rhs.totalFootprintBytes
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection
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
            footerBar
        }
        .padding(22)
        .frame(width: 550)
        .background(LoftPalette.canvas)
        .tint(LoftPalette.action)
        .onAppear { localError = nil }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 12) {
            GroupIconView(descriptor: resolvedPreviewLogo, size: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text("Register Managed Service")
                    .font(.system(size: 16.5, weight: .bold))
                Text(
                    "Pick a project folder or click a running dev project to auto-fill "
                        + "command, ports, and hexly.ai app icon."
                )
                .font(LoftPalette.caption)
                .foregroundStyle(LoftPalette.detail)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var quickRunningDevStrip: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("1-CLICK REGISTER RUNNING DEV PROJECTS")
                .font(LoftPalette.micro)
                .tracking(0.6)
                .foregroundStyle(LoftPalette.detail)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(unregisteredDevGroups.prefix(8)) { group in
                        Button {
                            quickRegister(group)
                        } label: {
                            HStack(spacing: 7) {
                                GroupIconView(descriptor: group.logo, size: 20)
                                Text(group.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .fixedSize(horizontal: true, vertical: false)
                                if let firstPort = group.listeningSockets.first?.port {
                                    Text(":\(firstPort)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(LoftPalette.accent)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                Image(systemName: "plus.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(LoftPalette.accent)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(LoftPalette.surface.opacity(0.9), in: Capsule())
                            .overlay {
                                Capsule().strokeBorder(LoftPalette.accent.opacity(0.32), lineWidth: 0.8)
                            }
                        }
                        .buttonStyle(PressFeedback())
                        .disabled(isSaving)
                        .help("Register \(group.title) immediately as a Mode A service")
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .loftSurface(radius: 13)
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            folderPickerRow
            HStack(spacing: 10) {
                formField("Service ID (slug)", placeholder: "e.g. raven", text: $serviceID)
                formField("Display Name", placeholder: "Auto-filled from project", text: $displayName)
            }
            formField("Command", placeholder: "bun run start", text: $commandLine)
            if !scriptOptions.isEmpty {
                scriptQuickPills
            }
            HStack(spacing: 10) {
                formField("Expected Ports", placeholder: "3000, 3001", text: $portsText)
                modePicker
            }
            Divider()
            hexlyIconBar
        }
        .padding(16)
        .loftSurface()
    }

    private var folderPickerRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Project Folder")
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
            HStack(spacing: 8) {
                TextField("/Users/.../project", text: $workingDirectory)
                    .loftField(height: 33)
                    .onSubmit {
                        if !workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            applyProjectInspection(workingDirectory)
                        }
                    }
                Button {
                    chooseProjectFolder()
                } label: {
                    Label("Choose Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
                .disabled(isSaving)
            }
        }
    }

    private var scriptQuickPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Text("Scripts:")
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                ForEach(scriptOptions.prefix(8)) { option in
                    let formatted = CommandTokenizer.format(option.command)
                    let active = commandLine == formatted
                    Button {
                        commandLine = formatted
                        if let port = option.detectedPort {
                            portsText = String(port)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(option.name)
                                .font(.system(size: 11, weight: active ? .semibold : .medium, design: .monospaced))
                            if let port = option.detectedPort {
                                Text(":\(port)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(active ? Color.white.opacity(0.85) : LoftPalette.muted)
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .foregroundStyle(active ? Color.white : Color.primary)
                        .background(
                            active ? LoftPalette.accent : LoftPalette.inset.opacity(0.82),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(PressFeedback())
                }
            }
        }
    }

    private var modePicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Execution Mode")
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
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

    private var hexlyIconBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("App Icon · hexly.ai")
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.detail)
                Spacer()
                if customLogoPath != nil {
                    Button("Reset Icon") {
                        customLogoPath = nil
                        iconStatusText = nil
                    }
                    .buttonStyle(.plain)
                    .font(LoftPalette.micro)
                    .foregroundStyle(LoftPalette.muted)
                }
            }
            HStack(spacing: 8) {
                TextField("GitHub owner/repo (e.g. nocoo/raven)", text: $githubRepoText)
                    .loftField(height: 32)
                Button(isFetchingIcon ? "Fetching…" : "Fetch Icon") {
                    triggerHexlyFetch(autoApplyTitle: false)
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
            Text(label)
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.detail)
            TextField(placeholder, text: text)
                .loftField(height: 33)
        }
    }
}

private extension AddServiceSheetView {
    func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Select Project"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        applyProjectInspection(url.path)
    }

    func applyProjectInspection(_ path: String) {
        let preview = viewModel.inspectProjectDirectory(path)
        workingDirectory = preview.rootPath
        serviceID = preview.suggestedID
        displayName = preview.suggestedName
        commandLine = CommandTokenizer.format(preview.suggestedCommand)
        portsText = preview.suggestedPorts.map(String.init).joined(separator: ", ")
        scriptOptions = preview.scriptOptions
        detectedLocalLogo = preview.localLogo
        customLogoPath = nil
        localError = nil
        if let repo = preview.githubRepo {
            githubRepoText = repo.fullName
            triggerHexlyFetch(autoApplyTitle: true)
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
        let targetSlug = serviceID.trimmingCharacters(in: .whitespacesAndNewlines)
        isFetchingIcon = true
        iconStatusText = "Fetching icon from hexly.ai for \(repo)…"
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
                iconStatusText = "Synced '\(fetched.identity.title)' icon from hexly.ai."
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
        customLogoPath = url.path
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
            expectedPorts: ports,
            logoPath: customLogoPath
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
