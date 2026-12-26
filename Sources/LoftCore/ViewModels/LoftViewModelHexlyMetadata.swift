import Foundation

public struct HexlyProjectMetadata: Sendable, Codable, Equatable {
    public let lookupKey: String
    public let identity: HexlyProjectIdentity
    public let localIconPath: String?
    public let fetchedAtEpochSec: TimeInterval

    public init(
        lookupKey: String,
        identity: HexlyProjectIdentity,
        localIconPath: String? = nil,
        fetchedAtEpochSec: TimeInterval
    ) {
        self.lookupKey = lookupKey
        self.identity = identity
        self.localIconPath = localIconPath
        self.fetchedAtEpochSec = fetchedAtEpochSec
    }
}

private struct HexlyMetadataCachePayload: Codable {
    var schemaVersion = 1
    var entries: [String: HexlyProjectMetadata]
}

public enum HexlyMetadataLookup {
    public static func candidateSlugs(for group: ServiceGroup) -> [GitHubRepoSlug] {
        var candidates: [GitHubRepoSlug] = []
        var seen = Set<String>()

        func appendUnique(_ slug: GitHubRepoSlug?) {
            guard let slug else { return }
            if seen.insert(slug.fullName).inserted {
                candidates.append(slug)
            }
        }

        if let root = group.project?.rootPath {
            appendUnique(GitRemoteParser.parseGitHubOrigin(at: root))
        }
        if let svcCwd = group.serviceDefinition?.cwd {
            appendUnique(GitRemoteParser.parseGitHubOrigin(at: svcCwd))
        }
        for route in group.caddyRoutes where route.scope == .local {
            for slug in slugsFromHost(route.host) {
                appendUnique(slug)
            }
        }
        if let urlStr = group.serviceDefinition?.url, let host = URL(string: urlStr)?.host {
            for slug in slugsFromHost(host) {
                appendUnique(slug)
            }
        }
        return candidates
    }

    public static func slugsFromHost(_ host: String) -> [GitHubRepoSlug] {
        let lower = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = lower.split(separator: ".").first, first.count >= 2 else { return [] }
        let base = String(first)
        let repoNames = [base, "\(base).now", "\(base).ai", "\(base).dev", "\(base).fm"]
        return repoNames.compactMap { GitHubRepoSlug.parse("nocoo/\($0)") }
    }

    public static func cacheKey(for group: ServiceGroup) -> String? {
        if let svc = group.serviceDefinition {
            return "service:\(svc.id)"
        }
        if let root = group.project?.rootPath {
            return "repo:\(root)"
        }
        if let route = group.caddyRoutes.first(where: { $0.scope == .local }) {
            return "host:\(route.host.lowercased())"
        }
        return nil
    }
}

extension LoftViewModel {
    static let hexlyNegativeCacheTTLSec: TimeInterval = 3_600
    private static let hexlyMetadataRefreshSec: TimeInterval = 86_400

    static func loadHexlyMetadataCache(iconsDir: URL) -> [String: HexlyProjectMetadata] {
        let url = iconsDir.appendingPathComponent("hexly-catalog-cache.json")
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(HexlyMetadataCachePayload.self, from: data) else {
            return [:]
        }
        return decoded.entries
    }

    private func persistHexlyMetadataCache() {
        let url = context.paths.iconsDir.appendingPathComponent("hexly-catalog-cache.json")
        let payload = HexlyMetadataCachePayload(entries: hexlyMetadataByKey)
        guard let data = try? CLIJSON.makeEncoder(pretty: true).encode(payload) else { return }
        try? AtomicFileWriter.write(data, to: url, permissions: 0o644)
    }

    public func hexlyMetadata(for group: ServiceGroup) -> HexlyProjectMetadata? {
        if let key = HexlyMetadataLookup.cacheKey(for: group), let exact = hexlyMetadataByKey[key] {
            return exact
        }
        if let svc = group.serviceDefinition, let hit = hexlyMetadata(for: svc) {
            return hit
        }
        for route in group.caddyRoutes where route.scope == .local {
            if let hit = hexlyMetadataByKey["host:\(route.host.lowercased())"] {
                return hit
            }
        }
        return nil
    }

    public func hexlyMetadata(for service: ServiceDefinition) -> HexlyProjectMetadata? {
        if let hit = hexlyMetadataByKey["service:\(service.id)"] {
            return hit
        }
        if let hit = hexlyMetadataByKey["repo:\(service.cwd)"] {
            return hit
        }
        if let urlStr = service.url, let host = URL(string: urlStr)?.host?.lowercased(),
           let hit = hexlyMetadataByKey["host:\(host)"] {
            return hit
        }
        return nil
    }

    public func resolvedLogo(for group: ServiceGroup) -> LogoDescriptor {
        switch group.logo {
        case .customFile, .projectAsset, .appBundle:
            return group.logo
        case .runtimeBadge:
            if let iconPath = hexlyMetadata(for: group)?.localIconPath,
               FileManager.default.fileExists(atPath: iconPath) {
                let attrs = try? FileManager.default.attributesOfItem(atPath: iconPath)
                let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                return .customFile(path: iconPath, mtimeEpochSec: mtime)
            }
            return group.logo
        }
    }

    public func enrichHexlyMetadata(for groups: [ServiceGroup]) async {
        let now = context.clock.nowDate()
        let nowEpoch = now.timeIntervalSince1970
        hexlyLookupNegativeCache = hexlyLookupNegativeCache.filter {
            now.timeIntervalSince($0.value) < Self.hexlyNegativeCacheTTLSec
        }
        var didMutate = false

        for group in groups {
            guard shouldEnrichGroup(group),
                  let key = HexlyMetadataLookup.cacheKey(for: group) else { continue }
            if let existing = hexlyMetadataByKey[key],
               nowEpoch - existing.fetchedAtEpochSec < Self.hexlyMetadataRefreshSec,
               !needsIconDownload(group: group, cached: existing) {
                continue
            }
            if let failedAt = hexlyLookupNegativeCache[key],
               now.timeIntervalSince(failedAt) < Self.hexlyNegativeCacheTTLSec {
                continue
            }

            let candidates = HexlyMetadataLookup.candidateSlugs(for: group)
            guard !candidates.isEmpty else { continue }

            if let entry = await resolveFirstMatchingHexlyEntry(
                lookupKey: key,
                candidates: candidates,
                needsIcon: needsIconDownload(group: group, cached: hexlyMetadataByKey[key]),
                nowEpoch: nowEpoch
            ) {
                hexlyMetadataByKey[key] = entry
                if let routeHost = group.caddyRoutes.first(where: { $0.scope == .local })?.host.lowercased() {
                    hexlyMetadataByKey["host:\(routeHost)"] = entry
                }
                didMutate = true
            } else {
                hexlyLookupNegativeCache[key] = now
            }
        }

        if didMutate {
            persistHexlyMetadataCache()
        }
    }

    private func shouldEnrichGroup(_ group: ServiceGroup) -> Bool {
        if group.serviceDefinition != nil || group.isOwnProject {
            return true
        }
        return group.caddyRoutes.contains { $0.scope == .local }
    }

    private func needsIconDownload(group: ServiceGroup, cached: HexlyProjectMetadata?) -> Bool {
        switch group.logo {
        case .customFile, .projectAsset, .appBundle:
            return false
        case .runtimeBadge:
            if let path = cached?.localIconPath, FileManager.default.fileExists(atPath: path) {
                return false
            }
            return true
        }
    }

    private func resolveFirstMatchingHexlyEntry(
        lookupKey: String,
        candidates: [GitHubRepoSlug],
        needsIcon: Bool,
        nowEpoch: TimeInterval
    ) async -> HexlyProjectMetadata? {
        for slug in candidates {
            if needsIcon {
                if case let .success(fetched) = await context.hexlyIconClient.fetchAndCacheIcon(
                    owner: slug.owner,
                    repo: slug.repo,
                    targetSlug: slug.repo,
                    iconsDir: context.paths.iconsDir
                ) {
                    return HexlyProjectMetadata(
                        lookupKey: lookupKey,
                        identity: fetched.identity,
                        localIconPath: fetched.localIconPath,
                        fetchedAtEpochSec: nowEpoch
                    )
                }
            } else {
                if case let .success(identity) = await context.hexlyIconClient.fetchIdentity(
                    owner: slug.owner,
                    repo: slug.repo
                ) {
                    return HexlyProjectMetadata(
                        lookupKey: lookupKey,
                        identity: identity,
                        localIconPath: nil,
                        fetchedAtEpochSec: nowEpoch
                    )
                }
            }
        }
        return nil
    }
}
