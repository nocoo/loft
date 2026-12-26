import Foundation

public struct CleanItemOutcome: Codable, Equatable, Sendable {
    public let projectKey: String
    public let rootPID: Int32
    public let ageSeconds: TimeInterval
    public let idleSeconds: TimeInterval?
    public let ports: [Int]
    public let status: String
    public let forceToken: String?
    public let survivingPIDs: [Int32]
    public let message: String?

    public init(
        projectKey: String,
        rootPID: Int32,
        ageSeconds: TimeInterval,
        idleSeconds: TimeInterval? = nil,
        ports: [Int],
        status: String,
        forceToken: String? = nil,
        survivingPIDs: [Int32] = [],
        message: String? = nil
    ) {
        self.projectKey = projectKey
        self.rootPID = rootPID
        self.ageSeconds = ageSeconds
        self.idleSeconds = idleSeconds
        self.ports = ports
        self.status = status
        self.forceToken = forceToken
        self.survivingPIDs = survivingPIDs
        self.message = message
    }
}

public struct CleanResultData: Codable, Equatable, Sendable {
    public let dryRun: Bool
    public let byUptime: Bool
    public let totalCandidates: Int
    public let stoppedCount: Int
    public let timeoutCount: Int
    public let reassignedCount: Int
    public let skippedCount: Int
    public let failedCount: Int
    public let items: [CleanItemOutcome]
}

private struct CleanTarget {
    let group: ServiceGroup
    let tree: ProcessTree
    let ageSeconds: TimeInterval
    let idleSeconds: TimeInterval?
}

private struct CleanRunSpec {
    let byUptime: Bool
    let thresholdSec: TimeInterval
    let termination: TerminationConfig
    let context: CLIRuntimeContext
}

extension CLIApplication {
    static func previewCleanDirect(
        thresholdSec: TimeInterval,
        context: CLIRuntimeContext
    ) async throws -> (result: CleanResultData, targets: Set<CleanTargetIdentity>) {
        var opts = CleanCommandOptions()
        opts.agentIdleSec = thresholdSec
        opts.dryRun = true
        let env = try await scanFresh(context: context, checkDaemon: true)
        let daemonHistory = try await resolveCleanHistory(
            opts: opts,
            env: env,
            thresholdSec: thresholdSec,
            context: context
        )
        let candidates = selectCleanCandidates(
            env: env,
            history: daemonHistory,
            opts: opts,
            thresholdSec: thresholdSec,
            nowDate: context.clock.nowDate()
        )
        let targets = Set(candidates.map {
            CleanTargetIdentity(
                projectKey: $0.group.projectKey,
                rootPID: $0.tree.root.pid,
                rootStartTimeEpochUs: $0.tree.root.startTimeEpochUs
            )
        })
        return (dryRunPayload(candidates: candidates, byUptime: false), targets)
    }

    static func runCleanDirect(
        _ opts: CleanCommandOptions,
        context: CLIRuntimeContext
    ) async throws -> CleanResultData {
        let env = try await scanFresh(context: context, checkDaemon: true)
        let thresholdSec = opts.agentIdleSec ?? 4 * 3600
        let daemonHistory = try await resolveCleanHistory(
            opts: opts,
            env: env,
            thresholdSec: thresholdSec,
            context: context
        )
        let candidates = selectCleanCandidates(
            env: env,
            history: daemonHistory,
            opts: opts,
            thresholdSec: thresholdSec,
            nowDate: context.clock.nowDate()
        )
        return opts.dryRun
            ? dryRunPayload(candidates: candidates, byUptime: opts.byUptime)
            : try await executeCleanTargets(
                candidates,
                opts: opts,
                thresholdSec: thresholdSec,
                termination: env.config.termination,
                context: context
            )
    }

    static func runClean(
        _ opts: CleanCommandOptions,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        let payload = try await runCleanDirect(opts, context: context)
        return formatCleanResult(payload, json: json, date: context.clock.nowDate())
    }

    private static func resolveCleanHistory(
        opts: CleanCommandOptions,
        env: FreshScanEnvironment,
        thresholdSec: TimeInterval,
        context: CLIRuntimeContext
    ) async throws -> DaemonHistorySnapshot? {
        if opts.byUptime { return nil }
        guard env.daemonOnline, let history = await fetchDaemonHistory(context: context) else {
            throw LoftError(
                code: .insufficientHistory,
                message: "Loft.app continuous idle history unavailable; pass --by-uptime to clean by age."
            )
        }
        if history.monitoringSeconds < thresholdSec {
            throw LoftError(
                code: .insufficientHistory,
                message: "Insufficient monitoring history (\(Int(history.monitoringSeconds))s < \(Int(thresholdSec))s)."
            )
        }
        return history
    }

    private static func dryRunPayload(candidates: [CleanTarget], byUptime: Bool) -> CleanResultData {
        let items = candidates.map {
            CleanItemOutcome(
                projectKey: $0.group.projectKey,
                rootPID: $0.tree.root.pid,
                ageSeconds: $0.ageSeconds,
                idleSeconds: $0.idleSeconds,
                ports: $0.tree.listeningSockets.map(\.port),
                status: "dryRun"
            )
        }
        return CleanResultData(
            dryRun: true,
            byUptime: byUptime,
            totalCandidates: items.count,
            stoppedCount: 0,
            timeoutCount: 0,
            reassignedCount: 0,
            skippedCount: 0,
            failedCount: 0,
            items: items
        )
    }

    private static func selectCleanCandidates(
        env: FreshScanEnvironment,
        history: DaemonHistorySnapshot?,
        opts: CleanCommandOptions,
        thresholdSec: TimeInterval,
        nowDate: Date
    ) -> [CleanTarget] {
        let nowUs = Int64(nowDate.timeIntervalSince1970 * 1_000_000)
        var idleMap: [ProcessIdentity: TreeIdleHistory] = [:]
        for item in history?.idleHistories ?? [] {
            idleMap[ProcessIdentity(pid: item.rootPID, startTimeEpochUs: item.rootStartTimeEpochUs)] = item
        }
        var results: [CleanTarget] = []
        for group in env.snapshot.groups where group.section == .dev {
            for tree in group.trees where tree.origin.kind == .codingAgent {
                if let allowed = opts.allowedTargets {
                    let identity = CleanTargetIdentity(
                        projectKey: group.projectKey,
                        rootPID: tree.root.pid,
                        rootStartTimeEpochUs: tree.root.startTimeEpochUs
                    )
                    if !allowed.contains(identity) { continue }
                }
                let ageSec = Double(max(0, nowUs - tree.root.startTimeEpochUs)) / 1_000_000
                if opts.byUptime {
                    if ageSec >= thresholdSec {
                        results.append(CleanTarget(group: group, tree: tree, ageSeconds: ageSec, idleSeconds: nil))
                    }
                    continue
                }
                let key = ProcessIdentity(pid: tree.root.pid, startTimeEpochUs: tree.root.startTimeEpochUs)
                if let idle = idleMap[key], idle.idleSeconds >= thresholdSec {
                    let cand = CleanTarget(
                        group: group,
                        tree: tree,
                        ageSeconds: ageSec,
                        idleSeconds: idle.idleSeconds
                    )
                    results.append(cand)
                }
            }
        }
        return results
    }

    private static func executeCleanTargets(
        _ targets: [CleanTarget],
        opts: CleanCommandOptions,
        thresholdSec: TimeInterval,
        termination: TerminationConfig,
        context: CLIRuntimeContext
    ) async throws -> CleanResultData {
        let spec = CleanRunSpec(
            byUptime: opts.byUptime,
            thresholdSec: thresholdSec,
            termination: termination,
            context: context
        )
        var items: [CleanItemOutcome] = []
        var counts = (stopped: 0, timeout: 0, reassigned: 0)
        var extra = (skipped: 0, failed: 0)

        for target in targets {
            let outcome = await stopSingleCleanTarget(target, spec: spec)
            items.append(outcome)
            switch outcome.status {
            case "stopped": counts.stopped += 1
            case "gracefulTimeout": counts.timeout += 1
            case "portReassigned": counts.reassigned += 1
            case "skippedActive": extra.skipped += 1
            default: extra.failed += 1
            }
        }

        return CleanResultData(
            dryRun: false,
            byUptime: opts.byUptime,
            totalCandidates: targets.count,
            stoppedCount: counts.stopped,
            timeoutCount: counts.timeout,
            reassignedCount: counts.reassigned,
            skippedCount: extra.skipped,
            failedCount: extra.failed,
            items: items
        )
    }

    private static func reverifyTarget(_ target: CleanTarget, spec: CleanRunSpec) async -> CleanTarget? {
        guard let freshEnv = try? await scanFresh(context: spec.context, noCaddy: true) else { return nil }
        let matched = freshEnv.snapshot.groups
            .filter { $0.section == .dev && $0.projectKey == target.group.projectKey }
            .flatMap { grp in grp.trees.map { (grp, $0) } }
            .first {
                $0.1.origin.kind == .codingAgent
                    && $0.1.root.pid == target.tree.root.pid
                    && $0.1.root.startTimeEpochUs == target.tree.root.startTimeEpochUs
            }
        guard let (freshGroup, freshTree) = matched else { return nil }
        if !spec.byUptime {
            guard let refreshed = await fetchDaemonHistory(context: spec.context) else { return nil }
            let liveIdle = refreshed.idleHistories.first {
                $0.rootPID == freshTree.root.pid && $0.rootStartTimeEpochUs == freshTree.root.startTimeEpochUs
            }
            guard let liveIdle, liveIdle.idleSeconds >= spec.thresholdSec else { return nil }
            return CleanTarget(
                group: freshGroup,
                tree: freshTree,
                ageSeconds: target.ageSeconds,
                idleSeconds: liveIdle.idleSeconds
            )
        }
        return CleanTarget(group: freshGroup, tree: freshTree, ageSeconds: target.ageSeconds, idleSeconds: nil)
    }

    private static func stopSingleCleanTarget(_ target: CleanTarget, spec: CleanRunSpec) async -> CleanItemOutcome {
        let ports = target.tree.listeningSockets.map(\.port)
        guard let verified = await reverifyTarget(target, spec: spec) else {
            return CleanItemOutcome(
                projectKey: target.group.projectKey,
                rootPID: target.tree.root.pid,
                ageSeconds: target.ageSeconds,
                idleSeconds: target.idleSeconds,
                ports: ports,
                status: "skippedActive",
                message: "Tree became active or changed ownership before termination."
            )
        }
        do {
            let res = try await spec.context.terminator.stop(
                group: verified.group,
                trees: [verified.tree],
                scope: .tree,
                targetLabel: "pid:\(verified.tree.root.pid)",
                config: spec.termination
            )
            return outcomeFromStop(res, target: verified, ports: verified.tree.listeningSockets.map(\.port))
        } catch {
            return CleanItemOutcome(
                projectKey: target.group.projectKey,
                rootPID: target.tree.root.pid,
                ageSeconds: target.ageSeconds,
                idleSeconds: target.idleSeconds,
                ports: ports,
                status: "failed",
                message: error.localizedDescription
            )
        }
    }

    private static func outcomeFromStop(
        _ res: CloseOutcome,
        target: CleanTarget,
        ports: [Int]
    ) -> CleanItemOutcome {
        switch res {
        case .stopped, .dryRun:
            return CleanItemOutcome(
                projectKey: target.group.projectKey,
                rootPID: target.tree.root.pid,
                ageSeconds: target.ageSeconds,
                idleSeconds: target.idleSeconds,
                ports: ports,
                status: "stopped"
            )
        case let .gracefulTimeout(token, surviving):
            return CleanItemOutcome(
                projectKey: target.group.projectKey,
                rootPID: target.tree.root.pid,
                ageSeconds: target.ageSeconds,
                idleSeconds: target.idleSeconds,
                ports: ports,
                status: "gracefulTimeout",
                forceToken: token.tokenId,
                survivingPIDs: surviving,
                message: "Run loft kill --force-token \(token.tokenId) --yes"
            )
        case let .portReassigned(port, owners):
            return CleanItemOutcome(
                projectKey: target.group.projectKey,
                rootPID: target.tree.root.pid,
                ageSeconds: target.ageSeconds,
                idleSeconds: target.idleSeconds,
                ports: ports,
                status: "portReassigned",
                message: "Port \(port) reassigned to pid(s) \(owners)."
            )
        }
    }

    private static func formatCleanResult(_ payload: CleanResultData, json: Bool, date: Date) -> CLIExecutionResult {
        let errorCode: LoftErrorCode?
        if payload.dryRun || (payload.timeoutCount == 0 && payload.reassignedCount == 0 && payload.failedCount == 0) {
            errorCode = nil
        } else if payload.timeoutCount > 0 && payload.reassignedCount == 0 && payload.failedCount == 0 {
            errorCode = .gracefulTimeout
        } else if payload.reassignedCount > 0 && payload.timeoutCount == 0 && payload.failedCount == 0 {
            errorCode = .portReassigned
        } else {
            errorCode = .runtimeError
        }

        guard let errorCode else {
            let text = "Cleaned \(payload.stoppedCount)/\(payload.totalCandidates) "
                + "coding-agent tree(s) (dryRun=\(payload.dryRun), skipped=\(payload.skippedCount)).\n"
            let out = json ? CLIJSON.encodeEnvelope(command: "clean", data: payload, date: date) : text
            return CLIExecutionResult(exitCode: 0, stdout: out)
        }

        let summary = "Clean completed with stopped=\(payload.stoppedCount), timeout=\(payload.timeoutCount), "
            + "reassigned=\(payload.reassignedCount), failed=\(payload.failedCount)."
        let errBody = CLIErrorBody(code: errorCode.rawValue, message: summary)
        let exitCode = LoftError.defaultExitCode(for: errorCode)
        if json {
            let env = CLIEnvelope(ok: false, command: "clean", generatedAt: date, data: payload, error: errBody)
            let encoded = (try? CLIJSON.makeEncoder().encode(env)).flatMap {
                String(data: $0, encoding: .utf8)
            } ?? "{}"
            return CLIExecutionResult(exitCode: exitCode, stdout: encoded + "\n")
        }
        return CLIExecutionResult(exitCode: exitCode, stderr: summary + "\n")
    }
}
