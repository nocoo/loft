import Foundation

public struct TreeIdleHistory: Sendable, Codable, Equatable {
    public let treeID: String
    public let rootPID: Int32
    public let rootStartTimeEpochUs: Int64
    public let idleSeconds: TimeInterval
    public let continuousSampleCount: Int

    public init(
        treeID: String,
        rootPID: Int32,
        rootStartTimeEpochUs: Int64,
        idleSeconds: TimeInterval,
        continuousSampleCount: Int
    ) {
        self.treeID = treeID
        self.rootPID = rootPID
        self.rootStartTimeEpochUs = rootStartTimeEpochUs
        self.idleSeconds = idleSeconds
        self.continuousSampleCount = continuousSampleCount
    }
}

public struct DaemonHistorySnapshot: Sendable, Codable, Equatable {
    public let capturedAt: Date
    public let alerts: [AlertItem]
    public let idleHistories: [TreeIdleHistory]
    public let monitoringSeconds: TimeInterval

    public init(
        capturedAt: Date,
        alerts: [AlertItem],
        idleHistories: [TreeIdleHistory],
        monitoringSeconds: TimeInterval
    ) {
        self.capturedAt = capturedAt
        self.alerts = alerts
        self.idleHistories = idleHistories
        self.monitoringSeconds = monitoringSeconds
    }
}

public final class AlertEvaluator: @unchecked Sendable {
    private struct TreeTracker {
        let treeID: String
        let rootPID: Int32
        let rootStartTimeEpochUs: Int64
        var memberIdentities: Set<ProcessIdentity>
        var highMemoryStreak: Int = 0
        var highCPUSinceNs: UInt64?
        var idleSinceNs: UInt64?
        var continuousIdleSamples: Int = 0
        var lastSampleNs: UInt64
        var lastExpectedIntervalSec: Int
        var isCodingAgentDev: Bool
    }

    private var trackers: [String: TreeTracker] = [:]
    private var monitoringStartedAtNs: UInt64?
    private var caddyFailureStreak = 0
    private let lock = NSLock()

    public init() {}

    public func evaluateOnline(
        groups: [ServiceGroup],
        caddyStatus: CaddyStatus,
        config: AlertRuleConfig,
        nowNs: UInt64,
        expectedIntervalSec: Int
    ) -> [AlertItem] {
        lock.lock()
        defer { lock.unlock() }

        if monitoringStartedAtNs == nil {
            monitoringStartedAtNs = nowNs
        }
        var alerts: [AlertItem] = []
        var activeTreeKeys = Set<String>()

        for group in groups {
            if let conflict = Self.portConflictAlert(for: group) {
                alerts.append(conflict)
            }
            for tree in group.trees {
                activeTreeKeys.insert(tree.id)
                alerts.append(contentsOf: evaluateOnlineTree(
                    tree: tree,
                    group: group,
                    config: config,
                    nowNs: nowNs,
                    expectedIntervalSec: expectedIntervalSec
                ))
            }
        }

        trackers = trackers.filter { activeTreeKeys.contains($0.key) }
        if let caddyAlert = evaluateOnlineCaddy(caddyStatus: caddyStatus) {
            alerts.append(caddyAlert)
        }
        return alerts
    }

    public func historySnapshot(nowNs: UInt64, nowDate: Date, lastAlerts: [AlertItem]) -> DaemonHistorySnapshot {
        lock.lock()
        defer { lock.unlock() }

        var idleList: [TreeIdleHistory] = []
        for tracker in trackers.values where tracker.isCodingAgentDev {
            let maxGapNs = UInt64(max(tracker.lastExpectedIntervalSec, 1)) * 2 * 1_000_000_000
            guard nowNs >= tracker.lastSampleNs, (nowNs - tracker.lastSampleNs) <= maxGapNs,
                  let idleSince = tracker.idleSinceNs, nowNs >= idleSince else {
                continue
            }
            let idleSec = Double(nowNs - idleSince) / 1_000_000_000
            idleList.append(TreeIdleHistory(
                treeID: tracker.treeID,
                rootPID: tracker.rootPID,
                rootStartTimeEpochUs: tracker.rootStartTimeEpochUs,
                idleSeconds: idleSec,
                continuousSampleCount: tracker.continuousIdleSamples
            ))
        }
        let monitoringSec: TimeInterval
        if let started = monitoringStartedAtNs, nowNs >= started {
            monitoringSec = Double(nowNs - started) / 1_000_000_000
        } else {
            monitoringSec = 0
        }
        return DaemonHistorySnapshot(
            capturedAt: nowDate,
            alerts: lastAlerts,
            idleHistories: idleList.sorted { $0.rootPID < $1.rootPID },
            monitoringSeconds: monitoringSec
        )
    }

    private func evaluateOnlineTree(
        tree: ProcessTree,
        group: ServiceGroup,
        config: AlertRuleConfig,
        nowNs: UInt64,
        expectedIntervalSec: Int
    ) -> [AlertItem] {
        let key = tree.id
        let memberIDs = Set(tree.allNodes.map {
            ProcessIdentity(pid: $0.pid, startTimeEpochUs: $0.startTimeEpochUs)
        })
        let existing = trackers[key]
        let effectiveInterval = max(expectedIntervalSec, existing?.lastExpectedIntervalSec ?? expectedIntervalSec, 1)
        let maxGapNs = UInt64(effectiveInterval) * 2 * 1_000_000_000
        let gapDiscontinuity = existing.map {
            nowNs < $0.lastSampleNs || (nowNs - $0.lastSampleNs) > maxGapNs
        } ?? false

        var tracker = existing ?? TreeTracker(
            treeID: tree.id,
            rootPID: tree.root.pid,
            rootStartTimeEpochUs: tree.root.startTimeEpochUs,
            memberIdentities: memberIDs,
            lastSampleNs: nowNs,
            lastExpectedIntervalSec: expectedIntervalSec,
            isCodingAgentDev: group.section == .dev && tree.origin.kind == .codingAgent
        )
        if gapDiscontinuity || tracker.memberIdentities != memberIDs {
            tracker.highCPUSinceNs = nil
            tracker.idleSinceNs = nil
            tracker.continuousIdleSamples = 0
            tracker.memberIdentities = memberIDs
        }
        tracker.isCodingAgentDev = group.section == .dev && tree.origin.kind == .codingAgent
        tracker.lastSampleNs = nowNs
        tracker.lastExpectedIntervalSec = expectedIntervalSec

        var items = evaluateTreeMemory(tree: tree, group: group, config: config, tracker: &tracker)
        if let cpuAlert = evaluateTreeCPU(tree: tree, group: group, config: config, nowNs: nowNs, tracker: &tracker) {
            items.append(cpuAlert)
        }
        if let idleAlert = evaluateTreeIdle(tree: tree, group: group, config: config, nowNs: nowNs, tracker: &tracker) {
            items.append(idleAlert)
        }
        trackers[key] = tracker
        return items
    }

    private func evaluateOnlineCaddy(caddyStatus: CaddyStatus) -> AlertItem? {
        guard caddyStatus.enabled && !caddyStatus.reachable else {
            caddyFailureStreak = 0
            return nil
        }
        caddyFailureStreak += 1
        guard caddyFailureStreak >= 2 else { return nil }
        return AlertItem(
            type: .caddyUnreachable,
            severity: .warning,
            status: .active,
            targetKey: "caddy",
            title: "Caddy",
            message: "Caddy Admin API is unreachable at \(caddyStatus.adminURL)"
        )
    }

    private func evaluateTreeMemory(
        tree: ProcessTree,
        group: ServiceGroup,
        config: AlertRuleConfig,
        tracker: inout TreeTracker
    ) -> [AlertItem] {
        let warnBytes = UInt64(config.memoryWarnMB) * 1024 * 1024
        let critBytes = UInt64(config.memoryCriticalMB) * 1024 * 1024
        guard tree.totalFootprintBytes >= warnBytes else {
            tracker.highMemoryStreak = 0
            return []
        }
        tracker.highMemoryStreak += 1
        guard tracker.highMemoryStreak >= 2 else { return [] }
        let sev: AlertSeverity = tree.totalFootprintBytes >= critBytes ? .critical : .warning
        return [AlertItem(
            type: .highMemory,
            severity: sev,
            status: .active,
            targetKey: tree.id,
            title: group.title,
            message: "Memory footprint \(tree.totalFootprintBytes / (1024 * 1024)) MB",
            groupID: group.id,
            treeID: tree.id,
            footprintBytes: tree.totalFootprintBytes
        )]
    }

    private func evaluateTreeCPU(
        tree: ProcessTree,
        group: ServiceGroup,
        config: AlertRuleConfig,
        nowNs: UInt64,
        tracker: inout TreeTracker
    ) -> AlertItem? {
        guard let cpu = tree.totalCPUPercent, cpu >= config.cpuWarnPercent else {
            tracker.highCPUSinceNs = nil
            return nil
        }
        let since = tracker.highCPUSinceNs ?? nowNs
        tracker.highCPUSinceNs = since
        let requiredNs = UInt64(config.cpuSustainedSec) * 1_000_000_000
        guard nowNs >= since, (nowNs - since) >= requiredNs else { return nil }
        return AlertItem(
            type: .sustainedHighCPU,
            severity: .warning,
            status: .active,
            targetKey: tree.id,
            title: group.title,
            message: String(format: "Sustained CPU %.1f%% for >= %ds", cpu, config.cpuSustainedSec),
            groupID: group.id,
            treeID: tree.id,
            cpuPercent: cpu
        )
    }

    private func evaluateTreeIdle(
        tree: ProcessTree,
        group: ServiceGroup,
        config: AlertRuleConfig,
        nowNs: UInt64,
        tracker: inout TreeTracker
    ) -> AlertItem? {
        guard group.section == .dev, tree.origin.kind == .codingAgent,
              let cpu = tree.totalCPUPercent, cpu < 2.0 else {
            tracker.idleSinceNs = nil
            tracker.continuousIdleSamples = 0
            return nil
        }
        let since = tracker.idleSinceNs ?? nowNs
        tracker.idleSinceNs = since
        tracker.continuousIdleSamples += 1
        let requiredNs = UInt64(config.agentIdleWarnMinutes) * 60 * 1_000_000_000
        guard nowNs >= since, (nowNs - since) >= requiredNs else { return nil }
        let mins = Int((nowNs - since) / 60_000_000_000)
        return AlertItem(
            type: .agentIdle,
            severity: .info,
            status: .active,
            targetKey: tree.id,
            title: group.title,
            message: "Agent process idle for \(mins)m",
            groupID: group.id,
            treeID: tree.id,
            cpuPercent: cpu,
            idleMinutes: mins
        )
    }
}

extension AlertEvaluator {
    public static func evaluateColdSnapshot(
        groups: [ServiceGroup],
        caddyStatus: CaddyStatus,
        config: AlertRuleConfig,
        sampledCPU: Bool = false
    ) -> [AlertItem] {
        var alerts: [AlertItem] = []

        for group in groups {
            if let conflict = portConflictAlert(for: group) {
                alerts.append(conflict)
            }
            for tree in group.trees {
                alerts.append(contentsOf: evaluateColdTree(
                    tree: tree,
                    group: group,
                    config: config,
                    sampledCPU: sampledCPU
                ))
            }
        }

        if caddyStatus.enabled && !caddyStatus.reachable {
            alerts.append(AlertItem(
                type: .caddyUnreachable,
                severity: .warning,
                status: .instantUnreachable,
                targetKey: "caddy",
                title: "Caddy",
                message: "Caddy Admin API unreachable in instant check"
            ))
        }
        return alerts
    }

    private static func portConflictAlert(for group: ServiceGroup) -> AlertItem? {
        guard group.section == .services,
              group.serviceState == .portConflict,
              let svc = group.serviceDefinition else {
            return nil
        }
        let portsStr = svc.expectedPorts.map(String.init).joined(separator: ", ")
        return AlertItem(
            type: .portConflict,
            severity: .critical,
            status: .active,
            targetKey: "service:\(svc.id)",
            title: group.title,
            message: "Port conflict on expected port(s) \(portsStr)",
            groupID: group.id
        )
    }

    private static func evaluateColdTree(
        tree: ProcessTree,
        group: ServiceGroup,
        config: AlertRuleConfig,
        sampledCPU: Bool
    ) -> [AlertItem] {
        let warnBytes = UInt64(config.memoryWarnMB) * 1024 * 1024
        let critBytes = UInt64(config.memoryCriticalMB) * 1024 * 1024
        var alerts: [AlertItem] = []
        if tree.totalFootprintBytes >= warnBytes {
            let sev: AlertSeverity = tree.totalFootprintBytes >= critBytes ? .critical : .warning
            alerts.append(AlertItem(
                type: .highMemory,
                severity: sev,
                status: .snapshotOnly,
                targetKey: tree.id,
                title: group.title,
                message: "Snapshot memory \(tree.totalFootprintBytes / (1024 * 1024)) MB exceeds threshold",
                groupID: group.id,
                treeID: tree.id,
                footprintBytes: tree.totalFootprintBytes
            ))
        }
        let cpuMsg = sampledCPU
            ? "Short sample cannot prove \(config.cpuSustainedSec)s sustained CPU"
            : "Cold CLI snapshot lacks CPU history"
        alerts.append(AlertItem(
            type: .sustainedHighCPU,
            severity: .info,
            status: .insufficientHistory,
            targetKey: tree.id,
            title: group.title,
            message: cpuMsg,
            groupID: group.id,
            treeID: tree.id,
            cpuPercent: tree.totalCPUPercent
        ))
        if group.section == .dev && tree.origin.kind == .codingAgent {
            alerts.append(AlertItem(
                type: .agentIdle,
                severity: .info,
                status: .insufficientHistory,
                targetKey: tree.id,
                title: group.title,
                message: "Cold CLI snapshot lacks \(config.agentIdleWarnMinutes)m continuous idle history",
                groupID: group.id,
                treeID: tree.id
            ))
        }
        return alerts
    }
}
