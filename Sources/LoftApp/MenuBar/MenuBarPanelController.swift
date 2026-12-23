import AppKit
import LoftCore
import SwiftUI

@MainActor
final class MenuBarPanelController: NSObject {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let content: () -> MenuBarPanelView?
    private let onVisibilityChanged: (Bool) -> Void
    private var panel: MenuPanel?
    private var globalClickMonitor: Any?
    private var localMonitor: Any?

    init(
        onVisibilityChanged: @escaping (Bool) -> Void,
        content: @escaping () -> MenuBarPanelView?
    ) {
        self.onVisibilityChanged = onVisibilityChanged
        self.content = content
        super.init()
        guard let button = item.button else { return }
        button.image = LoftStatusIcon.image(alertState: .normal, isDarkMenuBar: false)
        button.imagePosition = .imageLeading
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        button.toolTip = "Loft"
        button.setAccessibilityLabel("Loft")
        button.target = self
        button.action = #selector(toggle)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    var isVisible: Bool {
        panel?.isVisible == true
    }

    func updateStatus(title: String, critical: Bool, warning: Bool) {
        guard let button = item.button else { return }
        if button.title != title {
            button.title = title
        }
        let state: LoftStatusAlertState = critical ? .critical : (warning ? .warning : .normal)
        let isDark = button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        button.image = LoftStatusIcon.image(alertState: state, isDarkMenuBar: isDark)
        button.toolTip = critical ? "Loft · Critical Alert" : (warning ? "Loft · Warning" : "Loft")
    }

    @objc private func toggle() {
        if panel?.isVisible == true {
            dismiss()
        } else {
            show()
        }
    }

    func show() {
        guard let button = item.button, let window = button.window, let view = content() else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let bounds = (window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? window.frame)
            .insetBy(dx: 8, dy: 8)
        let width = MenuBarPanelView.width
        let top = min(bounds.maxY, anchor.minY - 6)
        let host = NSHostingController(rootView: view)
        let popup = panel ?? MenuPanel()
        panel = popup
        host.sizingOptions = []
        popup.contentViewController = host
        let maxHeight = min(720, max(320, top - bounds.minY))
        let fitting = host.sizeThatFits(in: NSSize(width: width, height: maxHeight))
        let height = min(max(ceil(fitting.height), 420), maxHeight)
        let left = min(max(bounds.minX, anchor.midX - width / 2), bounds.maxX - width)
        popup.setFrame(NSRect(x: round(left), y: round(top - height), width: width, height: height), display: true)
        popup.makeKeyAndOrderFront(nil)
        onVisibilityChanged(true)
        installMonitors()
    }

    func dismiss() {
        guard panel?.contentViewController != nil else { return }
        removeMonitors()
        panel?.orderOut(nil)
        panel?.contentViewController = nil
        onVisibilityChanged(false)
    }

    private func installMonitors() {
        removeMonitors()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.dismiss()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union(.keyDown)) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53,
                   let panel = self.panel,
                   panel.isKeyWindow,
                   event.window === panel {
                    self.dismiss()
                    return nil
                }
            } else if event.window !== self.panel && event.window !== self.item.button?.window {
                self.dismiss()
            }
            return event
        }
    }

    private func removeMonitors() {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalClickMonitor = nil
        localMonitor = nil
    }
}

private final class MenuPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .statusBar
        collectionBehavior = [.transient, .moveToActiveSpace, .ignoresCycle, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        animationBehavior = .none
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private enum LoftStatusAlertState: Int {
    case normal = 0
    case warning = 1
    case critical = 2
}

@MainActor
private enum LoftStatusIcon {
    private static let templateImage = renderTemplate()
    private static var alertCache: [Int: NSImage] = [:]

    static func image(alertState: LoftStatusAlertState, isDarkMenuBar: Bool) -> NSImage {
        guard alertState != .normal else { return templateImage }
        let key = alertState.rawValue * 2 + (isDarkMenuBar ? 1 : 0)
        if let cached = alertCache[key] { return cached }
        let built = renderAlert(critical: alertState == .critical, isDarkMenuBar: isDarkMenuBar)
        alertCache[key] = built
        return built
    }

    private static func renderTemplate() -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            drawLayers(strokeColor: .black, fillAlpha: 0.22)
            return true
        }
        img.isTemplate = true
        return img
    }

    private static func renderAlert(critical: Bool, isDarkMenuBar: Bool) -> NSImage {
        let fg: NSColor = isDarkMenuBar ? .white : .black
        let dot: NSColor = critical
            ? NSColor(srgbRed: 0.96, green: 0.31, blue: 0.42, alpha: 1)
            : NSColor(srgbRed: 0.98, green: 0.68, blue: 0.22, alpha: 1)
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            drawLayers(strokeColor: fg, fillAlpha: 0.20)
            let halo = NSBezierPath(ovalIn: NSRect(x: 11.2, y: 1.2, width: 6.2, height: 6.2))
            NSColor.clear.setFill()
            halo.fill()
            let badge = NSBezierPath(ovalIn: NSRect(x: 12.0, y: 2.0, width: 4.6, height: 4.6))
            dot.setFill()
            badge.fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    private static func drawLayers(strokeColor: NSColor, fillAlpha: CGFloat) {
        let centersY: [CGFloat] = [5.4, 9.0, 12.6]
        for (index, cy) in centersY.enumerated() {
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 8.2, y: cy + 2.7))
            path.line(to: NSPoint(x: 9.8, y: cy + 2.7))
            path.line(to: NSPoint(x: 15.0, y: cy + 0.3))
            path.line(to: NSPoint(x: 15.0, y: cy - 0.3))
            path.line(to: NSPoint(x: 9.8, y: cy - 2.7))
            path.line(to: NSPoint(x: 8.2, y: cy - 2.7))
            path.line(to: NSPoint(x: 3.0, y: cy - 0.3))
            path.line(to: NSPoint(x: 3.0, y: cy + 0.3))
            path.close()
            if index == 2 {
                strokeColor.withAlphaComponent(fillAlpha).setFill()
                path.fill()
            }
            strokeColor.setStroke()
            path.lineWidth = 1.35
            path.lineJoinStyle = .round
            path.stroke()
        }
    }
}
