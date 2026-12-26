import Foundation

public struct CleanPreviewState: Sendable, Equatable {
    public let result: CleanResultData
    public let allowedTargets: Set<CleanTargetIdentity>
    public let createdAt: Date
    public let expiresAt: Date

    public init(
        result: CleanResultData,
        allowedTargets: Set<CleanTargetIdentity> = [],
        createdAt: Date,
        expiresAt: Date
    ) {
        self.result = result
        self.allowedTargets = allowedTargets
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

public struct SaveServiceDraft: Sendable, Equatable {
    public var id: String
    public var name: String
    public var cwd: String
    public var command: [String]
    public var expectedPorts: [Int]
    public var logoPath: String?
    public var mode: ServiceMode

    public init(
        id: String,
        name: String,
        cwd: String,
        command: [String],
        expectedPorts: [Int],
        logoPath: String? = nil,
        mode: ServiceMode = .loft
    ) {
        self.id = id
        self.name = name
        self.cwd = cwd
        self.command = command
        self.expectedPorts = expectedPorts
        self.logoPath = logoPath
        self.mode = mode
    }

    public static func from(group: ServiceGroup, tree: ProcessTree) -> SaveServiceDraft {
        let rawId = group.title.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let safeId = rawId.isEmpty ? "svc-\(tree.root.pid)" : String(rawId.prefix(64))
        let cmd = !tree.root.arguments.isEmpty
            ? tree.root.arguments
            : [tree.root.executablePath ?? tree.root.name]
        let cwd = ServiceMatcher.canonicalPath(tree.root.cwd ?? FileManager.default.currentDirectoryPath)
        let ports = tree.listeningSockets.map(\.port).sorted()
        return SaveServiceDraft(id: safeId, name: group.title, cwd: cwd, command: cmd, expectedPorts: ports)
    }
}

extension LoftViewModel {
    private static func extractCLIErrorMessage(from res: CLIExecutionResult) -> String {
        if !res.stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return res.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let data = res.stdout.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = obj["error"] as? [String: Any],
           let msg = err["message"] as? String, !msg.isEmpty {
            return msg
        }
        return res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func startService(id: String, takeover: Bool = false) async {
        guard transitioningServices[id] == nil else { return }
        setTransitioning(id, action: .starting)
        defer { setTransitioning(id, action: nil) }
        var args = ["start", id, "--json"]
        if takeover { args.append("--takeover") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        if res.exitCode != 0 {
            actionError = Self.extractCLIErrorMessage(from: res)
            await refreshNow(forceLaunchd: true)
            return
        }
        actionError = nil
        await refreshAfterStart(serviceID: id)
    }

    public func restartService(id: String, takeover: Bool = false) async {
        guard transitioningServices[id] == nil else { return }
        setTransitioning(id, action: .restarting)
        defer { setTransitioning(id, action: nil) }
        var args = ["restart", id, "--json"]
        if takeover { args.append("--takeover") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        if res.exitCode != 0 {
            actionError = Self.extractCLIErrorMessage(from: res)
            await refreshNow(forceLaunchd: true)
            return
        }
        actionError = nil
        await refreshAfterStart(serviceID: id)
    }

    private func refreshAfterStart(serviceID: String) async {
        await refreshNow(forceLaunchd: true)
        let isRunning = snapshot?.groups.first { $0.serviceDefinition?.id == serviceID }
            .map { $0.serviceState == .runningManaged || $0.serviceState == .runningExternal } ?? false
        if !isRunning {
            try? await context.clock.sleep(nanoseconds: 350_000_000)
            await refreshNow(forceLaunchd: false)
        }
    }

    public func stopGroup(_ group: ServiceGroup, singlePid: Int32? = nil) async {
        guard !stoppingTargets.contains(group.projectKey) else { return }
        setStopping(group.projectKey, active: true)
        if let svcID = group.serviceDefinition?.id, singlePid == nil {
            setTransitioning(svcID, action: .stopping)
        }
        defer {
            setStopping(group.projectKey, active: false)
            if let svcID = group.serviceDefinition?.id, singlePid == nil {
                setTransitioning(svcID, action: nil)
            }
        }
        do {
            let effectiveSvc = try reconcileAndReloadServiceForStop(group.serviceDefinition)
            if let svc = effectiveSvc, svc.mode == .launchd, singlePid == nil {
                let inspector = context.launchdInspector
                let snap = inspector.refresh(queryPrintForRunning: false, bypassPlistCache: true)
                try context.launchAgentManager.stop(service: svc, snapshot: snap) {
                    inspector.refresh(queryPrintForRunning: false, bypassPlistCache: true)
                }
                setForceToken(nil, forKey: group.projectKey)
                actionError = nil
                await refreshNow(forceLaunchd: true)
                return
            }
            let outcome = try await stopProcessTrees(group: group, service: effectiveSvc, singlePid: singlePid)
            applyStopOutcome(outcome, forGroupKey: group.projectKey)
            await refreshNow(forceLaunchd: true)
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func reconcileAndReloadServiceForStop(_ service: ServiceDefinition?) throws -> ServiceDefinition? {
        guard let svc = service else { return nil }
        try context.launchAgentManager.reconcileOrThrow(serviceId: svc.id, serviceStore: context.serviceStore)
        guard let reloaded = try context.serviceStore.service(id: svc.id) else {
            throw LoftError(code: .notFound, message: "Service '\(svc.id)' no longer exists after recovery.")
        }
        return reloaded
    }

    private func stopProcessTrees(
        group: ServiceGroup,
        service: ServiceDefinition?,
        singlePid: Int32?
    ) async throws -> CloseOutcome {
        let stopLease: StopLease? = (service?.mode == .loft && singlePid == nil)
            ? service.flatMap { try? context.runner.markStopping(serviceId: $0.id, matchingTrees: group.trees) }
            : nil
        let label = service.map { "id:\($0.id)" } ?? group.projectKey
        let scope: CloseScope = singlePid.map { .singlePid($0) } ?? .tree
        let outcome: CloseOutcome
        do {
            outcome = try await context.terminator.stop(
                group: group,
                trees: group.trees,
                scope: scope,
                targetLabel: label,
                config: config.termination
            )
        } catch {
            context.runner.finalizeStopping(lease: stopLease, stopped: false)
            throw error
        }
        let didStop: Bool = if case .stopped = outcome { true } else { false }
        context.runner.finalizeStopping(lease: stopLease, stopped: didStop)
        return outcome
    }

    private func applyStopOutcome(_ outcome: CloseOutcome, forGroupKey key: String) {
        switch outcome {
        case .stopped, .dryRun:
            setForceToken(nil, forKey: key)
            actionError = nil
        case let .portReassigned(port, owners):
            setForceToken(nil, forKey: key)
            actionError = "Original exited; port \(port) held by pid(s) \(owners)."
        case let .gracefulTimeout(token, _):
            setForceToken(token, forKey: key)
            actionError = "Process did not exit within timeout."
        }
    }

    public func redeemForceToken(forGroupKey groupKey: String) async {
        guard !stoppingTargets.contains(groupKey), let token = pendingForceTokens[groupKey] else { return }
        if remainingSeconds(for: token) == nil || token.consumed {
            setForceToken(nil, forKey: groupKey)
            actionError = "Force kill token expired; run Stop again if needed."
            return
        }
        setStopping(groupKey, active: true)
        defer { setStopping(groupKey, active: false) }
        do {
            _ = try await context.terminator.redeemForceToken(
                tokenId: token.tokenId,
                expectedTargetLabel: token.savedTargetLabel
            )
            setForceToken(nil, forKey: groupKey)
            actionError = nil
            await refreshNow(forceLaunchd: true)
        } catch {
            setForceToken(nil, forKey: groupKey)
            actionError = error.localizedDescription
        }
    }

    public func dismissForceToken(forGroupKey groupKey: String) {
        setForceToken(nil, forKey: groupKey)
    }

    public func submitService(_ service: ServiceDefinition) async -> Result<Void, LoftError> {
        var base = service
        base.mode = .loft
        let defaultGeneric = "com.loft.service.\(service.id)"
        let resolvedLabel = (service.launchd.label.isEmpty || service.launchd.label == defaultGeneric)
            ? "\(config.ownership.defaultLaunchdPrefix)\(service.id)"
            : service.launchd.label
        base.launchd.label = resolvedLabel
        if service.mode == .launchd {
            base.launchd.keepAlive = false
            base.launchd.runAtLoad = false
        }
        do {
            try context.serviceStore.create(base)
        } catch let err as LoftError {
            return .failure(err)
        } catch {
            return .failure(LoftError(code: .runtimeError, message: error.localizedDescription))
        }
        if service.mode == .launchd {
            let res = await CLIApplication.execute(
                arguments: ["promote", service.id, "--label", resolvedLabel, "--no-start", "--json"]
            ) { _ in self.context }
            if res.exitCode != 0 {
                let promoteMsg = Self.extractCLIErrorMessage(from: res)
                do {
                    try context.serviceStore.remove(id: service.id)
                    services = (try? context.serviceStore.load().services) ?? services
                    return .failure(LoftError(code: .runtimeError, message: promoteMsg))
                } catch {
                    services = (try? context.serviceStore.load().services) ?? services
                    let combined = "\(promoteMsg) (rollback failed: \(error.localizedDescription); "
                        + "registration '\(service.id)' may remain as Mode A)"
                    return .failure(LoftError(code: .runtimeError, message: combined))
                }
            }
        }
        await refreshNow(forceLaunchd: true)
        return .success(())
    }

    public func submitSaveDraft(_ draft: SaveServiceDraft) async -> Result<Void, LoftError> {
        let svc = ServiceDefinition(
            id: draft.id.trimmingCharacters(in: .whitespacesAndNewlines),
            name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
            mode: draft.mode,
            cwd: ServiceMatcher.canonicalPath(draft.cwd),
            command: draft.command,
            expectedPorts: draft.expectedPorts.sorted(),
            logoPath: draft.logoPath
        )
        return await submitService(svc)
    }

    @discardableResult
    public func createService(_ service: ServiceDefinition) async -> Bool {
        switch await submitService(service) {
        case .success:
            actionError = nil
            return true
        case let .failure(err):
            actionError = err.message
            return false
        }
    }

    @discardableResult
    public func saveTreeAsService(draft: SaveServiceDraft) async -> Bool {
        switch await submitSaveDraft(draft) {
        case .success:
            actionError = nil
            return true
        case let .failure(err):
            actionError = err.message
            return false
        }
    }

    @discardableResult
    public func saveGroupAsService(
        _ group: ServiceGroup,
        id: String,
        treeID: String? = nil,
        mode: ServiceMode = .loft
    ) async -> Bool {
        guard !group.trees.isEmpty else {
            actionError = "Group '\(group.title)' has no active process tree to save."
            return false
        }
        let targetTree: ProcessTree
        if let treeID {
            guard let matched = group.trees.first(where: { $0.id == treeID }) else {
                actionError = "Selected process tree '\(treeID)' is no longer running."
                return false
            }
            targetTree = matched
        } else if group.trees.count == 1 {
            targetTree = group.trees[0]
        } else {
            actionError = "Group '\(group.title)' has multiple trees; select a specific tree to save."
            return false
        }

        var draft = SaveServiceDraft.from(group: group, tree: targetTree)
        draft.id = id
        draft.mode = mode
        return await saveTreeAsService(draft: draft)
    }

    public func previewPromotePlist(id: String, noStart: Bool = false) async -> Result<String, LoftError> {
        var args = ["promote", id, "--dry-run"]
        if noStart { args.append("--no-start") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        guard res.exitCode == 0 else {
            return .failure(LoftError(code: .runtimeError, message: Self.extractCLIErrorMessage(from: res)))
        }
        return .success(res.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func promoteService(id: String, takeover: Bool = false, noStart: Bool = false) async {
        var args = ["promote", id, "--json"]
        if takeover { args.append("--takeover") }
        if noStart { args.append("--no-start") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        if res.exitCode != 0 {
            actionError = Self.extractCLIErrorMessage(from: res)
        } else {
            actionError = nil
        }
        await refreshNow(forceLaunchd: true)
    }

    public func demoteService(id: String, deletePlist: Bool = false) async {
        var args = ["demote", id, "--json"]
        if deletePlist { args.append("--delete-plist") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        if res.exitCode != 0 {
            actionError = Self.extractCLIErrorMessage(from: res)
        } else {
            actionError = nil
        }
        await refreshNow(forceLaunchd: true)
    }

    public func removeService(id: String, unload: Bool = true, deletePlist: Bool = false) async {
        var args = ["rm", id, "--yes", "--json"]
        if unload { args.append("--unload") }
        if deletePlist { args.append("--delete-plist") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        if res.exitCode != 0 {
            actionError = Self.extractCLIErrorMessage(from: res)
        } else {
            actionError = nil
        }
        await refreshNow(forceLaunchd: true)
    }

    public func previewCleanIdleAgents() async {
        guard !isCleaningIdle else { return }
        if let existing = cleanPreviewState, context.clock.nowDate() <= existing.expiresAt {
            return
        }
        isCleaningIdle = true
        defer { isCleaningIdle = false }
        do {
            let preview = try await CLIApplication.previewCleanDirect(thresholdSec: 4 * 3600, context: context)
            actionError = nil
            if preview.result.totalCandidates == 0 {
                cleanPreviewState = nil
                cleanStatusNotice = "No idle agent trees older than 4h."
            } else {
                let now = context.clock.nowDate()
                cleanStatusNotice = nil
                cleanPreviewState = CleanPreviewState(
                    result: preview.result,
                    allowedTargets: preview.targets,
                    createdAt: now,
                    expiresAt: now.addingTimeInterval(60)
                )
            }
        } catch {
            cleanPreviewState = nil
            actionError = error.localizedDescription
        }
    }

    public func dismissCleanPreview() {
        cleanPreviewState = nil
        cleanStatusNotice = nil
    }

    public func cleanIdleAgents(dryRun: Bool = false) async {
        guard !isCleaningIdle else { return }
        isCleaningIdle = true
        defer { isCleaningIdle = false }
        if dryRun {
            await runCleanViaCLI(dryRun: true)
            await refreshNow()
            return
        }
        let now = context.clock.nowDate()
        guard let preview = cleanPreviewState, now <= preview.expiresAt else {
            cleanPreviewState = nil
            cleanStatusNotice = "Clean preview expired; preview again."
            return
        }
        let allowed = preview.allowedTargets
        cleanPreviewState = nil
        guard !allowed.isEmpty else { return }
        var opts = CleanCommandOptions()
        opts.agentIdleSec = 4 * 3600
        opts.dryRun = false
        opts.yes = true
        opts.allowedTargets = allowed
        do {
            let data = try await CLIApplication.runCleanDirect(opts, context: context)
            actionError = nil
            if data.totalCandidates < allowed.count {
                cleanStatusNotice = "Stopped \(data.stoppedCount) of \(allowed.count) previewed agent(s)."
            } else {
                cleanStatusNotice = "Stopped \(data.stoppedCount)/\(data.totalCandidates) idle agent(s)."
            }
        } catch {
            actionError = error.localizedDescription
        }
        await refreshNow()
    }

    private func runCleanViaCLI(dryRun: Bool) async {
        var args = ["clean", "--agent-idle", "4h", "--json"]
        if dryRun { args.append("--dry-run") } else { args.append("--yes") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        cleanPreviewState = nil
        if res.exitCode != 0 {
            actionError = Self.extractCLIErrorMessage(from: res)
        } else if let env = try? CLIJSON.makeDecoder().decode(CleanEnvelopePayload.self, from: Data(res.stdout.utf8)),
                  let data = env.data {
            actionError = nil
            cleanStatusNotice = "\(data.totalCandidates) idle agent(s) eligible."
        }
    }

    @discardableResult
    public func saveConfig(_ updated: LoftConfig) -> String? {
        let oldSort = config.ui.defaultSort
        let oldIncludeSystem = config.scan.includeSystemPorts
        do {
            try context.configStore.save(updated)
            config = updated
            if updated.ui.defaultSort != oldSort {
                sortOrder = updated.ui.defaultSort
                sortAscending = Self.defaultAscending(for: updated.ui.defaultSort)
            }
            if updated.scan.includeSystemPorts != oldIncludeSystem {
                showSystemProcesses = updated.scan.includeSystemPorts
            }
            actionError = nil
            return nil
        } catch {
            actionError = error.localizedDescription
            return error.localizedDescription
        }
    }

    public func updateConfig(_ updated: LoftConfig) { _ = saveConfig(updated) }
}

private struct CleanEnvelopePayload: Decodable { let data: CleanResultData? }
