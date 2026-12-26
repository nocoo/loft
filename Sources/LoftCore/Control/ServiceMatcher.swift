import Foundation

public struct PortConflictInfo: Sendable, Codable, Equatable {
    public let port: Int
    public let pids: [Int32]
    public let processNames: [String]

    public init(port: Int, pids: [Int32], processNames: [String]) {
        self.port = port
        self.pids = pids
        self.processNames = processNames
    }
}

public struct ServiceStateReport: Sendable, Equatable {
    public let service: ServiceDefinition
    public let state: ServiceRuntimeState
    public let matchedTrees: [ProcessTree]
    public let conflicts: [PortConflictInfo]
    public let detail: String?

    public init(
        service: ServiceDefinition,
        state: ServiceRuntimeState,
        matchedTrees: [ProcessTree] = [],
        conflicts: [PortConflictInfo] = [],
        detail: String? = nil
    ) {
        self.service = service
        self.state = state
        self.matchedTrees = matchedTrees
        self.conflicts = conflicts
        self.detail = detail
    }
}

public enum ServiceMatcher {
    public static func evaluateState(
        service: ServiceDefinition,
        groups: [ServiceGroup],
        pidState: RuntimePidState?,
        launchdSnapshot: LaunchdSnapshot,
        resolvedExecutable: String?
    ) -> ServiceStateReport {
        if service.mode == .launchd {
            return evaluateLaunchdState(
                service: service,
                groups: groups,
                launchdSnapshot: launchdSnapshot
            )
        }
        return evaluateLoftState(
            service: service,
            groups: groups,
            pidState: pidState,
            resolvedExecutable: resolvedExecutable
        )
    }

    private static func evaluateLaunchdState(
        service: ServiceDefinition,
        groups: [ServiceGroup],
        launchdSnapshot: LaunchdSnapshot
    ) -> ServiceStateReport {
        let label = service.launchd.label
        if let job = launchdSnapshot.jobsByLabel[label], job.isLoaded, let pid = job.pid {
            if let expectedPlist = service.launchd.plistPath,
               let actualPlist = job.plistPath,
               canonicalPath(expectedPlist) != canonicalPath(actualPlist) {
                let msg = "Launchd job '\(label)' plist mismatch: expected '\(expectedPlist)', found '\(actualPlist)'."
                return ServiceStateReport(service: service, state: .ambiguous, detail: msg)
            }
            let trees = groups.flatMap(\.trees).filter { $0.root.pid == pid || $0.launchdLabel == label }
            return ServiceStateReport(service: service, state: .runningManaged, matchedTrees: trees)
        }

        let conflicts = findPortConflicts(expectedPorts: service.expectedPorts, in: groups, excludingPIDs: [])
        if !conflicts.isEmpty {
            return ServiceStateReport(
                service: service,
                state: .portConflict,
                conflicts: conflicts,
                detail: formatConflictDetail(conflicts)
            )
        }
        return ServiceStateReport(service: service, state: .stopped)
    }

    private static func evaluateLoftState(
        service: ServiceDefinition,
        groups: [ServiceGroup],
        pidState: RuntimePidState?,
        resolvedExecutable: String?
    ) -> ServiceStateReport {
        let allTrees = groups.flatMap(\.trees)
        if let pidState {
            if pidState.state == .running || pidState.state == .stopping, let pid = pidState.pid {
                let matching = allTrees.filter {
                    $0.root.pid == pid && $0.root.startTimeEpochUs == pidState.startTimeEpochUs
                }
                if matching.count == 1 {
                    return ServiceStateReport(service: service, state: .runningManaged, matchedTrees: matching)
                }
            }
            if pidState.state == .starting {
                return reconcileStartingState(
                    service: service,
                    allTrees: allTrees,
                    groups: groups,
                    resolvedExecutable: resolvedExecutable
                )
            }
        }

        return evaluateExternalOrStopped(
            service: service,
            groups: groups,
            allTrees: allTrees,
            resolvedExecutable: resolvedExecutable
        )
    }

    private static func reconcileStartingState(
        service: ServiceDefinition,
        allTrees: [ProcessTree],
        groups: [ServiceGroup],
        resolvedExecutable: String?
    ) -> ServiceStateReport {
        let candidates = matchingExternalTrees(
            service: service,
            allTrees: allTrees,
            resolvedExecutable: resolvedExecutable
        )
        if candidates.count == 1 {
            return ServiceStateReport(
                service: service,
                state: .runningExternal,
                matchedTrees: candidates,
                detail: "Recovered candidate process for interrupted starting state."
            )
        }
        if candidates.count > 1 {
            return ServiceStateReport(
                service: service,
                state: .ambiguous,
                matchedTrees: candidates,
                detail: "Multiple candidates match interrupted starting state for '\(service.id)'."
            )
        }
        let conflicts = findPortConflicts(expectedPorts: service.expectedPorts, in: groups, excludingPIDs: [])
        if !conflicts.isEmpty {
            return ServiceStateReport(service: service, state: .portConflict, conflicts: conflicts)
        }
        return ServiceStateReport(
            service: service,
            state: .ambiguous,
            detail: "Service '\(service.id)' left an unresolved starting runtime state."
        )
    }

    private static func evaluateExternalOrStopped(
        service: ServiceDefinition,
        groups: [ServiceGroup],
        allTrees: [ProcessTree],
        resolvedExecutable: String?
    ) -> ServiceStateReport {
        let candidates = matchingExternalTrees(
            service: service,
            allTrees: allTrees,
            resolvedExecutable: resolvedExecutable
        )
        if candidates.count > 1 {
            return ServiceStateReport(
                service: service,
                state: .ambiguous,
                matchedTrees: candidates,
                detail: "Multiple running process trees match '\(service.id)'."
            )
        }
        if let match = candidates.first {
            if !service.expectedPorts.isEmpty {
                let matchPIDs = Set(match.allNodes.map(\.pid))
                let splitConflicts = findPortConflicts(
                    expectedPorts: service.expectedPorts,
                    in: groups,
                    excludingPIDs: matchPIDs
                )
                if !splitConflicts.isEmpty {
                    return ServiceStateReport(
                        service: service,
                        state: .ambiguous,
                        matchedTrees: [match],
                        conflicts: splitConflicts,
                        detail: "Expected ports split across another process: \(formatConflictDetail(splitConflicts))."
                    )
                }
            }
            return ServiceStateReport(service: service, state: .runningExternal, matchedTrees: [match])
        }

        let conflicts = findPortConflicts(expectedPorts: service.expectedPorts, in: groups, excludingPIDs: [])
        if !conflicts.isEmpty {
            return ServiceStateReport(
                service: service,
                state: .portConflict,
                conflicts: conflicts,
                detail: formatConflictDetail(conflicts)
            )
        }
        return ServiceStateReport(service: service, state: .stopped)
    }

    public static func matchingExternalTrees(
        service: ServiceDefinition,
        allTrees: [ProcessTree],
        resolvedExecutable: String?
    ) -> [ProcessTree] {
        let expectedCwd = canonicalPath(service.cwd)
        let expectedPorts = Set(service.expectedPorts)
        return allTrees.filter { tree in
            let matchesCommandTree = tree.allNodes.contains { node in
                guard let nodeCwd = node.cwd, canonicalPath(nodeCwd) == expectedCwd else { return false }
                return matchesCommand(
                    node: node,
                    serviceCommand: service.command,
                    resolvedExecutable: resolvedExecutable
                )
            }
            guard matchesCommandTree else { return false }
            guard !expectedPorts.isEmpty else { return true }
            let treePorts = Set(tree.listeningSockets.map(\.port))
            return expectedPorts.isSubset(of: treePorts)
        }
    }

    public static func matchesCommand(
        node: ProcessNode,
        serviceCommand: [String],
        resolvedExecutable: String?
    ) -> Bool {
        guard let cmdZero = serviceCommand.first, !cmdZero.isEmpty else { return false }
        if let resolvedExecutable, let nodeExe = node.executablePath,
           canonicalPath(nodeExe) != canonicalPath(resolvedExecutable) {
            return false
        }
        guard !node.arguments.isEmpty else { return false }
        let resolvedMatch = resolvedExecutable.map {
            canonicalPath(node.arguments[0]) == canonicalPath($0)
        } ?? false
        let arg0Last = URL(fileURLWithPath: node.arguments[0]).lastPathComponent
        let cmdLast = URL(fileURLWithPath: cmdZero).lastPathComponent
        let arg0Matches = node.arguments[0] == cmdZero || resolvedMatch || arg0Last == cmdLast
        guard arg0Matches else { return false }
        return Array(node.arguments.dropFirst()) == Array(serviceCommand.dropFirst())
    }

    public static func findPortConflicts(
        expectedPorts: [Int],
        in groups: [ServiceGroup],
        excludingPIDs: Set<Int32>
    ) -> [PortConflictInfo] {
        let portSet = Set(expectedPorts)
        guard !portSet.isEmpty else { return [] }
        var ownersByPort: [Int: [(Int32, String)]] = [:]
        for node in groups.flatMap(\.trees).flatMap(\.allNodes) where !excludingPIDs.contains(node.pid) {
            for sock in node.listeningSockets where portSet.contains(sock.port) {
                ownersByPort[sock.port, default: []].append((node.pid, node.name))
            }
        }
        return ownersByPort.keys.sorted().map { port in
            let entries = ownersByPort[port] ?? []
            let pids = Array(Set(entries.map(\.0))).sorted()
            let names = Array(Set(entries.map(\.1))).sorted()
            return PortConflictInfo(port: port, pids: pids, processNames: names)
        }
    }

    public static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    public static func matchesExternal(tree: ProcessTree, definition: ServiceDefinition) -> Bool {
        let normalizedSvcCWD = canonicalPath(definition.cwd)
        let rootCWD = tree.root.cwd.map { canonicalPath($0) }
        return matchesExternal(
            tree: tree,
            definition: definition,
            normalizedServiceCWD: normalizedSvcCWD,
            normalizedRootCWD: rootCWD
        )
    }

    static func matchesExternal(
        tree: ProcessTree,
        definition: ServiceDefinition,
        normalizedServiceCWD: String,
        normalizedRootCWD: String?
    ) -> Bool {
        guard normalizedRootCWD == normalizedServiceCWD, !definition.command.isEmpty else { return false }

        let expectedExeBase = PathString.lastComponent(definition.command[0])
        let rootArgs = tree.root.arguments
        if !rootArgs.isEmpty {
            let actualExeBase = tree.root.executablePath.map(PathString.lastComponent)
                ?? PathString.lastComponent(rootArgs[0])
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

    private static func formatConflictDetail(_ conflicts: [PortConflictInfo]) -> String {
        conflicts.map { "port \($0.port) held by \($0.processNames.joined(separator: ",")) (pid \($0.pids))" }
            .joined(separator: "; ")
    }
}
