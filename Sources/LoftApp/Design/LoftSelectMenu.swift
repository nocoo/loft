import AppKit
import SwiftUI

struct LoftSelectMenu<Value: Hashable>: View {
    let title: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var width: CGFloat?
    var compact = false
    var height: CGFloat?
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    @State private var isOpen = false
    @State private var anchorView: NSView?

    private var currentTitle: String {
        options.first { $0.value == selection }?.title ?? String(describing: selection)
    }

    var body: some View {
        let resolvedHeight = height ?? (compact ? LoftPalette.compactControlHeight : LoftPalette.controlHeight)
        let radius: CGFloat = compact ? 10 : 12
        Button(action: presentNativeMenu) {
            HStack(spacing: compact ? 6 : 8) {
                Text(currentTitle)
                    .font(.system(size: compact ? 12.5 : 13.5, weight: .medium))
                    .foregroundStyle(enabled ? Color.primary : LoftPalette.detail.opacity(0.62))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: compact ? 10 : 10.5, weight: .semibold))
                    .foregroundStyle(isOpen ? LoftPalette.accent : LoftPalette.detail)
            }
            .padding(.horizontal, compact ? 11 : 14)
            .frame(maxWidth: width ?? .infinity, minHeight: resolvedHeight)
            .background(
                LoftPalette.surface.opacity(enabled ? (hovered || isOpen ? 1.0 : 0.9) : 0.55),
                in: .rect(cornerRadius: radius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        isOpen ? LoftPalette.accent.opacity(0.72) : LoftPalette.edge,
                        lineWidth: isOpen ? 1.5 : 0.8
                    )
            }
            .shadow(color: .black.opacity(0.04), radius: 3, y: 1)
            .contentShape(.rect(cornerRadius: radius, style: .continuous))
            .background(SelectMenuAnchor { view in
                if anchorView !== view { anchorView = view }
            })
        }
        .buttonStyle(.plain)
        .frame(width: width, alignment: .trailing)
        .help(currentTitle)
        .accessibilityLabel(title)
        .accessibilityValue(currentTitle)
        .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: hovered)
        .animation(reduceMotion ? nil : .smooth(duration: 0.14), value: isOpen)
        .onHover { hovered = $0 }
    }

    private func presentNativeMenu() {
        guard enabled, let anchor = anchorView, !options.isEmpty else { return }
        let menu = NSMenu(title: title)
        let font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
        let maxTextWidth = options
            .map { ceil(($0.title as NSString).size(withAttributes: [.font: font]).width) }
            .max() ?? 0
        let menuWidth = min(360, max(anchor.bounds.width, maxTextWidth + 52))
        menu.minimumWidth = menuWidth
        for option in options {
            let value = option.value
            let item = NSMenuItem()
            let row = SelectMenuRowView(
                title: option.title,
                isSelected: option.value == selection,
                width: menuWidth
            ) {
                selection = value
            }
            item.view = row
            menu.addItem(item)
        }
        let originX = menuWidth > anchor.bounds.width ? (anchor.bounds.width - menuWidth) : 0
        isOpen = true
        _ = menu.popUp(positioning: nil, at: NSPoint(x: originX, y: -4), in: anchor)
        isOpen = false
    }
}

private struct SelectMenuAnchor: NSViewRepresentable {
    let onResolve: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onResolve(view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { onResolve(nsView) }
    }
}

@MainActor
private final class SelectMenuRowView: NSView {
    private static let rowHeight: CGFloat = 34

    private let title: String
    private let isSelected: Bool
    private let onSelect: () -> Void
    private var isHovered = false {
        didSet {
            if oldValue != isHovered { needsDisplay = true }
        }
    }

    init(title: String, isSelected: Bool, width: CGFloat, onSelect: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.onSelect = onSelect
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.rowHeight))
        setAccessibilityElement(true)
        setAccessibilityRole(.menuItem)
        setAccessibilityLabel(title)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var allowsVibrancy: Bool { true }
    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseUp(with event: NSEvent) {
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        enclosingMenuItem?.menu?.cancelTracking()
        onSelect()
    }

    override func draw(_ dirtyRect: NSRect) {
        let pillRect = bounds.insetBy(dx: 6, dy: 2)
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 8, yRadius: 8)
        if isHovered {
            LoftPalette.actionNSColor.setFill()
            pillPath.fill()
        } else if isSelected {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            pillPath.fill()
        }

        let fgColor: NSColor = isHovered ? .white : .labelColor
        let font = NSFont.systemFont(ofSize: 13.5, weight: isSelected ? .semibold : .medium)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: fgColor,
            .paragraphStyle: style
        ]
        let textSize = (title as NSString).size(withAttributes: attrs)
        let trailingReserve: CGFloat = isSelected ? 34 : 16
        let textRect = NSRect(
            x: 16,
            y: round((bounds.height - textSize.height) * 0.5),
            width: max(20, bounds.width - 16 - trailingReserve),
            height: ceil(textSize.height)
        )
        (title as NSString).draw(in: textRect, withAttributes: attrs)

        if isSelected,
           let symbol = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
                .applying(.init(paletteColors: [isHovered ? .white : LoftPalette.accentNSColor]))
            if let tinted = symbol.withSymbolConfiguration(cfg) {
                let iconSize = tinted.size
                let iconRect = NSRect(
                    x: bounds.maxX - 16 - iconSize.width,
                    y: round((bounds.height - iconSize.height) * 0.5),
                    width: iconSize.width,
                    height: iconSize.height
                )
                tinted.draw(in: iconRect)
            }
        }
    }
}
