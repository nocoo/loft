import AppKit
import LoftCore
import SwiftUI

struct SettingsPageView: View {
    private enum FieldFocus: Hashable {
        case projectRoot
        case discoveryDir
        case adminURL
    }

    @Bindable var viewModel: LoftViewModel

    @State private var symlinkState = LoginItemService.installedCLISymlinkState()
    @State private var symlinkFeedback: String?
    @State private var loginStatus = LoginItemService.shared.currentStatus()
    @State private var loginFeedback: String?
    @State private var newProjectRoot = ""
    @State private var discoveryDirDraft = ""
    @State private var adminURLDraft = ""
    @State private var caddyURLError: String?
    @FocusState private var focusedField: FieldFocus?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            PageHeader(
                "Settings",
                subtitle: "Menu bar behavior, workspace discovery, sampling cadence, and Caddy integration."
            ) {
                EmptyView()
            }
            generalGroup
            workspaceAutoDiscoveryGroup
            discoveryGroup
            samplingAndAlertsGroup
            caddyGroup
        }
        .onAppear { syncLocalState() }
        .onChange(of: viewModel.config.caddy.adminURL) { _, newURL in
            adminURLDraft = newURL
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginStatus = LoginItemService.shared.currentStatus()
            symlinkState = LoginItemService.installedCLISymlinkState()
        }
    }

    private var generalGroup: some View {
        let configMismatch = viewModel.config.ui.launchAtLogin != (loginStatus == .enabled)
        return PreferenceGroup("General & CLI") {
            PreferenceRow(
                "Menu Bar Format",
                detail: "Sample: \(formatExampleText) · Live: \(liveMenuLabel)",
                symbol: "menubar.rectangle"
            ) {
                LoftSelectMenu(
                    title: "Menu Bar Format",
                    options: [
                        (.iconOnly, "Icon Only"),
                        (.count, "Active Count"),
                        (.countAndMemory, "Count & Memory")
                    ],
                    selection: Binding(
                        get: { viewModel.config.ui.menuBarFormat },
                        set: { val in mutateConfig { $0.ui.menuBarFormat = val } }
                    ),
                    width: 240
                )
            }
            Divider()
            PreferenceRow(
                "Default Sort Order",
                detail: "Default ranking across menu bar and Ports & Trees tables.",
                symbol: "arrow.up.arrow.down"
            ) {
                LoftSelectMenu(
                    title: "Default Sort Order",
                    options: [
                        (.importance, "Priority (Important First)"),
                        (.memoryDesc, "Memory Usage"),
                        (.cpuDesc, "CPU Usage"),
                        (.portAsc, "Port Number"),
                        (.nameAsc, "Name (A–Z)"),
                        (.uptimeDesc, "Uptime")
                    ],
                    selection: Binding(
                        get: { viewModel.config.ui.defaultSort },
                        set: { val in mutateConfig { $0.ui.defaultSort = val } }
                    ),
                    width: 240
                )
            }
            Divider()
            PreferenceRow(
                "Show macOS System Processes",
                detail: "Include Apple LaunchAgents, system daemons, and /System binaries (hidden by default).",
                symbol: "apple.logo"
            ) {
                Toggle("Show macOS System Processes", isOn: Binding(
                    get: { viewModel.showSystemProcesses },
                    set: { val in viewModel.setShowSystemProcesses(val) }
                ))
                .toggleStyle(LoftToggleStyle(showsLabel: false))
                .labelsHidden()
            }
            Divider()
            PreferenceRow(
                "Auto-Fetch hexly.ai Icons",
                detail: "Sends GitHub owner/repo to hexly.ai during registration (manual Fetch Icon always available).",
                symbol: "sparkles"
            ) {
                Toggle("Auto-Fetch hexly.ai Icons", isOn: Binding(
                    get: { viewModel.config.ui.autoFetchHexlyIcons },
                    set: { val in mutateConfig { $0.ui.autoFetchHexlyIcons = val } }
                ))
                .toggleStyle(LoftToggleStyle(showsLabel: false))
                .labelsHidden()
            }
            Divider()
            PreferenceRow(
                "On Quit Mode A Policy",
                detail: "How Loft handles active Mode A processes when quitting.",
                symbol: "power"
            ) {
                LoftSelectMenu(
                    title: "Quit Policy",
                    options: [
                        (.stop, "Stop Managed Services"),
                        (.detach, "Detach & Keep Running"),
                        (.ask, "Ask on Quit")
                    ],
                    selection: Binding(
                        get: { viewModel.config.termination.onQuitManagedPolicy },
                        set: { val in mutateConfig { $0.termination.onQuitManagedPolicy = val } }
                    ),
                    width: 240
                )
            }
            Divider()
            PreferenceRow(
                "Launch at Login",
                detail: loginDetailText(mismatch: configMismatch),
                symbol: "person.crop.circle.badge.checkmark"
            ) {
                if configMismatch && loginStatus != .unsupportedInDevBuild {
                    Button("Sync") {
                        mutateConfig { $0.ui.launchAtLogin = (loginStatus == .enabled) }
                    }
                    .buttonStyle(LoftButtonStyle(role: .caution, compact: true))
                }
                Button("System Settings") {
                    LoginItemService.shared.openSystemLoginSettings()
                }
                .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                Toggle("Launch at Login", isOn: Binding(
                    get: { loginStatus == .enabled },
                    set: { enabled in toggleLaunchAtLogin(enabled) }
                ))
                .toggleStyle(LoftToggleStyle(showsLabel: false))
                .labelsHidden()
            }
            Divider()
            PreferenceRow(
                "CLI Symlink (loft)",
                detail: symlinkFeedback ?? symlinkState.summaryText,
                symbol: "terminal"
            ) {
                Button("Install Symlink") { installSymlink() }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                    .disabled(!symlinkState.canInstallSafely)
            }
        }
    }

    private var workspaceAutoDiscoveryGroup: some View {
        workspaceAutoDiscoverySection
    }

    private var discoveryGroup: some View {
        PreferenceGroup("Ownership Discovery") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Project roots whose child runtimes are grouped under Own Dev Projects.")
                    .font(LoftPalette.caption)
                    .foregroundStyle(LoftPalette.detail)
                ForEach(viewModel.config.ownership.projectRoots, id: \.self) { root in
                    HStack(spacing: 10) {
                        Image(systemName: "folder")
                            .font(.system(size: 13))
                            .foregroundStyle(LoftPalette.accent)
                        Text(root)
                            .font(LoftPalette.mono)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        Spacer()
                        Button("Remove") {
                            mutateConfig { $0.ownership.projectRoots.removeAll { $0 == root } }
                        }
                        .buttonStyle(LoftButtonStyle(role: .destructive, compact: true, horizontalPadding: 10))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(LoftPalette.inset.opacity(0.62), in: .rect(cornerRadius: 10, style: .continuous))
                }
                HStack(spacing: 8) {
                    TextField("~/workspace", text: $newProjectRoot)
                        .focused($focusedField, equals: .projectRoot)
                        .loftField(height: LoftPalette.compactControlHeight, focused: focusedField == .projectRoot)
                    Button("Add Path") {
                        let trimmed = newProjectRoot.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty else { return }
                        mutateConfig { cfg in
                            if !cfg.ownership.projectRoots.contains(trimmed) {
                                cfg.ownership.projectRoots.append(trimmed)
                            }
                        }
                        newProjectRoot = ""
                    }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                    Button("Choose Folder…") { chooseProjectFolder() }
                        .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
                }
            }
            .padding(.vertical, 10)
        }
    }

    private var samplingAndAlertsGroup: some View {
        let bounds = AlertRuleConfig.memoryStepperBounds(
            warnMB: viewModel.config.alerts.memoryWarnMB,
            criticalMB: viewModel.config.alerts.memoryCriticalMB
        )
        return PreferenceGroup("Sampling & Memory Alerts") {
            PreferenceRow(
                "Foreground Scan Interval",
                detail: "Cadence while panel or workspace is open.",
                symbol: "timer"
            ) {
                LoftStepper(
                    value: viewModel.config.scan.foregroundIntervalSec,
                    range: 1...60,
                    step: 1,
                    suffix: " s"
                ) { next in
                    mutateConfig { $0.scan.foregroundIntervalSec = next }
                }
            }
            Divider()
            PreferenceRow(
                "Background Scan Interval",
                detail: "Low-overhead daemon cadence when idle.",
                symbol: "moon.zzz"
            ) {
                LoftStepper(
                    value: viewModel.config.scan.backgroundIntervalSec,
                    range: 2...300,
                    step: 2,
                    suffix: " s"
                ) { next in
                    mutateConfig { $0.scan.backgroundIntervalSec = next }
                }
            }
            Divider()
            PreferenceRow(
                "Memory Warning Threshold",
                detail: "Per-group physical footprint warning.",
                symbol: "memorychip"
            ) {
                LoftStepper(
                    value: viewModel.config.alerts.memoryWarnMB,
                    range: bounds.warn,
                    step: 256,
                    suffix: " MB"
                ) { next in
                    mutateConfig { cfg in
                        cfg.alerts.memoryWarnMB = next
                        if cfg.alerts.memoryCriticalMB < next { cfg.alerts.memoryCriticalMB = next }
                    }
                }
            }
            Divider()
            PreferenceRow(
                "Memory Critical Threshold",
                detail: "Triggers critical alert badge.",
                symbol: "exclamationmark.octagon"
            ) {
                LoftStepper(
                    value: viewModel.config.alerts.memoryCriticalMB,
                    range: bounds.critical,
                    step: 256,
                    suffix: " MB"
                ) { next in
                    mutateConfig { cfg in
                        cfg.alerts.memoryCriticalMB = max(next, cfg.alerts.memoryWarnMB)
                    }
                }
            }
            Divider()
            PreferenceRow(
                "Desktop Notifications",
                detail: "Cooldown-throttled macOS alert banners.",
                symbol: "bell.badge"
            ) {
                Toggle("Desktop Notifications", isOn: Binding(
                    get: { viewModel.config.alerts.desktopNotifications },
                    set: { val in mutateConfig { $0.alerts.desktopNotifications = val } }
                ))
                .toggleStyle(LoftToggleStyle(showsLabel: false))
                .labelsHidden()
            }
        }
    }
}

private extension SettingsPageView {
    var caddyGroup: some View {
        PreferenceGroup("Caddy Admin Integration") {
            PreferenceRow(
                "Read-Only Route Discovery",
                detail: "Query local Caddy Admin API to pair domains with listening ports.",
                symbol: "network"
            ) {
                Toggle("Enable Caddy Discovery", isOn: Binding(
                    get: { viewModel.config.caddy.enabled },
                    set: { val in mutateConfig { $0.caddy.enabled = val } }
                ))
                .toggleStyle(LoftToggleStyle(showsLabel: false))
                .labelsHidden()
            }
            Divider()
            PreferenceRow(
                "Admin API Endpoint",
                detail: caddyURLError ?? "Default: http://127.0.0.1:2019",
                symbol: "link"
            ) {
                TextField("http://127.0.0.1:2019", text: $adminURLDraft)
                    .focused($focusedField, equals: .adminURL)
                    .loftField(height: LoftPalette.compactControlHeight, focused: focusedField == .adminURL)
                    .frame(width: 220)
                    .onSubmit { applyAdminURL() }
                Button("Apply") { applyAdminURL() }
                    .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
                    .disabled(adminURLDraft == viewModel.config.caddy.adminURL)
            }
        }
    }

    var formatExampleText: String {
        switch viewModel.config.ui.menuBarFormat {
        case .iconOnly: "[Icon]"
        case .count: "3"
        case .countAndMemory: "3 · 412 MB"
        }
    }

    var liveMenuLabel: String {
        let trimmed = viewModel.menuBarTitle.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "icon" : trimmed
    }

    func loginDetailText(mismatch: Bool) -> String {
        if let loginFeedback { return loginFeedback }
        if mismatch && loginStatus != .unsupportedInDevBuild {
            return "Status: \(loginStatus.rawValue) (differs from saved config)"
        }
        return "Status: \(loginStatus.rawValue)"
    }

    func syncLocalState() {
        adminURLDraft = viewModel.config.caddy.adminURL
        discoveryDirDraft = viewModel.config.discovery.scanDirectories.first ?? "~/workspace/personal"
        loginStatus = LoginItemService.shared.currentStatus()
        symlinkState = LoginItemService.installedCLISymlinkState()
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        loginFeedback = nil
        switch LoginItemService.shared.apply(enabled: enabled) {
        case let .success(status):
            loginStatus = status
            let targetPref = (status == .enabled || status == .requiresApproval)
            var next = viewModel.config
            next.ui.launchAtLogin = targetPref
            if let err = viewModel.saveConfig(next) {
                loginFeedback = "System updated (\(status.rawValue)), config save failed: \(err)"
            }
        case let .failure(err):
            loginStatus = LoginItemService.shared.currentStatus()
            loginFeedback = err.message
        }
    }

    func installSymlink() {
        symlinkFeedback = nil
        switch LoginItemService.installCLISymlink() {
        case .success:
            symlinkState = LoginItemService.installedCLISymlinkState()
        case let .failure(err):
            symlinkFeedback = err.message
            symlinkState = LoginItemService.installedCLISymlinkState()
        }
    }

    func applyAdminURL() {
        var next = viewModel.config
        next.caddy.adminURL = adminURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        caddyURLError = viewModel.saveConfig(next)
    }

    func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Root"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.path
        mutateConfig { cfg in
            if !cfg.ownership.projectRoots.contains(path) {
                cfg.ownership.projectRoots.append(path)
            }
        }
    }

    func mutateConfig(_ transform: (inout LoftConfig) -> Void) {
        var next = viewModel.config
        transform(&next)
        _ = viewModel.saveConfig(next)
    }

    var workspaceAutoDiscoverySection: some View {
        let ignoredCount = viewModel.config.discovery.ignoredDirectories.count
        return PreferenceGroup("Workspace Service Auto-Discovery") {
            PreferenceRow(
                "Daily Auto-Scan",
                detail: "Scan at most once per day for unregistered runnable services (always requires confirmation).",
                symbol: "sparkle.magnifyingglass"
            ) {
                Toggle("Daily Auto-Scan", isOn: Binding(
                    get: { viewModel.config.discovery.enabled },
                    set: { val in mutateConfig { $0.discovery.enabled = val } }
                ))
                .toggleStyle(LoftToggleStyle(showsLabel: false))
                .labelsHidden()
            }
            Divider()
            PreferenceRow(
                "Scan Directory",
                detail: "Default folder scanned for local projects (e.g. ~/workspace/personal).",
                symbol: "folder.badge.gearshape"
            ) {
                TextField("~/workspace/personal", text: $discoveryDirDraft)
                    .focused($focusedField, equals: .discoveryDir)
                    .loftField(height: LoftPalette.compactControlHeight, focused: focusedField == .discoveryDir)
                    .frame(width: 210)
                    .onSubmit { saveDiscoveryDir() }
                Button("Save") { saveDiscoveryDir() }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                Button(viewModel.isDiscoveringWorkspace ? "Scanning…" : "Scan Now") {
                    saveDiscoveryDir()
                    Task { _ = await viewModel.runWorkspaceDiscovery(isAutomatic: false) }
                }
                .buttonStyle(LoftButtonStyle(role: .primary, compact: true))
                .disabled(viewModel.isDiscoveringWorkspace)
            }
            if ignoredCount > 0 {
                Divider()
                PreferenceRow(
                    "Ignored Directories",
                    detail: "\(ignoredCount) directory(ies) hidden from discovery suggestions.",
                    symbol: "eye.slash"
                ) {
                    Button("Clear Ignored (\(ignoredCount))") {
                        viewModel.clearIgnoredDiscoveryDirectories()
                    }
                    .buttonStyle(LoftButtonStyle(role: .secondary, compact: true))
                }
            }
        }
    }

    func saveDiscoveryDir() {
        let trimmed = discoveryDirDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        mutateConfig { $0.discovery.scanDirectories = [trimmed] }
    }
}
