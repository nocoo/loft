import Foundation
import XCTest
@testable import LoftCore

final class ProcessTreeBoundaryRegressionTests: XCTestCase {
    private func makeProc(
        pid: Int32,
        ppid: Int32 = 1,
        comm: String,
        exe: String,
        args: [String] = [],
        cwd: String? = nil,
        ports: [Int] = []
    ) -> RawProcessInfo {
        RawProcessInfo(
            pid: pid,
            ppid: ppid,
            pgid: pid,
            uid: 501,
            comm: comm,
            startTimeEpochUs: Int64(pid) * 10,
            executablePath: exe,
            arguments: args,
            cwd: cwd,
            footprintBytes: 1000,
            listeningSockets: ports.map { ListeningSocket(port: $0, addresses: ["127.0.0.1"]) }
        )
    }

    private func makePidState(id: String, pid: Int32, exe: String) -> RuntimePidState {
        RuntimePidState(
            serviceId: id,
            state: .running,
            operationId: "op-\(id)",
            pid: pid,
            pgid: pid,
            executablePath: exe,
            startTimeEpochUs: Int64(pid) * 10,
            owner: "cli",
            logPath: "/tmp/\(id).log",
            generation: 1,
            startedAtEpochSec: 1
        )
    }

    func testSelfSupervisorUnderLaunchdIsolatesChildren() {
        var config = LoftConfig.default
        config.ownership.projectRoots = ["/ws/personal"]

        let runner = makeProc(pid: 100, comm: "Runner.Listener", exe: "/opt/runner/Runner.Listener")
        let xctest = makeProc(pid: 200, ppid: 100, comm: "xctest", exe: "/usr/bin/xctest")
        let listener = makeProc(
            pid: 210,
            ppid: 200,
            comm: "python",
            exe: "/opt/bin/python3",
            cwd: "/ws/personal/app",
            ports: [18080]
        )
        let managed = makeProc(
            pid: 220,
            ppid: 200,
            comm: "python",
            exe: "/opt/bin/python3",
            args: ["python3", "-m", "http.server"],
            cwd: "/tmp/svc"
        )
        let job = LaunchdJobInfo(label: "actions.runner.host", pid: 100, isApplicationGUI: false)
        let def = ServiceDefinition(
            id: "s1",
            name: "S1",
            mode: .loft,
            cwd: "/tmp/svc",
            command: ["python3", "-m", "http.server"]
        )

        let groups = ProcessTreeBuilder(config: config, currentUID: 501, selfPID: 200).build(
            processes: [runner, xctest, listener, managed],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [100: job], jobsByLabel: [:]),
            services: [def],
            pidStates: ["s1": makePidState(id: "s1", pid: 220, exe: "/opt/bin/python3")],
            caddyRoutes: []
        )

        let allTrees = groups.flatMap(\.trees)
        XCTAssertTrue(allTrees.contains { $0.root.pid == 210 })
        XCTAssertTrue(allTrees.contains { $0.root.pid == 220 })
        XCTAssertFalse(allTrees.contains { $0.root.pid == 100 && $0.allNodes.contains { $0.pid == 210 } })
    }

    func testInnerManagedRootUnderLaunchdIsNotSwallowed() {
        let runner = makeProc(pid: 100, comm: "Runner.Listener", exe: "/opt/runner/Runner.Listener")
        let shell = makeProc(pid: 300, ppid: 100, comm: "bash", exe: "/bin/bash")
        let managed = makeProc(
            pid: 310,
            ppid: 300,
            comm: "node",
            exe: "/opt/bin/node",
            args: ["node", "srv.js"],
            cwd: "/tmp/inner",
            ports: [18081]
        )
        let job = LaunchdJobInfo(label: "actions.runner.host", pid: 100, isApplicationGUI: false)
        let def = ServiceDefinition(
            id: "s2",
            name: "S2",
            mode: .loft,
            cwd: "/tmp/inner",
            command: ["node", "srv.js"],
            expectedPorts: [18081]
        )

        let groups = ProcessTreeBuilder(config: .default, currentUID: 501, selfPID: 99999).build(
            processes: [runner, shell, managed],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [100: job], jobsByLabel: [:]),
            services: [def],
            pidStates: ["s2": makePidState(id: "s2", pid: 310, exe: "/opt/bin/node")],
            caddyRoutes: []
        )

        let allTrees = groups.flatMap(\.trees)
        XCTAssertTrue(allTrees.contains { $0.root.pid == 310 })
        XCTAssertFalse(allTrees.contains { $0.root.pid == 100 && $0.allNodes.contains { $0.pid == 310 } })
    }

    func testLaunchdTerminalHostIsNotMisattributedToChildShellProject() {
        let herdr = makeProc(
            pid: 1149,
            comm: "herdr",
            exe: "/opt/homebrew/Cellar/herdr/0.9.5/bin/herdr",
            args: ["herdr", "server"],
            cwd: "/"
        )
        let idleShell = makeProc(
            pid: 1192,
            ppid: 1149,
            comm: "-zsh",
            exe: "/bin/zsh",
            cwd: "/Users/nocoo/workspace/personal/raven"
        )
        let devShell = makeProc(
            pid: 1200,
            ppid: 1149,
            comm: "-zsh",
            exe: "/bin/zsh",
            cwd: "/Users/nocoo/workspace/personal/mico"
        )
        let devServer = makeProc(
            pid: 1201,
            ppid: 1200,
            comm: "bun",
            exe: "/opt/homebrew/bin/bun",
            args: ["bun", "run", "dev"],
            cwd: "/Users/nocoo/workspace/personal/mico",
            ports: [7088]
        )
        let job = LaunchdJobInfo(label: "sh.brew.herdr", pid: 1149, isApplicationGUI: false)
        let groups = ProcessTreeBuilder(config: .default, currentUID: 501, selfPID: 99999).build(
            processes: [herdr, idleShell, devShell, devServer],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [1149: job], jobsByLabel: [:]),
            services: [],
            pidStates: [:],
            caddyRoutes: []
        )

        XCTAssertFalse(groups.contains { $0.title == "raven" })
        XCTAssertFalse(groups.contains { $0.trees.contains { $0.root.pid == 1149 } })
        let mico = groups.first { $0.trees.contains { $0.root.pid == 1201 } }
        XCTAssertEqual(mico?.section, .dev)
        XCTAssertEqual(mico?.trees.first?.origin.kind, .terminal)
        XCTAssertEqual(mico?.trees.first?.origin.label, "herdr")
    }

    func testBuiltInLauncherHostsIsolatedEvenWhenConfigListIsStale() {
        var staleConfig = LoftConfig.default
        staleConfig.ownership.launchers = ["zsh"]
        let hc = makeProc(pid: 52595, ppid: 1, comm: "herdr-core", exe: "/Users/nocoo/.local/bin/hc", cwd: "/tmp/bot")
        let node = makeProc(
            pid: 55286,
            ppid: 52595,
            comm: "node",
            exe: "/opt/bin/node",
            args: ["node", "next-server"],
            cwd: "/Users/nocoo/workspace/personal/signoff.now",
            ports: [7042]
        )
        let groups = ProcessTreeBuilder(config: staleConfig, currentUID: 501, selfPID: 99999).build(
            processes: [hc, node],
            launchdSnapshot: LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:]),
            services: [],
            pidStates: [:],
            caddyRoutes: []
        )
        let target = groups.first { $0.trees.contains { $0.root.pid == 55286 } }
        XCTAssertNotNil(target)
        XCTAssertFalse(groups.contains { $0.trees.contains { $0.root.pid == 52595 } })
    }
}
