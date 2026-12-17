import Foundation
import XCTest
@testable import LoftCore

final class ProcessTreeBuilderTests: XCTestCase {
    private func makeConfig() -> LoftConfig {
        var config = LoftConfig.default
        config.ownership.projectRoots = ["/ws/personal", "/ws/work"]
        config.ownership.ownLaunchdPrefixes = ["com.hexly."]
        return config
    }

    private func makeProc(
        pid: Int32,
        ppid: Int32 = 1,
        comm: String,
        exe: String? = nil,
        args: [String] = [],
        cwd: String? = nil,
        footprint: UInt64 = 1000,
        ports: [Int] = []
    ) -> RawProcessInfo {
        RawProcessInfo(
            pid: pid,
            ppid: ppid,
            pgid: pid,
            uid: 501,
            comm: comm,
            startTimeEpochUs: Int64(pid) * 10,
            executablePath: exe ?? "/opt/bin/\(comm)",
            arguments: args,
            cwd: cwd,
            footprintBytes: footprint,
            listeningSockets: ports.map { ListeningSocket(port: $0, addresses: ["127.0.0.1"]) }
        )
    }

    func testSupervisorIsolationAndSiblingModeATrees() {
        let loftProc = makeProc(pid: 500, comm: "LoftApp", exe: "/Applications/Loft.app/Contents/MacOS/LoftApp")
        let svcA = makeProc(
            pid: 510,
            ppid: 500,
            comm: "bun",
            args: ["bun", "run", "start"],
            cwd: "/ws/personal/raven",
            ports: [7024]
        )
        let svcB = makeProc(
            pid: 520,
            ppid: 500,
            comm: "bun",
            args: ["bun", "run", "start"],
            cwd: "/ws/personal/speedo",
            ports: [7069]
        )
        let defA = ServiceDefinition(
            id: "raven",
            name: "Raven",
            mode: .loft,
            cwd: "/ws/personal/raven",
            command: ["bun", "run", "start"],
            expectedPorts: [7024]
        )
        let pidStateA = RuntimePidState(
            serviceId: "raven",
            state: .running,
            operationId: "op1",
            pid: 510,
            pgid: 510,
            executablePath: "/opt/bin/bun",
            startTimeEpochUs: 5100,
            owner: "app",
            logPath: "/tmp/r.log",
            generation: 1,
            startedAtEpochSec: 2
        )
        let groups = ProcessTreeBuilder(config: makeConfig(), currentUID: 501, selfPID: 500).build(
            processes: [loftProc, svcA, svcB],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:]),
            services: [defA],
            pidStates: ["raven": pidStateA],
            caddyRoutes: []
        )
        let ravenGroup = groups.first { $0.serviceDefinition?.id == "raven" }
        XCTAssertEqual(ravenGroup?.section, .services)
        XCTAssertEqual(ravenGroup?.trees.first?.root.pid, 510)
        XCTAssertFalse(ravenGroup?.trees.first?.allNodes.contains { $0.pid == 500 } ?? true)
        XCTAssertFalse(ravenGroup?.trees.first?.allNodes.contains { $0.pid == 520 } ?? true)
    }

    func testListeningIDEHostRemainsOtherAndSplitsChildDevSessions() {
        let ide = makeProc(
            pid: 7534,
            comm: "Antigravity",
            exe: "/Applications/Antigravity.app/Contents/MacOS/Antigravity",
            ports: [50030]
        )
        let langSrv = makeProc(
            pid: 7611,
            ppid: 7534,
            comm: "language_server",
            exe: "/Applications/Antigravity.app/Contents/Resources/bin/language_server",
            ports: [50036]
        )
        let devBun = makeProc(
            pid: 8001,
            ppid: 7611,
            comm: "bun",
            args: ["bun", "run", "dev"],
            cwd: "/ws/personal/kiwy",
            footprint: 50_000_000,
            ports: [37070]
        )
        let mlx = makeProc(
            pid: 8002,
            ppid: 8001,
            comm: "python",
            exe: "/tmp/venv/python",
            args: ["python", "worker.py"],
            cwd: "/ws/personal/kiwy/workers/mlx",
            footprint: 20_000_000_000,
            ports: [18185]
        )
        let job = LaunchdJobInfo(label: "application.com.antigravity.1", pid: 7534, isApplicationGUI: true)
        let groups = ProcessTreeBuilder(config: makeConfig(), currentUID: 501, selfPID: 99999).build(
            processes: [ide, langSrv, devBun, mlx],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [7534: job], jobsByLabel: [:]),
            services: [],
            pidStates: [:],
            caddyRoutes: []
        )
        let devGroup = groups.first { $0.section == .dev }
        XCTAssertEqual(devGroup?.trees.count, 1)
        XCTAssertEqual(devGroup?.trees.first?.root.pid, 8001)
        XCTAssertEqual(devGroup?.trees.first?.origin.kind, .codingAgent)
        XCTAssertEqual(devGroup?.totalFootprintBytes, 20_050_000_000)
        XCTAssertFalse(groups.first { $0.section == .otherPorts }?
            .trees.flatMap(\.allNodes).contains { $0.pid == 8001 } ?? true)
    }

    func testTerminalDevAndMagpieEmbedded() {
        let term = makeProc(
            pid: 100,
            comm: "Terminal",
            exe: "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"
        )
        let zsh = makeProc(pid: 101, ppid: 100, comm: "zsh", exe: "/bin/zsh")
        let devBun = makeProc(
            pid: 102,
            ppid: 101,
            comm: "bun",
            args: ["bun", "run", "dev"],
            cwd: "/tmp/other-dev",
            ports: [5173]
        )
        let magpie = makeProc(
            pid: 200,
            comm: "magpie",
            exe: "/Applications/magpie.app/Contents/MacOS/magpie",
            ports: [3425]
        )
        let magpieBun = makeProc(
            pid: 201,
            ppid: 200,
            comm: "magpie-bun",
            exe: "/Users/u/.cache/magpie/magpie-bun",
            cwd: "/ws/personal/kiwy",
            ports: [7070]
        )
        let route = CaddyRoute(
            host: "kiwy.dev.hexly.ai",
            upstreamDial: "127.0.0.1:7070",
            upstreamPort: 7070,
            serverName: "s",
            routeProtocol: .https,
            scope: .local
        )
        let groups = ProcessTreeBuilder(config: makeConfig(), currentUID: 501, selfPID: 99999).build(
            processes: [term, zsh, devBun, magpie, magpieBun],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:]),
            services: [],
            pidStates: [:],
            caddyRoutes: [route]
        )
        XCTAssertEqual(groups.first { $0.listeningSockets.contains { $0.port == 5173 } }?.section, .dev)
        XCTAssertEqual(groups.first { $0.listeningSockets.contains { $0.port == 7070 } }?.section, .otherPorts)
    }

    func testShellWrappedLaunchdRemainsBackground() {
        let jobBash = makeProc(
            pid: 300,
            comm: "bash",
            exe: "/bin/bash",
            args: ["/bin/bash", "-c", "node srv.js"]
        )
        let jobNode = makeProc(pid: 301, ppid: 300, comm: "node", cwd: "/ws/personal/eagle", ports: [9001])
        let job = LaunchdJobInfo(label: "com.hexly.eagle", pid: 300, hasKeepAlive: true, isApplicationGUI: false)
        let groups = ProcessTreeBuilder(config: makeConfig(), currentUID: 501, selfPID: 99999).build(
            processes: [jobBash, jobNode],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [300: job], jobsByLabel: [:]),
            services: [],
            pidStates: [:],
            caddyRoutes: []
        )
        let bg = groups.first { $0.listeningSockets.contains { $0.port == 9001 } }
        XCTAssertEqual(bg?.section, .background)
        XCTAssertEqual(bg?.trees.first?.root.pid, 300)
    }

    func testUnknownLaunchdAndExternalServiceDedup() {
        let orphanLike = makeProc(
            pid: 400,
            comm: "daemon",
            exe: "/usr/local/bin/daemon",
            cwd: "/tmp/daemon",
            ports: [8888]
        )
        let builder = ProcessTreeBuilder(config: makeConfig(), currentUID: 501, selfPID: 99999)
        let unknownGroups = builder.build(
            processes: [orphanLike],
            launchdSnapshot: LaunchdSnapshot(availability: .unavailable, jobsByPID: [:], jobsByLabel: [:]),
            services: [],
            pidStates: [:],
            caddyRoutes: []
        )
        XCTAssertEqual(unknownGroups.first?.section, .otherPorts)
        XCTAssertEqual(unknownGroups.first?.trees.first?.launchdStateUnknown, true)

        let extRaven = makeProc(
            pid: 600,
            comm: "bun",
            args: ["bun", "run", "start"],
            cwd: "/tmp/raven-ext",
            ports: [7023]
        )
        let svcDef = ServiceDefinition(
            id: "raven",
            name: "Raven",
            mode: .loft,
            cwd: "/tmp/raven-ext",
            command: ["bun", "run", "start"],
            expectedPorts: [7023]
        )
        let extGroups = builder.build(
            processes: [extRaven],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:]),
            services: [svcDef],
            pidStates: [:],
            caddyRoutes: []
        )
        XCTAssertEqual(extGroups.count, 1)
        XCTAssertEqual(extGroups.first?.section, .services)
        XCTAssertEqual(extGroups.first?.serviceState, .runningExternal)
    }

    func testMonorepoMergesTwoTreesRegardlessOfOrder() throws {
        let tmpRoot = URL(fileURLWithPath: "/tmp/loft-mono-\(UUID().uuidString.prefix(6))")
        let pkgA = tmpRoot.appendingPathComponent("apps/web")
        let pkgB = tmpRoot.appendingPathComponent("apps/api")
        try FileManager.default.createDirectory(
            at: tmpRoot.appendingPathComponent(".git"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: pkgA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pkgB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let procA = makeProc(pid: 1001, comm: "node", cwd: pkgA.path, footprint: 100, ports: [7068])
        let procB = makeProc(pid: 1002, comm: "go", cwd: pkgB.path, footprint: 200, ports: [47068])
        var cfg = makeConfig()
        cfg.ownership.projectRoots = [tmpRoot.deletingLastPathComponent().path]
        let builder = ProcessTreeBuilder(config: cfg, currentUID: 501, selfPID: 99999)
        let snap = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])
        let forward = builder.build(
            processes: [procA, procB],
            launchdSnapshot: snap,
            services: [],
            pidStates: [:],
            caddyRoutes: []
        )
        let reversed = builder.build(
            processes: [procB, procA],
            launchdSnapshot: snap,
            services: [],
            pidStates: [:],
            caddyRoutes: []
        )
        XCTAssertEqual(forward.count, 1)
        XCTAssertEqual(forward.first?.trees.count, 2)
        XCTAssertEqual(forward.first?.totalFootprintBytes, 300)
        XCTAssertEqual(forward.first?.projectKey, reversed.first?.projectKey)
        XCTAssertEqual(forward.first?.title, reversed.first?.title)
    }
}
