import Foundation

public enum ServiceFormValidator {
    public static func parsePorts(_ text: String) -> Result<[Int], LoftError> {
        let rawTokens = text
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if rawTokens.count == 1 && rawTokens[0].isEmpty {
            return .success([])
        }
        var seen = Set<Int>()
        var ports: [Int] = []
        for token in rawTokens {
            guard !token.isEmpty else {
                return .failure(LoftError(code: .invalidArgs, message: "Remove empty commas in expected ports."))
            }
            guard let port = Int(token), (1...65535).contains(port) else {
                return .failure(
                    LoftError(code: .invalidArgs, message: "Invalid port '\(token)'. Use integers 1–65535.")
                )
            }
            if seen.insert(port).inserted {
                ports.append(port)
            }
        }
        return .success(ports)
    }
}

extension LoftViewModel {
    public func inspectProjectDirectory(_ path: String) -> ProjectRegistrationPreview {
        ProjectRegistrationInspector.inspect(
            directory: path,
            caddyRoutes: snapshot?.caddyStatus.routes ?? [],
            projectRoots: config.ownership.projectRoots
        )
    }

    public func fetchHexlyIconPreview(ownerRepo: String) async -> Result<HexlyIconPayload, LoftError> {
        guard let slug = GitHubRepoSlug.parse(ownerRepo) else {
            return .failure(LoftError(code: .invalidArgs, message: "Use GitHub 'owner/repo' format (e.g. nocoo/loft)."))
        }
        return await context.hexlyIconClient.fetchIconPayload(owner: slug.owner, repo: slug.repo)
    }

    public func persistHexlyIcon(
        _ payload: HexlyIconPayload,
        targetSlug: String
    ) -> Result<HexlyIconFetchResult, LoftError> {
        let safeSlug = ProjectRegistrationInspector.sanitizeSlug(
            targetSlug.isEmpty ? payload.identity.repo : targetSlug
        )
        return context.hexlyIconClient.persistIconPayload(
            payload,
            targetSlug: safeSlug,
            iconsDir: context.paths.iconsDir
        )
    }

    public func beginManagedIconSubmission(atPath path: String) {
        let canonical = ServiceMatcher.canonicalPath(path)
        inFlightManagedIconClaims[canonical, default: 0] += 1
    }

    public func endManagedIconSubmission(atPath path: String, cleanupIfCreated: Bool) {
        let canonical = ServiceMatcher.canonicalPath(path)
        let remaining = max(0, (inFlightManagedIconClaims[canonical] ?? 1) - 1)
        if remaining == 0 {
            inFlightManagedIconClaims.removeValue(forKey: canonical)
        } else {
            inFlightManagedIconClaims[canonical] = remaining
        }
        if cleanupIfCreated && remaining == 0 {
            cleanupUnreferencedManagedIcon(atPath: path)
        }
    }

    public func cleanupUnreferencedManagedIcon(atPath path: String) {
        let canonicalIconsDir = ServiceMatcher.canonicalPath(context.paths.iconsDir.path)
        let prefix = canonicalIconsDir.hasSuffix("/") ? canonicalIconsDir : "\(canonicalIconsDir)/"
        let canonicalTarget = ServiceMatcher.canonicalPath(path)
        guard canonicalTarget.hasPrefix(prefix),
              (inFlightManagedIconClaims[canonicalTarget] ?? 0) == 0 else { return }
        try? context.serviceStore.withLockedRead { registry in
            let isReferenced: (ServiceDefinition) -> Bool = { svc in
                guard let logo = svc.logoPath else { return false }
                return logo == path || ServiceMatcher.canonicalPath(logo) == canonicalTarget
            }
            guard !registry.services.contains(where: isReferenced),
                  !services.contains(where: isReferenced) else {
                return
            }
            try? FileManager.default.removeItem(atPath: canonicalTarget)
        }
    }

    public func fetchHexlyIcon(
        ownerRepo: String,
        targetSlug: String
    ) async -> Result<HexlyIconFetchResult, LoftError> {
        guard let slug = GitHubRepoSlug.parse(ownerRepo) else {
            return .failure(LoftError(code: .invalidArgs, message: "Use GitHub 'owner/repo' format (e.g. nocoo/loft)."))
        }
        let safeSlug = ProjectRegistrationInspector.sanitizeSlug(targetSlug.isEmpty ? slug.repo : targetSlug)
        return await context.hexlyIconClient.fetchAndCacheIcon(
            owner: slug.owner,
            repo: slug.repo,
            targetSlug: safeSlug,
            iconsDir: context.paths.iconsDir
        )
    }

    @discardableResult
    public func updateService(_ updated: ServiceDefinition) async -> Result<ServiceDefinition, LoftError> {
        do {
            var savedService: ServiceDefinition?
            let registry = try context.serviceStore.mutate { registry in
                guard let idx = registry.services.firstIndex(where: { $0.id == updated.id }) else {
                    throw LoftError(code: .notFound, message: "Service '\(updated.id)' not found.")
                }
                var existing = registry.services[idx]
                existing.name = updated.name.trimmingCharacters(in: .whitespacesAndNewlines)
                existing.cwd = ServiceMatcher.canonicalPath(updated.cwd)
                existing.command = updated.command
                existing.expectedPorts = updated.expectedPorts.sorted()
                existing.url = updated.url
                existing.logoPath = updated.logoPath
                existing.autoStartWithLoft = updated.autoStartWithLoft
                registry.services[idx] = existing
                savedService = existing
            }
            services = registry.services
            guard let saved = savedService else {
                let err = LoftError(code: .notFound, message: "Service '\(updated.id)' not found.")
                actionError = err.message
                return .failure(err)
            }
            actionError = nil
            showActionNotice("Updated '\(saved.name)'")
            await refreshNow(forceLaunchd: true)
            return .success(saved)
        } catch let err as LoftError {
            actionError = err.message
            return .failure(err)
        } catch {
            let err = LoftError(code: .runtimeError, message: error.localizedDescription)
            actionError = err.message
            return .failure(err)
        }
    }

    @discardableResult
    public func quickRegisterGroup(_ group: ServiceGroup) async -> Result<ServiceDefinition, LoftError> {
        guard !registeringGroups.contains(group.projectKey) else {
            return .failure(LoftError(code: .runtimeError, message: "Registration already in progress."))
        }
        guard !group.trees.isEmpty else {
            let err = LoftError(code: .notFound, message: "Group '\(group.title)' has no active process tree.")
            actionError = err.message
            return .failure(err)
        }
        guard group.trees.count == 1, let tree = group.trees.first else {
            let msg = "Group '\(group.title)' has \(group.trees.count) process trees; select one in Save as Service."
            let err = LoftError(code: .ambiguousTarget, message: msg)
            actionError = err.message
            return .failure(err)
        }

        setRegistering(group.projectKey, active: true)
        defer { setRegistering(group.projectKey, active: false) }

        var draft = SaveServiceDraft.from(group: group, tree: tree)
        draft.id = nextAvailableServiceID(base: draft.id)
        let iconNote = await enrichQuickRegisterDraft(&draft, group: group)
        let treePorts = Set(tree.listeningSockets.map(\.port))
        let matchedURL = group.caddyRoutes
            .first { route in route.upstreamPort.map { treePorts.contains($0) } ?? false }?
            .clickableURL

        let svc = ServiceDefinition(
            id: draft.id,
            name: draft.name,
            mode: .loft,
            cwd: ServiceMatcher.canonicalPath(draft.cwd),
            command: draft.command,
            expectedPorts: draft.expectedPorts.sorted(),
            url: matchedURL,
            logoPath: draft.logoPath
        )
        switch await submitService(svc) {
        case .success:
            actionError = nil
            showActionNotice("Registered '\(svc.name)' (id:\(svc.id))\(iconNote)")
            return .success(svc)
        case let .failure(err):
            actionError = err.message
            return .failure(err)
        }
    }

    private func enrichQuickRegisterDraft(_ draft: inout SaveServiceDraft, group: ServiceGroup) async -> String {
        guard config.ui.autoFetchHexlyIcons else { return "" }
        let repoSlug = GitRemoteParser.parseGitHubOrigin(at: draft.cwd)
            ?? group.project.flatMap { GitRemoteParser.parseGitHubOrigin(at: $0.rootPath) }
        guard let repoSlug,
              case let .success(fetched) = await context.hexlyIconClient.fetchAndCacheIcon(
                  owner: repoSlug.owner,
                  repo: repoSlug.repo,
                  targetSlug: draft.id,
                  iconsDir: context.paths.iconsDir
              ) else {
            return ""
        }
        draft.logoPath = fetched.localIconPath
        if draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !fetched.identity.title.isEmpty {
            draft.name = fetched.identity.title
        }
        return " · icon from hexly.ai"
    }

    @discardableResult
    public func syncHexlyIcon(
        forServiceID id: String,
        explicitOwnerRepo: String? = nil
    ) async -> Result<ServiceDefinition, LoftError> {
        guard let initial = services.first(where: { $0.id == id }) else {
            let err = LoftError(code: .notFound, message: "Service '\(id)' not found.")
            actionError = err.message
            return .failure(err)
        }
        let repoSlug = resolveGitHubRepo(forCWD: initial.cwd, explicitOwnerRepo: explicitOwnerRepo)
        guard let slug = repoSlug else {
            let err = LoftError(
                code: .notFound,
                message: "No GitHub remote found in '\(initial.cwd)' for hexly.ai lookup."
            )
            actionError = err.message
            return .failure(err)
        }

        let fetched = await context.hexlyIconClient.fetchIconPayload(owner: slug.owner, repo: slug.repo)
        switch fetched {
        case let .failure(err):
            actionError = err.message
            return .failure(err)
        case let .success(payload):
            return await commitSyncedIconPayload(payload, forServiceID: id)
        }
    }

    private func resolveGitHubRepo(forCWD cwd: String, explicitOwnerRepo: String?) -> GitHubRepoSlug? {
        if let explicit = explicitOwnerRepo?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return GitHubRepoSlug.parse(explicit)
        }
        if let direct = GitRemoteParser.parseGitHubOrigin(at: cwd) {
            return direct
        }
        if let enclosing = ProjectEnricher.enrich(cwd: cwd, projectRoots: config.ownership.projectRoots) {
            return GitRemoteParser.parseGitHubOrigin(at: enclosing.rootPath)
        }
        return nil
    }

    private func commitSyncedIconPayload(
        _ payload: HexlyIconPayload,
        forServiceID id: String
    ) async -> Result<ServiceDefinition, LoftError> {
        do {
            var updatedService: ServiceDefinition?
            let registry = try context.serviceStore.mutate { registry in
                guard let idx = registry.services.firstIndex(where: { $0.id == id }) else {
                    throw LoftError(code: .notFound, message: "Service '\(id)' was removed during icon sync.")
                }
                let persisted = context.hexlyIconClient.persistIconPayload(
                    payload,
                    targetSlug: id,
                    iconsDir: context.paths.iconsDir
                )
                switch persisted {
                case let .failure(err):
                    throw err
                case let .success(saved):
                    registry.services[idx].logoPath = saved.localIconPath
                    updatedService = registry.services[idx]
                }
            }
            services = registry.services
            guard let updated = updatedService else {
                let err = LoftError(code: .notFound, message: "Service '\(id)' not found.")
                actionError = err.message
                return .failure(err)
            }
            actionError = nil
            showActionNotice("Synced '\(updated.name)' icon from hexly.ai")
            await refreshNow(forceLaunchd: true)
            return .success(updated)
        } catch let err as LoftError {
            actionError = err.message
            return .failure(err)
        } catch {
            let err = LoftError(code: .runtimeError, message: error.localizedDescription)
            actionError = err.message
            return .failure(err)
        }
    }

    func nextAvailableServiceID(base: String) -> String {
        let existing = Set(services.map(\.id))
        let clean = ProjectRegistrationInspector.sanitizeSlug(base)
        if ServiceStore.isValidServiceID(clean), !existing.contains(clean) {
            return clean
        }
        for suffix in 2...99 {
            let candidate = suffixedServiceID(base: clean, suffix: "-\(suffix)")
            if ServiceStore.isValidServiceID(candidate), !existing.contains(candidate) {
                return candidate
            }
        }
        let ts = Int(context.clock.nowDate().timeIntervalSince1970)
        for attempt in 0...99 {
            let tag = attempt == 0 ? "-\(ts)" : "-\(ts)-\(attempt)"
            let candidate = suffixedServiceID(base: clean, suffix: tag)
            if ServiceStore.isValidServiceID(candidate), !existing.contains(candidate) {
                return candidate
            }
        }
        return suffixedServiceID(base: "svc", suffix: "-\(UUID().uuidString.prefix(8).lowercased())")
    }

    private func suffixedServiceID(base: String, suffix: String) -> String {
        let maxBaseLen = max(1, 64 - suffix.count)
        let prefix = ProjectRegistrationInspector.sanitizeSlug(base, maxLength: maxBaseLen)
        return "\(prefix)\(suffix)"
    }
}
