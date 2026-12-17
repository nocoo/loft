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
    private var activeTab: MainWindowTab = .allPorts
    private var selectedServiceID: String?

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
    }

    private func setupPopover() {
        popover.contentSize = NSSize(width: 420, height: 640)
        popover.animates = true
        popover.behavior = .transient
        popover.delegate = self
        let root = PopoverView(
            viewModel: viewModel,
            onOpenMainWindow: { [weak self] tab in self?.openMainWindow(tab: tab) },
            onOpenServiceLogs: { [weak self] svc in
                self?.selectedServiceID = svc.id
                self?.openMainWindow(tab: .services)
            }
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
        activeTab = tab
        if popover.isShown { popover.performClose(nil) }
        if let wc = windowController {
            wc.showWindow(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let bindingTab = Binding(get: { self.activeTab }, set: { self.activeTab = $0 })
        let bindingSvc = Binding(get: { self.selectedServiceID }, set: { self.selectedServiceID = $0 })
        let host = NSHostingController(
            rootView: MainWindowView(viewModel: viewModel, selectedTab: bindingTab, selectedServiceID: bindingSvc)
        )
        let window = NSWindow(contentViewController: host)
        window.title = "Loft — Ports & Services"
        window.setContentSize(NSSize(width: 820, height: 560))
        window.delegate = self
        let wc = NSWindowController(window: window)
        self.windowController = wc
        viewModel.isMainWindowVisible = true
        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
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
