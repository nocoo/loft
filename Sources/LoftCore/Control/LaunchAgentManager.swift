import CryptoKit
import Darwin
import Foundation

public struct PromoteRequest: Sendable {
    public let service: ServiceDefinition
    public let options: PromoteOptions
    public let config: LoftConfig
    public let stateReport: ServiceStateReport
    public let launchdSnapshot: LaunchdSnapshot

    public init(
        service: ServiceDefinition,
        options: PromoteOptions,
        config: LoftConfig,
        stateReport: ServiceStateReport,
        launchdSnapshot: LaunchdSnapshot
    ) {
        self.service = service
        self.options = options
        self.config = config
        self.stateReport = stateReport
        self.launchdSnapshot = launchdSnapshot
    }
}

public struct LaunchAgentManager: Sendable {
    let paths: ConfigPaths
    let executor: any LaunchctlExecuting
    let pathResolver: any ShellPathResolving
    let terminator: SafeTerminator
    let uid: UInt32
    let allowCustomProfileLaunchd: Bool

    public init(
        paths: ConfigPaths,
        executor: any LaunchctlExecuting = SystemLaunchctlExecutor(),
        pathResolver: any ShellPathResolving = ShellPathResolver(),
        terminator: SafeTerminator? = nil,
        uid: UInt32 = getuid(),
        allowCustomProfileLaunchd: Bool = false
    ) {
        self.paths = paths
        self.executor = executor
        self.pathResolver = pathResolver
        self.terminator = terminator ?? SafeTerminator(paths: paths)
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

    public func start(service: ServiceDefinition, snapshot: LaunchdSnapshot) throws {
        try ensureLaunchdMutationAllowed()
        guard service.mode == .launchd, let plistPath = service.launchd.plistPath else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' is missing a LaunchAgent plistPath.")
        }
        let label = service.launchd.label
        let domain = "gui/\(uid)"
        let target = "\(domain)/\(label)"
        return try withServiceAndLaunchdLock(serviceId: service.id, label: label) {
            let job = snapshot.jobsByLabel[label]
            if job?.pid != nil { return }
            if job == nil {
                try runLaunchctl(["bootstrap", domain, plistPath], failurePrefix: "launchctl bootstrap")
            }
            if !service.launchd.runAtLoad || job != nil {
                try runLaunchctl(["kickstart", target], failurePrefix: "launchctl kickstart")
            }
        }
    }

    public func stop(service: ServiceDefinition, snapshot: LaunchdSnapshot) throws {
        try ensureLaunchdMutationAllowed()
        guard service.mode == .launchd else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' is not a LaunchAgent service.")
        }
        let label = service.launchd.label
        return try withServiceAndLaunchdLock(serviceId: service.id, label: label) {
            if snapshot.jobsByLabel[label] != nil {
                try runLaunchctl(["bootout", "gui/\(uid)/\(label)"], failurePrefix: "launchctl bootout")
            }
        }
    }

    public func restart(service: ServiceDefinition, snapshot: LaunchdSnapshot) throws {
        try ensureLaunchdMutationAllowed()
        guard service.mode == .launchd else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' is not a LaunchAgent service.")
        }
        let label = service.launchd.label
        return try withServiceAndLaunchdLock(serviceId: service.id, label: label) {
            if snapshot.jobsByLabel[label] != nil {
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
        try ensureLaunchdMutationAllowed()
        let service = request.service
        let options = request.options
        let config = request.config
        guard service.mode == .loft else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' is already mode 'launchd'.")
        }
        if options.noStart && service.launchd.keepAlive {
            throw LoftError(
                code: .invalidArgs,
                message: "Cannot combine --no-start with explicit keepAlive=true on '\(service.id)'."
            )
        }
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
        if options.dryRun {
            let xml = String(data: plistData, encoding: .utf8) ?? ""
            return .dryRun(label: label, plistPath: plistURL.path, plistXML: xml)
        }
        try validateStateForPromote(stateReport: request.stateReport, takeover: options.takeover, serviceId: service.id)
        try await stopExistingIfNeeded(request: request, label: label, plistURL: plistURL, plistData: plistData)
        let spec = PromoteCommitSpec(
            service: service,
            label: label,
            plistURL: plistURL,
            plistData: plistData,
            keepAlive: flag,
            runAtLoad: flag,
            noStart: options.noStart
        )
        return try commitPromoteTransaction(spec: spec, serviceStore: serviceStore)
    }

    private func stopExistingIfNeeded(
        request: PromoteRequest,
        label: String,
        plistURL: URL,
        plistData: Data
    ) async throws {
        let running = request.stateReport.state == .runningManaged || request.stateReport.state == .runningExternal
        let transition = TransitionSnapshot(
            operationId: UUID().uuidString.lowercased(),
            direction: .promote,
            serviceId: request.service.id,
            targetLabel: label,
            targetPlistPath: plistURL.path,
            originConfigDir: paths.configDir.path,
            previousService: request.service,
            wasLoaded: false,
            wasRunning: running
        )
        try writeTransitionAndOwnerMarker(transition: transition, plistData: plistData)
        if running {
            try await stopExistingForPromote(
                service: request.service,
                stateReport: request.stateReport,
                transition: transition,
                config: request.config.termination
            )
        }
    }

    public func demote(
        service: ServiceDefinition,
        deletePlist: Bool,
        launchdSnapshot: LaunchdSnapshot,
        serviceStore: ServiceStore
    ) throws -> DemoteOutcome {
        try ensureLaunchdMutationAllowed()
        guard service.mode == .launchd else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' is already mode 'loft'.")
        }
        let label = service.launchd.label
        let job = launchdSnapshot.jobsByLabel[label]
        let wasLoaded = job != nil
        let plistPath = service.launchd.plistPath ?? job?.plistPath
        let plistData = plistPath.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
        let snapshot = TransitionSnapshot(
            operationId: UUID().uuidString.lowercased(),
            direction: .demote,
            serviceId: service.id,
            targetLabel: label,
            targetPlistPath: plistPath ?? "",
            originConfigDir: paths.configDir.path,
            previousService: service,
            wasLoaded: wasLoaded,
            wasRunning: job?.pid != nil,
            previousPlistBase64: plistData?.base64EncodedString()
        )
        try AtomicFileWriter.write(
            try JSONEncoder().encode(snapshot),
            to: paths.transitionURL(for: service.id),
            permissions: 0o600
        )

        var updated = service
        updated.mode = .loft
        updated.launchd.plistPath = nil
        var plistResult: (archivedPath: String?, deleted: Bool) = (nil, false)

        try withServiceAndLaunchdLock(serviceId: service.id, label: label) {
            if wasLoaded {
                try runLaunchctl(["bootout", "gui/\(uid)/\(label)"], failurePrefix: "launchctl bootout")
            }
            try serviceStore.upsert(updated)
            plistResult = try archiveOrDeleteOwnedPlist(
                service: service,
                plistPath: plistPath,
                deletePlist: deletePlist
            )
        }

        try? FileManager.default.removeItem(at: paths.transitionURL(for: service.id))
        try? FileManager.default.removeItem(at: paths.launchdOwnerMarkerURL(forLabel: label))
        return DemoteOutcome(
            service: updated,
            archivedPlistPath: plistResult.archivedPath,
            deletedPlist: plistResult.deleted
        )
    }

    public func reconcilePendingTransition(
        serviceId: String,
        serviceStore: ServiceStore
    ) throws -> TransitionReconcileResult {
        let url = paths.transitionURL(for: serviceId)
        guard FileManager.default.fileExists(atPath: url.path) else { return .clean }
        let snapshot = try JSONDecoder().decode(TransitionSnapshot.self, from: Data(contentsOf: url))

        return try withServiceAndLaunchdLock(serviceId: serviceId, label: snapshot.targetLabel) {
            if snapshot.direction == .demote {
                let registry = try serviceStore.load()
                if let current = registry.services.first(where: { $0.id == serviceId }),
                   current.mode == .loft,
                   snapshot.previousService.launchd.ownedByLoft,
                   !snapshot.targetPlistPath.isEmpty,
                   FileManager.default.fileExists(atPath: snapshot.targetPlistPath) {
                    let src = URL(fileURLWithPath: snapshot.targetPlistPath)
                    try FileManager.default.createDirectory(at: paths.archiveDir, withIntermediateDirectories: true)
                    let dst = paths.archiveDir.appendingPathComponent(src.lastPathComponent)
                    try? FileManager.default.removeItem(at: dst)
                    try FileManager.default.moveItem(at: src, to: dst)
                    try? FileManager.default.removeItem(at: url)
                    return .recovered(
                        serviceId: serviceId,
                        message: "Archived leftover plist after interrupted demote."
                    )
                }
            }
            let markerURL = paths.launchdOwnerMarkerURL(forLabel: snapshot.targetLabel)
            if FileManager.default.fileExists(atPath: markerURL.path),
               let marker = try? JSONDecoder().decode(LaunchdOwnerMarker.self, from: Data(contentsOf: markerURL)),
               marker.operationId != snapshot.operationId || marker.originConfigDir != paths.configDir.path {
                return .partialRecovery(
                    serviceId: serviceId,
                    message: "Ownership marker conflict for '\(snapshot.targetLabel)'; manual inspection required."
                )
            }
            try? FileManager.default.removeItem(at: url)
            return .recovered(serviceId: serviceId, message: "Cleared stale transition snapshot for '\(serviceId)'.")
        }
    }
}
