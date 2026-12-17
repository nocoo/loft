import LoftCore
import SwiftUI

struct SettingsView: View {
    @Bindable var viewModel: LoftViewModel

    @State private var symlinkStatus = LoginItemService.installedCLISymlinkTarget() ?? "Not installed"
    @State private var newProjectRoot = ""

    var body: some View {
        TabView {
            generalTab.tabItem { Text("General") }
            discoveryTab.tabItem { Text("Discovery") }
            alertsTab.tabItem { Text("Alerts & Sampling") }
            caddyTab.tabItem { Text("Caddy") }
        }
        .padding(16)
    }

    private var generalTab: some View {
        Form {
            Picker("Menu Bar Display", selection: Binding(
                get: { viewModel.config.ui.menuBarFormat },
                set: { updateUI { $0.menuBarFormat = $1 }($0) }
            )) {
                Text("Icon Only").tag(MenuBarFormat.iconOnly)
                Text("Count").tag(MenuBarFormat.count)
                Text("Count & Memory").tag(MenuBarFormat.countAndMemory)
            }
            Picker("On Quit Mode A Policy", selection: Binding(
                get: { viewModel.config.termination.onQuitManagedPolicy },
                set: { val in mutateConfig { $0.termination.onQuitManagedPolicy = val } }
            )) {
                Text("Stop Managed Services").tag(QuitManagedPolicy.stop)
                Text("Detach & Keep Running").tag(QuitManagedPolicy.detach)
                Text("Ask on Quit").tag(QuitManagedPolicy.ask)
            }
            Toggle("Launch at Login", isOn: Binding(
                get: { viewModel.config.ui.launchAtLogin },
                set: { enabled in
                    mutateConfig { $0.ui.launchAtLogin = enabled }
                    _ = LoginItemService.shared.apply(enabled: enabled)
                }
            ))
            HStack {
                Text("System Login Status: \(LoginItemService.shared.currentStatus().rawValue)")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Open Settings") { LoginItemService.shared.openSystemLoginSettings() }
            }
            HStack {
                Text("loft CLI: \(symlinkStatus)").font(.caption)
                Spacer()
                Button("Install Symlink") {
                    switch LoginItemService.installCLISymlink() {
                    case let .success(path): symlinkStatus = path
                    case let .failure(err): symlinkStatus = err.message
                    }
                }
            }
        }
    }

    private var discoveryTab: some View {
        Form {
            VStack(alignment: .leading, spacing: 6) {
                Text("Project Roots").font(.headline)
                ForEach(viewModel.config.ownership.projectRoots, id: \.self) { root in
                    HStack {
                        Text(root).font(.caption.monospaced())
                        Spacer()
                        Button("Remove") {
                            mutateConfig { $0.ownership.projectRoots.removeAll { $0 == root } }
                        }
                    }
                }
                HStack {
                    TextField("~/workspace", text: $newProjectRoot)
                    Button("Add") {
                        let trimmed = newProjectRoot.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty else { return }
                        mutateConfig { $0.ownership.projectRoots.append(trimmed) }
                        newProjectRoot = ""
                    }
                }
            }
        }
    }

    private var alertsTab: some View {
        Form {
            Stepper(
                "Foreground Interval: \(viewModel.config.scan.foregroundIntervalSec)s",
                value: Binding(
                    get: { viewModel.config.scan.foregroundIntervalSec },
                    set: { val in mutateConfig { $0.scan.foregroundIntervalSec = val } }
                ),
                in: 1...60
            )
            Stepper(
                "Background Interval: \(viewModel.config.scan.backgroundIntervalSec)s",
                value: Binding(
                    get: { viewModel.config.scan.backgroundIntervalSec },
                    set: { val in mutateConfig { $0.scan.backgroundIntervalSec = val } }
                ),
                in: 2...300
            )
            Stepper(
                "Memory Warn: \(viewModel.config.alerts.memoryWarnMB) MB",
                value: Binding(
                    get: { viewModel.config.alerts.memoryWarnMB },
                    set: { val in mutateConfig { $0.alerts.memoryWarnMB = val } }
                ),
                in: 256...32768,
                step: 256
            )
            Toggle("Desktop Notifications", isOn: Binding(
                get: { viewModel.config.alerts.desktopNotifications },
                set: { val in mutateConfig { $0.alerts.desktopNotifications = val } }
            ))
        }
    }

    private var caddyTab: some View {
        Form {
            Toggle("Enable Read-Only Caddy Admin Discovery", isOn: Binding(
                get: { viewModel.config.caddy.enabled },
                set: { val in mutateConfig { $0.caddy.enabled = val } }
            ))
            TextField("Admin URL", text: Binding(
                get: { viewModel.config.caddy.adminURL },
                set: { val in mutateConfig { $0.caddy.adminURL = val } }
            ))
        }
    }

    private func updateUI<T>(_ mutate: @escaping (inout UIConfig, T) -> Void) -> (T) -> Void {
        { value in
            mutateConfig { mutate(&$0.ui, value) }
        }
    }

    private func mutateConfig(_ transform: (inout LoftConfig) -> Void) {
        var next = viewModel.config
        transform(&next)
        viewModel.updateConfig(next)
    }
}
