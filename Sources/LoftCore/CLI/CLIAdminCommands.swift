import Foundation

public struct FreshScanEnvironment {
    public let snapshot: ScanSnapshot
    public let config: LoftConfig
    public let services: [ServiceDefinition]
    public let pidStates: [String: RuntimePidState]
    public let launchdSnapshot: LaunchdSnapshot
    public let daemonOnline: Bool
}

private struct StopTargetResolution {
    let env: FreshScanEnvironment
    let hit: ResolvedTarget
    let earlyResult: CLIExecutionResult?
}

private extension CLIApplication {
    static func reconcileStopTarget(
        _ target: String,
        opts: StopCommandOptions,
        json: Bool,
        ctx: CLIRuntimeContext
    ) async throws -> StopTargetResolution {
        var env = try await scanFresh(context: ctx)
        var targets = try TargetResolver.resolve(
            target: opts.target,
            snapshot: env.snapshot,
            services: env.services,
            destructive: true
        )
        var hit = targets[0]
        if let svc = hit.serviceDefinition {
            let reconciled = try ctx.launchAgentManager.reconcilePendingTransition(
                serviceId: svc.id,
                serviceStore: ctx.serviceStore
            )
            if case let .partialRecovery(_, msg) = reconciled {
                throw LoftError(code: .indeterminate, message: msg)
            }
            if case .recovered = reconciled {
                env = try await scanFresh(context: ctx)
                targets = try TargetResolver.resolve(
                    target: opts.target,
                    snapshot: env.snapshot,
                    services: env.services,
                    destructive: true
                )
                hit = targets[0]
            }
        }
        if let svc = hit.serviceDefinition, svc.mode == .launchd, opts.singlePid == nil {
            if !opts.dryRun {
                let inspector = ctx.launchdInspector
                try ctx.launchAgentManager.stop(service: svc, snapshot: env.launchdSnapshot) {
                    inspector.refresh(queryPrintForRunning: false, bypassPlistCache: true)
                }
            }
            let data = ["status": opts.dryRun ? "dryRun" : "stopped", "target": hit.targetLabel]
            let out = json
                ? CLIJSON.encodeEnvelope(command: "stop", data: data, date: ctx.clock.nowDate())
                : "Stopped LaunchAgent '\(svc.id)'.\n"
            return StopTargetResolution(env: env, hit: hit, earlyResult: CLIExecutionResult(exitCode: 0, stdout: out))
        }
        return StopTargetResolution(env: env, hit: hit, earlyResult: nil)
    }
}

extension CLIApplication {
    static func runStop(
        _ opts: StopCommandOptions,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        let prepared = try await reconcileStopTarget(opts.target, opts: opts, json: json, ctx: context)
        if let earlyResult = prepared.earlyResult {
            return earlyResult
        }
        let hit = prepared.hit
        let stopLease: StopLease? = (!opts.dryRun && opts.singlePid == nil && hit.serviceDefinition?.mode == .loft)
            ? hit.serviceDefinition.flatMap {
                try? context.runner.markStopping(serviceId: $0.id, matchingTrees: hit.trees)
            }
            : nil

        let scope: CloseScope = opts.singlePid.map { .singlePid($0) } ?? .tree
        let outcome: CloseOutcome
        do {
            outcome = try await context.terminator.stop(
                group: hit.group,
                trees: hit.trees,
                scope: scope,
                targetLabel: hit.targetLabel,
                config: prepared.env.config.termination,
                timeoutOverrideSec: opts.timeoutSec,
                dryRun: opts.dryRun
            )
        } catch {
            context.runner.finalizeStopping(lease: stopLease, stopped: false)
            throw error
        }
        let didStop: Bool = if case .stopped = outcome { true } else { false }
        context.runner.finalizeStopping(lease: stopLease, stopped: didStop)
        return try formatStopOutcome(outcome, json: json, date: context.clock.nowDate())
    }

    private static func formatStopOutcome(
        _ outcome: CloseOutcome,
        json: Bool,
        date: Date
    ) throws -> CLIExecutionResult {
        switch outcome {
        case let .stopped(pids):
            let out = json
                ? CLIJSON.encodeEnvelope(command: "stop", data: ["stoppedPIDs": pids], date: date)
                : "Stopped pid(s): \(pids)\n"
            return CLIExecutionResult(exitCode: 0, stdout: out)
        case let .dryRun(plan):
            let out = json
                ? CLIJSON.encodeEnvelope(command: "stop", data: plan, date: date)
                : "Dry run would signal pid(s): \(plan.orderedNodes.map(\.pid))\n"
            return CLIExecutionResult(exitCode: 0, stdout: out)
        case let .portReassigned(port, owners):
            throw LoftError(
                code: .portReassigned,
                message: "Original exited, but port \(port) was reassigned to pid(s) \(owners)."
            )
        case let .gracefulTimeout(token, surviving):
            let data = StopTimeoutData(
                forceToken: token.tokenId,
                survivingPIDs: surviving,
                expiresAtEpochSec: token.expiresAtEpochSec
            )
            let errBody = CLIErrorBody(
                code: LoftErrorCode.gracefulTimeout.rawValue,
                message: "Surviving pid(s) \(surviving); run: loft kill --force-token \(token.tokenId) --yes"
            )
            if json {
                let env = CLIEnvelope(ok: false, command: "stop", generatedAt: date, data: data, error: errBody)
                let encoded = (try? CLIJSON.makeEncoder().encode(env)).flatMap {
                    String(data: $0, encoding: .utf8)
                } ?? "{}"
                return CLIExecutionResult(exitCode: 4, stdout: encoded + "\n")
            }
            return CLIExecutionResult(exitCode: 4, stderr: errBody.message + "\n")
        }
    }

    static func runKill(
        token: String,
        target: String?,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        let outcome = try await context.terminator.redeemForceToken(tokenId: token, expectedTargetLabel: target)
        switch outcome {
        case let .killed(killedPIDs, alreadyExited):
            let payload = ["killedPIDs": killedPIDs, "alreadyExitedPIDs": alreadyExited]
            let out = json
                ? CLIJSON.encodeEnvelope(command: "kill", data: payload, date: context.clock.nowDate())
                : "Sent SIGKILL to pid(s): \(killedPIDs)\n"
            return CLIExecutionResult(exitCode: 0, stdout: out)
        case let .survivingAfterKill(pids):
            throw LoftError(code: .runtimeError, message: "Process(es) survived SIGKILL: \(pids)")
        }
    }

    static func runCaddyStatus(json: Bool, context: CLIRuntimeContext) async throws -> CLIExecutionResult {
        let config = try context.configStore.load()
        let caddyPorts = await context.scanCoordinator.quickCaddyListeningPorts()
        let status = await context.caddyClient.fetchStatus(config: config.caddy, caddyListeningPorts: caddyPorts)
        let out = json
            ? CLIJSON.encodeEnvelope(
                command: "caddy status",
                data: status,
                date: context.clock.nowDate()
            )
            : CLIOutputFormatter.formatCaddyStatus(status)
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    static func runCaddyRoutes(
        portFilter: Int?,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        let config = try context.configStore.load()
        let caddyPorts = await context.scanCoordinator.quickCaddyListeningPorts()
        let status = await context.caddyClient.fetchStatus(config: config.caddy, caddyListeningPorts: caddyPorts)
        let routes = status.routes.filter { route in
            portFilter == nil || route.upstreamPort == portFilter
        }
        let out = json
            ? CLIJSON.encodeEnvelope(command: "caddy routes", data: routes, date: context.clock.nowDate())
            : CLIOutputFormatter.formatCaddyRoutes(routes)
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    static func runConfigCommand(
        _ command: CLICommand,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        switch command {
        case .configPath:
            let report = context.paths.pathReport()
            let out = json
                ? CLIJSON.encodeEnvelope(command: "config path", data: report, date: context.clock.nowDate())
                : report.keys.sorted().map { "\($0): \(report[$0] ?? "")" }.joined(separator: "\n") + "\n"
            return CLIExecutionResult(exitCode: 0, stdout: out)
        case .configShow:
            let cfg = try context.configStore.load()
            let out = CLIJSON.encodeEnvelope(command: "config show", data: cfg, date: context.clock.nowDate())
            return CLIExecutionResult(exitCode: 0, stdout: out)
        case let .configGet(key):
            let val = try context.configStore.getValue(key: key)
            let out = json
                ? CLIJSON.encodeEnvelope(command: "config get", data: ["key": key, "value": val])
                : "\(val)\n"
            return CLIExecutionResult(exitCode: 0, stdout: out)
        case let .configSet(key, rawValue):
            let updated = try context.configStore.setValue(key: key, rawValue: rawValue)
            if await context.socketClient.ping() {
                _ = try? await context.socketClient.send(
                    request: ControlRequest(method: "config.reload"),
                    isMutation: false,
                    gracefulTimeoutSec: 3
                )
            }
            let out = json
                ? CLIJSON.encodeEnvelope(command: "config set", data: updated, date: context.clock.nowDate())
                : "Updated \(key).\n"
            return CLIExecutionResult(exitCode: 0, stdout: out)
        case .configReset:
            let def = try context.configStore.reset()
            let out = json
                ? CLIJSON.encodeEnvelope(command: "config reset", data: def, date: context.clock.nowDate())
                : "Reset config.json to defaults.\n"
            return CLIExecutionResult(exitCode: 0, stdout: out)
        default:
            throw LoftError(code: .invalidArgs, message: "Invalid config command.")
        }
    }

    static func runDoctor(json: Bool, context: CLIRuntimeContext) async throws -> CLIExecutionResult {
        var issues: [String] = []
        let sockPath = context.paths.socketURL.path
        let sockBytes = sockPath.utf8.count
        let sockValid = sockBytes <= ConfigPaths.maxSunPathUTF8Bytes
        if !sockValid { issues.append("Socket path exceeds 103 UTF-8 bytes (\(sockBytes)).") }

        let env = try await scanFresh(context: context, checkDaemon: true)
        if !env.snapshot.coverage.isComplete { issues.append("Process scan coverage is incomplete.") }

        let pending = ((try? FileManager.default.contentsOfDirectory(
            at: context.paths.runtimeDir,
            includingPropertiesForKeys: nil
        )) ?? []).map(\.lastPathComponent).filter { $0.hasPrefix("transition-") }
        if !pending.isEmpty { issues.append("Pending transition files: \(pending.joined(separator: ", ")).") }

        let report = DoctorReport(
            healthy: issues.isEmpty,
            socketPath: sockPath,
            socketPathUTF8Bytes: sockBytes,
            socketPathValid: sockValid,
            daemonOnline: env.daemonOnline,
            scanComplete: env.snapshot.coverage.isComplete,
            caddyReachable: env.snapshot.caddyStatus.reachable,
            pendingTransitions: pending,
            issues: issues
        )
        let out = json
            ? CLIJSON.encodeEnvelope(command: "doctor", data: report, date: context.clock.nowDate())
            : "healthy=\(report.healthy) daemon=\(report.daemonOnline) socketBytes=\(sockBytes)/103\n"
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }
}
