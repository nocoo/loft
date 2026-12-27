import AppKit
import Darwin
import LoftCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let paths: ConfigPaths
    private let context: CLIRuntimeContext
    private let viewModel: LoftViewModel
    private let router = WorkspaceRouter()
    private var menuBarController: MenuBarPanelController?
    private var mainWindowController: MainWindowController?
    private var saveWindowController: NSWindowController?
    private var saveWindowGroupKey: String?
    private var saveWindowHasEdits = false
    private var socketServer: ControlSocketServer?
    private var pollingTask: Task<Void, Never>?
    private var appVisibilityObservers: [NSObjectProtocol] = []
    private var lastPressureReliefUptime: TimeInterval = 0

    override init() {
        let resolvedPaths = (try? ConfigPaths.resolve())
            ?? (try? ConfigPaths.resolve(cliConfigDir: "/tmp/loft-fallback"))
            ?? { fatalError("Unable to resolve fallback ConfigPaths") }()
        self.paths = resolvedPaths
        let reaper = AppChildReaper { svc, status in
            let alert = AlertItem(
                type: .serviceExited,
                severity: .warning,
                status: .active,
                targetKey: "crash:\(svc.id):\(status)",
                title: "\(svc.name) exited unexpectedly",
                message: "Service '\(svc.id)' exited with status \(status)."
            )
            Task { @MainActor in
                NotificationService.shared.deliver(alert: alert)
            }
        }
        self.context = CLIRuntimeContext.live(
            paths: resolvedPaths,
            processOwner: "app",
            childWatcher: reaper
        )
        self.viewModel = LoftViewModel(context: self.context)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let icon = BrandLogoImage.shared {
            NSApplication.shared.applicationIconImage = icon
        }
        NotificationService.shared.requestPermissionIfNeeded()
        viewModel.onAlertTriggered = { alert in
            NotificationService.shared.deliver(alert: alert)
        }
        setupMenuBar()
        observeAppVisibility()
        startControlSocket()
        startAutoStartServices()
        startPollingLoop()
        scheduleDailyWorkspaceDiscovery()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let runningModeA = viewModel.services.filter { svc in
            guard svc.mode == .loft,
                  let state = (try? context.runner.readPidState(serviceId: svc.id))?.state else { return false }
            return state == .running || state == .stopping
        }
        guard !runningModeA.isEmpty else { return .terminateNow }

        switch viewModel.config.termination.onQuitManagedPolicy {
        case .detach:
            return .terminateNow
        case .ask:
            let alert = NSAlert()
            alert.messageText = "Stop Loft-managed services before quitting?"
            alert.informativeText = "\(runningModeA.count) Mode A service(s) are currently running."
            alert.addButton(withTitle: "Stop & Quit")
            alert.addButton(withTitle: "Keep Running & Quit")
            alert.addButton(withTitle: "Cancel")
            let response = alert.runModal()
            if response == .alertThirdButtonReturn { return .terminateCancel }
            if response == .alertSecondButtonReturn { return .terminateNow }
        case .stop:
            break
        }

        Task { @MainActor in
            for svc in runningModeA {
                _ = await CLIApplication.execute(arguments: ["stop", "id:\(svc.id)"]) { _ in self.context }
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        pollingTask?.cancel()
        pollingTask = nil
        for observer in appVisibilityObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        appVisibilityObservers.removeAll()
        menuBarController?.dismiss()
        socketServer?.stop()
    }

    private func observeAppVisibility() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSApplication.didHideNotification,
            NSApplication.didUnhideNotification
        ]
        appVisibilityObservers = names.map { name in
            center.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.syncPollingVisibility()
                }
            }
        }
    }

    private func syncPollingVisibility(forceLaunchdOnForeground: Bool = false) {
        let wasForeground = viewModel.isPopoverVisible || viewModel.isMainWindowVisible
        let appHidden = NSApp.isHidden
        viewModel.isPopoverVisible = !appHidden && (menuBarController?.isVisible == true)
        viewModel.isMainWindowVisible = !appHidden && (mainWindowController?.isEffectivelyVisible == true)
        let isForeground = viewModel.isPopoverVisible || viewModel.isMainWindowVisible
        if pollingTask != nil && wasForeground != isForeground {
            startPollingLoop(forceInitialLaunchd: isForeground && forceLaunchdOnForeground)
        } else if isForeground && forceLaunchdOnForeground {
            Task { await viewModel.refreshNow(forceLaunchd: true) }
        }
    }

    private func setupMenuBar() {
        menuBarController = MenuBarPanelController(
            onVisibilityChanged: { [weak self] visible in
                guard let self else { return }
                self.syncPollingVisibility(forceLaunchdOnForeground: visible)
                if !visible {
                    self.releaseIdleResourcesIfNeeded()
                }
            },
            content: { [weak self] in
                guard let self else { return nil }
                return MenuBarPanelView(viewModel: self.viewModel) { [weak self] action in
                    self?.handleMenuAction(action)
                }
            }
        )
        syncStatusBarAppearance()
        observeStatusBarUpdates()
    }

    private func handleMenuAction(_ action: MenuPanelAction) {
        menuBarController?.dismiss()
        switch action {
        case let .openWorkspace(tab):
            openMainWindow(tab: tab)
        case .openAddService:
            router.selectedTab = .services
            router.showAddServiceSheet = true
            openMainWindow(tab: .services)
        case let .openServiceLogs(svc):
            router.selectedServiceID = svc.id
            openMainWindow(tab: .services)
        case let .editService(svc):
            router.selectedServiceID = svc.id
            router.editingServiceID = svc.id
            openMainWindow(tab: .services)
        case let .inspectGroup(group):
            router.inspectedGroup = group
            openMainWindow(tab: .ports)
        case let .saveGroup(group):
            openSaveServiceWindow(for: group)
        case .quit:
            NSApp.terminate(nil)
        }
    }

    private func observeStatusBarUpdates() {
        withObservationTracking {
            _ = viewModel.menuBarTitle
            _ = viewModel.hasCriticalAlert
            _ = viewModel.hasWarningAlert
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncStatusBarAppearance()
                self.observeStatusBarUpdates()
            }
        }
    }

    private func syncStatusBarAppearance() {
        menuBarController?.updateStatus(
            title: viewModel.menuBarTitle,
            critical: viewModel.hasCriticalAlert,
            warning: viewModel.hasWarningAlert
        )
    }

    func openMainWindow(tab: WorkspaceTab) {
        router.selectedTab = tab
        menuBarController?.dismiss()
        if let mainWindowController {
            mainWindowController.show()
            return
        }
        let root = MainWindowRootView(viewModel: viewModel, router: router) { [weak self] group in
            self?.openSaveServiceWindow(for: group)
        }
        let controller = MainWindowController(
            content: root,
            onBecomeKey: { [weak self] in
                guard let self else { return }
                Task { await self.viewModel.refreshNow(forceLaunchd: true) }
            },
            onVisibilityChanged: { [weak self] in
                self?.syncPollingVisibility()
            },
            onClose: { [weak self] in
                guard let self else { return }
                self.mainWindowController = nil
                self.syncPollingVisibility()
                self.restoreAccessoryModeIfNoWindows()
                self.releaseIdleResourcesIfNeeded()
            }
        )
        mainWindowController = controller
        controller.show()
    }

    func openSaveServiceWindow(for group: ServiceGroup) {
        menuBarController?.dismiss()
        if let existingWC = saveWindowController, let existingWindow = existingWC.window, existingWindow.isVisible {
            if saveWindowGroupKey == group.projectKey {
                MainWindowController.activateForeground(window: existingWindow)
                return
            }
            if saveWindowHasEdits && !confirmDiscardSaveDraft(existingTitle: existingWindow.title) {
                MainWindowController.activateForeground(window: existingWindow)
                return
            }
            existingWC.close()
        }
        saveWindowGroupKey = group.projectKey
        saveWindowHasEdits = false
        let window = NSWindow()
        window.title = "Save Service — \(group.title)"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        let root = SaveServiceSheetView(
            group: group,
            viewModel: viewModel,
            onDirtyChange: { [weak self, weak window] dirty in
                guard let self, self.saveWindowController?.window === window else { return }
                self.saveWindowHasEdits = dirty
            },
            onClose: { [weak self, weak window] in
                guard let self, let window, self.saveWindowController?.window === window else { return }
                self.saveWindowController?.close()
            }
        )
        window.contentViewController = NSHostingController(rootView: root)
        window.center()
        let wc = NSWindowController(window: window)
        saveWindowController = wc
        MainWindowController.activateForeground(window: window)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === saveWindowController?.window else { return }
        saveWindowController?.contentViewController = nil
        saveWindowController = nil
        saveWindowGroupKey = nil
        saveWindowHasEdits = false
        restoreAccessoryModeIfNoWindows()
        releaseIdleResourcesIfNeeded()
    }

    private func restoreAccessoryModeIfNoWindows() {
        guard mainWindowController == nil, saveWindowController == nil else { return }
        NSApp.mainMenu = nil
        NSApp.setActivationPolicy(.accessory)
    }

    private func releaseIdleResourcesIfNeeded() {
        guard mainWindowController == nil,
              saveWindowController == nil,
              menuBarController?.isVisible != true else { return }
        LogoImageCache.shared.clear()
        viewModel.releaseIdleCaches()
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastPressureReliefUptime >= 60 else { return }
        lastPressureReliefUptime = now
        DispatchQueue.global(qos: .utility).async {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func confirmDiscardSaveDraft(existingTitle: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Replace unsaved service draft?"
        alert.informativeText = "\(existingTitle) has unsaved edits that will be lost."
        alert.addButton(withTitle: "Discard & Switch")
        alert.addButton(withTitle: "Keep Editing")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

private extension AppDelegate {
    func startControlSocket() {
        let server = ControlSocketServer(paths: paths) { [weak self] request in
            guard let self else {
                return ControlResponse(requestId: request.requestId, ok: false, status: .failed)
            }
            return await self.handleSocketRPC(request)
        }
        socketServer = server
        Task { try? await server.start() }
    }

    func handleSocketRPC(_ request: ControlRequest) async -> ControlResponse {
        if request.method == "config.reload" {
            await MainActor.run { viewModel.reloadConfiguration() }
            return ControlResponse(requestId: request.requestId, ok: true, status: .completed)
        }
        if request.method == "history.snapshot" {
            let history = await context.scanCoordinator.currentHistorySnapshot()
            guard let data = try? CLIJSON.makeEncoder(pretty: false).encode(history),
                  let json = String(data: data, encoding: .utf8) else {
                return ControlResponse(
                    requestId: request.requestId,
                    ok: false,
                    status: .failed,
                    errorCode: LoftErrorCode.runtimeError.rawValue,
                    errorMessage: "Failed to encode daemon history snapshot."
                )
            }
            return ControlResponse(requestId: request.requestId, ok: true, status: .completed, payload: json)
        }
        if request.method == "status" {
            Task { @MainActor in await viewModel.refreshNow() }
            return ControlResponse(requestId: request.requestId, ok: true, status: .completed, payload: "ok")
        }
        return ControlResponse(
            requestId: request.requestId,
            ok: false,
            status: .failed,
            errorCode: LoftErrorCode.invalidArgs.rawValue,
            errorMessage: "Unsupported RPC method '\(request.method)'."
        )
    }

    func startAutoStartServices() {
        Task {
            for svc in viewModel.services where svc.mode == .loft && svc.autoStartWithLoft {
                await viewModel.startService(id: svc.id)
            }
        }
    }

    func scheduleDailyWorkspaceDiscovery() {
        Task { [weak self] in
            // Wait briefly for the initial telemetry + Caddy route scan so discovery can match Caddy domains.
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self else { return }
            _ = await self.viewModel.runWorkspaceDiscovery(isAutomatic: true)
        }
    }

    func startPollingLoop(forceInitialLaunchd: Bool = false) {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            var firstPass = true
            var idleTickCount = 0
            while let self, !Task.isCancelled {
                let forceLaunchd = firstPass && forceInitialLaunchd
                firstPass = false
                await self.viewModel.refreshNow(forceLaunchd: forceLaunchd)
                guard !Task.isCancelled else { break }
                self.syncStatusBarAppearance()
                if !self.viewModel.isPopoverVisible && !self.viewModel.isMainWindowVisible {
                    idleTickCount += 1
                    if idleTickCount >= 12 {
                        idleTickCount = 0
                        self.viewModel.releaseIdleCaches()
                    }
                } else {
                    idleTickCount = 0
                }
                let delaySec = max(1, self.viewModel.activePollingIntervalSec)
                try? await Task.sleep(nanoseconds: UInt64(delaySec) * 1_000_000_000)
            }
        }
    }
}
