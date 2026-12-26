import Foundation

public struct ProcessTreeBuilder: Sendable {
    public let config: LoftConfig
    public let currentUID: UInt32
    public let selfPID: Int32
    public let homeDirectory: String

    static let systemPathPrefixes = [
        "/System/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/bin/", "/sbin/", "/Library/Apple/"
    ]

    public init(
        config: LoftConfig,
        currentUID: UInt32 = getuid(),
        selfPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) {
        self.config = config
        self.currentUID = currentUID
        self.selfPID = selfPID
        self.homeDirectory = homeDirectory
    }

    public func build(
        processes: [RawProcessInfo],
        launchdSnapshot: LaunchdSnapshot,
        services: [ServiceDefinition],
        pidStates: [String: RuntimePidState],
        caddyRoutes: [CaddyRoute],
        includeUnregisteredSystemLaunchd: Bool = true
    ) -> [ServiceGroup] {
        let context = BuildContext(
            processes: processes,
            launchdSnapshot: launchdSnapshot,
            services: services,
            pidStates: pidStates,
            caddyRoutes: caddyRoutes,
            config: config,
            currentUID: currentUID,
            selfPID: selfPID,
            homeDirectory: homeDirectory,
            includeUnregisteredSystemLaunchd: includeUnregisteredSystemLaunchd
        )
        return context.buildGroups()
    }
}

struct GroupBucket {
    var trees: [ProcessTree]
    var project: ProjectInfo?
    var service: ServiceDefinition?
    var state: ServiceRuntimeState?
}

struct ExternalMatchSummary {
    let byTreeID: [String: ServiceDefinition]
    let ambiguousServiceIDs: Set<String>
}

final class ScanMemoCache {
    var canonicalPaths: [String: String] = [:]
    var projectByCWD: [String: ProjectInfo?] = [:]

    func canonicalPath(_ path: String) -> String {
        if let hit = canonicalPaths[path] { return hit }
        let resolved = ServiceMatcher.canonicalPath(path)
        canonicalPaths[path] = resolved
        return resolved
    }
}

struct BuildContext {
    let byPID: [Int32: RawProcessInfo]
    let childrenByPPID: [Int32: [Int32]]
    let roles: [Int32: NodeBoundaryRole]
    let managedServiceByRootPID: [Int32: ServiceDefinition]
    let registeredLaunchdLabels: Set<String>
    let expandedProjectRoots: [String]
    let originLookup: OriginLookup
    let memo = ScanMemoCache()
    let launchdSnapshot: LaunchdSnapshot
    let services: [ServiceDefinition]
    let caddyRoutesByPort: [Int: [CaddyRoute]]
    let config: LoftConfig
    let currentUID: UInt32
    let selfPID: Int32
    let homeDirectory: String
    let includeUnregisteredSystemLaunchd: Bool

    init(
        processes: [RawProcessInfo],
        launchdSnapshot: LaunchdSnapshot,
        services: [ServiceDefinition],
        pidStates: [String: RuntimePidState],
        caddyRoutes: [CaddyRoute],
        config: LoftConfig,
        currentUID: UInt32,
        selfPID: Int32,
        homeDirectory: String,
        includeUnregisteredSystemLaunchd: Bool = true
    ) {
        var pidMap: [Int32: RawProcessInfo] = [:]
        pidMap.reserveCapacity(processes.count)
        var childrenMap: [Int32: [Int32]] = [:]
        childrenMap.reserveCapacity(processes.count / 2)
        for proc in processes {
            pidMap[proc.pid] = proc
            childrenMap[proc.ppid, default: []].append(proc.pid)
        }
        for key in childrenMap.keys { childrenMap[key]?.sort() }
        self.byPID = pidMap
        self.childrenByPPID = childrenMap
        self.launchdSnapshot = launchdSnapshot
        self.services = services
        self.config = config
        self.currentUID = currentUID
        self.selfPID = selfPID
        self.homeDirectory = homeDirectory
        self.includeUnregisteredSystemLaunchd = includeUnregisteredSystemLaunchd
        self.caddyRoutesByPort = Self.indexLocalCaddyRoutes(caddyRoutes)
        let managedMap = Self.resolveManagedRoots(pidStates: pidStates, pidMap: pidMap, services: services)
        self.managedServiceByRootPID = managedMap
        let registeredLabels = Set(services.filter { $0.mode == .launchd }.map(\.launchd.label))
        self.registeredLaunchdLabels = registeredLabels
        self.expandedProjectRoots = ProjectEnricher.expandProjectRoots(
            config.ownership.projectRoots,
            homeDirectory: homeDirectory
        )
        self.originLookup = OriginLookup(config: config.ownership)
        let effectiveLaunchers = Set(config.ownership.launchers.map { $0.lowercased() })
            .union(OwnershipConfig.default.launchers.map { $0.lowercased() })
        self.roles = Self.resolveAllRoles(
            pidMap: pidMap,
            launchdSnapshot: launchdSnapshot,
            context: RoleResolutionContext(
                selfPID: selfPID,
                managedRootPIDs: Set(managedMap.keys),
                registeredLaunchdLabels: registeredLabels,
                launcherNames: effectiveLaunchers
            )
        )
    }

    func buildGroups() -> [ServiceGroup] {
        var triggerPIDs = Set(byPID.values.filter { !$0.listeningSockets.isEmpty }.map(\.pid))
        triggerPIDs.formUnion(managedServiceByRootPID.keys)
        for (pid, job) in launchdSnapshot.jobsByPID where !job.isApplicationGUI && byPID[pid] != nil {
            if roles[pid] == .launcherHost { continue }
            if !includeUnregisteredSystemLaunchd
                && LaunchdInspector.isSystemLabel(job.label)
                && !registeredLaunchdLabels.contains(job.label) {
                continue
            }
            triggerPIDs.insert(pid)
        }

        var rootCandidates: [Int32: Bool] = [:]
        for pid in triggerPIDs {
            let (rootPID, unverified) = findTreeRoot(from: pid)
            rootCandidates[rootPID] = (rootCandidates[rootPID] ?? false) || unverified
        }

        let sortedRoots = rootCandidates.keys.sorted { depthOf($0) < depthOf($1) }
        var claimedPIDs = Set<Int32>()
        var trees: [ProcessTree] = []
        for rootPID in sortedRoots {
            guard !claimedPIDs.contains(rootPID), let rootRaw = byPID[rootPID] else { continue }
            if roles[rootPID] == .selfSupervisor { continue }
            let tree = buildSingleTree(
                rootRaw: rootRaw,
                unverifiedChain: rootCandidates[rootPID] ?? false,
                claimed: &claimedPIDs
            )
            trees.append(tree)
        }
        return assembleServiceGroups(from: trees)
    }

    private func findTreeRoot(from triggerPID: Int32) -> (Int32, Bool) {
        var chain: [Int32] = []
        var cur = triggerPID
        var visited = Set<Int32>()
        var unverified = false

        while cur > 1, !visited.contains(cur), let proc = byPID[cur], chain.count < ProcessTreeLimits.maxAncestorDepth {
            if !chain.isEmpty, roles[cur] == .selfSupervisor {
                break
            }
            visited.insert(cur)
            chain.append(cur)
            if proc.isUnverified { unverified = true }
            let ppid = proc.ppid
            if ppid <= 1 { break }
            if let parent = byPID[ppid], parent.startTimeEpochUs > proc.startTimeEpochUs {
                unverified = true
                break
            }
            cur = ppid
        }

        if let authoritativeRoot = chain.first(where: {
            let role = roles[$0] ?? .normal
            return role == .managedServiceRoot || role == .nonGuiLaunchdJobRoot
        }) {
            return (authoritativeRoot, unverified)
        }
        if roles[triggerPID] == .launcherHost { return (triggerPID, unverified) }

        var lastNormal = triggerPID
        for pid in chain {
            let role = roles[pid] ?? .normal
            if role == .nonLauncherAppBundle {
                return (topMostNonLauncherApp(from: pid, in: chain), unverified)
            }
            if role == .selfSupervisor || role == .launcherHost { break }
            lastNormal = pid
        }
        return (lastNormal, unverified)
    }

    private func topMostNonLauncherApp(from appPID: Int32, in chain: [Int32]) -> Int32 {
        guard let idx = chain.firstIndex(of: appPID) else { return appPID }
        var top = appPID
        for nextPID in chain[(idx + 1)...] where roles[nextPID] == .nonLauncherAppBundle {
            top = nextPID
        }
        return top
    }

    private func depthOf(_ pid: Int32) -> Int {
        var depth = 0
        var cur = pid
        var seen = Set<Int32>()
        while cur > 1, !seen.contains(cur), let proc = byPID[cur], depth < ProcessTreeLimits.maxAncestorDepth {
            seen.insert(cur)
            cur = proc.ppid
            depth += 1
        }
        return depth
    }
}
