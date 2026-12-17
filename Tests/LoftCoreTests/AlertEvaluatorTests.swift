import Foundation
import XCTest
@testable import LoftCore

final class AlertEvaluatorTests: XCTestCase {
    private func makeNode(
        pid: Int32,
        ppid: Int32,
        name: String,
        footprintBytes: UInt64,
        cpuPercent: Double?
    ) -> ProcessNode {
        ProcessNode(
            pid: pid,
            ppid: ppid,
            pgid: ppid == 1 ? pid : ppid,
            uid: 501,
            startTimeEpochUs: Int64(pid) * 10,
            name: name,
            executablePath: "/bin/\(name)",
            commandLine: name == "bun" ? "bun run dev" : "worker.py",
            cwd: "/ws/app",
            footprintBytes: footprintBytes,
            cpuPercent: cpuPercent,
            listeningSockets: ppid == 1 ? [ListeningSocket(port: 7070, addresses: ["127.0.0.1"])] : [],
            role: .normal,
            isLeaf: ppid != 1
        )
    }

    private func makeTree(
        pid: Int32 = 100,
        footprintBytes: UInt64 = 100_000_000,
        cpuPercent: Double? = 0.5,
        childCPUs: [Double?] = [],
        originKind: OriginKind = .codingAgent,
        section: ServiceSection = .dev
    ) -> (ServiceGroup, ProcessTree) {
        let sock = [ListeningSocket(port: 7070, addresses: ["127.0.0.1"])]
        let rootNode = ProcessNode(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: 501,
            startTimeEpochUs: Int64(pid) * 10,
            name: "bun",
            executablePath: "/bin/bun",
            commandLine: "bun run dev",
            cwd: "/ws/app",
            footprintBytes: footprintBytes,
            cpuPercent: cpuPercent,
            listeningSockets: sock,
            role: .normal,
            isLeaf: childCPUs.isEmpty
        )
        var nodes = [rootNode]
        var totalCPU = cpuPercent
        for (idx, childCPU) in childCPUs.enumerated() {
            if let val = childCPU, let sum = totalCPU { totalCPU = sum + val } else { totalCPU = nil }
            nodes.append(makeNode(
                pid: pid + Int32(idx + 1),
                ppid: pid,
                name: "python",
                footprintBytes: 1000,
                cpuPercent: childCPU
            ))
        }
        let tree = ProcessTree(
            root: rootNode,
            allNodes: nodes,
            totalFootprintBytes: footprintBytes + UInt64(childCPUs.count * 1000),
            totalCPUPercent: totalCPU,
            listeningSockets: sock,
            origin: OriginInfo(kind: originKind, label: "Antigravity")
        )
        let group = ServiceGroup(
            projectKey: "repo:/ws/app",
            section: section,
            title: "app",
            isOwnProject: true,
            trees: [tree],
            totalFootprintBytes: tree.totalFootprintBytes,
            totalCPUPercent: totalCPU,
            listeningSockets: sock
        )
        return (group, tree)
    }

    func testOnlineMemoryDebounceAndSustainedCPU() {
        let evaluator = AlertEvaluator()
        var cfg = AlertRuleConfig.default
        cfg.memoryWarnMB = 1000
        cfg.cpuWarnPercent = 80
        cfg.cpuSustainedSec = 30
        let (group, _) = makeTree(footprintBytes: 1500 * 1024 * 1024, cpuPercent: 95)
        let first = evaluator.evaluateOnline(
            groups: [group],
            caddyStatus: CaddyStatus(enabled: false),
            config: cfg,
            nowNs: 1_000_000_000,
            expectedIntervalSec: 2
        )
        XCTAssertFalse(first.contains { $0.type == .highMemory })
        let second = evaluator.evaluateOnline(
            groups: [group],
            caddyStatus: CaddyStatus(enabled: false),
            config: cfg,
            nowNs: 3_000_000_000,
            expectedIntervalSec: 2
        )
        XCTAssertTrue(second.contains { $0.type == .highMemory && $0.status == .active })
        _ = evaluator.evaluateOnline(
            groups: [group],
            caddyStatus: CaddyStatus(enabled: false),
            config: cfg,
            nowNs: 20_000_000_000,
            expectedIntervalSec: 20
        )
        let sustained = evaluator.evaluateOnline(
            groups: [group],
            caddyStatus: CaddyStatus(enabled: false),
            config: cfg,
            nowNs: 32_000_000_000,
            expectedIntervalSec: 20
        )
        XCTAssertTrue(sustained.contains { $0.type == .sustainedHighCPU && $0.status == .active })
    }

    func testAgentIdleResetsOnMissingWorkerCPUAndSamplingGap() {
        let evaluator = AlertEvaluator()
        var cfg = AlertRuleConfig.default
        cfg.agentIdleWarnMinutes = 5
        let (idleGroup, _) = makeTree(footprintBytes: 100_000, cpuPercent: 0.2)
        _ = evaluator.evaluateOnline(
            groups: [idleGroup],
            caddyStatus: CaddyStatus(enabled: false),
            config: cfg,
            nowNs: 1_000_000_000,
            expectedIntervalSec: 200
        )
        let activeAt310 = evaluator.evaluateOnline(
            groups: [idleGroup],
            caddyStatus: CaddyStatus(enabled: false),
            config: cfg,
            nowNs: 310_000_000_000,
            expectedIntervalSec: 200
        )
        XCTAssertTrue(activeAt310.contains { $0.type == .agentIdle && $0.status == .active })
        let (workerJoined, _) = makeTree(footprintBytes: 100_000, cpuPercent: 0.2, childCPUs: [nil])
        let reset = evaluator.evaluateOnline(
            groups: [workerJoined],
            caddyStatus: CaddyStatus(enabled: false),
            config: cfg,
            nowNs: 312_000_000_000,
            expectedIntervalSec: 200
        )
        XCTAssertFalse(reset.contains { $0.type == .agentIdle })
    }

    func testOfflineColdCLIReportsInsufficientHistory() {
        let (group, _) = makeTree(footprintBytes: 5000 * 1024 * 1024, cpuPercent: nil)
        let alerts = AlertEvaluator.evaluateColdSnapshot(
            groups: [group],
            caddyStatus: CaddyStatus(enabled: true, reachable: false),
            config: AlertRuleConfig.default
        )
        XCTAssertTrue(alerts.contains { $0.type == .highMemory && $0.status == .snapshotOnly })
        XCTAssertTrue(alerts.contains { $0.type == .sustainedHighCPU && $0.status == .insufficientHistory })
        XCTAssertTrue(alerts.contains { $0.type == .agentIdle && $0.status == .insufficientHistory })
        XCTAssertTrue(alerts.contains { $0.type == .caddyUnreachable && $0.status == .instantUnreachable })
    }
}
