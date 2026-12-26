import Darwin
import Foundation

public struct DiscoveredServiceCandidate: Sendable, Codable, Equatable, Identifiable {
    public var id: String { rootPath }
    public let rootPath: String
    public let suggestedID: String
    public let suggestedName: String
    public let suggestedCommand: [String]
    public let suggestedPorts: [Int]
    public let matchedCaddyURL: String?
    public let scriptOptions: [ProjectScriptOption]
    public let githubOwnerRepo: String?
    public let hasTrustedLaunchScript: Bool
    public let localLogoPath: String?
    public let confidenceRank: Int

    public init(
        rootPath: String,
        suggestedID: String,
        suggestedName: String,
        suggestedCommand: [String],
        suggestedPorts: [Int],
        matchedCaddyURL: String?,
        scriptOptions: [ProjectScriptOption],
        githubOwnerRepo: String?,
        hasTrustedLaunchScript: Bool,
        localLogoPath: String?,
        confidenceRank: Int
    ) {
        self.rootPath = rootPath
        self.suggestedID = suggestedID
        self.suggestedName = suggestedName
        self.suggestedCommand = suggestedCommand
        self.suggestedPorts = suggestedPorts
        self.matchedCaddyURL = matchedCaddyURL
        self.scriptOptions = scriptOptions
        self.githubOwnerRepo = githubOwnerRepo
        self.hasTrustedLaunchScript = hasTrustedLaunchScript
        self.localLogoPath = localLogoPath
        self.confidenceRank = confidenceRank
    }
}

public struct WorkspaceDiscoveryReport: Sendable, Codable, Equatable {
    public let scannedDirectories: [String]
    public let inspectedProjectCount: Int
    public let candidates: [DiscoveredServiceCandidate]
    public let skippedRegisteredCount: Int
    public let skippedIgnoredCount: Int
    public let scannedAt: Date

    public init(
        scannedDirectories: [String],
        inspectedProjectCount: Int,
        candidates: [DiscoveredServiceCandidate],
        skippedRegisteredCount: Int,
        skippedIgnoredCount: Int,
        scannedAt: Date
    ) {
        self.scannedDirectories = scannedDirectories
        self.inspectedProjectCount = inspectedProjectCount
        self.candidates = candidates
        self.skippedRegisteredCount = skippedRegisteredCount
        self.skippedIgnoredCount = skippedIgnoredCount
        self.scannedAt = scannedAt
    }
}

public struct DiscoveredRegistrationDraft: Sendable, Equatable {
    public let candidate: DiscoveredServiceCandidate
    public var id: String
    public var name: String
    public var command: [String]
    public var expectedPorts: [Int]
    public var url: String?
    public var autoStartWithLoft: Bool

    public init(
        candidate: DiscoveredServiceCandidate,
        id: String? = nil,
        name: String? = nil,
        command: [String]? = nil,
        expectedPorts: [Int]? = nil,
        url: String? = nil,
        autoStartWithLoft: Bool = false
    ) {
        self.candidate = candidate
        self.id = id ?? candidate.suggestedID
        self.name = name ?? candidate.suggestedName
        self.command = command ?? candidate.suggestedCommand
        self.expectedPorts = expectedPorts ?? candidate.suggestedPorts
        self.url = url ?? candidate.matchedCaddyURL
        self.autoStartWithLoft = autoStartWithLoft
    }
}

public enum WorkspaceDiscoveryScanner {
    public static let defaultAutoScanIntervalSec: TimeInterval = 86_400
    private static let trustedScripts: Set<String> = ["start", "dev", "serve", "preview"]

    public static func isAutoScanDue(
        lastAutoScanEpochSec: Int64?,
        now: Date,
        intervalSec: TimeInterval = defaultAutoScanIntervalSec
    ) -> Bool {
        guard let last = lastAutoScanEpochSec else { return true }
        return now.timeIntervalSince1970 - Double(last) >= intervalSec
    }

    public static func expandDirectoryPath(
        _ rawPath: String,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "~" { return ServiceMatcher.canonicalPath(homeDirectory) }
        if trimmed.hasPrefix("~/") {
            let suffix = String(trimmed.dropFirst(2))
            return ServiceMatcher.canonicalPath(
                URL(fileURLWithPath: homeDirectory).appendingPathComponent(suffix).path
            )
        }
        return ServiceMatcher.canonicalPath(trimmed)
    }

    public static func scan(
        directories: [String],
        registeredServices: [ServiceDefinition],
        ignoredDirectories: [String] = [],
        caddyRoutes: [CaddyRoute] = [],
        projectRoots: [String] = [],
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        now: Date = Date()
    ) -> WorkspaceDiscoveryReport {
        let fm = FileManager.default
        let context = ScanContext(
            registeredPaths: Set(registeredServices.map { ServiceMatcher.canonicalPath($0.cwd) }),
            ignoredPaths: Set(ignoredDirectories.map { expandDirectoryPath($0, homeDirectory: homeDirectory) }),
            caddyRoutes: caddyRoutes,
            expandedProjectRoots: ProjectEnricher.expandProjectRoots(projectRoots, homeDirectory: homeDirectory),
            homeDirectory: homeDirectory
        )
        var state = ScanAccumulator(usedIDs: Set(registeredServices.map(\.id)))

        for rawDir in directories {
            let basePath = expandDirectoryPath(rawDir, homeDirectory: homeDirectory)
            guard !basePath.isEmpty, state.seenDirs.insert(basePath).inserted else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: basePath, isDirectory: &isDir), isDir.boolValue else { continue }
            state.scannedDirs.append(basePath)
            scanChildren(of: basePath, fileManager: fm, context: context, state: &state)
        }

        state.candidates.sort(by: sortCandidates)
        return WorkspaceDiscoveryReport(
            scannedDirectories: state.scannedDirs,
            inspectedProjectCount: state.inspectedCount,
            candidates: state.candidates,
            skippedRegisteredCount: state.skippedRegistered,
            skippedIgnoredCount: state.skippedIgnored,
            scannedAt: now
        )
    }
}

private struct ScanContext {
    let registeredPaths: Set<String>
    let ignoredPaths: Set<String>
    let caddyRoutes: [CaddyRoute]
    let expandedProjectRoots: [String]
    let homeDirectory: String
}

private struct ScanAccumulator {
    var usedIDs: Set<String>
    var seenDirs: Set<String> = []
    var seenCandidatePaths: Set<String> = []
    var scannedDirs: [String] = []
    var candidates: [DiscoveredServiceCandidate] = []
    var inspectedCount = 0
    var skippedRegistered = 0
    var skippedIgnored = 0
}

private struct InspectedCandidate: Sendable {
    let preview: ProjectRegistrationPreview
    let hasTrusted: Bool
    let matchedURL: String?
}

private final class PreviewResultsBox: @unchecked Sendable {
    private let lock = NSLock()
    var entries: [Int: InspectedCandidate] = [:]

    func set(_ index: Int, value: InspectedCandidate) {
        lock.lock()
        entries[index] = value
        lock.unlock()
    }
}

private extension WorkspaceDiscoveryScanner {
    static func scanChildren(
        of basePath: String,
        fileManager: FileManager,
        context: ScanContext,
        state: inout ScanAccumulator
    ) {
        var toInspect: [String] = []
        for childPath in directChildDirectories(of: basePath, fileManager: fileManager) {
            let canonical = ServiceMatcher.canonicalPath(childPath)
            guard state.seenCandidatePaths.insert(canonical).inserted else { continue }
            if context.registeredPaths.contains(canonical) {
                state.skippedRegistered += 1
                continue
            }
            if context.ignoredPaths.contains(canonical) {
                state.skippedIgnored += 1
                continue
            }
            toInspect.append(canonical)
        }
        state.inspectedCount += toInspect.count
        guard !toInspect.isEmpty else { return }

        let paths = toInspect
        let box = PreviewResultsBox()
        let routes = context.caddyRoutes
        let roots = context.expandedProjectRoots
        let home = context.homeDirectory
        DispatchQueue.concurrentPerform(iterations: paths.count) { idx in
            let preview = ProjectRegistrationInspector.inspect(
                directory: paths[idx],
                caddyRoutes: routes,
                expandedProjectRoots: roots,
                homeDirectory: home
            )
            let hasTrusted = preview.scriptOptions.contains { trustedScripts.contains($0.name) }
            let matchedURL = matchCaddyURL(slug: preview.suggestedID, ports: preview.suggestedPorts, routes: routes)
            guard hasTrusted || matchedURL != nil else { return }
            box.set(idx, value: InspectedCandidate(preview: preview, hasTrusted: hasTrusted, matchedURL: matchedURL))
        }

        for idx in paths.indices {
            guard let hit = box.entries[idx] else { continue }
            state.candidates.append(buildCandidate(
                preview: hit.preview,
                hasTrustedScript: hit.hasTrusted,
                matchedURL: hit.matchedURL,
                usedIDs: &state.usedIDs
            ))
        }
    }

    static func buildCandidate(
        preview: ProjectRegistrationPreview,
        hasTrustedScript: Bool,
        matchedURL: String?,
        usedIDs: inout Set<String>
    ) -> DiscoveredServiceCandidate {
        let uniqueID = nextUniqueID(base: preview.suggestedID, usedIDs: &usedIDs)
        let rank = matchedURL != nil ? 0 : (!preview.suggestedPorts.isEmpty ? 1 : 2)
        let localLogoPath: String? = if case let .projectAsset(path, _) = preview.localLogo { path } else { nil }
        return DiscoveredServiceCandidate(
            rootPath: preview.rootPath,
            suggestedID: uniqueID,
            suggestedName: preview.suggestedName,
            suggestedCommand: preview.suggestedCommand,
            suggestedPorts: preview.suggestedPorts,
            matchedCaddyURL: matchedURL,
            scriptOptions: preview.scriptOptions,
            githubOwnerRepo: preview.githubRepo.map { "\($0.owner)/\($0.repo)" },
            hasTrustedLaunchScript: hasTrustedScript,
            localLogoPath: localLogoPath,
            confidenceRank: rank
        )
    }

    static func sortCandidates(_ lhs: DiscoveredServiceCandidate, _ rhs: DiscoveredServiceCandidate) -> Bool {
        if lhs.confidenceRank != rhs.confidenceRank {
            return lhs.confidenceRank < rhs.confidenceRank
        }
        let cmp = lhs.suggestedName.localizedCaseInsensitiveCompare(rhs.suggestedName)
        if cmp != .orderedSame { return cmp == .orderedAscending }
        return lhs.rootPath < rhs.rootPath
    }

    static func directChildDirectories(of basePath: String, fileManager: FileManager) -> [String] {
        let baseURL = URL(fileURLWithPath: basePath, isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(
            at: baseURL,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries.compactMap { url in
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), name != "node_modules" else { return nil }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isDirectory == true { return url.path }
            if values?.isSymbolicLink == true {
                var st = stat()
                if stat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
                    return url.path
                }
            }
            return nil
        }.sorted()
    }

    static func matchCaddyURL(slug: String, ports: [Int], routes: [CaddyRoute]) -> String? {
        let portSet = Set(ports)
        if let portMatch = routes.first(where: { $0.upstreamPort.map { portSet.contains($0) } == true }) {
            let scheme = portMatch.routeProtocol == .http ? "http" : "https"
            return "\(scheme)://\(portMatch.host)"
        }
        let loweredSlug = slug.lowercased()
        guard loweredSlug.count >= 2 else { return nil }
        if let hostMatch = routes.first(where: {
            $0.host.split(separator: ".").first?.lowercased() == loweredSlug
        }) {
            let scheme = hostMatch.routeProtocol == .http ? "http" : "https"
            return "\(scheme)://\(hostMatch.host)"
        }
        return nil
    }

    static func nextUniqueID(base: String, usedIDs: inout Set<String>) -> String {
        if usedIDs.insert(base).inserted { return base }
        var suffix = 2
        while suffix < 1_000 {
            let candidate = "\(base)-\(suffix)"
            if ServiceStore.isValidServiceID(candidate), usedIDs.insert(candidate).inserted {
                return candidate
            }
            suffix += 1
        }
        return base
    }
}
