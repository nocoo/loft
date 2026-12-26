import Darwin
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
        if let customLogoPath, !customLogoPath.isEmpty,
           let mtime = modificationEpoch(atPath: customLogoPath) {
            return .customFile(path: customLogoPath, mtimeEpochSec: mtime)
        }

        if let projectRoot, !projectRoot.isEmpty {
            let base = projectRoot.hasSuffix("/") ? String(projectRoot.dropLast()) : projectRoot
            for rel in candidatePaths {
                let candidate = "\(base)/\(rel)"
                if let mtime = modificationEpoch(atPath: candidate) {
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

    private static func modificationEpoch(atPath path: String) -> TimeInterval? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1_000_000_000.0
    }
}
