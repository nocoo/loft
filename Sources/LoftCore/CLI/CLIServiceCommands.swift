import Foundation

public struct LogFrameEvent: Codable, Equatable, Sendable {
    public let event: String
    public let ts: Date
    public let line: String?
    public let message: String?

    public init(event: String, ts: Date = Date(), line: String? = nil, message: String? = nil) {
        self.event = event
        self.ts = ts
        self.line = line
        self.message = message
    }
}

extension CLIApplication {
    static func dispatchServiceCommand(
        command: CLICommand,
        flags: CLIGlobalFlags,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        switch command {
        case let .start(id, takeover):
            return try await runStart(id: id, takeover: takeover, json: flags.json, context: context)
        case let .restart(id, takeover):
            return try await runRestart(id: id, takeover: takeover, json: flags.json, context: context)
        case let .save(opts):
            return try await runSave(opts, json: flags.json, context: context)
        case let .add(opts):
            return try await runAdd(opts, json: flags.json, context: context)
        case let .rm(opts):
            return try await runRemove(opts, json: flags.json, context: context)
        case let .promote(opts):
            return try await runPromote(opts, json: flags.json, context: context)
        case let .demote(id, deletePlist):
            return try await runDemote(id: id, deletePlist: deletePlist, json: flags.json, context: context)
        case let .logs(id, lines, follow):
            return try await runLogs(id: id, lines: lines, follow: follow, json: flags.json, context: context)
        default:
            throw LoftError(code: .invalidArgs, message: "Unsupported command.")
        }
    }

    struct ResolvedServiceState {
        let service: ServiceDefinition
        let report: ServiceStateReport
        let config: LoftConfig
        let launchdSnap: LaunchdSnapshot
    }

    private static func resolveServiceAndState(
        id: String,
        context: CLIRuntimeContext
    ) async throws -> ResolvedServiceState {
        let env = try await scanFresh(context: context)
        guard let svc = env.services.first(where: { $0.id == id }) else {
            throw LoftError(code: .notFound, message: "Service '\(id)' is not registered.")
        }
        let pidState = env.pidStates[id]
        let effPath = context.pathResolver.effectivePath(override: env.config.ownership.loginPathOverride)
        let exe = svc.command.first.flatMap { context.pathResolver.resolveExecutable($0, path: effPath, cwd: svc.cwd) }
        let launchdSnap = env.launchdSnapshot
        let report = ServiceMatcher.evaluateState(
            service: svc,
            groups: env.snapshot.groups,
            pidState: pidState,
            launchdSnapshot: launchdSnap,
            resolvedExecutable: exe
        )
        return ResolvedServiceState(
            service: svc,
            report: report,
            config: env.config,
            launchdSnap: launchdSnap
        )
    }

    private static func runStart(
        id: String,
        takeover: Bool,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        try context.launchAgentManager.reconcileOrThrow(serviceId: id, serviceStore: context.serviceStore)
        let info = try await resolveServiceAndState(id: id, context: context)
        switch info.report.state {
        case .runningManaged:
            if info.service.mode != .launchd {
                let out = json
                    ? CLIJSON.encodeEnvelope(command: "start", data: ["id": id, "status": "alreadyRunning"])
                    : "Service '\(id)' is already running.\n"
                return CLIExecutionResult(exitCode: 0, stdout: out)
            }
        case .portConflict:
            throw LoftError(code: .portConflict, message: info.report.detail ?? "Expected port conflict.")
        case .ambiguous:
            throw LoftError(code: .ambiguousTarget, message: info.report.detail ?? "Ambiguous service runtime state.")
        case .runningExternal:
            guard takeover else {
                let out = json
                    ? CLIJSON.encodeEnvelope(command: "start", data: ["id": id, "status": "runningExternal"])
                    : "Service '\(id)' is running externally (pass --takeover to replace).\n"
                return CLIExecutionResult(exitCode: 0, stdout: out)
            }
            try await stopMatchedExternal(info.service, report: info.report, config: info.config, context: context)
        case .stopped:
            break
        }

        if info.service.mode == .launchd {
            let inspector = context.launchdInspector
            let started = try context.launchAgentManager.start(service: info.service, snapshot: info.launchdSnap) {
                inspector.refresh(queryPrintForRunning: false, bypassPlistCache: true)
            }
            let status = started ? "started" : "alreadyRunning"
            let text = started ? "Started LaunchAgent '\(id)'.\n" : "Service '\(id)' is already running.\n"
            let out = json
                ? CLIJSON.encodeEnvelope(command: "start", data: ["id": id, "mode": "launchd", "status": status])
                : text
            return CLIExecutionResult(exitCode: 0, stdout: out)
        }

        let pidState = try context.runner.start(service: info.service, config: info.config, owner: context.processOwner)
        let out = json
            ? CLIJSON.encodeEnvelope(command: "start", data: pidState, date: context.clock.nowDate())
            : "Started '\(id)' (pid \(pidState.pid ?? 0)).\n"
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    private static func runRestart(
        id: String,
        takeover: Bool,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        try context.launchAgentManager.reconcileOrThrow(serviceId: id, serviceStore: context.serviceStore)
        let info = try await resolveServiceAndState(id: id, context: context)
        if info.report.state == .portConflict {
            throw LoftError(code: .portConflict, message: info.report.detail ?? "Expected port conflict.")
        }
        if info.report.state == .runningExternal && !takeover {
            throw LoftError(
                code: .invalidArgs,
                message: "Service '\(id)' is running externally; pass --takeover to restart it."
            )
        }
        if info.report.state == .ambiguous {
            throw LoftError(code: .ambiguousTarget, message: info.report.detail ?? "Ambiguous service state.")
        }
        if info.service.mode == .launchd {
            if info.report.state == .runningExternal {
                try await stopMatchedExternal(info.service, report: info.report, config: info.config, context: context)
            }
            let inspector = context.launchdInspector
            try context.launchAgentManager.restart(service: info.service, snapshot: info.launchdSnap) {
                inspector.refresh(queryPrintForRunning: false, bypassPlistCache: true)
            }
            let out = json
                ? CLIJSON.encodeEnvelope(command: "restart", data: ["id": id, "mode": "launchd"])
                : "Restarted LaunchAgent '\(id)'.\n"
            return CLIExecutionResult(exitCode: 0, stdout: out)
        }
        if !info.report.matchedTrees.isEmpty {
            try await stopMatchedExternal(info.service, report: info.report, config: info.config, context: context)
        }
        let started = try context.runner.start(service: info.service, config: info.config, owner: context.processOwner)
        let out = json
            ? CLIJSON.encodeEnvelope(command: "restart", data: started, date: context.clock.nowDate())
            : "Restarted '\(id)' (pid \(started.pid ?? 0)).\n"
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    private static func stopMatchedExternal(
        _ service: ServiceDefinition,
        report: ServiceStateReport,
        config: LoftConfig,
        context: CLIRuntimeContext
    ) async throws {
        let dummy = ServiceGroup(projectKey: service.id, section: .services, title: service.name, isOwnProject: true)
        let stopLease: StopLease? = service.mode == .loft
            ? (try? context.runner.markStopping(serviceId: service.id, matchingTrees: report.matchedTrees))
            : nil
        let outcome: CloseOutcome
        do {
            outcome = try await context.terminator.stop(
                group: dummy,
                trees: report.matchedTrees,
                scope: .tree,
                targetLabel: "id:\(service.id)",
                config: config.termination
            )
        } catch {
            context.runner.finalizeStopping(lease: stopLease, stopped: false)
            throw error
        }
        switch outcome {
        case .stopped:
            context.runner.finalizeStopping(lease: stopLease, stopped: true)
        case .dryRun:
            context.runner.finalizeStopping(lease: stopLease, stopped: false)
        case let .portReassigned(port, owners):
            context.runner.finalizeStopping(lease: stopLease, stopped: false)
            throw LoftError(code: .portReassigned, message: "Port \(port) reassigned to pid(s) \(owners).")
        case let .gracefulTimeout(token, _):
            context.runner.finalizeStopping(lease: stopLease, stopped: false)
            throw LoftError(
                code: .gracefulTimeout,
                message: "Graceful stop timed out (forceToken=\(token.tokenId))."
            )
        }
    }

    private static func runSave(
        _ opts: SaveServiceOptions,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        let env = try await scanFresh(context: context)
        let targets = try TargetResolver.resolve(
            target: opts.target,
            snapshot: env.snapshot,
            services: env.services,
            destructive: true
        )
        let hit = targets[0]
        guard let tree = hit.trees.first else {
            throw LoftError(code: .notFound, message: "Target '\(opts.target)' has no live process tree to save.")
        }
        let cmd = !tree.root.arguments.isEmpty ? tree.root.arguments : [tree.root.executablePath ?? tree.root.name]
        let cwd = tree.root.cwd ?? FileManager.default.currentDirectoryPath
        let ports = tree.listeningSockets.map(\.port).sorted()
        let saved = ServiceDefinition(
            id: opts.id,
            name: opts.name ?? hit.group.title,
            mode: .loft,
            cwd: ServiceMatcher.canonicalPath(cwd),
            command: cmd,
            expectedPorts: ports
        )
        try context.serviceStore.create(saved)
        if opts.mode == .launchd && opts.takeover {
            var promOpts = PromoteCommandOptions(id: opts.id)
            promOpts.takeover = true
            return try await runPromote(promOpts, json: json, context: context)
        }
        let out = json
            ? CLIJSON.encodeEnvelope(command: "save", data: saved, date: context.clock.nowDate())
            : "Saved service '\(saved.id)' in mode '\(saved.mode.rawValue)'.\n"
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    private static func runAdd(
        _ opts: AddServiceOptions,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        let config = try context.configStore.load()
        let label = opts.label ?? "\(config.ownership.defaultLaunchdPrefix)\(opts.id)"
        let launchdCfg = LaunchdConfig(
            label: label,
            ownedByLoft: true,
            keepAlive: false,
            runAtLoad: false
        )
        let service = ServiceDefinition(
            id: opts.id,
            name: opts.name ?? opts.id,
            mode: .loft,
            cwd: opts.cwd,
            command: opts.command,
            env: opts.env,
            expectedPorts: opts.ports,
            url: opts.url,
            launchd: launchdCfg
        )
        try context.serviceStore.create(service)
        if opts.mode == .launchd {
            var prom = PromoteCommandOptions(id: opts.id)
            prom.explicitLabel = label
            prom.noStart = true
            return try await runPromote(prom, json: json, context: context)
        }
        let out = json
            ? CLIJSON.encodeEnvelope(command: "add", data: service, date: context.clock.nowDate())
            : "Added service '\(service.id)'.\n"
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    private static func runRemove(
        _ opts: RemoveServiceOptions,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        let registry = try context.serviceStore.load()
        guard let svc = registry.services.first(where: { $0.id == opts.id }) else {
            throw LoftError(code: .notFound, message: "Service '\(opts.id)' not found.")
        }
        if opts.unload {
            if svc.mode == .launchd {
                let inspector = context.launchdInspector
                let snap = inspector.refresh(queryPrintForRunning: false, bypassPlistCache: true)
                try context.launchAgentManager.stop(service: svc, snapshot: snap) {
                    inspector.refresh(queryPrintForRunning: false, bypassPlistCache: true)
                }
            } else {
                let info = try await resolveServiceAndState(id: svc.id, context: context)
                switch info.report.state {
                case .runningManaged, .runningExternal:
                    if !info.report.matchedTrees.isEmpty {
                        try await stopMatchedExternal(svc, report: info.report, config: info.config, context: context)
                    }
                case .ambiguous:
                    throw LoftError(
                        code: .ambiguousTarget,
                        message: "Service '\(svc.id)' is ambiguous across live trees; resolve or omit --unload."
                    )
                case .stopped, .portConflict:
                    break
                }
            }
        }
        if svc.mode == .launchd && opts.deletePlist && svc.launchd.ownedByLoft,
           let plistPath = svc.launchd.plistPath,
           FileManager.default.fileExists(atPath: plistPath) {
            try FileManager.default.removeItem(atPath: plistPath)
        }
        try context.serviceStore.remove(id: opts.id)
        let out = json
            ? CLIJSON.encodeEnvelope(command: "rm", data: ["removed": opts.id])
            : "Removed service '\(opts.id)'.\n"
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    private static func runPromote(
        _ opts: PromoteCommandOptions,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        try context.launchAgentManager.reconcileOrThrow(serviceId: opts.id, serviceStore: context.serviceStore)
        let info = try await resolveServiceAndState(id: opts.id, context: context)
        let promOpts = PromoteOptions(
            explicitLabel: opts.explicitLabel,
            takeover: opts.takeover,
            noStart: opts.noStart,
            dryRun: opts.dryRun
        )
        let inspector = context.launchdInspector
        let promReq = PromoteRequest(
            service: info.service,
            options: promOpts,
            config: info.config,
            stateReport: info.report,
            launchdSnapshot: info.launchdSnap
        ) {
            inspector.refresh(queryPrintForRunning: false, bypassPlistCache: true)
        }
        let outcome = try await context.launchAgentManager.promote(request: promReq, serviceStore: context.serviceStore)
        switch outcome {
        case let .dryRun(label, plistPath, xml):
            let payload = ["label": label, "plistPath": plistPath, "plistXML": xml]
            let out = json
                ? CLIJSON.encodeEnvelope(command: "promote", data: payload, date: context.clock.nowDate())
                : xml + "\n"
            return CLIExecutionResult(exitCode: 0, stdout: out)
        case let .promoted(service, label, plistPath, started):
            let data = ["id": service.id, "label": label, "plistPath": plistPath, "started": "\(started)"]
            let out = json
                ? CLIJSON.encodeEnvelope(command: "promote", data: data, date: context.clock.nowDate())
                : "Promoted '\(service.id)' to LaunchAgent '\(label)'.\n"
            return CLIExecutionResult(exitCode: 0, stdout: out)
        }
    }

    private static func runDemote(
        id: String,
        deletePlist: Bool,
        json: Bool,
        context: CLIRuntimeContext
    ) async throws -> CLIExecutionResult {
        try context.launchAgentManager.reconcileOrThrow(serviceId: id, serviceStore: context.serviceStore)
        let info = try await resolveServiceAndState(id: id, context: context)
        let inspector = context.launchdInspector
        let outcome = try context.launchAgentManager.demote(
            service: info.service,
            deletePlist: deletePlist,
            launchdSnapshot: info.launchdSnap,
            serviceStore: context.serviceStore
        ) {
            inspector.refresh(queryPrintForRunning: false, bypassPlistCache: true)
        }
        let out = json
            ? CLIJSON.encodeEnvelope(command: "demote", data: outcome.service, date: context.clock.nowDate())
            : "Demoted '\(id)' to mode 'loft'.\n"
        return CLIExecutionResult(exitCode: 0, stdout: out)
    }

    static func runLogs(
        id: String,
        lines: Int,
        follow: Bool,
        json: Bool,
        context: CLIRuntimeContext,
        followIterations: Int? = nil
    ) async throws -> CLIExecutionResult {
        let registry = try context.serviceStore.load()
        guard let svc = registry.services.first(where: { $0.id == id }) else {
            throw LoftError(code: .notFound, message: "Service '\(id)' not found.")
        }
        let logURL: URL = svc.mode == .launchd
            ? (svc.launchd.plistPath.flatMap { _ in context.paths.launchdLogURL(for: id) }
                ?? context.paths.launchdLogURL(for: id))
            : context.paths.modeALogURL(for: id)
        let cfg = try context.configStore.load()
        let initial = try ManagedProcessRunner.readLogTail(
            logURL: logURL,
            maxLines: min(lines, cfg.ui.logBufferLines),
            maxBytes: cfg.ui.logBufferMaxBytes
        )

        if !follow {
            let out = json
                ? CLIJSON.encodeEnvelope(command: "logs", data: initial, date: context.clock.nowDate())
                : (initial.lines.isEmpty ? "" : initial.lines.joined(separator: "\n") + "\n")
            return CLIExecutionResult(exitCode: 0, stdout: out)
        }

        let initialSlice = initialFollowSlice(
            logURL: logURL,
            maxLines: min(lines, cfg.ui.logBufferLines),
            maxBytes: cfg.ui.logBufferMaxBytes
        )
        for line in initialSlice.lines {
            emitFollowLine(line, json: json, context: context)
        }
        var follower = LogFollower(url: logURL, initialOffset: initialSlice.completeOffset)
        var completedIterations = 0
        while !Task.isCancelled {
            if let limit = followIterations, completedIterations >= limit {
                break
            }
            try await context.clock.sleep(nanoseconds: 250_000_000)
            for line in follower.pollNewLines(at: logURL) {
                emitFollowLine(line, json: json, context: context)
            }
            completedIterations += 1
        }
        if json {
            let endFrame = LogFrameEvent(event: "end", ts: context.clock.nowDate(), message: "eof")
            if let data = try? CLIJSON.makeEncoder(pretty: false).encode(endFrame),
               let str = String(data: data, encoding: .utf8) {
                context.stdoutHandler(str + "\n")
            }
        }
        return CLIExecutionResult(exitCode: 0, stdout: "")
    }

    private static func initialFollowSlice(
        logURL: URL,
        maxLines: Int,
        maxBytes: Int
    ) -> (lines: [String], completeOffset: UInt64) {
        guard let handle = try? FileHandle(forReadingFrom: logURL),
              let fileSize = try? handle.seekToEnd(), fileSize > 0 else {
            return ([], 0)
        }
        defer { try? handle.close() }
        let byteCap = UInt64(max(1, maxBytes))
        let startOffset = fileSize > byteCap ? (fileSize - byteCap) : 0
        try? handle.seek(toOffset: startOffset)
        let data = handle.readDataToEndOfFile()
        guard let lastNewlineIdx = data.lastIndex(of: 0x0A) else {
            return ([], startOffset)
        }
        let completeEnd = data.distance(from: data.startIndex, to: lastNewlineIdx) + 1
        let completeData = data.prefix(completeEnd)
        let completeOffset = startOffset + UInt64(completeEnd)
        let text = String(bytes: completeData, encoding: .utf8)
            ?? (String(bytes: completeData.map { $0 < 0x80 ? $0 : 0x3F }, encoding: .ascii) ?? "")
        var rawLines = text.components(separatedBy: .newlines)
        if startOffset > 0, rawLines.count > 1 { rawLines.removeFirst() }
        if rawLines.last?.isEmpty == true { rawLines.removeLast() }
        let bounded = rawLines.count > maxLines ? Array(rawLines.suffix(maxLines)) : rawLines
        return (bounded, completeOffset)
    }

    private static func emitFollowLine(_ line: String, json: Bool, context: CLIRuntimeContext) {
        if json {
            let frame = LogFrameEvent(event: "line", ts: context.clock.nowDate(), line: line)
            if let data = try? CLIJSON.makeEncoder(pretty: false).encode(frame),
               let str = String(data: data, encoding: .utf8) {
                context.stdoutHandler(str + "\n")
            }
        } else {
            context.stdoutHandler(line + "\n")
        }
    }
}
