import Darwin
import Foundation

public struct SafeTerminator: Sendable {
    public static let systemBinaryPrefixes = [
        "/System/", "/usr/bin/", "/usr/sbin/", "/usr/libexec/", "/bin/", "/sbin/", "/Library/Apple/"
    ]

    private let paths: ConfigPaths
    private let signaler: any ProcessSignaling
    private let identityChecker: any ProcessIdentityChecking
    private let clock: any ClockProviding
    private let currentUID: UInt32
    private let selfPID: Int32
    private let pollIntervalNs: UInt64
    private let tokenTTLSeconds: TimeInterval

    public init(
        paths: ConfigPaths,
        signaler: any ProcessSignaling = SystemProcessSignalAdapter(),
        identityChecker: any ProcessIdentityChecking = SystemProcessSignalAdapter(),
        clock: any ClockProviding = SystemClock(),
        currentUID: UInt32 = getuid(),
        selfPID: Int32 = ProcessInfo.processInfo.processIdentifier,
        pollIntervalNs: UInt64 = 200_000_000,
        tokenTTLSeconds: TimeInterval = 120
    ) {
        self.paths = paths
        self.signaler = signaler
        self.identityChecker = identityChecker
        self.clock = clock
        self.currentUID = currentUID
        self.selfPID = selfPID
        self.pollIntervalNs = pollIntervalNs
        self.tokenTTLSeconds = tokenTTLSeconds
    }

    public func buildPlan(
        group: ServiceGroup,
        trees: [ProcessTree],
        scope: CloseScope,
        targetLabel: String,
        config: TerminationConfig
    ) throws -> ClosePlan {
        guard currentUID != 0 else {
            throw LoftError(code: .targetProtected, message: "Refusing process termination as root user (uid 0).")
        }
        switch scope {
        case let .singlePid(pid):
            return try buildSinglePidPlan(
                group: group,
                trees: trees,
                pid: pid,
                targetLabel: targetLabel,
                config: config
            )
        case .tree:
            return try buildTreePlan(trees: trees, targetLabel: targetLabel, config: config)
        }
    }

    public func stop(
        group: ServiceGroup,
        trees: [ProcessTree],
        scope: CloseScope = .tree,
        targetLabel: String,
        config: TerminationConfig,
        timeoutOverrideSec: Int? = nil,
        dryRun: Bool = false
    ) async throws -> CloseOutcome {
        let plan = try buildPlan(group: group, trees: trees, scope: scope, targetLabel: targetLabel, config: config)
        if dryRun { return .dryRun(plan: plan) }

        let (signaledPIDs, lockedNodes) = try sendGracefulSignals(for: plan.orderedNodes)
        let timeoutSec = max(1, min(30, timeoutOverrideSec ?? config.gracefulTimeoutSec))
        let deadlineNs = clock.nowUptimeNs() + UInt64(timeoutSec) * 1_000_000_000
        let poll = try await waitForTermination(
            targets: lockedNodes,
            deadlineNs: deadlineNs,
            intervalNs: pollIntervalNs
        )
        if poll.surviving.isEmpty {
            if let reassigned = checkPortReassignment(lockedPorts: plan.lockedPorts, lockedNodes: lockedNodes) {
                return reassigned
            }
            return .stopped(signaledPIDs: signaledPIDs)
        }

        let token = try persistForceToken(targetLabel: targetLabel, scope: scope, surviving: poll.surviving)
        return .gracefulTimeout(token: token, survivingPIDs: poll.surviving.map(\.pid))
    }

    public func redeemForceToken(
        tokenId: String,
        expectedTargetLabel: String? = nil
    ) async throws -> ForceRedeemOutcome {
        guard currentUID != 0 else {
            throw LoftError(code: .targetProtected, message: "Refusing process termination as root user (uid 0).")
        }
        let token = try claimForceToken(tokenId: tokenId, expectedTargetLabel: expectedTargetLabel)
        var killedPIDs: [Int32] = []
        var alreadyExited: [Int32] = []
        var targetsToPoll: [LockedTargetNode] = []

        for target in token.survivingInstances {
            try validateForceTokenTarget(target)
            switch evaluateLiveIdentity(target) {
            case .exitedOrRecycled:
                alreadyExited.append(target.pid)
                continue
            case let .unverifiedExecutable(pid):
                throw LoftError(
                    code: .indeterminate,
                    message: "Refusing SIGKILL for pid \(pid): live executable identity could not be verified."
                )
            case .matched:
                break
            }
            let rc = signaler.sendSignal(SIGKILL, to: target.pid)
            if rc == ESRCH {
                alreadyExited.append(target.pid)
            } else if rc == 0 {
                killedPIDs.append(target.pid)
                targetsToPoll.append(target)
            } else {
                throw LoftError(
                    code: .runtimeError,
                    message: "Failed to send SIGKILL to pid \(target.pid): \(String(cString: strerror(rc)))"
                )
            }
        }

        let deadlineNs = clock.nowUptimeNs() + 1_000_000_000
        let poll = try await waitForTermination(
            targets: targetsToPoll,
            deadlineNs: deadlineNs,
            intervalNs: min(pollIntervalNs, 50_000_000)
        )
        if !poll.surviving.isEmpty {
            return .survivingAfterKill(survivingPIDs: poll.surviving.map(\.pid))
        }
        return .killed(killedPIDs: killedPIDs, alreadyExitedPIDs: alreadyExited)
    }

    private func buildTreePlan(
        trees: [ProcessTree],
        targetLabel: String,
        config: TerminationConfig
    ) throws -> ClosePlan {
        guard !trees.isEmpty else {
            throw LoftError(code: .notFound, message: "No live processes found for '\(targetLabel)'.")
        }
        var seen = Set<Int32>()
        var ordered: [LockedTargetNode] = []
        for tree in trees {
            if config.protectAppsAndSystem && tree.launchdStateUnknown {
                throw LoftError(
                    code: .targetProtected,
                    message: "Target '\(targetLabel)' has unknown launchd state and is protected."
                )
            }
            var nodesBottomUp: [ProcessNode] = []
            collectBottomUp(node: tree.root, into: &nodesBottomUp)
            for node in nodesBottomUp {
                try validateNodeProtection(node: node, protectAppsAndSystem: config.protectAppsAndSystem)
                if seen.insert(node.pid).inserted {
                    ordered.append(lockSpec(for: node))
                }
            }
        }
        return ClosePlan(targetLabel: targetLabel, scope: .tree, orderedNodes: ordered)
    }

    private func buildSinglePidPlan(
        group: ServiceGroup,
        trees: [ProcessTree],
        pid: Int32,
        targetLabel: String,
        config: TerminationConfig
    ) throws -> ClosePlan {
        guard group.section == .dev else {
            throw LoftError(
                code: .targetProtected,
                message: "--single-pid is only allowed on My Projects & Dev trees."
            )
        }
        for tree in trees {
            guard let node = tree.allNodes.first(where: { $0.pid == pid }) else { continue }
            guard node.pid != tree.root.pid, node.isLeaf else {
                throw LoftError(
                    code: .targetProtected,
                    message: "PID \(pid) is not a verified leaf child inside tree '\(targetLabel)'."
                )
            }
            guard node.role != .nonGuiLaunchdJobRoot else {
                throw LoftError(code: .targetProtected, message: "PID \(pid) belongs to LaunchAgent and is protected.")
            }
            try validateNodeProtection(node: node, protectAppsAndSystem: config.protectAppsAndSystem)
            return ClosePlan(targetLabel: targetLabel, scope: .singlePid(pid), orderedNodes: [lockSpec(for: node)])
        }
        throw LoftError(code: .notFound, message: "PID \(pid) does not belong to target '\(targetLabel)'.")
    }

    public static func isSystemBinaryPath(_ path: String) -> Bool {
        PathString.matchesAnyPrefixCaseInsensitive(path, prefixes: systemBinaryPrefixes)
    }

    private func validateNodeProtection(node: ProcessNode, protectAppsAndSystem: Bool) throws {
        if node.uid != currentUID {
            throw LoftError(code: .targetProtected, message: "PID \(node.pid) is owned by another UID.")
        }
        if node.pid <= 1 || node.pid == selfPID || node.role == .selfSupervisor {
            throw LoftError(code: .targetProtected, message: "PID \(node.pid) is Loft self or system init.")
        }
        if node.role == .launcherHost || node.role == .nonLauncherAppBundle {
            throw LoftError(code: .targetProtected, message: "PID \(node.pid) (\(node.name)) is a protected app/host.")
        }
        if protectAppsAndSystem {
            try validateProtectedExecutable(node: node)
        }
    }

    private func validateProtectedExecutable(node: ProcessNode) throws {
        if node.role == .nonGuiLaunchdJobRoot {
            throw LoftError(code: .targetProtected, message: "PID \(node.pid) is managed by LaunchAgent.")
        }
        guard let exe = node.executablePath, exe.hasPrefix("/") else {
            throw LoftError(code: .targetProtected, message: "PID \(node.pid) has unverified executable path.")
        }
        if let vnode = node.executableVnode {
            guard vnode.isUnlinked, vnode.inode != 0, vnode.ownerUID == currentUID else {
                throw LoftError(code: .targetProtected, message: "PID \(node.pid) has unverified executable path.")
            }
            if let regionPath = vnode.regionPath {
                if Self.isSystemBinaryPath(regionPath) {
                    throw LoftError(code: .targetProtected, message: "PID \(node.pid) runs a protected system binary.")
                }
                if PathString.isAppBundleExecutable(regionPath) {
                    let msg = "PID \(node.pid) (\(node.name)) is a protected app/host."
                    throw LoftError(code: .targetProtected, message: msg)
                }
            }
        }
        if Self.isSystemBinaryPath(exe) {
            throw LoftError(code: .targetProtected, message: "PID \(node.pid) runs a protected system binary.")
        }
    }

    private func validateForceTokenTarget(_ target: LockedTargetNode) throws {
        guard target.uid == currentUID, target.pid > 1, target.pid != selfPID else {
            throw LoftError(code: .targetProtected, message: "Refusing SIGKILL for protected target pid \(target.pid).")
        }
        let candidatePaths = [target.executablePath, target.executableVnode?.regionPath].compactMap { $0 }
        if candidatePaths.contains(where: PathString.isAppBundleExecutable) {
            throw LoftError(code: .targetProtected, message: "Refusing SIGKILL for protected app pid \(target.pid).")
        }
        if let vnode = target.executableVnode {
            guard vnode.isUnlinked, vnode.inode != 0, vnode.ownerUID == currentUID else {
                throw LoftError(code: .targetProtected, message: "PID \(target.pid) has unverified executable path.")
            }
            if candidatePaths.contains(where: Self.isSystemBinaryPath) {
                throw LoftError(code: .targetProtected, message: "PID \(target.pid) runs a protected system binary.")
            }
        }
    }

    private func collectBottomUp(node: ProcessNode, into out: inout [ProcessNode]) {
        for child in node.children {
            collectBottomUp(node: child, into: &out)
        }
        out.append(node)
    }

    private func lockSpec(for node: ProcessNode) -> LockedTargetNode {
        LockedTargetNode(
            pid: node.pid,
            startTimeEpochUs: node.startTimeEpochUs,
            uid: node.uid,
            executablePath: node.executablePath,
            executableVnode: node.executableVnode,
            listeningPorts: node.listeningSockets.map(\.port),
            name: node.name
        )
    }

    private func checkPortReassignment(lockedPorts: Set<Int>, lockedNodes: [LockedTargetNode]) -> CloseOutcome? {
        guard !lockedPorts.isEmpty else { return nil }
        let lockedPIDs = Set(lockedNodes.map(\.pid))
        let owners = identityChecker.activePortOwners(ports: lockedPorts)
        for port in lockedPorts.sorted() {
            let foreign = (owners[port] ?? []).subtracting(lockedPIDs)
            if !foreign.isEmpty {
                return .portReassigned(port: port, ownerPIDs: foreign.sorted())
            }
        }
        return nil
    }

    private func persistForceToken(
        targetLabel: String,
        scope: CloseScope,
        surviving: [LockedTargetNode]
    ) throws -> ForceCloseToken {
        let token = ForceCloseToken(
            savedTargetLabel: targetLabel,
            scope: scope,
            survivingInstances: surviving,
            expiresAtEpochSec: clock.nowDate().timeIntervalSince1970 + tokenTTLSeconds
        )
        let data = try JSONEncoder().encode(token)
        try FileLock.withLock(at: paths.tokensLockURL) {
            let dest = paths.tokensDir.appendingPathComponent("\(ConfigPaths.sanitizeFilename(token.tokenId)).json")
            try AtomicFileWriter.write(data, to: dest, permissions: 0o600)
        }
        return token
    }

    private func claimForceToken(tokenId: String, expectedTargetLabel: String?) throws -> ForceCloseToken {
        let cleanId = ConfigPaths.sanitizeFilename(tokenId)
        let tokenURL = paths.tokensDir.appendingPathComponent("\(cleanId).json")
        return try FileLock.withLock(at: paths.tokensLockURL) {
            guard FileManager.default.fileExists(atPath: tokenURL.path) else {
                throw LoftError(code: .notFound, message: "Force token '\(tokenId)' not found.")
            }
            let data = try Data(contentsOf: tokenURL)
            var token = try JSONDecoder().decode(ForceCloseToken.self, from: data)
            if token.consumed {
                throw LoftError(code: .invalidArgs, message: "Force token '\(tokenId)' was already consumed.")
            }
            if clock.nowDate().timeIntervalSince1970 > token.expiresAtEpochSec {
                throw LoftError(code: .invalidArgs, message: "Force token '\(tokenId)' has expired.")
            }
            if let expectedTargetLabel, !expectedTargetLabel.isEmpty, expectedTargetLabel != token.savedTargetLabel {
                throw LoftError(
                    code: .invalidArgs,
                    message: "Token belongs to '\(token.savedTargetLabel)', not '\(expectedTargetLabel)'."
                )
            }
            token.consumed = true
            let updated = try JSONEncoder().encode(token)
            try AtomicFileWriter.write(updated, to: tokenURL, permissions: 0o600)
            return token
        }
    }
}

private extension SafeTerminator {
    enum LiveIdentityStatus {
        case matched(upgradedVnode: ExecutableVnodeIdentity?)
        case exitedOrRecycled
        case unverifiedExecutable(pid: Int32)
    }

    func evaluateLiveIdentity(_ target: LockedTargetNode) -> LiveIdentityStatus {
        guard let live = identityChecker.liveIdentity(pid: target.pid) else { return .exitedOrRecycled }
        guard live.startTimeEpochUs == target.startTimeEpochUs, live.uid == target.uid else {
            return .exitedOrRecycled
        }
        guard matchesLiveExecutable(target: target, live: live) else {
            return .unverifiedExecutable(pid: target.pid)
        }
        return .matched(upgradedVnode: target.executableVnode ?? live.executableVnode)
    }

    func isSafeLiveUnlinkedVnode(_ vnode: ExecutableVnodeIdentity, expectedUID: UInt32) -> Bool {
        guard vnode.isUnlinked, vnode.inode != 0, vnode.ownerUID == expectedUID else { return false }
        if let region = vnode.regionPath,
           Self.isSystemBinaryPath(region) || PathString.isAppBundleExecutable(region) {
            return false
        }
        return true
    }

    func matchesLiveExecutable(target: LockedTargetNode, live: LiveProcessIdentity) -> Bool {
        if let expectedVnode = target.executableVnode {
            guard expectedVnode.isUnlinked,
                  expectedVnode.inode != 0,
                  let liveVnode = live.executableVnode,
                  isSafeLiveUnlinkedVnode(liveVnode, expectedUID: expectedVnode.ownerUID),
                  liveVnode.device == expectedVnode.device,
                  liveVnode.inode == expectedVnode.inode else {
                return false
            }
            return live.executablePath == target.executablePath
        }
        if let expectedExe = target.executablePath {
            if let liveVnode = live.executableVnode,
               !isSafeLiveUnlinkedVnode(liveVnode, expectedUID: target.uid) {
                return false
            }
            return live.executablePath == expectedExe
        }
        return live.executablePath == nil && live.executableVnode == nil
    }

    func upgradedTarget(_ target: LockedTargetNode, vnode: ExecutableVnodeIdentity?) -> LockedTargetNode {
        guard target.executableVnode == nil, let vnode else { return target }
        return LockedTargetNode(
            pid: target.pid,
            startTimeEpochUs: target.startTimeEpochUs,
            uid: target.uid,
            executablePath: target.executablePath,
            executableVnode: vnode,
            listeningPorts: target.listeningPorts,
            name: target.name
        )
    }

    func sendGracefulSignals(
        for targets: [LockedTargetNode]
    ) throws -> (signaledPIDs: [Int32], lockedNodes: [LockedTargetNode]) {
        var signaledPIDs: [Int32] = []
        var lockedNodes: [LockedTargetNode] = []
        for target in targets {
            let lockedTarget: LockedTargetNode
            switch evaluateLiveIdentity(target) {
            case .exitedOrRecycled:
                continue
            case let .unverifiedExecutable(pid):
                throw LoftError(
                    code: .indeterminate,
                    message: "Refusing to signal pid \(pid): live executable identity could not be verified."
                )
            case let .matched(upgradedVnode):
                lockedTarget = upgradedTarget(target, vnode: upgradedVnode)
            }
            lockedNodes.append(lockedTarget)
            let rc = signaler.sendSignal(SIGTERM, to: lockedTarget.pid)
            if rc == 0 {
                signaledPIDs.append(lockedTarget.pid)
            } else if rc != ESRCH {
                throw LoftError(
                    code: .runtimeError,
                    message: "Failed to send SIGTERM to pid \(lockedTarget.pid): \(String(cString: strerror(rc)))"
                )
            }
        }
        return (signaledPIDs, lockedNodes)
    }

    func waitForTermination(
        targets: [LockedTargetNode],
        deadlineNs: UInt64,
        intervalNs: UInt64
    ) async throws -> (surviving: [LockedTargetNode], unverifiedPIDs: [Int32]) {
        var poll = inspectSurviving(in: targets)
        while (!poll.surviving.isEmpty || !poll.unverifiedPIDs.isEmpty) && clock.nowUptimeNs() < deadlineNs {
            try await clock.sleep(nanoseconds: intervalNs)
            poll = inspectSurviving(in: targets)
        }
        if !poll.unverifiedPIDs.isEmpty {
            throw LoftError(
                code: .indeterminate,
                message: "Cannot confirm exit for pid(s) \(poll.unverifiedPIDs): executable identity unverified."
            )
        }
        return poll
    }

    func inspectSurviving(in targets: [LockedTargetNode]) -> (surviving: [LockedTargetNode], unverifiedPIDs: [Int32]) {
        var surviving: [LockedTargetNode] = []
        var unverified: [Int32] = []
        for target in targets {
            switch evaluateLiveIdentity(target) {
            case let .matched(upgradedVnode):
                surviving.append(upgradedTarget(target, vnode: upgradedVnode))
            case let .unverifiedExecutable(pid):
                unverified.append(pid)
            case .exitedOrRecycled:
                break
            }
        }
        return (surviving, unverified)
    }
}
