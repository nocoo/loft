import Foundation
import XCTest
@testable import LoftCore

private final class ScannerTestClock: ClockProviding, @unchecked Sendable {
    var nowNs: UInt64 = 100_000_000_000
    var date = Date(timeIntervalSince1970: 1_750_000_000)

    func nowUptimeNs() -> UInt64 { nowNs }
    func nowDate() -> Date { date }
    func sleep(nanoseconds: UInt64) async throws { nowNs += nanoseconds }
}

private final class ScannerTestSignaler: ProcessSignaling, ProcessIdentityChecking, @unchecked Sendable {
    var liveByPID: [Int32: LiveProcessIdentity] = [:]
    var sentSignals: [(Int32, Int32)] = []

    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        sentSignals.append((signal, pid))
        return 0
    }
    func liveIdentity(pid: Int32) -> LiveProcessIdentity? { liveByPID[pid] }
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }
}

final class ScannerHardeningTests: XCTestCase {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/loft-\(prefix)-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeRaw(
        pid: Int32,
        ppid: Int32,
        comm: String,
        exe: String?,
        port: Int? = nil
    ) -> RawProcessInfo {
        let sockets = port.map { [ListeningSocket(port: $0, addresses: ["127.0.0.1"])] } ?? []
        return RawProcessInfo(
            pid: pid,
            ppid: ppid,
            pgid: 11,
            uid: 501,
            comm: comm,
            startTimeEpochUs: Int64(pid),
            executablePath: exe,
            listeningSockets: sockets
        )
    }

    private func makeSingleNodePair(pid: Int32, port: Int, exe: String?) -> (ServiceGroup, ProcessTree) {
        let sockets = [ListeningSocket(port: port, addresses: ["127.0.0.1"])]
        let node = ProcessNode(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: 501,
            startTimeEpochUs: Int64(pid),
            name: "mystery",
            executablePath: exe,
            commandLine: "mystery",
            cwd: nil,
            footprintBytes: 0,
            cpuPercent: nil,
            listeningSockets: sockets,
            role: .normal,
            isLeaf: true
        )
        let tree = ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 0,
            totalCPUPercent: nil,
            listeningSockets: sockets,
            origin: OriginInfo(kind: .terminal, label: "Terminal")
        )
        let group = ServiceGroup(
            projectKey: "g",
            section: .dev,
            title: "g",
            isOwnProject: true,
            trees: [tree]
        )
        return (group, tree)
    }

    func testDeepAncestorChainsAndMissingExeProtection() throws {
        let dir = try makeTempDir("deep")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let emptyLD = LaunchdSnapshot(availability: .available, jobsByPID: [:], jobsByLabel: [:])

        for depth in [16, 17, 31, 32] {
            var procs = [
                makeRaw(pid: 10, ppid: 1, comm: "zsh", exe: "/bin/zsh"),
                makeRaw(pid: 11, ppid: 10, comm: "python3", exe: "/usr/bin/python3")
            ]
            for idx in 1...depth {
                let pid = Int32(11 + idx)
                let port = idx == depth ? 8000 + depth : nil
                procs.append(makeRaw(pid: pid, ppid: pid - 1, comm: "w\(idx)", exe: "/opt/bin/w", port: port))
            }
            let groups = ProcessTreeBuilder(config: .default, currentUID: 501, selfPID: 99999).build(
                processes: procs,
                launchdSnapshot: emptyLD,
                services: [],
                pidStates: [:],
                caddyRoutes: []
            )
            let hit = try XCTUnwrap(groups.first { $0.listeningSockets.contains { $0.port == 8000 + depth } })
            let root = try XCTUnwrap(hit.trees.first?.root)
            XCTAssertEqual(root.pid, depth <= 31 ? 11 : 12)
        }

        let (group, tree) = makeSingleNodePair(pid: 500, port: 9090, exe: nil)
        let term = SafeTerminator(paths: paths, currentUID: 501, selfPID: 99999)
        XCTAssertThrowsError(
            try term.buildPlan(group: group, trees: [tree], scope: .tree, targetLabel: "g", config: .default)
        ) { err in
            XCTAssertEqual((err as? LoftError)?.exitCode, 3)
        }
    }

    func testMatchesLiveIdentityRejectsNilExpectedExeWhenLiveHasExe() async throws {
        let dir = try makeTempDir("nilid")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = try ConfigPaths.resolve(cliConfigDir: dir.path, environment: [:], homeDirectory: dir.path)
        let stub = ScannerTestSignaler()
        stub.liveByPID[701] = LiveProcessIdentity(
            pid: 701,
            startTimeEpochUs: 701,
            uid: 501,
            executablePath: "/usr/bin/python3",
            listeningPorts: [9091]
        )
        let (group, tree) = makeSingleNodePair(pid: 701, port: 9091, exe: nil)
        let term = SafeTerminator(
            paths: paths,
            signaler: stub,
            identityChecker: stub,
            clock: ScannerTestClock(),
            currentUID: 501,
            selfPID: 99999
        )
        var unprot = TerminationConfig.default
        unprot.protectAppsAndSystem = false
        do {
            _ = try await term.stop(
                group: group,
                trees: [tree],
                scope: .tree,
                targetLabel: "g",
                config: unprot
            )
            XCTFail("Expected indeterminate error when live executable identity is unverified")
        } catch let err as LoftError {
            XCTAssertEqual(err.code, .indeterminate)
            XCTAssertTrue(stub.sentSignals.isEmpty)
        }
    }

    func testParseKernProcargs2BoundariesAndTruncatedInputs() {
        func buildRaw(argc: Int32, execPath: String, args: [String], terminateLast: Bool, tail: Int = 0) -> Data {
            var data = Data()
            var count = argc
            data.append(Data(bytes: &count, count: MemoryLayout<Int32>.size))
            data.append(Data(execPath.utf8))
            data.append(contentsOf: [0, 0, 0])
            for (idx, arg) in args.enumerated() {
                data.append(Data(arg.utf8))
                if idx < args.count - 1 || terminateLast { data.append(0) }
            }
            if tail > 0 { data.append(Data(repeating: 0x41, count: tail)) }
            return data
        }

        let big = buildRaw(
            argc: 3,
            execPath: "/opt/bin/bun",
            args: ["/opt/bin/bun", "run", String(repeating: "x", count: 8200)],
            terminateLast: true,
            tail: 4096
        )
        XCTAssertEqual(DarwinProcessScanner.parseKernProcargs2(big).count, 3)

        let unterminated = buildRaw(
            argc: 2,
            execPath: "/opt/bin/bun",
            args: ["bun", "cut"],
            terminateLast: false
        )
        XCTAssertTrue(DarwinProcessScanner.parseKernProcargs2(unterminated).isEmpty)

        var noExecNul = Data()
        var one: Int32 = 1
        noExecNul.append(Data(bytes: &one, count: 4))
        noExecNul.append(Data("/opt/bin/bun".utf8))
        XCTAssertTrue(DarwinProcessScanner.parseKernProcargs2(noExecNul).isEmpty)
    }
}
