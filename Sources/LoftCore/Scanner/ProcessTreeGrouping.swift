import Foundation

extension BuildContext {
    func buildSingleTree(
        rootRaw: RawProcessInfo,
        unverifiedChain: Bool,
        claimed: inout Set<Int32>
    ) -> ProcessTree {
        let rootRole = roles[rootRaw.pid] ?? .normal
        let allowShellPiercing = rootRole == .managedServiceRoot || rootRole == .nonGuiLaunchdJobRoot

        func collectNode(pid: Int32, isRoot: Bool) -> ProcessNode? {
            guard let raw = byPID[pid], !claimed.contains(pid) else { return nil }
            let role = roles[pid] ?? .normal
            if !isRoot {
                if rootRole == .launcherHost {
                    return nil
                }
                if shouldPruneEdge(role: role, allowShellPiercing: allowShellPiercing) {
                    return nil
                }
            }
            claimed.insert(pid)
            let childNodes = (childrenByPPID[pid] ?? []).compactMap { collectNode(pid: $0, isRoot: false) }
            return makeNode(from: raw, role: role, children: childNodes)
        }

        let rootNode = collectNode(pid: rootRaw.pid, isRoot: true)
            ?? makeNode(from: rootRaw, role: rootRole, children: [])
        let flat = flattenNodes(rootNode)
        let totalFootprint = flat.reduce(UInt64(0)) { $0 + $1.footprintBytes }
        let totalCPU: Double? = flat.allSatisfy { $0.cpuPercent != nil }
            ? flat.reduce(0.0) { $0 + ($1.cpuPercent ?? 0) }
            : nil
        let job = launchdSnapshot.jobsByPID[rootRaw.pid]
        let origin = OriginEnricher.resolve(
            rootPID: rootRaw.pid,
            byPID: byPID,
            roles: roles,
            launchdSnapshot: launchdSnapshot,
            lookup: originLookup
        )
        return ProcessTree(
            root: rootNode,
            allNodes: flat,
            totalFootprintBytes: totalFootprint,
            totalCPUPercent: totalCPU,
            listeningSockets: mergeSocketArrays(flat.flatMap(\.listeningSockets)),
            origin: origin,
            launchdLabel: job?.label,
            launchdStateUnknown: rootRaw.ppid == 1 && launchdSnapshot.availability == .unavailable && job == nil,
            unverifiedChain: unverifiedChain
        )
    }

    func shouldPruneEdge(role: NodeBoundaryRole, allowShellPiercing: Bool) -> Bool {
        if role == .selfSupervisor || role == .managedServiceRoot || role == .nonGuiLaunchdJobRoot {
            return true
        }
        return !allowShellPiercing && role == .launcherHost
    }

    func makeNode(from raw: RawProcessInfo, role: NodeBoundaryRole, children: [ProcessNode]) -> ProcessNode {
        let fallbackName = raw.executablePath.map(PathString.lastComponent) ?? "pid:\(raw.pid)"
        return ProcessNode(
            pid: raw.pid,
            ppid: raw.ppid,
            pgid: raw.pgid,
            uid: raw.uid,
            startTimeEpochUs: raw.startTimeEpochUs,
            name: raw.comm.isEmpty ? fallbackName : raw.comm,
            executablePath: raw.executablePath,
            executableVnode: raw.executableVnode,
            arguments: raw.arguments,
            commandLine: raw.commandLine,
            cwd: raw.cwd,
            footprintBytes: raw.footprintBytes ?? 0,
            cpuPercent: raw.cpuPercent,
            listeningSockets: raw.listeningSockets,
            role: role,
            isLeaf: children.isEmpty,
            children: children
        )
    }

    func assembleServiceGroups(from trees: [ProcessTree]) -> [ServiceGroup] {
        struct Key: Hashable {
            let section: ServiceSection
            let projectKey: String
        }

        let externalMatches = computeUniqueExternalMatches(trees: trees)
        var matchedServiceIDs = Set<String>()
        var grouped: [Key: GroupBucket] = [:]

        for tree in trees {
            let managedMatch = matchManagedService(for: tree)
            let externalMatch = managedMatch == nil ? externalMatches.byTreeID[tree.id] : nil
            let matchedService = managedMatch ?? externalMatch
            let state: ServiceRuntimeState? = managedMatch != nil
                ? .runningManaged
                : (externalMatch != nil ? .runningExternal : nil)
            if let svc = matchedService { matchedServiceIDs.insert(svc.id) }

            let project = resolveProjectInfo(for: tree)
            let section = classifySection(tree: tree, project: project, matchedService: matchedService)
            let projKey = resolveProjectKey(tree: tree, project: project, matchedService: matchedService)
            let key = Key(section: section, projectKey: projKey)

            var bucket = grouped[key] ?? GroupBucket(
                trees: [],
                project: project,
                service: matchedService,
                state: state
            )
            bucket.trees.append(tree)
            if bucket.project == nil { bucket.project = project }
            grouped[key] = bucket
        }

        var result = grouped.map { key, bucket in
            makeActiveGroup(section: key.section, projectKey: key.projectKey, bucket: bucket)
        }
        appendInactiveServiceGroups(
            into: &result,
            matchedServiceIDs: matchedServiceIDs,
            ambiguousServiceIDs: externalMatches.ambiguousServiceIDs
        )
        return result.sorted { sortGroups($0, $1) }
    }

    func makeActiveGroup(section: ServiceSection, projectKey: String, bucket: GroupBucket) -> ServiceGroup {
        let sortedTrees = bucket.trees.sorted { $0.root.pid < $1.root.pid }
        let footprint = sortedTrees.reduce(UInt64(0)) { $0 + $1.totalFootprintBytes }
        let cpu: Double? = sortedTrees.allSatisfy { $0.totalCPUPercent != nil }
            ? sortedTrees.reduce(0.0) { $0 + ($1.totalCPUPercent ?? 0) }
            : nil
        let sockets = mergeSocketArrays(sortedTrees.flatMap(\.listeningSockets))
        let routes = sockets.flatMap { caddyRoutesByPort[$0.port] ?? [] }
        let firstTree = sortedTrees[0]
        let bundlePath = appBundlePath(from: firstTree.root.executablePath)
        let title = resolveDisplayTitle(bucket: bucket, firstTree: firstTree, bundlePath: bundlePath)
        let logo = LogoEnricher.resolve(
            customLogoPath: bucket.service?.logoPath,
            projectRoot: bucket.project?.rootPath,
            appBundlePath: bundlePath,
            commandLine: firstTree.root.commandLine
        )
        let isOwn = (bucket.project?.isOwnProject ?? false)
            || bucket.service != nil
            || isOwnLaunchd(firstTree.launchdLabel)

        return ServiceGroup(
            projectKey: projectKey,
            section: section,
            title: title,
            isOwnProject: isOwn,
            project: bucket.project,
            logo: logo,
            serviceDefinition: bucket.service,
            serviceState: bucket.state,
            trees: sortedTrees,
            totalFootprintBytes: footprint,
            totalCPUPercent: cpu,
            listeningSockets: sockets,
            caddyRoutes: Array(Set(routes)).sorted { $0.host < $1.host }
        )
    }

    func appendInactiveServiceGroups(
        into result: inout [ServiceGroup],
        matchedServiceIDs: Set<String>,
        ambiguousServiceIDs: Set<String>
    ) {
        let activePorts = Set(result.flatMap(\.listeningSockets).map(\.port))
        for svc in services where !matchedServiceIDs.contains(svc.id) {
            let state: ServiceRuntimeState = ambiguousServiceIDs.contains(svc.id)
                ? .ambiguous
                : (svc.expectedPorts.contains { activePorts.contains($0) } ? .portConflict : .stopped)
            let proj = enrichedProject(forCWD: svc.cwd)
            let logo = LogoEnricher.resolve(
                customLogoPath: svc.logoPath,
                projectRoot: proj?.rootPath ?? svc.cwd,
                appBundlePath: nil,
                commandLine: svc.command.joined(separator: " ")
            )
            let routes = svc.expectedPorts.flatMap { caddyRoutesByPort[$0] ?? [] }
            result.append(ServiceGroup(
                projectKey: "service:\(svc.id)",
                section: .services,
                title: svc.name,
                isOwnProject: true,
                project: proj,
                logo: logo,
                serviceDefinition: svc,
                serviceState: state,
                trees: [],
                totalFootprintBytes: 0,
                totalCPUPercent: nil,
                listeningSockets: [],
                caddyRoutes: Array(Set(routes)).sorted { $0.host < $1.host }
            ))
        }
    }
}

extension BuildContext {
    func computeUniqueExternalMatches(trees: [ProcessTree]) -> ExternalMatchSummary {
        guard !services.isEmpty else {
            return ExternalMatchSummary(byTreeID: [:], ambiguousServiceIDs: [])
        }
        var byTreeID: [String: ServiceDefinition] = [:]
        var ambiguous = Set<String>()
        var treesByCWD: [String: [ProcessTree]] = [:]
        for tree in trees where matchManagedService(for: tree) == nil {
            guard let cwd = tree.root.cwd else { continue }
            treesByCWD[memo.canonicalPath(cwd), default: []].append(tree)
        }

        var treesByService: [String: [ProcessTree]] = [:]
        var servicesByTree: [String: [ServiceDefinition]] = [:]
        for svc in services {
            let svcCWD = memo.canonicalPath(svc.cwd)
            let hits = (treesByCWD[svcCWD] ?? []).filter {
                ServiceMatcher.matchesExternal(
                    tree: $0,
                    definition: svc,
                    normalizedServiceCWD: svcCWD,
                    normalizedRootCWD: svcCWD
                )
            }
            treesByService[svc.id] = hits
            for tree in hits { servicesByTree[tree.id, default: []].append(svc) }
        }

        for svc in services {
            let hits = treesByService[svc.id] ?? []
            if hits.count > 1 {
                ambiguous.insert(svc.id)
                continue
            }
            guard hits.count == 1, let hit = hits.first else { continue }
            let competing = servicesByTree[hit.id] ?? []
            if competing.count == 1 {
                byTreeID[hit.id] = svc
            } else {
                ambiguous.formUnion(competing.map(\.id))
            }
        }
        return ExternalMatchSummary(byTreeID: byTreeID, ambiguousServiceIDs: ambiguous)
    }

    func matchManagedService(for tree: ProcessTree) -> ServiceDefinition? {
        if let managed = managedServiceByRootPID[tree.root.pid] {
            return managed
        }
        if let label = tree.launchdLabel {
            return services.first { $0.mode == .launchd && $0.launchd.label == label }
        }
        return nil
    }

    func classifySection(
        tree: ProcessTree,
        project: ProjectInfo?,
        matchedService: ServiceDefinition?
    ) -> ServiceSection {
        if matchedService != nil { return .services }
        if tree.root.role == .nonGuiLaunchdJobRoot { return .background }
        if tree.root.role == .launcherHost || tree.root.role == .nonLauncherAppBundle { return .otherPorts }
        if tree.root.uid != currentUID { return .otherPorts }
        if tree.launchdStateUnknown { return .otherPorts }

        let hasCaddyMatch = tree.listeningSockets.contains { caddyRoutesByPort[$0.port] != nil }
        let isInteractiveOrigin = tree.origin.kind == .codingAgent || tree.origin.kind == .terminal
        if (project?.isOwnProject ?? false) || hasCaddyMatch || isInteractiveOrigin {
            return .dev
        }
        let rootPaths = [tree.root.executablePath, tree.root.executableVnode?.regionPath].compactMap { $0 }
        if rootPaths.contains(where: {
            PathString.matchesAnyPrefixCaseInsensitive($0, prefixes: ProcessTreeBuilder.systemPathPrefixes)
        }) {
            return .otherPorts
        }
        if tree.origin.kind == .orphan { return .dev }
        return .otherPorts
    }

    func sortGroups(_ lhs: ServiceGroup, _ rhs: ServiceGroup) -> Bool {
        if lhs.section != rhs.section { return sectionOrder(lhs.section) < sectionOrder(rhs.section) }
        if lhs.isOwnProject != rhs.isOwnProject { return lhs.isOwnProject }
        if lhs.totalFootprintBytes != rhs.totalFootprintBytes {
            return lhs.totalFootprintBytes > rhs.totalFootprintBytes
        }
        return lhs.projectKey < rhs.projectKey
    }

    func sectionOrder(_ section: ServiceSection) -> Int {
        switch section {
        case .services: return 0
        case .dev: return 1
        case .background: return 2
        case .otherPorts: return 3
        }
    }

    func resolveProjectInfo(for tree: ProcessTree) -> ProjectInfo? {
        if tree.root.role == .launcherHost || tree.root.role == .nonLauncherAppBundle {
            return nil
        }
        let nonLauncherNodes = tree.allNodes
            .filter { $0.role != .launcherHost }
            .sorted { $0.pid < $1.pid }
        let candidateCWDs = ([tree.root.cwd] + nonLauncherNodes.map(\.cwd))
            .compactMap { $0 }
            .filter { $0 != "/" && $0 != homeDirectory }
        guard let cwd = candidateCWDs.first else { return nil }
        return enrichedProject(forCWD: cwd)
    }

    func enrichedProject(forCWD cwd: String) -> ProjectInfo? {
        if let cached = memo.projectByCWD[cwd] {
            return cached
        }
        let info = ProjectEnricher.enrich(
            cwd: cwd,
            expandedProjectRoots: expandedProjectRoots,
            homeDirectory: homeDirectory
        )
        memo.projectByCWD[cwd] = info
        return info
    }

    func resolveProjectKey(tree: ProcessTree, project: ProjectInfo?, matchedService: ServiceDefinition?) -> String {
        if let svc = matchedService { return "service:\(svc.id)" }
        if let root = project?.rootPath { return "repo:\(root)" }
        if let label = tree.launchdLabel { return "launchd:\(label)" }
        if let app = appBundlePath(from: tree.root.executablePath) { return "app:\(app)" }
        return "pid:\(tree.root.pid):\(tree.root.startTimeEpochUs)"
    }

    func appBundlePath(from exePath: String?) -> String? {
        guard let exePath, let range = exePath.range(of: ".app/") else { return nil }
        return String(exePath[..<range.upperBound].dropLast())
    }

    private static let genericBundleDirNames: Set<String> = [
        "macos", "data", "resources", "helpers", "contents", "bin", "frameworks"
    ]

    func resolveDisplayTitle(bucket: GroupBucket, firstTree: ProcessTree, bundlePath: String?) -> String {
        if let serviceName = bucket.service?.name, !serviceName.isEmpty {
            return serviceName
        }
        let appName = bundlePath.map {
            URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
        }
        if let project = bucket.project {
            let genericName = Self.genericBundleDirNames.contains(project.displayName.lowercased())
            if !genericName || project.isOwnProject {
                return project.displayName
            }
            if let appName, !appName.isEmpty {
                return appName
            }
        }
        if let appName, !appName.isEmpty {
            return appName
        }
        if let label = firstTree.launchdLabel {
            return Self.cleanLaunchdDisplayName(label)
        }
        return firstTree.root.name
    }

    static func cleanLaunchdDisplayName(_ label: String) -> String {
        if label.hasPrefix("application.") {
            let parts = label.dropFirst("application.".count).split(separator: ".")
            let trimmed = parts.reversed().drop { $0.allSatisfy(\.isNumber) }.reversed()
            if let last = trimmed.last, !last.isEmpty {
                return String(last)
            }
        }
        return label
    }

    func isOwnLaunchd(_ label: String?) -> Bool {
        guard let label else { return false }
        return config.ownership.ownLaunchdPrefixes.contains { label.hasPrefix($0) }
    }

    func flattenNodes(_ node: ProcessNode) -> [ProcessNode] {
        [node] + node.children.flatMap(flattenNodes)
    }

    func mergeSocketArrays(_ sockets: [ListeningSocket]) -> [ListeningSocket] {
        let grouped = Dictionary(grouping: sockets, by: \.port)
        return grouped.keys.sorted().map { port in
            let items = grouped[port] ?? []
            return ListeningSocket(
                port: port,
                addresses: items.flatMap(\.addresses),
                isIPv4: items.contains { $0.isIPv4 },
                isIPv6: items.contains { $0.isIPv6 }
            )
        }
    }

    static func indexLocalCaddyRoutes(_ routes: [CaddyRoute]) -> [Int: [CaddyRoute]] {
        var map: [Int: [CaddyRoute]] = [:]
        for route in routes where route.scope == .local {
            if let port = route.upstreamPort { map[port, default: []].append(route) }
        }
        return map
    }

    static func resolveManagedRoots(
        pidStates: [String: RuntimePidState],
        pidMap: [Int32: RawProcessInfo],
        services: [ServiceDefinition]
    ) -> [Int32: ServiceDefinition] {
        var map: [Int32: ServiceDefinition] = [:]
        let byID = Dictionary(uniqueKeysWithValues: services.map { ($0.id, $0) })
        for (svcID, state) in pidStates {
            guard state.state == .running || state.state == .stopping,
                  let pid = state.pid, let proc = pidMap[pid],
                  proc.startTimeEpochUs == state.startTimeEpochUs,
                  let def = byID[svcID] else { continue }
            map[pid] = def
        }
        return map
    }

    struct RoleResolutionContext {
        let selfPID: Int32
        let managedRootPIDs: Set<Int32>
        let registeredLaunchdLabels: Set<String>
        let launcherNames: Set<String>
    }

    static func resolveAllRoles(
        pidMap: [Int32: RawProcessInfo],
        launchdSnapshot: LaunchdSnapshot,
        context: RoleResolutionContext
    ) -> [Int32: NodeBoundaryRole] {
        pidMap.mapValues { proc in
            resolveRole(
                proc: proc,
                launchdJob: launchdSnapshot.jobsByPID[proc.pid],
                context: context
            )
        }
    }

    private static let shellNames: Set<String> = ["sh", "zsh", "bash", "fish", "nu"]

    private static func resolveRole(
        proc: RawProcessInfo,
        launchdJob: LaunchdJobInfo?,
        context: RoleResolutionContext
    ) -> NodeBoundaryRole {
        let candidatePaths = [proc.executablePath, proc.executableVnode?.regionPath].compactMap { $0 }
        let basenames = candidateBasenames(proc: proc, candidatePaths: candidatePaths)
        if proc.pid == context.selfPID || basenames.contains("loftapp") { return .selfSupervisor }
        if context.managedRootPIDs.contains(proc.pid) { return .managedServiceRoot }
        if let job = launchdJob, !job.isApplicationGUI, context.registeredLaunchdLabels.contains(job.label) {
            return .nonGuiLaunchdJobRoot
        }
        let nonShellLauncher = basenames.contains { context.launcherNames.contains($0) && !shellNames.contains($0) }
            || candidatePaths.contains { PathString.matchesAppBundleName($0, in: context.launcherNames) }
        if nonShellLauncher { return .launcherHost }
        if let job = launchdJob, !job.isApplicationGUI { return .nonGuiLaunchdJobRoot }
        if basenames.contains(where: { context.launcherNames.contains($0) }) { return .launcherHost }
        if candidatePaths.contains(where: PathString.isAppBundleExecutable) { return .nonLauncherAppBundle }
        if let job = launchdJob, job.isApplicationGUI { return .nonLauncherAppBundle }
        return .normal
    }

    private static func candidateBasenames(proc: RawProcessInfo, candidatePaths: [String]) -> [String] {
        var names = candidatePaths.map { PathString.lastComponent($0).lowercased() }.filter { !$0.isEmpty }
        let comm = proc.comm.hasPrefix("-") ? String(proc.comm.dropFirst()) : proc.comm
        if !comm.isEmpty { names.append(comm.lowercased()) }
        return names
    }
}
