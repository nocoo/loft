import AppKit
import CoreGraphics
import Foundation
import LoftCore

@MainActor
final class LogoImageCache {
    static let shared = LogoImageCache()

    private let maxEntries = 24
    private let pixelSide = 64
    private var entries: [String: NSImage] = [:]
    private var lruKeys: [String] = []

    func clear() {
        entries.removeAll(keepingCapacity: false)
        lruKeys.removeAll(keepingCapacity: false)
    }

    func image(for descriptor: LogoDescriptor) -> NSImage {
        let key = cacheKey(for: descriptor)
        if let hit = entries[key] {
            promote(key: key)
            return hit
        }
        let img = loadImage(for: descriptor)
        store(img, forKey: key)
        return img
    }

    private func cacheKey(for descriptor: LogoDescriptor) -> String {
        switch descriptor {
        case let .customFile(path, mtime): return "custom:\(path):\(Int64(mtime * 1000))"
        case let .projectAsset(path, mtime): return "asset:\(path):\(Int64(mtime * 1000))"
        case let .appBundle(path): return "app:\(path)"
        case let .runtimeBadge(kind): return "badge:\(kind.rawValue)"
        }
    }

    private func loadImage(for descriptor: LogoDescriptor) -> NSImage {
        switch descriptor {
        case let .customFile(path, _), let .projectAsset(path, _):
            if let img = NSImage(contentsOfFile: path) {
                return downsampled(img)
            }
        case let .appBundle(path):
            let img = NSWorkspace.shared.icon(forFile: path)
            return downsampled(img)
        case let .runtimeBadge(kind):
            return symbolImage(for: kind)
        }
        return symbolImage(for: .generic)
    }

    private func symbolImage(for kind: RuntimeKind) -> NSImage {
        let name: String
        switch kind {
        case .bun, .node: name = "shippingbox.fill"
        case .vite, .nextjs: name = "bolt.fill"
        case .cloudflare: name = "cloud.fill"
        case .python: name = "terminal.fill"
        case .go, .rust: name = "gearshape.2.fill"
        case .caddy: name = "network"
        case .generic: name = "circle.hexagongrid.fill"
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: kind.rawValue)
            ?? NSImage(size: NSSize(width: 24, height: 24))
    }

    private func downsampled(_ source: NSImage) -> NSImage {
        var proposed = NSRect(x: 0, y: 0, width: pixelSide, height: pixelSide)
        guard let cgSource = source.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else {
            return source
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelSide,
            height: pixelSide,
            bitsPerComponent: 8,
            bytesPerRow: pixelSide * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return source
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgSource, in: CGRect(x: 0, y: 0, width: pixelSide, height: pixelSide))
        guard let scaled = ctx.makeImage() else { return source }
        return NSImage(cgImage: scaled, size: NSSize(width: 32, height: 32))
    }

    private func promote(key: String) {
        lruKeys.removeAll { $0 == key }
        lruKeys.append(key)
    }

    private func store(_ image: NSImage, forKey key: String) {
        entries[key] = image
        promote(key: key)
        while lruKeys.count > maxEntries {
            let evicted = lruKeys.removeFirst()
            entries.removeValue(forKey: evicted)
        }
    }
}
