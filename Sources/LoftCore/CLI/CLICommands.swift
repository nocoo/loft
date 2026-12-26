import Darwin
import Foundation

public struct ListResultData: Encodable {
    public let coverage: ScanCoverage
    public let groups: [ServiceGroup]
    public let alerts: [AlertItem]
    public let caddy: CaddyStatus
}

public struct InspectResultData: Encodable {
    public let coverage: ScanCoverage
    public let targets: [ResolvedTarget]
}

public struct StopTimeoutData: Encodable {
    public let forceToken: String
    public let survivingPIDs: [Int32]
    public let expiresAtEpochSec: TimeInterval
}

public struct DoctorReport: Codable, Equatable, Sendable {
    public let healthy: Bool
    public let socketPath: String
    public let socketPathUTF8Bytes: Int
    public let socketPathValid: Bool
    public let daemonOnline: Bool
    public let scanComplete: Bool
    public let caddyReachable: Bool
    public let pendingTransitions: [String]
    public let issues: [String]
}

public enum CLIApplication {
    public static func run(arguments: [String]) async -> CLIExecutionResult {
        await execute(arguments: arguments) { cliConfigDir in
            let paths = try ConfigPaths.resolve(cliConfigDir: cliConfigDir)
            return CLIRuntimeContext.live(paths: paths)
        }
    }

    public static func execute(
        arguments: [String],
        contextFactory: @Sendable (String?) throws -> CLIRuntimeContext
    ) async -> CLIExecutionResult {
        var jsonMode = arguments.contains("--json")
        var cmdName = arguments.first { !$0.hasPrefix("-") } ?? "loft"
        do {
            let parsed = try CLIRouter.parse(arguments: arguments)
            jsonMode = parsed.flags.json
            cmdName = parsed.commandLabel
            if let early = handleStandaloneCommand(parsed.command, json: jsonMode) {
                return early
            }
            let context = try contextFactory(parsed.flags.configDir)
            return try await dispatch(command: parsed.command, flags: parsed.flags, context: context)
        } catch let err as LoftError {
            return formatError(err, command: cmdName, json: jsonMode)
        } catch {
            let wrapped = LoftError(code: .runtimeError, message: error.localizedDescription)
            return formatError(wrapped, command: cmdName, json: jsonMode)
        }
    }

    private static func handleStandaloneCommand(_ command: CLICommand, json: Bool) -> CLIExecutionResult? {
        switch command {
        case .skill:
            if json {
                return CLIExecutionResult(
                    exitCode: 0,
                    stdout: CLIJSON.encodeEnvelope(command: "skill", data: ["markdown": EmbeddedSkill.markdown])
                )
            }
            return CLIExecutionResult(exitCode: 0, stdout: EmbeddedSkill.markdown)
        case .help:
            return CLIExecutionResult(exitCode: 0, stdout: CLIOutputFormatter.helpText + "\n")
        case .version:
            let version = LoftCoreInfo.version
            let out = json
                ? CLIJSON.encodeEnvelope(command: "version", data: ["version": version])
                : "loft \(version)\n"
            return CLIExecutionResult(exitCode: 0, stdout: out)
        case let .schema(target):
            guard let schema = EmbeddedSkill.jsonSchema(for: target) else {
                let err = LoftError(code: .invalidArgs, message: "Unknown schema target '\(target)'.")
                return formatError(err, command: "schema", json: json)
            }
            return CLIExecutionResult(exitCode: 0, stdout: schema + "\n")
        default:
            return nil
        }
    }

    private static func dispatch(
        command: CLICommand,
        flags: CLIGlobalFlags,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        switch command {
        case let .ls(opts):
            return try await runList(opts, json: flags.json, context: context)
        case let .inspect(target, sampleSec):
            return try await runInspect(target: target, sampleSec: sampleSec, json: flags.json, context: context)
        case let .alerts(sampleSec):
            return try await runAlerts(sampleSec: sampleSec, json: flags.json, context: context)
        case let .stop(opts):
            return try await runStop(opts, json: flags.json, context: context)
        case let .kill(token, target, _):
            return try await runKill(token: token, target: target, json: flags.json, context: context)
        case let .clean(opts):
            return try await runClean(opts, json: flags.json, context: context)
        case .caddyStatus:
            return try await runCaddyStatus(json: flags.json, context: context)
        case let .caddyRoutes(port):
            return try await runCaddyRoutes(portFilter: port, json: flags.json, context: context)
        default:
            return try await dispatchRemaining(command: command, flags: flags, context: context)
        }
    }

    private static func dispatchRemaining(
        command: CLICommand,
        flags: CLIGlobalFlags,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        switch command {
        case .configShow, .configGet, .configSet, .configReset, .configPath:
            return try await runConfigCommand(command, json: flags.json, context: context)
        case .doctor:
            return try await runDoctor(json: flags.json, context: context)
        case let .discover(directories):
            return try await runDiscover(directories: directories, json: flags.json, context: context)
        default:
            return try await dispatchServiceCommand(command: command, flags: flags, context: context)
        }
    }

    static func runDiscover(
        directories: [String],
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        let config = try context.configStore.load()
        let services = try context.serviceStore.load().services
        let caddyStatus = config.caddy.enabled
            ? await context.caddyClient.fetchStatus(config: config.caddy, caddyListeningPorts: [])
            : CaddyStatus()
        let targetDirs = directories.isEmpty ? config.discovery.scanDirectories : directories
        let report = WorkspaceDiscoveryScanner.scan(
            directories: targetDirs,
            registeredServices: services,
            ignoredDirectories: config.discovery.ignoredDirectories,
            caddyRoutes: caddyStatus.routes,
            projectRoots: config.ownership.projectRoots,
            now: context.clock.nowDate()
        )
        let out = json
            ? CLIJSON.encodeEnvelope(command: "discover", data: report, date: context.clock.nowDate())
            : CLIOutputFormatter.formatDiscovery(report)
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    static func scanFresh(
        context: CLIRuntimeContext,
        sampleSec: Int? = nil,
        noCaddy: Bool = false,
        checkDaemon: Bool = false,
        includeSystemLaunchd: Bool = false
    ) async throws -> FreshScanEnvironment {
        var config = try context.configStore.load()
        if noCaddy { config.caddy.enabled = false }
        let services = try context.serviceStore.load().services
        let pidStates = loadPidStates(paths: context.paths, services: services)
        let daemonOnline = checkDaemon ? await context.socketClient.ping() : false

        var snap = await context.scanCoordinator.runOnce(
            config: config,
            services: services,
            pidStates: pidStates,
            options: ScanRunOptions(
                forceRefreshLaunchd: true,
                forceRefreshCaddy: !noCaddy,
                isOnlineDaemon: false,
                waitIfInFlight: true,
                awaitExternalRefresh: true,
                includeSystemLaunchd: includeSystemLaunchd
            )
        )
        if let sampleSec, sampleSec > 0 {
            try await context.clock.sleep(nanoseconds: UInt64(sampleSec) * 1_000_000_000)
            snap = await context.scanCoordinator.runOnce(
                config: config,
                services: services,
                pidStates: pidStates,
                options: ScanRunOptions(
                    forceRefreshLaunchd: false,
                    forceRefreshCaddy: false,
                    isOnlineDaemon: false,
                    waitIfInFlight: true,
                    awaitExternalRefresh: true,
                    includeSystemLaunchd: includeSystemLaunchd
                )
            )
        }
        guard let resolved = snap else {
            throw LoftError(code: .runtimeError, message: "Scan failed to produce a snapshot.")
        }
        let launchdSnapshot = await context.scanCoordinator.currentLaunchdSnapshot()
        return FreshScanEnvironment(
            snapshot: resolved,
            config: config,
            services: services,
            pidStates: pidStates,
            launchdSnapshot: launchdSnapshot,
            daemonOnline: daemonOnline
        )
    }

    static func loadPidStates(paths: ConfigPaths, services: [ServiceDefinition]) -> [String: RuntimePidState] {
        var map: [String: RuntimePidState] = [:]
        for svc in services where svc.mode == .loft {
            let url = paths.pidStateURL(for: svc.id)
            if let data = try? Data(contentsOf: url),
               let state = try? JSONDecoder().decode(RuntimePidState.self, from: data) {
                map[svc.id] = state
            }
        }
        return map
    }

    private static func runList(
        _ opts: ListCommandOptions,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        let env = try await scanFresh(
            context: context,
            sampleSec: opts.sampleSec,
            noCaddy: opts.noCaddy,
            includeSystemLaunchd: opts.includeAll || opts.backgroundOnly
        )
        let filtered = filterGroups(env.snapshot.groups, opts: opts, alerts: env.snapshot.alerts)
        let sorted = sortGroups(filtered, by: opts.sort)
        let payload = ListResultData(
            coverage: env.snapshot.coverage,
            groups: sorted,
            alerts: env.snapshot.alerts,
            caddy: env.snapshot.caddyStatus
        )
        let out = json
            ? CLIJSON.encodeEnvelope(command: "ls", data: payload, date: context.clock.nowDate())
            : CLIOutputFormatter.formatList(groups: sorted, caddy: env.snapshot.caddyStatus, flat: opts.flat)
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    private static func filterGroups(
        _ groups: [ServiceGroup],
        opts: ListCommandOptions,
        alerts: [AlertItem]
    ) -> [ServiceGroup] {
        let alertKeys = Set(alerts.compactMap(\.groupID))
        return groups.filter { group in
            if opts.alertsOnly && !alertKeys.contains(group.id) { return false }
            if opts.mineOnly { return group.isOwnProject }
            if opts.devOnly { return group.section == .dev }
            if opts.managedOnly { return group.section == .services }
            if opts.backgroundOnly { return group.section == .background }
            if opts.includeAll { return true }
            return group.section == .services || group.section == .dev
        }
    }

    private static func sortGroups(_ groups: [ServiceGroup], by sort: CLISortOption) -> [ServiceGroup] {
        switch sort {
        case .mem: return groups.sorted { $0.totalFootprintBytes > $1.totalFootprintBytes }
        case .cpu: return groups.sorted { ($0.totalCPUPercent ?? -1) > ($1.totalCPUPercent ?? -1) }
        case .port:
            return groups.sorted {
                ($0.listeningSockets.first?.port ?? Int.max) < ($1.listeningSockets.first?.port ?? Int.max)
            }
        case .age:
            return groups.sorted {
                ($0.trees.first?.root.startTimeEpochUs ?? Int64.max)
                    < ($1.trees.first?.root.startTimeEpochUs ?? Int64.max)
            }
        }
    }

    private static func runInspect(
        target: String,
        sampleSec: Int?,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        let env = try await scanFresh(context: context, sampleSec: sampleSec, includeSystemLaunchd: true)
        let resolved = try TargetResolver.resolve(
            target: target,
            snapshot: env.snapshot,
            services: env.services,
            destructive: false
        )
        let data = InspectResultData(coverage: env.snapshot.coverage, targets: resolved)
        let out = json
            ? CLIJSON.encodeEnvelope(command: "inspect", data: data, date: context.clock.nowDate())
            : CLIOutputFormatter.formatInspect(resolved, coverage: env.snapshot.coverage)
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    static func fetchDaemonHistory(context: CLIRuntimeContext) async -> DaemonHistorySnapshot? {
        guard let resp = try? await context.socketClient.send(
            request: ControlRequest(method: "history.snapshot"),
            isMutation: false,
            gracefulTimeoutSec: 3
        ), resp.ok, let json = resp.payload, let data = json.data(using: .utf8) else {
            return nil
        }
        return try? CLIJSON.makeDecoder().decode(DaemonHistorySnapshot.self, from: data)
    }

    private static func runAlerts(
        sampleSec: Int?,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        let env = try await scanFresh(context: context, sampleSec: sampleSec, checkDaemon: true)
        let alerts: [AlertItem]
        if env.daemonOnline, let history = await fetchDaemonHistory(context: context) {
            alerts = history.alerts
        } else {
            alerts = env.snapshot.alerts
        }
        let out = json
            ? CLIJSON.encodeEnvelope(command: "alerts", data: alerts, date: context.clock.nowDate())
            : CLIOutputFormatter.formatAlerts(alerts)
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    static func formatError(_ error: LoftError, command: String, json: Bool) -> CLIExecutionResult {
        if json {
            return CLIExecutionResult(
                exitCode: error.exitCode,
                stdout: CLIJSON.encodeError(command: command, error: error),
                stderr: ""
            )
        }
        return CLIExecutionResult(
            exitCode: error.exitCode,
            stdout: "",
            stderr: "error[\(error.code.rawValue)]: \(error.message)\n"
        )
    }
}
