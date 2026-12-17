import Foundation
import XCTest
@testable import LoftCore

final class CLIRoutingTests: XCTestCase {
    func testParseEmbeddedSkillCommandsExactParity() throws {
        let md = EmbeddedSkill.markdown
        let pattern = #"`(loft [^`]+)`"#
        let regex = try NSRegularExpression(pattern: pattern)
        let ns = md as NSString
        let matches = regex.matches(in: md, range: NSRange(location: 0, length: ns.length))
        XCTAssertGreaterThanOrEqual(matches.count, 10)

        for match in matches {
            let raw = ns.substring(with: match.range(at: 1))
                .replacingOccurrences(of: "<token>", with: "tok-123")
                .replacingOccurrences(of: "<leaf-pid>", with: "4200")
                .replacingOccurrences(of: "<id>", with: "raven")
                .replacingOccurrences(of: "<dir>", with: "/tmp/app")
                .replacingOccurrences(of: "<p>", with: "7070")
            let parts = raw.split(separator: " ").map(String.init).dropFirst()
            XCTAssertNoThrow(try CLIRouter.parse(arguments: Array(parts)), "Failed parsing '\(raw)'")
        }
    }

    func testAddCommandBarrierAndAllRouterSubcommands() throws {
        let add = try CLIRouter.parse(arguments: [
            "add", "--id", "raven", "--cwd", "/ws/raven", "--port", "7023",
            "--env", "NODE_ENV=dev", "--json", "--", "bun", "--port", "7023", "run", "start"
        ])
        XCTAssertTrue(add.flags.json)
        if case let .add(opts) = add.command {
            XCTAssertEqual(opts.id, "raven")
            XCTAssertEqual(opts.ports, [7023])
            XCTAssertEqual(opts.env["NODE_ENV"], "dev")
            XCTAssertEqual(opts.command, ["bun", "--port", "7023", "run", "start"])
        } else {
            XCTFail("Expected .add")
        }

        XCTAssertThrowsError(try CLIRouter.parse(arguments: ["kill", "--yes"])) { err in
            XCTAssertEqual((err as? LoftError)?.exitCode, 2)
        }
        XCTAssertThrowsError(try CLIRouter.parse(arguments: ["clean"])) { err in
            XCTAssertEqual((err as? LoftError)?.exitCode, 2)
        }
        XCTAssertEqual(try CLIRouter.parseDurationSeconds("4h"), 14_400)
        XCTAssertEqual(try CLIRouter.parseDurationSeconds("30s"), 30)
        XCTAssertEqual(try CLIRouter.parseDurationSeconds("2d"), 172_800)
    }

    private func makeNode(pid: Int32, port: Int, cwd: String = "/ws/app") -> ProcessNode {
        ProcessNode(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: 501,
            startTimeEpochUs: Int64(pid) * 10,
            name: "bun",
            executablePath: "/opt/homebrew/bin/bun",
            arguments: ["bun", "run"],
            commandLine: "bun run",
            cwd: cwd,
            footprintBytes: 1000,
            cpuPercent: 0.1,
            listeningSockets: [ListeningSocket(port: port, addresses: ["127.0.0.1"])],
            role: .normal,
            isLeaf: true
        )
    }

    private func wrapTree(_ node: ProcessNode) -> ProcessTree {
        ProcessTree(
            root: node,
            allNodes: [node],
            totalFootprintBytes: 1000,
            totalCPUPercent: 0.1,
            listeningSockets: node.listeningSockets,
            origin: OriginInfo(kind: .terminal, label: "T")
        )
    }

    func testTargetResolverDisambiguationAndMultiOwnerPortCardinality() throws {
        let treeA = wrapTree(makeNode(pid: 7070, port: 8080))
        let treeB = wrapTree(makeNode(pid: 8081, port: 8080))
        let treeC = wrapTree(makeNode(pid: 9001, port: 7070))
        let grp = ServiceGroup(
            projectKey: "app",
            section: .dev,
            title: "alpha",
            isOwnProject: true,
            trees: [treeA, treeB]
        )
        let grpC = ServiceGroup(projectKey: "c", section: .dev, title: "gamma", isOwnProject: true, trees: [treeC])
        let snap = ScanSnapshot(
            generation: 1,
            coverage: ScanCoverage(),
            groups: [grp, grpC],
            alerts: [],
            caddyStatus: CaddyStatus(),
            launchdAvailability: .available
        )

        XCTAssertThrowsError(
            try TargetResolver.resolve(target: "port:8080", snapshot: snap, services: [], destructive: true)
        ) {
            XCTAssertEqual(($0 as? LoftError)?.code, .ambiguousTarget)
        }
        XCTAssertThrowsError(
            try TargetResolver.resolve(target: "8080", snapshot: snap, services: [], destructive: true)
        ) {
            XCTAssertEqual(($0 as? LoftError)?.code, .ambiguousTarget)
        }
        let insp = try TargetResolver.resolve(target: "port:8080", snapshot: snap, services: [], destructive: false)
        XCTAssertEqual(insp.count, 2)

        XCTAssertThrowsError(
            try TargetResolver.resolve(target: "7070", snapshot: snap, services: [], destructive: true)
        ) {
            XCTAssertEqual(($0 as? LoftError)?.code, .ambiguousTarget)
        }
        let byPid = try TargetResolver.resolve(target: "pid:7070", snapshot: snap, services: [], destructive: true)
        let byName = try TargetResolver.resolve(target: "gamma", snapshot: snap, services: [], destructive: true)
        XCTAssertEqual(byPid.count, 1)
        XCTAssertEqual(byName.count, 1)
    }
}
