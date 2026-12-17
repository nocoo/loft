import Foundation

extension LoftViewModel {
    public func startService(id: String, takeover: Bool = false) async {
        var args = ["start", id, "--json"]
        if takeover { args.append("--takeover") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        if res.exitCode != 0 {
            lastError = res.stderr.isEmpty ? res.stdout : res.stderr
        } else {
            lastError = nil
        }
        await refreshNow(forceLaunchd: true)
    }

    public func restartService(id: String, takeover: Bool = false) async {
        var args = ["restart", id, "--json"]
        if takeover { args.append("--takeover") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        if res.exitCode != 0 {
            lastError = res.stderr.isEmpty ? res.stdout : res.stderr
        } else {
            lastError = nil
        }
        await refreshNow(forceLaunchd: true)
    }

    public func stopGroup(_ group: ServiceGroup, singlePid: Int32? = nil) async {
        setStopping(group.projectKey, active: true)
        defer { setStopping(group.projectKey, active: false) }

        do {
            if let svc = group.serviceDefinition, svc.mode == .launchd, singlePid == nil {
                let snap = context.launchdInspector.refresh(queryPrintForRunning: false)
                try context.launchAgentManager.stop(service: svc, snapshot: snap)
                setForceToken(nil, forKey: group.projectKey)
                lastError = nil
                await refreshNow(forceLaunchd: true)
                return
            }

            let label = group.serviceDefinition.map { "id:\($0.id)" } ?? group.projectKey
            let scope: CloseScope = singlePid.map { .singlePid($0) } ?? .tree
            let outcome = try await context.terminator.stop(
                group: group,
                trees: group.trees,
                scope: scope,
                targetLabel: label,
                config: config.termination
            )
            switch outcome {
            case .stopped, .dryRun:
                setForceToken(nil, forKey: group.projectKey)
                lastError = nil
            case let .portReassigned(port, owners):
                setForceToken(nil, forKey: group.projectKey)
                lastError = "Original exited; port \(port) held by pid(s) \(owners)."
            case let .gracefulTimeout(token, _):
                setForceToken(token, forKey: group.projectKey)
                lastError = "Process did not exit within timeout."
            }
            await refreshNow(forceLaunchd: true)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func redeemForceToken(forGroupKey groupKey: String) async {
        guard let token = pendingForceTokens[groupKey] else { return }
        setStopping(groupKey, active: true)
        defer { setStopping(groupKey, active: false) }
        do {
            _ = try await context.terminator.redeemForceToken(
                tokenId: token.tokenId,
                expectedTargetLabel: token.savedTargetLabel
            )
            setForceToken(nil, forKey: groupKey)
            lastError = nil
            await refreshNow(forceLaunchd: true)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func saveGroupAsService(_ group: ServiceGroup, id: String, mode: ServiceMode = .loft) async {
        guard let tree = group.trees.first else { return }
        let cmd = !tree.root.arguments.isEmpty
            ? tree.root.arguments
            : [tree.root.executablePath ?? tree.root.name]
        let cwd = ServiceMatcher.canonicalPath(tree.root.cwd ?? FileManager.default.currentDirectoryPath)
        let svc = ServiceDefinition(
            id: id,
            name: group.title,
            mode: mode,
            cwd: cwd,
            command: cmd,
            expectedPorts: group.listeningSockets.map(\.port).sorted()
        )
        do {
            try context.serviceStore.upsert(svc)
            lastError = nil
            await refreshNow(forceLaunchd: true)
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func promoteService(id: String, noStart: Bool = false) async {
        var args = ["promote", id, "--takeover", "--json"]
        if noStart { args.append("--no-start") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        if res.exitCode != 0 { lastError = res.stderr.isEmpty ? res.stdout : res.stderr } else { lastError = nil }
        await refreshNow(forceLaunchd: true)
    }

    public func demoteService(id: String, deletePlist: Bool = false) async {
        var args = ["demote", id, "--json"]
        if deletePlist { args.append("--delete-plist") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        if res.exitCode != 0 { lastError = res.stderr.isEmpty ? res.stdout : res.stderr } else { lastError = nil }
        await refreshNow(forceLaunchd: true)
    }

    public func cleanIdleAgents(dryRun: Bool = false) async {
        var args = ["clean", "--agent-idle", "4h", "--json"]
        if dryRun { args.append("--dry-run") } else { args.append("--yes") }
        let res = await CLIApplication.execute(arguments: args) { _ in self.context }
        if res.exitCode != 0 { lastError = res.stderr.isEmpty ? res.stdout : res.stderr } else { lastError = nil }
        await refreshNow()
    }

    public func updateConfig(_ updated: LoftConfig) {
        do {
            try context.configStore.save(updated)
            config = updated
            sortOrder = updated.ui.defaultSort
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }
}
