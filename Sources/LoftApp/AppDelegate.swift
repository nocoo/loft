import AppKit
import Combine
import LoftCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    private let paths: ConfigPaths
    private let context: CLIRuntimeContext
    private let viewModel: LoftViewModel
    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var windowController: NSWindowController?
    private var socketServer: ControlSocketServer?
    private var pollingTask: Task<Void, Never>?
    private let windowRouter = MainWindowRouter()
    private var saveWindowController: NSWindowController?
    private var saveWindowGroupKey: String?
    private var saveWindowHasEdits = false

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
        NotificationService.shared.requestPermissionIfNeeded()
        viewModel.onAlertTriggered = { alert in
            NotificationService.shared.deliver(alert: alert)
        }
        setupStatusItem()
        setupPopover()
        startControlSocket()
        startAutoStartServices()
        startPollingLoop()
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
        socketServer?.stop()
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "Loft")
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(togglePopover)
        }
        self.statusItem = item
        updateStatusBarTitle()
        observeStatusBarUpdates()
    }

    private func observeStatusBarUpdates() {
        withObservationTracking {
            _ = viewModel.menuBarTitle
            _ = viewModel.hasCriticalAlert
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateStatusBarTitle()
                self.observeStatusBarUpdates()
            }
        }
    }

    private func setupPopover() {
        popover.contentSize = NSSize(width: 420, height: 640)
        popover.animates = true
        popover.behavior = .transient
        popover.delegate = self
        let root = PopoverView(
            viewModel: viewModel,
            onOpenMainWindow: { [weak self] tab in self?.openMainWindow(tab: tab) },
            onOpenAddService: { [weak self] in
                self?.windowRouter.selectedTab = .services
                self?.windowRouter.showAddServiceSheet = true
                self?.openMainWindow(tab: .services)
            },
            onOpenServiceLogs: { [weak self] svc in
                self?.windowRouter.selectedServiceID = svc.id
                self?.openMainWindow(tab: .services)
            },
            onSaveGroup: { [weak self] group in self?.openSaveServiceWindow(for: group) }
        )
        popover.contentViewController = NSHostingController(rootView: root)
    }

    @objc private func togglePopover() {
        guard let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func popoverWillShow(_ notification: Notification) {
        viewModel.isPopoverVisible = true
        Task { await viewModel.refreshNow(forceLaunchd: true) }
    }

    func popoverDidClose(_ notification: Notification) {
        viewModel.isPopoverVisible = false
    }

    func openMainWindow(tab: MainWindowTab) {
        windowRouter.selectedTab = tab
        if popover.isShown { popover.performClose(nil) }
        if let wc = windowController {
            wc.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let host = NSHostingController(
            rootView: MainWindowView(viewModel: viewModel, router: windowRouter) { [weak self] group in
                self?.openSaveServiceWindow(for: group)
            }
        )
        let window = NSWindow(contentViewController: host)
        window.title = "Loft"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 980, height: 640))
        window.minSize = NSSize(width: 840, height: 540)
        window.delegate = self
        let wc = NSWindowController(window: window)
        self.windowController = wc
        viewModel.isMainWindowVisible = true
        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openSaveServiceWindow(for group: ServiceGroup) {
        if popover.isShown { popover.performClose(nil) }
        if let existingWC = saveWindowController, let existingWindow = existingWC.window, existingWindow.isVisible {
            if saveWindowGroupKey == group.projectKey {
                existingWC.showWindow(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            if saveWindowHasEdits && !confirmDiscardSaveDraft(existingTitle: existingWindow.title) {
                existingWC.showWindow(nil)
                NSApp.activate(ignoringOtherApps: true)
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
                self.saveWindowController = nil
                self.saveWindowGroupKey = nil
                self.saveWindowHasEdits = false
            }
        )
        window.contentViewController = NSHostingController(rootView: root)
        let wc = NSWindowController(window: window)
        self.saveWindowController = wc
        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func confirmDiscardSaveDraft(existingTitle: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Replace unsaved service draft?"
        alert.informativeText = "\(existingTitle) has unsaved edits that will be lost."
        alert.addButton(withTitle: "Discard & Switch")
        alert.addButton(withTitle: "Keep Editing")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        if closing === saveWindowController?.window {
            saveWindowController?.contentViewController = nil
            saveWindowController = nil
            saveWindowGroupKey = nil
            saveWindowHasEdits = false
            return
        }
        guard closing === windowController?.window else { return }
        viewModel.isMainWindowVisible = false
        windowController?.contentViewController = nil
        windowController = nil
    }

    private func startControlSocket() {
        let server = ControlSocketServer(paths: paths) { [weak self] request in
            guard let self else {
                return ControlResponse(requestId: request.requestId, ok: false, status: .failed)
            }
            return await self.handleSocketRPC(request)
        }
        self.socketServer = server
        Task { try? await server.start() }
    }

    private func handleSocketRPC(_ request: ControlRequest) async -> ControlResponse {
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

    private func startAutoStartServices() {
        Task {
            for svc in viewModel.services where svc.mode == .loft && svc.autoStartWithLoft {
                await viewModel.startService(id: svc.id)
            }
        }
    }

    private func startPollingLoop() {
        pollingTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.viewModel.refreshNow()
                self.updateStatusBarTitle()
                let delaySec = max(1, self.viewModel.activePollingIntervalSec)
                try? await Task.sleep(nanoseconds: UInt64(delaySec) * 1_000_000_000)
            }
        }
    }

    private func updateStatusBarTitle() {
        guard let button = statusItem?.button else { return }
        button.title = viewModel.menuBarTitle
        if viewModel.hasCriticalAlert {
            button.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Alert")
        } else {
            button.image = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "Loft")
            button.image?.isTemplate = true
        }
    }
}
