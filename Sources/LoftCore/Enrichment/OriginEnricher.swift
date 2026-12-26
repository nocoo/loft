import Foundation

public struct OriginLookup: Sendable {
    public let agentSet: Set<String>
    public let terminalSet: Set<String>

    public init(config: OwnershipConfig) {
        let agents = Set(config.codingAgents.map { $0.lowercased() })
        self.agentSet = agents
        self.terminalSet = Set(config.launchers.map { $0.lowercased() })
            .union(OwnershipConfig.default.launchers.map { $0.lowercased() })
            .subtracting(agents)
    }
}

public enum OriginEnricher {
    private static let shellSet: Set<String> = ["zsh", "bash", "fish", "sh", "nu"]

    public static func resolve(
        rootPID: Int32,
        byPID: [Int32: RawProcessInfo],
        roles: [Int32: NodeBoundaryRole],
        launchdSnapshot: LaunchdSnapshot,
        config: OwnershipConfig
    ) -> OriginInfo {
        resolve(
            rootPID: rootPID,
            byPID: byPID,
            roles: roles,
            launchdSnapshot: launchdSnapshot,
            lookup: OriginLookup(config: config)
        )
    }

    public static func resolve(
        rootPID: Int32,
        byPID: [Int32: RawProcessInfo],
        roles: [Int32: NodeBoundaryRole],
        launchdSnapshot: LaunchdSnapshot,
        lookup: OriginLookup
    ) -> OriginInfo {
        if let job = launchdSnapshot.jobsByPID[rootPID], !job.isApplicationGUI {
            return OriginInfo(kind: .launchd, label: job.label)
        }

        var chainNames: [String] = []
        var cur = byPID[rootPID]?.ppid ?? 0
        var visited = Set<Int32>([rootPID])

        while cur > 1, !visited.contains(cur), let proc = byPID[cur], chainNames.count < 12 {
            visited.insert(cur)
            chainNames.append(displayName(for: proc))
            cur = proc.ppid
        }

        for name in chainNames where lookup.agentSet.contains(name.lowercased()) {
            return OriginInfo(kind: .codingAgent, label: name, ancestorChain: chainNames)
        }
        if let outerHost = chainNames.first(where: {
            let lower = $0.lowercased()
            return lookup.terminalSet.contains(lower) && !shellSet.contains(lower)
        }) {
            return OriginInfo(kind: .terminal, label: outerHost, ancestorChain: chainNames)
        }
        for name in chainNames where lookup.terminalSet.contains(name.lowercased()) {
            return OriginInfo(kind: .terminal, label: name, ancestorChain: chainNames)
        }

        if let rootProc = byPID[rootPID] {
            if roles[rootPID] == .nonLauncherAppBundle || roles[rootPID] == .launcherHost {
                return OriginInfo(kind: .app, label: displayName(for: rootProc), ancestorChain: chainNames)
            }
            if rootProc.ppid == 1 && launchdSnapshot.availability == .available {
                return OriginInfo(kind: .orphan, label: "Orphan", ancestorChain: chainNames)
            }
        }

        return OriginInfo(kind: .unknown, label: "Unknown", ancestorChain: chainNames)
    }

    private static func displayName(for proc: RawProcessInfo) -> String {
        if let exe = proc.executablePath, let range = exe.range(of: ".app/") {
            let appName = PathString.lastComponent(String(exe[..<range.lowerBound]))
            if !appName.isEmpty { return appName }
        }
        if let exe = proc.executablePath {
            let base = PathString.lastComponent(exe)
            if !base.isEmpty { return base }
        }
        return proc.comm.hasPrefix("-") ? String(proc.comm.dropFirst()) : proc.comm
    }
}
