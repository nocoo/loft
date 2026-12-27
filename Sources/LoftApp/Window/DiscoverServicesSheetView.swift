import AppKit
import LoftCore
import SwiftUI

struct DiscoverServicesSheetView: View {
    @Bindable var viewModel: LoftViewModel
    @Binding var selectedServiceID: String?
    @Environment(\.dismiss) private var dismiss

    @State private var scanDirectoryText: String
    @State private var filterText = ""
    @FocusState private var scanDirFocused: Bool
    @FocusState private var filterFocused: Bool
    @State private var selectedPaths: Set<String> = []
    @State private var commandOverrides: [String: [String]] = [:]
    @State private var portOverrides: [String: [Int]] = [:]
    @State private var isRegistering = false
    @State private var registrationErrors: [String] = []

    init(viewModel: LoftViewModel, selectedServiceID: Binding<String?>) {
        self.viewModel = viewModel
        self._selectedServiceID = selectedServiceID
        let initialDir = viewModel.config.discovery.scanDirectories.first ?? "~/workspace/personal"
        self._scanDirectoryText = State(initialValue: initialDir)
    }

    private var filteredCandidates: [DiscoveredServiceCandidate] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return viewModel.discoveredCandidates }
        return viewModel.discoveredCandidates.filter { item in
            item.suggestedName.lowercased().contains(query)
                || item.suggestedID.lowercased().contains(query)
                || item.rootPath.lowercased().contains(query)
                || (item.matchedCaddyURL?.lowercased().contains(query) == true)
                || item.suggestedPorts.contains { String($0).contains(query) }
        }
    }

    private var caddyMatchedCandidates: [DiscoveredServiceCandidate] {
        filteredCandidates.filter { $0.matchedCaddyURL != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            directoryBar
            selectionBar
            candidateList
            if !registrationErrors.isEmpty {
                errorBanner
            }
            footerBar
        }
        .padding(20)
        .frame(width: 680, height: 580)
        .background(LoftPalette.canvas)
        .tint(LoftPalette.accent)
        .task {
            if viewModel.lastDiscoveryReport == nil {
                await triggerScan()
            }
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LoftPalette.accent.opacity(0.14))
                    .frame(width: 40, height: 40)
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(LoftPalette.accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Discover Local Services")
                    .font(.system(size: 16.5, weight: .bold))
                Text("Select unregistered projects below and confirm to add them as Loft-managed services.")
                    .font(LoftPalette.caption)
                    .foregroundStyle(LoftPalette.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    private var directoryBar: some View {
        HStack(spacing: 8) {
            TextField("~/workspace/personal", text: $scanDirectoryText)
                .focused($scanDirFocused)
                .loftField(height: LoftPalette.compactControlHeight, focused: scanDirFocused)
                .onSubmit { Task { await triggerScan() } }
            Button("Choose…") { chooseScanDirectory() }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                .disabled(viewModel.isDiscoveringWorkspace || isRegistering)
            Button {
                Task { await triggerScan() }
            } label: {
                if viewModel.isDiscoveringWorkspace {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Scanning…")
                    }
                } else {
                    Label("Scan Now", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
            .disabled(viewModel.isDiscoveringWorkspace || isRegistering)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            LoftSearchField(
                placeholder: "Filter discovered projects, ports, domains…",
                text: $filterText,
                height: LoftPalette.compactControlHeight,
                isFocused: $filterFocused
            )
            if !caddyMatchedCandidates.isEmpty {
                Button("Caddy (\(caddyMatchedCandidates.count))") {
                    for item in caddyMatchedCandidates { selectedPaths.insert(item.rootPath) }
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
                .help("Select all candidates matched to an active Caddy route")
            }
            Button(selectedPaths.isEmpty ? "Select All" : "Clear") {
                if selectedPaths.isEmpty {
                    selectedPaths = Set(filteredCandidates.map(\.rootPath))
                } else {
                    selectedPaths.removeAll()
                }
            }
            .buttonStyle(LoftButtonStyle(role: .secondary, compact: true, horizontalPadding: 10))
            .disabled(filteredCandidates.isEmpty)
        }
    }

    private var candidateList: some View {
        Group {
            if viewModel.isDiscoveringWorkspace && viewModel.discoveredCandidates.isEmpty {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Scanning \(scanDirectoryText)…")
                        .font(LoftPalette.caption)
                        .foregroundStyle(LoftPalette.detail)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredCandidates.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(filteredCandidates) { item in
                            candidateRow(item)
                        }
                    }
                    .padding(8)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .loftSurface(radius: 14)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.seal")
                .font(.system(size: 24))
                .foregroundStyle(LoftPalette.muted)
            let msg = filterText.isEmpty
                ? "No unregistered runnable services found."
                : "No candidates match \"\(filterText)\"."
            Text(msg)
                .font(LoftPalette.label)
                .foregroundStyle(LoftPalette.detail)
            if let report = viewModel.lastDiscoveryReport, filterText.isEmpty {
                let summary = "Inspected \(report.inspectedProjectCount) dir(s) · "
                    + "\(report.skippedRegisteredCount) registered · \(report.skippedIgnoredCount) ignored"
                Text(summary)
                    .font(LoftPalette.micro.monospacedDigit())
                    .foregroundStyle(LoftPalette.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
    }

    private func candidateRow(_ item: DiscoveredServiceCandidate) -> some View {
        let isSelected = selectedPaths.contains(item.rootPath)
        let activeCmd = commandOverrides[item.rootPath] ?? item.suggestedCommand
        let activePorts = portOverrides[item.rootPath] ?? item.suggestedPorts
        let logo = LogoEnricher.resolve(
            customLogoPath: item.localLogoPath,
            projectRoot: item.rootPath,
            appBundlePath: nil,
            commandLine: activeCmd.joined(separator: " ")
        )

        return HStack(alignment: .center, spacing: 10) {
            Button {
                if isSelected { selectedPaths.remove(item.rootPath) } else { selectedPaths.insert(item.rootPath) }
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isSelected ? LoftPalette.accent : LoftPalette.muted)
            }
            .buttonStyle(.plain)

            GroupIconView(descriptor: logo, size: 30)

            candidateInfoColumn(item: item, activePorts: activePorts)
                .onTapGesture {
                    if isSelected {
                        selectedPaths.remove(item.rootPath)
                    } else {
                        selectedPaths.insert(item.rootPath)
                    }
                }

            commandSelector(for: item, activeCommand: activeCmd)
            ignoreButton(for: item)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            isSelected ? LoftPalette.accent.opacity(0.10) : LoftPalette.inset.opacity(0.42),
            in: .rect(cornerRadius: 11, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isSelected ? LoftPalette.accent.opacity(0.35) : LoftPalette.edge.opacity(0.5),
                    lineWidth: 0.7
                )
        }
    }
}

private extension DiscoverServicesSheetView {
    func ignoreButton(for item: DiscoveredServiceCandidate) -> some View {
        Button {
            selectedPaths.remove(item.rootPath)
            viewModel.ignoreDiscoveredCandidate(path: item.rootPath)
        } label: {
            Image(systemName: "eye.slash")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(LoftPalette.muted)
                .frame(width: 26, height: 26)
                .background(LoftPalette.inset.opacity(0.7), in: Circle())
        }
        .buttonStyle(PressFeedback())
        .help("Ignore this directory in future discovery scans")
    }

    func candidateInfoColumn(item: DiscoveredServiceCandidate, activePorts: [Int]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(item.suggestedName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)
                if let url = item.matchedCaddyURL {
                    Text(url.replacingOccurrences(of: "https://", with: ""))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LoftPalette.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(LoftPalette.accent.opacity(0.12), in: Capsule())
                        .lineLimit(1)
                }
                ForEach(activePorts.prefix(2), id: \.self) { port in
                    Text(verbatim: ":\(port)")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(LoftPalette.detail)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(LoftPalette.inset.opacity(0.85), in: Capsule())
                }
            }
            Text(item.rootPath)
                .font(LoftPalette.micro)
                .foregroundStyle(LoftPalette.muted)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    func commandSelector(for item: DiscoveredServiceCandidate, activeCommand: [String]) -> some View {
        if item.scriptOptions.count > 1 {
            let options: [(value: String, title: String)] = item.scriptOptions.map { option in
                let cmdText = option.command.joined(separator: " ")
                let portSuffix = option.detectedPort.map { " (:\($0))" } ?? ""
                return (cmdText, "\(option.name)\(portSuffix) — \(cmdText)")
            }
            let currentKey = activeCommand.joined(separator: " ")
            LoftSelectMenu(
                title: "Command",
                options: options,
                selection: Binding(
                    get: { currentKey },
                    set: { chosen in
                        guard let matched = item.scriptOptions.first(
                            where: { $0.command.joined(separator: " ") == chosen }
                        ) else { return }
                        commandOverrides[item.rootPath] = matched.command
                        if let port = matched.detectedPort {
                            portOverrides[item.rootPath] = [port]
                        }
                    }
                ),
                width: 172,
                compact: true,
                height: 28
            )
        } else {
            Text(activeCommand.joined(separator: " "))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(LoftPalette.detail)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .background(LoftPalette.surface.opacity(0.75), in: .rect(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(LoftPalette.edge, lineWidth: 0.7)
                }
                .fixedSize()
        }
    }

    var errorBanner: some View {
        Label(registrationErrors.joined(separator: " · "), systemImage: "exclamationmark.triangle.fill")
            .font(LoftPalette.caption)
            .foregroundStyle(LoftPalette.danger)
            .fixedSize(horizontal: false, vertical: true)
    }

    var footerBar: some View {
        HStack {
            Text("\(selectedPaths.count) selected · \(viewModel.discoveredCandidates.count) candidate(s)")
                .font(LoftPalette.caption.monospacedDigit())
                .foregroundStyle(LoftPalette.detail)
            Spacer()
            Button("Cancel") { dismiss() }
                .buttonStyle(LoftButtonStyle(role: .secondary))
                .disabled(isRegistering)
            Button {
                Task { await confirmRegister() }
            } label: {
                if isRegistering {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Registering…")
                    }
                } else {
                    Text("Register Selected (\(selectedPaths.count))")
                }
            }
            .buttonStyle(LoftButtonStyle(role: .primary))
            .disabled(selectedPaths.isEmpty || isRegistering)
        }
    }

    func chooseScanDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Scan Folder"
        if panel.runModal() == .OK, let url = panel.url {
            scanDirectoryText = url.path
            Task { await triggerScan() }
        }
    }

    func triggerScan() async {
        let trimmed = scanDirectoryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        registrationErrors = []
        if viewModel.config.discovery.scanDirectories != [trimmed] {
            var next = viewModel.config
            next.discovery.scanDirectories = [trimmed]
            _ = viewModel.saveConfig(next)
        }
        _ = await viewModel.runWorkspaceDiscovery(directories: [trimmed], isAutomatic: false)
        let validPaths = Set(viewModel.discoveredCandidates.map(\.rootPath))
        selectedPaths = selectedPaths.intersection(validPaths)
    }

    func confirmRegister() async {
        let chosen = viewModel.discoveredCandidates.filter { selectedPaths.contains($0.rootPath) }
        guard !chosen.isEmpty else { return }
        isRegistering = true
        registrationErrors = []
        let drafts = chosen.map { item in
            DiscoveredRegistrationDraft(
                candidate: item,
                command: commandOverrides[item.rootPath] ?? item.suggestedCommand,
                expectedPorts: portOverrides[item.rootPath] ?? item.suggestedPorts
            )
        }
        let result = await viewModel.registerDiscoveredCandidates(drafts)
        isRegistering = false
        if let first = result.registered.first {
            selectedServiceID = first.id
        }
        if result.failures.isEmpty {
            viewModel.dismissDiscoveryPrompt()
            dismiss()
        } else {
            registrationErrors = result.failures
            let validPaths = Set(viewModel.discoveredCandidates.map(\.rootPath))
            selectedPaths = selectedPaths.intersection(validPaths)
        }
    }
}
