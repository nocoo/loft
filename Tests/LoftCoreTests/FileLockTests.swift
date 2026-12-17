import Darwin
import Foundation
import XCTest
@testable import LoftCore

final class FileLockTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-lock-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testNonBlockingLockContentionAndCloexecFlag() throws {
        let lockURL = tmpDir.appendingPathComponent("test.lock")
        let lock1 = try FileLock.acquire(at: lockURL, blocking: false)
        let fdFlags = fcntl(lock1.fileDescriptor, F_GETFD)
        XCTAssertNotEqual(fdFlags & FD_CLOEXEC, 0)

        XCTAssertThrowsError(try FileLock.acquire(at: lockURL, blocking: false)) { err in
            XCTAssertEqual((err as? LoftError)?.code, .lockBusy)
        }

        lock1.release()
        let lock2 = try FileLock.acquire(at: lockURL, blocking: false)
        lock2.release()
    }

    func testAtomicWriterPermissionsAndErrors() throws {
        let dest = tmpDir.appendingPathComponent("atomic.txt")
        try AtomicFileWriter.write(Data("hello".utf8), to: dest, permissions: 0o600)
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "hello")

        let err = LoftError(code: .gracefulTimeout, message: "timeout")
        XCTAssertEqual(err.errorDescription, "timeout")
        XCTAssertEqual(LoftError.defaultExitCode(for: .portConflict), 5)
        XCTAssertEqual(LoftError.defaultExitCode(for: .targetProtected), 3)
    }

    func testCoreProcessModelsRoundTrip() throws {
        let socket = ListeningSocket(port: 7070, addresses: ["127.0.0.1"])
        let raw = RawProcessInfo(
            pid: 100,
            ppid: 1,
            pgid: 100,
            uid: 501,
            comm: "bun",
            startTimeEpochUs: 999,
            executablePath: "/bin/bun",
            arguments: ["bun", "run", "dev"],
            cwd: "/tmp/app",
            footprintBytes: 1024,
            cpuTimeNs: 500,
            cpuPercent: 1.5,
            listeningSockets: [socket]
        )
        XCTAssertEqual(raw.commandLine, "bun run dev")
        XCTAssertEqual(raw.identity, ProcessIdentity(pid: 100, startTimeEpochUs: 999))
        let cov = ScanCoverage(uninspectedSocketPIDCount: 1, uninspectedSocketPIDs: [100])
        XCTAssertFalse(cov.isComplete)
        let covData = try JSONEncoder().encode(cov)
        let decodedCov = try JSONDecoder().decode(ScanCoverage.self, from: covData)
        XCTAssertFalse(decodedCov.isComplete)
    }

    func testServiceGroupAndCaddyModels() {
        let socket = ListeningSocket(port: 7070, addresses: ["127.0.0.1"])
        let route = CaddyRoute(
            host: "app.dev.hexly.ai",
            upstreamDial: "127.0.0.1:7070",
            upstreamPort: 7070,
            serverName: "srv0",
            routeProtocol: .https,
            scope: .local
        )
        XCTAssertEqual(route.clickableURL, "https://app.dev.hexly.ai")
        let node = ProcessNode(
            pid: 100,
            ppid: 1,
            pgid: 100,
            uid: 501,
            startTimeEpochUs: 999,
            name: "bun",
            executablePath: "/bin/bun",
            commandLine: "bun run dev",
            cwd: "/tmp/app",
            footprintBytes: 1024,
            cpuPercent: 1.5,
            listeningSockets: [socket],
            role: .normal,
            isLeaf: true
        )
        let tree = ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 1024,
            totalCPUPercent: 1.5,
            listeningSockets: [socket],
            origin: OriginInfo(kind: .terminal, label: "zsh")
        )
        let group = ServiceGroup(
            projectKey: "repo:/tmp/app",
            section: .dev,
            title: "app",
            isOwnProject: true,
            project: ProjectInfo(rootPath: "/tmp/app", displayName: "app"),
            trees: [tree],
            totalFootprintBytes: 1024,
            listeningSockets: [socket],
            caddyRoutes: [route]
        )
        XCTAssertEqual(group.id, "dev::repo:/tmp/app")
        let caddyStatus = CaddyStatus(reachable: true, routeCount: 1, routes: [route])
        XCTAssertTrue(caddyStatus.reachable)
    }

    func testAlertAndRuntimePidModels() {
        let alert = AlertItem(
            type: .highMemory,
            severity: .warning,
            status: .active,
            targetKey: "100:999",
            title: "app",
            message: "high mem"
        )
        XCTAssertEqual(alert.id, "highMemory::100:999")
        let pidState = RuntimePidState(
            serviceId: "raven",
            state: .starting,
            operationId: "op1",
            owner: "cli",
            logPath: "/tmp/r.log",
            generation: 1,
            startedAtEpochSec: 10
        )
        XCTAssertEqual(pidState.state, .starting)
    }
}
