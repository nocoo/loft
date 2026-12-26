import CryptoKit
import Darwin
import Foundation

public struct PromoteRequest: Sendable {
    public let service: ServiceDefinition
    public let options: PromoteOptions
    public let config: LoftConfig
    public let stateReport: ServiceStateReport
    public let launchdSnapshot: LaunchdSnapshot
    public let refreshSnapshot: (@Sendable () -> LaunchdSnapshot)?

    public init(
        service: ServiceDefinition,
        options: PromoteOptions,
        config: LoftConfig,
        stateReport: ServiceStateReport,
        launchdSnapshot: LaunchdSnapshot,
        refreshSnapshot: (@Sendable () -> LaunchdSnapshot)? = nil
    ) {
        self.service = service
        self.options = options
        self.config = config
        self.stateReport = stateReport
        self.launchdSnapshot = launchdSnapshot
        self.refreshSnapshot = refreshSnapshot
    }
}

public struct LaunchAgentManager: Sendable {
    let paths: ConfigPaths
    let executor: any LaunchctlExecuting
    let pathResolver: any ShellPathResolving
    let terminator: SafeTerminator
    let runner: ManagedProcessRunner
    let uid: UInt32
    let allowCustomProfileLaunchd: Bool

    public init(
        paths: ConfigPaths,
        executor: any LaunchctlExecuting = SystemLaunchctlExecutor(),
        pathResolver: any ShellPathResolving = ShellPathResolver(),
        terminator: SafeTerminator? = nil,
        runner: ManagedProcessRunner? = nil,
        uid: UInt32 = getuid(),
        allowCustomProfileLaunchd: Bool = false
    ) {
        self.paths = paths
        self.executor = executor
        self.pathResolver = pathResolver
        self.terminator = terminator ?? SafeTerminator(paths: paths)
        self.runner = runner ?? ManagedProcessRunner(paths: paths, pathResolver: pathResolver)
        self.uid = uid
        self.allowCustomProfileLaunchd = allowCustomProfileLaunchd
    }

    public func ensureLaunchdMutationAllowed() throws {
        if paths.isCustomProfile && !allowCustomProfileLaunchd {
            throw LoftError(
                code: .invalidArgs,
                message: "Cannot mutate global ~/Library/LaunchAgents from a custom --config-dir profile."
            )
        }
    }

    public func resolveLabel(for service: ServiceDefinition, explicitLabel: String?, config: LoftConfig) -> String {
        if let explicitLabel, !explicitLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return explicitLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !service.launchd.label.isEmpty {
            return service.launchd.label
        }
        return "\(config.ownership.defaultLaunchdPrefix)\(service.id)"
    }

    public func renderPlistData(
        service: ServiceDefinition,
        label: String,
        executableArguments: [String],
        effectivePath: String,
        flags: (keepAlive: Bool, runAtLoad: Bool)
    ) throws -> Data {
        var env = service.env
        env["PATH"] = effectivePath
        let logURL = paths.launchdLogURL(for: service.id)
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": executableArguments,
            "WorkingDirectory": service.cwd,
            "EnvironmentVariables": env,
            "RunAtLoad": flags.runAtLoad,
            "KeepAlive": flags.keepAlive,
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path
        ]
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    public func ensureLaunchdAvailable(_ snapshot: LaunchdSnapshot) throws {
        guard snapshot.availability == .available else {
            throw LoftError(
                code: .runtimeError,
                message: "launchd state unavailable (launchctl list failed); refusing LaunchAgent lifecycle change."
            )
        }
    }

    @discardableResult
    public func start(
        service: ServiceDefinition,
        snapshot: LaunchdSnapshot,
        refreshSnapshot: (@Sendable () -> LaunchdSnapshot)? = nil
    ) throws -> Bool {
        try ensureLaunchdMutationAllowed()
        guard service.mode == .launchd, let plistPath = service.launchd.plistPath else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' is missing a LaunchAgent plistPath.")
        }
        let label = service.launchd.label
        let domain = "gui/\(uid)"
        let target = "\(domain)/\(label)"
        return try withServiceAndLaunchdLock(serviceId: service.id, label: label) {
            let liveSnap = refreshSnapshot?() ?? snapshot
            try ensureLaunchdAvailable(liveSnap)
            let job = liveSnap.jobsByLabel[label]
            let isLoaded = liveSnap.isLoaded(label: label)
            if isLoaded && job?.pid != nil { return false }
            if !isLoaded {
                try runLaunchctl(["bootstrap", domain, plistPath], failurePrefix: "launchctl bootstrap")
                if !service.launchd.runAtLoad {
                    try runLaunchctl(["kickstart", target], failurePrefix: "launchctl kickstart")
                }
                return true
            }
            try runLaunchctl(["kickstart", target], failurePrefix: "launchctl kickstart")
            return true
        }
    }

    public func stop(
        service: ServiceDefinition,
        snapshot: LaunchdSnapshot,
        refreshSnapshot: (@Sendable () -> LaunchdSnapshot)? = nil
    ) throws {
        try ensureLaunchdMutationAllowed()
        guard service.mode == .launchd else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' is not a LaunchAgent service.")
        }
        let label = service.launchd.label
        return try withServiceAndLaunchdLock(serviceId: service.id, label: label) {
            let liveSnap = refreshSnapshot?() ?? snapshot
            try ensureLaunchdAvailable(liveSnap)
            if liveSnap.isLoaded(label: label) {
                try runLaunchctl(["bootout", "gui/\(uid)/\(label)"], failurePrefix: "launchctl bootout")
            }
        }
    }

    public func restart(
        service: ServiceDefinition,
        snapshot: LaunchdSnapshot,
        refreshSnapshot: (@Sendable () -> LaunchdSnapshot)? = nil
    ) throws {
        try ensureLaunchdMutationAllowed()
        guard service.mode == .launchd else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' is not a LaunchAgent service.")
        }
        let label = service.launchd.label
        return try withServiceAndLaunchdLock(serviceId: service.id, label: label) {
            let liveSnap = refreshSnapshot?() ?? snapshot
            try ensureLaunchdAvailable(liveSnap)
            if liveSnap.isLoaded(label: label) {
                try runLaunchctl(["kickstart", "-k", "gui/\(uid)/\(label)"], failurePrefix: "launchctl kickstart -k")
            } else {
                guard let plistPath = service.launchd.plistPath else {
                    throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' missing plistPath.")
                }
                try runLaunchctl(["bootstrap", "gui/\(uid)", plistPath], failurePrefix: "launchctl bootstrap")
                if !service.launchd.runAtLoad {
                    try runLaunchctl(["kickstart", "gui/\(uid)/\(label)"], failurePrefix: "launchctl kickstart")
                }
            }
        }
    }

    public func promote(request: PromoteRequest, serviceStore: ServiceStore) async throws -> PromoteOutcome {
        let service = request.service
        let options = request.options
        if !options.dryRun {
            try ensureLaunchdMutationAllowed()
        }
        guard service.mode == .loft else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' is already mode 'launchd'.")
        }
        if options.noStart && service.launchd.keepAlive {
            throw LoftError(
                code: .invalidArgs,
                message: "Cannot combine --no-start with explicit keepAlive=true on '\(service.id)'."
            )
        }
        let spec = try preparePromoteCommitSpec(request: request)
        if case let .dryRun(label, path, xml) = spec.outcomeOrContinue {
            return .dryRun(label: label, plistPath: path, plistXML: xml)
        }
        try validateStateForPromote(
            stateReport: request.stateReport,
            takeover: options.takeover,
            serviceId: service.id
        )
        let transition = try await preparePromoteTransition(
            request: request,
            label: spec.label,
            plistURL: spec.plistURL,
            plistData: spec.plistData
        )
        let commitSpec = PromoteCommitSpec(
            service: service,
            label: spec.label,
            plistURL: spec.plistURL,
            plistData: spec.plistData,
            keepAlive: spec.keepAlive,
            runAtLoad: spec.runAtLoad,
            noStart: options.noStart,
            transition: transition,
            refreshSnapshot: request.refreshSnapshot
        )
        return try commitPromoteTransaction(spec: commitSpec, serviceStore: serviceStore)
    }

    private struct PreparedPromote {
        let label: String
        let plistURL: URL
        let plistData: Data
        let keepAlive: Bool
        let runAtLoad: Bool
        let outcomeOrContinue: PromoteOutcome?
    }

    private func preparePromoteCommitSpec(request: PromoteRequest) throws -> PreparedPromote {
        let service = request.service
        let options = request.options
        let config = request.config
        let label = resolveLabel(for: service, explicitLabel: options.explicitLabel, config: config)
        let plistURL = paths.userLaunchAgentsDir.appendingPathComponent("\(label).plist")
        try validatePromoteCollisions(label: label, plistURL: plistURL, snapshot: request.launchdSnapshot)

        let effPath = pathResolver.effectivePath(override: config.ownership.loginPathOverride)
        guard let cmd0 = service.command.first,
              let exePath = pathResolver.resolveExecutable(cmd0, path: effPath, cwd: service.cwd) else {
            throw LoftError(code: .notFound, message: "Executable for '\(service.id)' not found in effective PATH.")
        }
        let flag = !options.noStart
        let plistData = try renderPlistData(
            service: service,
            label: label,
            executableArguments: [exePath] + Array(service.command.dropFirst()),
            effectivePath: effPath,
            flags: (keepAlive: flag, runAtLoad: flag)
        )
        let dry: PromoteOutcome? = options.dryRun
            ? .dryRun(label: label, plistPath: plistURL.path, plistXML: String(data: plistData, encoding: .utf8) ?? "")
            : nil
        return PreparedPromote(
            label: label,
            plistURL: plistURL,
            plistData: plistData,
            keepAlive: flag,
            runAtLoad: flag,
            outcomeOrContinue: dry
        )
    }

    private func preparePromoteTransition(
        request: PromoteRequest,
        label: String,
        plistURL: URL,
        plistData: Data
    ) async throws -> TransitionSnapshot {
        let running = request.stateReport.state == .runningManaged || request.stateReport.state == .runningExternal
        let transition = TransitionSnapshot(
            operationId: UUID().uuidString.lowercased(),
            direction: .promote,
            serviceId: request.service.id,
            targetLabel: label,
            targetPlistPath: plistURL.path,
            originConfigDir: paths.configDir.path,
            previousService: request.service,
            phase: .prepared,
            wasLoaded: false,
            wasRunning: running
        )
        try withServiceAndLaunchdLock(serviceId: request.service.id, label: label) {
            if let refresh = request.refreshSnapshot {
                try validatePromoteCollisions(label: label, plistURL: plistURL, snapshot: refresh())
            }
            if FileManager.default.fileExists(atPath: paths.launchdOwnerMarkerURL(forLabel: label).path)
                || FileManager.default.fileExists(atPath: paths.transitionURL(for: request.service.id).path) {
                throw LoftError(
                    code: .indeterminate,
                    message: "Pending transition or ownership marker exists for '\(label)'; reconcile first."
                )
            }
            try writeTransitionAndOwnerMarker(transition: transition, plistData: plistData)
        }
        if running {
            try await stopExistingForPromote(
                service: request.service,
                stateReport: request.stateReport,
                transition: transition,
                config: request.config.termination
            )
        }
        return transition
    }
}

extension LaunchAgentManager {
    public func demote(
        service: ServiceDefinition,
        deletePlist: Bool,
        launchdSnapshot: LaunchdSnapshot,
        serviceStore: ServiceStore,
        refreshSnapshot: (@Sendable () -> LaunchdSnapshot)? = nil
    ) throws -> DemoteOutcome {
        try ensureLaunchdMutationAllowed()
        guard service.mode == .launchd else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' is already mode 'loft'.")
        }
        let label = service.launchd.label
        var updated = service
        updated.mode = .loft
        updated.launchd.plistPath = nil
        let spec = DemoteExecutionSpec(
            service: service,
            updated: updated,
            label: label,
            deletePlist: deletePlist,
            launchdSnapshot: launchdSnapshot,
            refreshSnapshot: refreshSnapshot
        )
        let plistResult = try executeDemoteLocked(spec: spec, serviceStore: serviceStore)
        return DemoteOutcome(
            service: updated,
            archivedPlistPath: plistResult.archivedPath,
            deletedPlist: plistResult.deleted
        )
    }

    private struct DemoteExecutionSpec {
        let service: ServiceDefinition
        let updated: ServiceDefinition
        let label: String
        let deletePlist: Bool
        let launchdSnapshot: LaunchdSnapshot
        let refreshSnapshot: (@Sendable () -> LaunchdSnapshot)?
    }

    private func executeDemoteLocked(spec: DemoteExecutionSpec, serviceStore: ServiceStore) throws -> PlistDisposition {
        try withServiceAndLaunchdLock(serviceId: spec.service.id, label: spec.label) {
            let liveSnap = spec.refreshSnapshot?() ?? spec.launchdSnapshot
            try ensureLaunchdAvailable(liveSnap)
            let plistPath = spec.service.launchd.plistPath ?? liveSnap.jobsByLabel[spec.label]?.plistPath
            let markerURL = paths.launchdOwnerMarkerURL(forLabel: spec.label)
            if FileManager.default.fileExists(atPath: markerURL.path)
                || FileManager.default.fileExists(atPath: paths.transitionURL(for: spec.service.id).path) {
                throw LoftError(
                    code: .indeterminate,
                    message: "Pending transition or ownership marker exists for '\(spec.label)'; reconcile first."
                )
            }
            var current = buildDemoteTransition(
                service: spec.service,
                updated: spec.updated,
                label: spec.label,
                plistPath: plistPath,
                snapshot: liveSnap
            )
            let snapshotData = plistPath.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
            try writeTransitionAndOwnerMarker(transition: current, plistData: snapshotData ?? Data())
            if current.wasLoaded {
                try runLaunchctl(["bootout", "gui/\(uid)/\(spec.label)"], failurePrefix: "launchctl bootout")
                current = current.advancing(phase: .bootedOut)
                try persistTransitionSnapshot(current)
            }
            do {
                try serviceStore.upsert(spec.updated)
            } catch {
                if current.wasLoaded, let plistPath,
                   FileManager.default.fileExists(atPath: plistPath) {
                    try? runLaunchctl(["bootstrap", "gui/\(uid)", plistPath], failurePrefix: "rollback bootstrap")
                }
                throw error
            }
            current = current.advancing(phase: .registryUpdated)
            try persistTransitionSnapshot(current)
            let result = try archiveOrDeleteOwnedPlist(
                service: spec.service,
                plistPath: plistPath,
                deletePlist: spec.deletePlist
            )
            clearTransitionArtifacts(
                serviceId: spec.service.id,
                label: spec.label,
                operationId: current.operationId
            )
            return result
        }
    }

    private func buildDemoteTransition(
        service: ServiceDefinition,
        updated: ServiceDefinition,
        label: String,
        plistPath: String?,
        snapshot: LaunchdSnapshot
    ) -> TransitionSnapshot {
        let job = snapshot.jobsByLabel[label]
        let plistData = plistPath.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
        return TransitionSnapshot(
            operationId: UUID().uuidString.lowercased(),
            direction: .demote,
            serviceId: service.id,
            targetLabel: label,
            targetPlistPath: plistPath ?? "",
            originConfigDir: paths.configDir.path,
            previousService: service,
            targetService: updated,
            phase: .prepared,
            wasLoaded: snapshot.isLoaded(label: label),
            wasRunning: job?.pid != nil,
            previousPlistBase64: plistData?.base64EncodedString()
        )
    }
}
