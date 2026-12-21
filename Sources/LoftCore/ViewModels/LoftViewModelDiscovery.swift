import Foundation

public struct BatchDiscoveryRegistrationResult: Sendable, Equatable {
    public let registered: [ServiceDefinition]
    public let failures: [String]

    public init(registered: [ServiceDefinition], failures: [String]) {
        self.registered = registered
        self.failures = failures
    }
}

extension LoftViewModel {
    @discardableResult
    public func runWorkspaceDiscovery(
        directories: [String]? = nil,
        isAutomatic: Bool = false
    ) async -> WorkspaceDiscoveryReport? {
        guard !isDiscoveringWorkspace else { return lastDiscoveryReport }
        let now = context.clock.nowDate()
        if isAutomatic {
            guard config.discovery.enabled,
                  WorkspaceDiscoveryScanner.isAutoScanDue(
                      lastAutoScanEpochSec: config.discovery.lastAutoScanEpochSec,
                      now: now
                  ) else {
                return nil
            }
        }

        let targetDirs = directories ?? config.discovery.scanDirectories
        let currentServices = services
        let ignored = config.discovery.ignoredDirectories
        let routes = snapshot?.caddyStatus.routes ?? []
        let projectRoots = config.ownership.projectRoots

        isDiscoveringWorkspace = true
        defer { isDiscoveringWorkspace = false }

        let report = await Task.detached(priority: .utility) {
            WorkspaceDiscoveryScanner.scan(
                directories: targetDirs,
                registeredServices: currentServices,
                ignoredDirectories: ignored,
                caddyRoutes: routes,
                projectRoots: projectRoots,
                now: now
            )
        }.value

        lastDiscoveryReport = report
        discoveredCandidates = report.candidates
        if !report.candidates.isEmpty {
            discoveryPromptDismissed = false
        }
        if isAutomatic {
            var next = config
            next.discovery.lastAutoScanEpochSec = Int64(now.timeIntervalSince1970)
            _ = saveConfig(next)
        }
        return report
    }

    public func dismissDiscoveryPrompt() {
        discoveryPromptDismissed = true
    }

    public func ignoreDiscoveredCandidate(path: String) {
        let canonical = WorkspaceDiscoveryScanner.expandDirectoryPath(path)
        var next = config
        if !next.discovery.ignoredDirectories.contains(canonical) {
            next.discovery.ignoredDirectories.append(canonical)
            _ = saveConfig(next)
        }
        discoveredCandidates.removeAll { ServiceMatcher.canonicalPath($0.rootPath) == canonical }
    }

    public func clearIgnoredDiscoveryDirectories() {
        guard !config.discovery.ignoredDirectories.isEmpty else { return }
        var next = config
        next.discovery.ignoredDirectories = []
        _ = saveConfig(next)
        showActionNotice("Cleared ignored workspace directories")
    }

    public func registerDiscoveredCandidates(
        _ drafts: [DiscoveredRegistrationDraft]
    ) async -> BatchDiscoveryRegistrationResult {
        guard !drafts.isEmpty else {
            return BatchDiscoveryRegistrationResult(registered: [], failures: [])
        }
        var registered: [ServiceDefinition] = []
        var failures: [String] = []
        let autoFetchIcon = config.ui.autoFetchHexlyIcons

        for draft in drafts {
            let trimmedID = draft.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedName = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !draft.command.isEmpty else {
                failures.append("\(trimmedName.isEmpty ? trimmedID : trimmedName): command is required.")
                continue
            }
            var logoPath = draft.candidate.localLogoPath
            if logoPath == nil, autoFetchIcon, let ownerRepo = draft.candidate.githubOwnerRepo {
                if case let .success(fetched) = await fetchHexlyIcon(ownerRepo: ownerRepo, targetSlug: trimmedID) {
                    logoPath = fetched.localIconPath
                }
            }
            let svc = ServiceDefinition(
                id: trimmedID,
                name: trimmedName.isEmpty ? trimmedID : trimmedName,
                mode: .loft,
                cwd: draft.candidate.rootPath,
                command: draft.command,
                expectedPorts: draft.expectedPorts.sorted(),
                url: draft.url,
                logoPath: logoPath,
                autoStartWithLoft: draft.autoStartWithLoft
            )
            switch await submitService(svc) {
            case .success:
                registered.append(svc)
                let canonical = ServiceMatcher.canonicalPath(draft.candidate.rootPath)
                discoveredCandidates.removeAll { ServiceMatcher.canonicalPath($0.rootPath) == canonical }
            case let .failure(err):
                failures.append("\(svc.name): \(err.message)")
            }
        }

        if !registered.isEmpty {
            let suffix = failures.isEmpty ? "" : " (\(failures.count) failed)"
            let plural = registered.count == 1 ? "" : "s"
            showActionNotice("Registered \(registered.count) discovered service\(plural)\(suffix)")
        }
        return BatchDiscoveryRegistrationResult(registered: registered, failures: failures)
    }
}
