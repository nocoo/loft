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
            projectRoots: projectRoots,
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
    let projectRoots: [String]
    let homeDirectory: String
}

private struct ScanAccumulator {
    var usedIDs: Set<String>
    var seenDirs: Set<String> = []
    var scannedDirs: [String] = []
    var candidates: [DiscoveredServiceCandidate] = []
    var inspectedCount = 0
    var skippedRegistered = 0
    var skippedIgnored = 0
}

private extension WorkspaceDiscoveryScanner {
    static func scanChildren(
        of basePath: String,
        fileManager: FileManager,
        context: ScanContext,
        state: inout ScanAccumulator
    ) {
        for childPath in directChildDirectories(of: basePath, fileManager: fileManager) {
            let canonical = ServiceMatcher.canonicalPath(childPath)
            if context.registeredPaths.contains(canonical) {
                state.skippedRegistered += 1
                continue
            }
            if context.ignoredPaths.contains(canonical) {
                state.skippedIgnored += 1
                continue
            }
            state.inspectedCount += 1
            if let candidate = evaluateProject(
                directory: canonical,
                usedIDs: &state.usedIDs,
                caddyRoutes: context.caddyRoutes,
                projectRoots: context.projectRoots,
                homeDirectory: context.homeDirectory
            ) {
                state.candidates.append(candidate)
            }
        }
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
            includingPropertiesForKeys: [.isDirectoryKey, .isHiddenKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries.compactMap { url in
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), name != "node_modules" else { return nil }
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return nil }
            return url.path
        }.sorted()
    }

    static func evaluateProject(
        directory: String,
        usedIDs: inout Set<String>,
        caddyRoutes: [CaddyRoute],
        projectRoots: [String],
        homeDirectory: String
    ) -> DiscoveredServiceCandidate? {
        let preview = ProjectRegistrationInspector.inspect(
            directory: directory,
            caddyRoutes: caddyRoutes,
            projectRoots: projectRoots,
            homeDirectory: homeDirectory
        )
        let hasTrustedScript = preview.scriptOptions.contains { trustedScripts.contains($0.name) }
        let matchedURL = matchCaddyURL(slug: preview.suggestedID, ports: preview.suggestedPorts, routes: caddyRoutes)
        guard hasTrustedScript || matchedURL != nil else { return nil }

        let uniqueID = nextUniqueID(base: preview.suggestedID, usedIDs: &usedIDs)
        let rank: Int
        if matchedURL != nil {
            rank = 0
        } else if !preview.suggestedPorts.isEmpty {
            rank = 1
        } else {
            rank = 2
        }
        let localLogoPath: String?
        if case let .projectAsset(path, _) = preview.localLogo {
            localLogoPath = path
        } else {
            localLogoPath = nil
        }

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
