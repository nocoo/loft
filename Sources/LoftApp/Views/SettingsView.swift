import AppKit
import LoftCore
import SwiftUI

struct SettingsView: View {
    @Bindable var viewModel: LoftViewModel

    @State private var symlinkState = LoginItemService.installedCLISymlinkState()
    @State private var symlinkFeedback: String?
    @State private var loginStatus = LoginItemService.shared.currentStatus()
    @State private var loginFeedback: String?
    @State private var newProjectRoot = ""
    @State private var adminURLDraft = ""
    @State private var caddyURLError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                generalCard
                discoveryCard
                samplingAndAlertsCard
                caddyCard
            }
            .padding(18)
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

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Settings")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(LoftTheme.inkPrimary)
            Text("Menu bar behavior, ownership discovery, sampling thresholds, and Caddy integration.")
                .font(.system(size: 11.5))
                .foregroundStyle(LoftTheme.inkSecondary)
        }
    }

    private var generalCard: some View {
        LoftBentoCard(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("General & CLI", icon: "slider.horizontal.3")
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Menu Bar Format").font(.system(size: 12.5, weight: .medium))
                        Text("Sample: \(formatExampleText) · Live: \(liveMenuLabel)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(LoftTheme.inkTertiary)
                    }
                    Spacer()
                    Picker("Menu Bar Display", selection: Binding(
                        get: { viewModel.config.ui.menuBarFormat },
                        set: { val in mutateConfig { $0.ui.menuBarFormat = val } }
                    )) {
                        Text("Icon Only").tag(MenuBarFormat.iconOnly)
                        Text("Count").tag(MenuBarFormat.count)
                        Text("Count & Memory").tag(MenuBarFormat.countAndMemory)
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }

                Divider().overlay(LoftTheme.dividerColor)

                HStack {
                    Text("On Quit Mode A Policy").font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Picker("On Quit Mode A Policy", selection: Binding(
                        get: { viewModel.config.termination.onQuitManagedPolicy },
                        set: { val in mutateConfig { $0.termination.onQuitManagedPolicy = val } }
                    )) {
                        Text("Stop Managed Services").tag(QuitManagedPolicy.stop)
                        Text("Detach & Keep Running").tag(QuitManagedPolicy.detach)
                        Text("Ask on Quit").tag(QuitManagedPolicy.ask)
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }

                Divider().overlay(LoftTheme.dividerColor)

                VStack(alignment: .leading, spacing: 4) {
                    let configMismatch = viewModel.config.ui.launchAtLogin != (loginStatus == .enabled)
                    HStack {
                        Toggle("Launch at Login", isOn: Binding(
                            get: { loginStatus == .enabled },
                            set: { enabled in toggleLaunchAtLogin(enabled) }
                        ))
                        Spacer()
                        Text(loginStatus.rawValue)
                            .font(.system(size: 11))
                            .foregroundStyle(
                                loginStatus == .requiresApproval ? LoftTheme.amber : LoftTheme.inkTertiary
                            )
                        Button("System Settings") { LoginItemService.shared.openSystemLoginSettings() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    if configMismatch && loginStatus != .unsupportedInDevBuild {
                        HStack(spacing: 6) {
                            Text("Saved preference differs from System Settings.")
                                .font(.system(size: 11))
                                .foregroundStyle(LoftTheme.amber)
                            Button("Sync Config") {
                                mutateConfig { $0.ui.launchAtLogin = (loginStatus == .enabled) }
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11, weight: .semibold))
                        }
                    }
                    if let loginFeedback {
                        Text(loginFeedback)
                            .font(.system(size: 11))
                            .foregroundStyle(LoftTheme.coral)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("CLI Symlink (loft)").font(.system(size: 12.5, weight: .medium))
                            Text(symlinkState.summaryText)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(
                                    symlinkState.canInstallSafely ? LoftTheme.inkTertiary : LoftTheme.amber
                                )
                        }
                        Spacer()
                        Button("Install Symlink") { installSymlink() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!symlinkState.canInstallSafely)
                    }
                    if let symlinkFeedback {
                        Text(symlinkFeedback)
                            .font(.system(size: 11))
                            .foregroundStyle(LoftTheme.coral)
                    }
                }
            }
        }
    }

    private var discoveryCard: some View {
        LoftBentoCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("Ownership Discovery", icon: "folder.badge.gearshape")
                Text("Project roots whose child runtimes are grouped under Own Dev Projects.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(LoftTheme.inkSecondary)

                ForEach(viewModel.config.ownership.projectRoots, id: \.self) { root in
                    HStack {
                        Text(root)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(LoftTheme.inkPrimary)
                        Spacer()
                        Button("Remove", role: .destructive) {
                            mutateConfig { $0.ownership.projectRoots.removeAll { $0 == root } }
                        }
                        .buttonStyle(.borderless)
                        .font(.system(size: 11))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(LoftTheme.wellSurface, in: RoundedRectangle(cornerRadius: 7))
                }

                HStack(spacing: 8) {
                    TextField("~/workspace", text: $newProjectRoot)
                        .textFieldStyle(.roundedBorder)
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
                    .buttonStyle(.bordered)
                    Button("Choose Folder…") { chooseProjectFolder() }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private var samplingAndAlertsCard: some View {
        let warnUpper = max(32768, viewModel.config.alerts.memoryWarnMB)
        let critLower = max(viewModel.config.alerts.memoryWarnMB, 256)
        let critUpper = max(32768, max(critLower, viewModel.config.alerts.memoryCriticalMB))
        return LoftBentoCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("Sampling & Memory Alerts", icon: "waveform.path.ecg")
                Stepper(
                    "Foreground Scan Interval: \(viewModel.config.scan.foregroundIntervalSec)s",
                    value: Binding(
                        get: { viewModel.config.scan.foregroundIntervalSec },
                        set: { val in mutateConfig { $0.scan.foregroundIntervalSec = val } }
                    ),
                    in: 1...60
                )
                Stepper(
                    "Background Scan Interval: \(viewModel.config.scan.backgroundIntervalSec)s",
                    value: Binding(
                        get: { viewModel.config.scan.backgroundIntervalSec },
                        set: { val in mutateConfig { $0.scan.backgroundIntervalSec = val } }
                    ),
                    in: 2...300
                )
                Stepper(
                    "Memory Warning Threshold: \(viewModel.config.alerts.memoryWarnMB) MB",
                    value: Binding(
                        get: { viewModel.config.alerts.memoryWarnMB },
                        set: { val in
                            mutateConfig { cfg in
                                cfg.alerts.memoryWarnMB = val
                                if cfg.alerts.memoryCriticalMB < val {
                                    cfg.alerts.memoryCriticalMB = val
                                }
                            }
                        }
                    ),
                    in: 256...warnUpper,
                    step: 256
                )
                Stepper(
                    "Memory Critical Threshold: \(viewModel.config.alerts.memoryCriticalMB) MB",
                    value: Binding(
                        get: { viewModel.config.alerts.memoryCriticalMB },
                        set: { val in
                            mutateConfig { cfg in
                                cfg.alerts.memoryCriticalMB = max(val, cfg.alerts.memoryWarnMB)
                            }
                        }
                    ),
                    in: critLower...critUpper,
                    step: 256
                )
                Toggle("Desktop Notifications", isOn: Binding(
                    get: { viewModel.config.alerts.desktopNotifications },
                    set: { val in mutateConfig { $0.alerts.desktopNotifications = val } }
                ))
            }
        }
    }
}

private extension SettingsView {
    var caddyCard: some View {
        LoftBentoCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("Caddy Admin Integration", icon: "network")
                Toggle("Enable Read-Only Caddy Admin Discovery", isOn: Binding(
                    get: { viewModel.config.caddy.enabled },
                    set: { val in mutateConfig { $0.caddy.enabled = val } }
                ))
                HStack(spacing: 8) {
                    Text("Admin URL").font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    TextField("http://127.0.0.1:2019", text: $adminURLDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                        .onSubmit { applyAdminURL() }
                    Button("Apply") { applyAdminURL() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(adminURLDraft == viewModel.config.caddy.adminURL)
                }
                if let caddyURLError {
                    Text(caddyURLError)
                        .font(.system(size: 11))
                        .foregroundStyle(LoftTheme.coral)
                }
            }
        }
    }

    private var formatExampleText: String {
        switch viewModel.config.ui.menuBarFormat {
        case .iconOnly: return "[Icon]"
        case .count: return "3"
        case .countAndMemory: return "3 · 412 MB"
        }
    }

    private var liveMenuLabel: String {
        let trimmed = viewModel.menuBarTitle.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "icon" : trimmed
    }

    private func sectionTitle(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LoftTheme.cobalt)
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(LoftTheme.inkPrimary)
        }
    }

    private func syncLocalState() {
        adminURLDraft = viewModel.config.caddy.adminURL
        loginStatus = LoginItemService.shared.currentStatus()
        symlinkState = LoginItemService.installedCLISymlinkState()
    }

    private func toggleLaunchAtLogin(_ enabled: Bool) {
        loginFeedback = nil
        switch LoginItemService.shared.apply(enabled: enabled) {
        case let .success(status):
            loginStatus = status
            let targetPref = (status == .enabled || status == .requiresApproval)
            if let err = viewModel.saveConfig({
                var next = viewModel.config
                next.ui.launchAtLogin = targetPref
                return next
            }()) {
                loginFeedback = "System status updated (\(status.rawValue)), but saving config failed: \(err)"
            }
        case let .failure(err):
            loginStatus = LoginItemService.shared.currentStatus()
            loginFeedback = err.message
        }
    }

    private func installSymlink() {
        symlinkFeedback = nil
        switch LoginItemService.installCLISymlink() {
        case .success:
            symlinkState = LoginItemService.installedCLISymlinkState()
        case let .failure(err):
            symlinkFeedback = err.message
            symlinkState = LoginItemService.installedCLISymlinkState()
        }
    }

    private func applyAdminURL() {
        let trimmed = adminURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = viewModel.config
        next.caddy.adminURL = trimmed
        if let err = viewModel.saveConfig(next) {
            caddyURLError = err
        } else {
            caddyURLError = nil
        }
    }

    private func chooseProjectFolder() {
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

    private func mutateConfig(_ transform: (inout LoftConfig) -> Void) {
        var next = viewModel.config
        transform(&next)
        _ = viewModel.saveConfig(next)
    }
}
