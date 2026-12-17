import Foundation

public enum LogoEnricher {
    private static let candidatePaths = [
        "logo.png", "logo.icns", "logo.jpg", "logo.webp",
        "assets/logo.png", "assets/logo.icns", "assets/logo.jpg", "assets/logo.webp",
        "assets/brand/icon.png", "assets/brand/icon-rounded.png", "assets/brand/app-icon-macos.png",
        "assets/icon.png", "assets/icon.icns",
        "public/logo.png", "public/logo.ico", "public/favicon.png", "public/favicon.ico",
        "app/icon.png", "app/icon.icns"
    ]

    public static func resolve(
        customLogoPath: String?,
        projectRoot: String?,
        appBundlePath: String?,
        commandLine: String
    ) -> LogoDescriptor {
        let fm = FileManager.default
        if let customLogoPath, !customLogoPath.isEmpty,
           let mtime = modificationEpoch(atPath: customLogoPath, fileManager: fm) {
            return .customFile(path: customLogoPath, mtimeEpochSec: mtime)
        }

        if let projectRoot {
            let rootURL = URL(fileURLWithPath: projectRoot, isDirectory: true)
            for rel in candidatePaths {
                let candidate = rootURL.appendingPathComponent(rel).path
                if let mtime = modificationEpoch(atPath: candidate, fileManager: fm) {
                    return .projectAsset(path: candidate, mtimeEpochSec: mtime)
                }
            }
        }

        if let appBundlePath {
            return .appBundle(path: appBundlePath)
        }

        return .runtimeBadge(detectRuntime(from: commandLine))
    }

    public static func detectRuntime(from commandLine: String) -> RuntimeKind {
        let lower = commandLine.lowercased()
        let rules: [(String, RuntimeKind)] = [
            ("caddy", .caddy),
            ("workerd", .cloudflare),
            ("cf dev", .cloudflare),
            ("wrangler", .cloudflare),
            ("next", .nextjs),
            ("vite", .vite),
            ("bun", .bun),
            ("node", .node),
            ("python", .python),
            ("cargo", .rust),
            ("go run", .go)
        ]
        for (needle, kind) in rules where lower.contains(needle) {
            return kind
        }
        return .generic
    }

    private static func modificationEpoch(atPath path: String, fileManager: FileManager) -> TimeInterval? {
        guard fileManager.fileExists(atPath: path),
              let attrs = try? fileManager.attributesOfItem(atPath: path),
              let date = attrs[.modificationDate] as? Date else {
            return nil
        }
        return date.timeIntervalSince1970
    }
}
