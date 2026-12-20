import Foundation

extension LoftViewModel {
    public func inspectProjectDirectory(_ path: String) -> ProjectRegistrationPreview {
        ProjectRegistrationInspector.inspect(
            directory: path,
            caddyRoutes: snapshot?.caddyStatus.routes ?? [],
            projectRoots: config.ownership.projectRoots
        )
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
    public func quickRegisterGroup(_ group: ServiceGroup) async -> Result<ServiceDefinition, LoftError> {
        guard let tree = group.trees.first else {
            let err = LoftError(code: .notFound, message: "Group '\(group.title)' has no active process tree.")
            actionError = err.message
            return .failure(err)
        }
        var draft = SaveServiceDraft.from(group: group, tree: tree)
        if let rootPath = group.project?.rootPath {
            draft.cwd = ServiceMatcher.canonicalPath(rootPath)
        }
        let uniqueID = nextAvailableServiceID(base: draft.id)
        draft.id = uniqueID

        var iconNote = ""
        if let repoSlug = GitRemoteParser.parseGitHubOrigin(at: draft.cwd) {
            if case let .success(fetched) = await context.hexlyIconClient.fetchAndCacheIcon(
                owner: repoSlug.owner,
                repo: repoSlug.repo,
                targetSlug: uniqueID,
                iconsDir: context.paths.iconsDir
            ) {
                draft.logoPath = fetched.localIconPath
                if !fetched.identity.title.isEmpty {
                    draft.name = fetched.identity.title
                }
                iconNote = " · icon from hexly.ai"
            }
        }

        let svc = ServiceDefinition(
            id: draft.id,
            name: draft.name,
            mode: .loft,
            cwd: ServiceMatcher.canonicalPath(draft.cwd),
            command: draft.command,
            expectedPorts: draft.expectedPorts.sorted(),
            url: group.caddyRoutes.first?.clickableURL,
            logoPath: draft.logoPath
        )
        switch await submitService(svc) {
        case .success:
            actionError = nil
            actionNotice = "Registered '\(svc.name)' (id:\(svc.id))\(iconNote)"
            return .success(svc)
        case let .failure(err):
            actionError = err.message
            return .failure(err)
        }
    }

    @discardableResult
    public func syncHexlyIcon(
        forServiceID id: String,
        explicitOwnerRepo: String? = nil
    ) async -> Result<ServiceDefinition, LoftError> {
        guard var target = services.first(where: { $0.id == id }) else {
            let err = LoftError(code: .notFound, message: "Service '\(id)' not found.")
            actionError = err.message
            return .failure(err)
        }
        let repoSlug: GitHubRepoSlug?
        if let explicit = explicitOwnerRepo?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            repoSlug = GitHubRepoSlug.parse(explicit)
        } else {
            repoSlug = GitRemoteParser.parseGitHubOrigin(at: target.cwd)
        }
        guard let slug = repoSlug else {
            let err = LoftError(
                code: .notFound,
                message: "No GitHub remote found in '\(target.cwd)' for hexly.ai lookup."
            )
            actionError = err.message
            return .failure(err)
        }

        let fetched = await context.hexlyIconClient.fetchAndCacheIcon(
            owner: slug.owner,
            repo: slug.repo,
            targetSlug: target.id,
            iconsDir: context.paths.iconsDir
        )
        switch fetched {
        case let .failure(err):
            actionError = err.message
            return .failure(err)
        case let .success(result):
            target.logoPath = result.localIconPath
            do {
                _ = try context.serviceStore.upsert(target)
                services = try context.serviceStore.load().services
                actionError = nil
                actionNotice = "Synced '\(target.name)' icon from hexly.ai"
                await refreshNow(forceLaunchd: true)
                return .success(target)
            } catch {
                let err = LoftError(code: .runtimeError, message: error.localizedDescription)
                actionError = err.message
                return .failure(err)
            }
        }
    }

    private func nextAvailableServiceID(base: String) -> String {
        let existing = Set(services.map(\.id))
        let clean = ProjectRegistrationInspector.sanitizeSlug(base)
        if !existing.contains(clean) { return clean }
        for suffix in 2...99 {
            let candidate = "\(clean)-\(suffix)"
            if !existing.contains(candidate) { return candidate }
        }
        return "\(clean)-\(Int(context.clock.nowDate().timeIntervalSince1970))"
    }
}
