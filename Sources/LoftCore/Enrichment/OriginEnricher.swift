import Foundation

public enum OriginEnricher {
    public static func resolve(
        rootPID: Int32,
        byPID: [Int32: RawProcessInfo],
        roles: [Int32: NodeBoundaryRole],
        launchdSnapshot: LaunchdSnapshot,
        config: OwnershipConfig
    ) -> OriginInfo {
        if let job = launchdSnapshot.jobsByPID[rootPID], !job.isApplicationGUI {
            return OriginInfo(kind: .launchd, label: job.label)
        }

        let agentSet = Set(config.codingAgents.map { $0.lowercased() })
        let terminalSet = Set(config.launchers.map { $0.lowercased() }).subtracting(agentSet)

        var chainNames: [String] = []
        var cur = byPID[rootPID]?.ppid ?? 0
        var visited = Set<Int32>([rootPID])

        while cur > 1, !visited.contains(cur), let proc = byPID[cur], chainNames.count < 12 {
            visited.insert(cur)
            let name = displayName(for: proc)
            chainNames.append(name)
            cur = proc.ppid
        }

        for name in chainNames {
            let lower = name.lowercased()
            if agentSet.contains(lower) {
                return OriginInfo(kind: .codingAgent, label: name, ancestorChain: chainNames)
            }
        }
        let shellSet: Set<String> = ["zsh", "bash", "fish", "sh", "nu"]
        if let outerHost = chainNames.first(where: {
            let lower = $0.lowercased()
            return terminalSet.contains(lower) && !shellSet.contains(lower)
        }) {
            return OriginInfo(kind: .terminal, label: outerHost, ancestorChain: chainNames)
        }
        for name in chainNames {
            let lower = name.lowercased()
            if terminalSet.contains(lower) {
                return OriginInfo(kind: .terminal, label: name, ancestorChain: chainNames)
            }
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
            let appPart = String(exe[..<range.lowerBound])
            let appName = URL(fileURLWithPath: appPart).lastPathComponent
            if !appName.isEmpty { return appName }
        }
        if let exe = proc.executablePath {
            let base = URL(fileURLWithPath: exe).lastPathComponent
            if !base.isEmpty { return base }
        }
        return proc.comm.hasPrefix("-") ? String(proc.comm.dropFirst()) : proc.comm
    }
}
