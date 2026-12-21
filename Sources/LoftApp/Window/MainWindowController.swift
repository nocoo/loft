import AppKit
import SwiftUI

@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let onBecomeKey: () -> Void
    private let onVisibilityChanged: () -> Void
    private let onClose: () -> Void

    var isEffectivelyVisible: Bool {
        window.isVisible && !window.isMiniaturized
    }

    init(
        content: MainWindowRootView,
        onBecomeKey: @escaping () -> Void = {},
        onVisibilityChanged: @escaping () -> Void = {},
        onClose: @escaping () -> Void
    ) {
        self.onBecomeKey = onBecomeKey
        self.onVisibilityChanged = onVisibilityChanged
        self.onClose = onClose
        let host = NSHostingController(rootView: content)
        host.sizingOptions = []
        window = NSWindow(contentViewController: host)
        window.title = "Loft"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 1_004, height: 640)
        window.setContentSize(NSSize(width: 1_160, height: 780))
        window.center()
        window.setFrameAutosaveName("Loft Workspace")
        super.init()
        window.delegate = self
    }

    func show() {
        Self.activateForeground(window: window)
        onVisibilityChanged()
    }

    static func activateForeground(window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        if NSApp.mainMenu == nil { NSApp.mainMenu = workspaceMenu() }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.orderFrontRegardless()
        window.makeKeyAndOrderFront(nil)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        NSApp.activate(ignoringOtherApps: true)
        // Re-assert activation on the next runloop tick so WindowServer finishes
        // transitioning from `.accessory` + non-activating MenuPanel to `.regular`.
        DispatchQueue.main.async { [weak window] in
            guard let window, window.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        onBecomeKey()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        onVisibilityChanged()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        onVisibilityChanged()
    }

    func windowWillClose(_ notification: Notification) {
        window.contentViewController = nil
        onClose()
    }

    static func workspaceMenu() -> NSMenu {
        let bar = NSMenu()
        let app = NSMenu(title: "Loft")
        app.addItem(withTitle: "Hide Loft", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Loft", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        for submenu in [app, file, edit] {
            let item = NSMenuItem()
            item.submenu = submenu
            bar.addItem(item)
        }
        return bar
    }
}
