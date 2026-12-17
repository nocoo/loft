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
        caddyRoutes: [CaddyRoute]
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
            homeDirectory: homeDirectory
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

struct BuildContext {
    let byPID: [Int32: RawProcessInfo]
    let childrenByPPID: [Int32: [Int32]]
    let roles: [Int32: NodeBoundaryRole]
    let managedServiceByRootPID: [Int32: ServiceDefinition]
    let launchdSnapshot: LaunchdSnapshot
    let services: [ServiceDefinition]
    let caddyRoutesByPort: [Int: [CaddyRoute]]
    let config: LoftConfig
    let currentUID: UInt32
    let selfPID: Int32
    let homeDirectory: String

    init(
        processes: [RawProcessInfo],
        launchdSnapshot: LaunchdSnapshot,
        services: [ServiceDefinition],
        pidStates: [String: RuntimePidState],
        caddyRoutes: [CaddyRoute],
        config: LoftConfig,
        currentUID: UInt32,
        selfPID: Int32,
        homeDirectory: String
    ) {
        var pidMap: [Int32: RawProcessInfo] = [:]
        var childrenMap: [Int32: [Int32]] = [:]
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
        self.caddyRoutesByPort = Self.indexLocalCaddyRoutes(caddyRoutes)
        let managedMap = Self.resolveManagedRoots(pidStates: pidStates, pidMap: pidMap, services: services)
        self.managedServiceByRootPID = managedMap
        self.roles = Self.resolveAllRoles(
            pidMap: pidMap,
            selfPID: selfPID,
            managedPIDs: Set(managedMap.keys),
            launchdSnapshot: launchdSnapshot,
            launchers: config.ownership.launchers
        )
    }

    func buildGroups() -> [ServiceGroup] {
        var triggerPIDs = Set(byPID.values.filter { !$0.listeningSockets.isEmpty }.map(\.pid))
        triggerPIDs.formUnion(managedServiceByRootPID.keys)
        for (pid, job) in launchdSnapshot.jobsByPID where !job.isApplicationGUI && byPID[pid] != nil {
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

        while cur > 1, !visited.contains(cur), let proc = byPID[cur], chain.count < 32 {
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

        for pid in chain.reversed() {
            let role = roles[pid] ?? .normal
            if role == .managedServiceRoot || role == .nonGuiLaunchdJobRoot {
                return (pid, unverified)
            }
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
        while cur > 1, !seen.contains(cur), let proc = byPID[cur], depth < 32 {
            seen.insert(cur)
            cur = proc.ppid
            depth += 1
        }
        return depth
    }
}

public enum ServiceMatcher {
    public static func matchesExternal(tree: ProcessTree, definition: ServiceDefinition) -> Bool {
        let normalizedSvcCWD = URL(fileURLWithPath: definition.cwd).resolvingSymlinksInPath().path
        let rootCWD = tree.root.cwd.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        guard rootCWD == normalizedSvcCWD, !definition.command.isEmpty else { return false }

        let expectedExeBase = URL(fileURLWithPath: definition.command[0]).lastPathComponent
        let rootArgs = tree.root.arguments
        if !rootArgs.isEmpty {
            let actualExeBase = tree.root.executablePath.map { URL(fileURLWithPath: $0).lastPathComponent }
                ?? URL(fileURLWithPath: rootArgs[0]).lastPathComponent
            guard actualExeBase == expectedExeBase else { return false }
            guard Array(rootArgs.dropFirst()) == Array(definition.command.dropFirst()) else { return false }
        } else {
            guard tree.root.commandLine == definition.command.joined(separator: " ") else { return false }
        }

        if !definition.expectedPorts.isEmpty {
            let treePorts = Set(tree.listeningSockets.map(\.port))
            guard Set(definition.expectedPorts).isSubset(of: treePorts) else { return false }
        }
        return true
    }
}
