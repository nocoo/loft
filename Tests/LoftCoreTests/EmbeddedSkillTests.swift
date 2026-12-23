import Foundation
import XCTest
@testable import LoftCore

final class EmbeddedSkillTests: XCTestCase {
    func testEmbeddedSkillMarkdownContainsCoreProtocol() {
        let md = EmbeddedSkill.markdown
        XCTAssertFalse(md.isEmpty)
        XCTAssertTrue(md.contains("loft ls --json"))
        XCTAssertTrue(md.contains("loft stop port:7070 --json"))
        XCTAssertTrue(md.contains("loft kill --force-token <token>"))
        XCTAssertTrue(md.contains("TARGET_PROTECTED"))
        XCTAssertTrue(md.contains("GRACEFUL_TIMEOUT"))
        XCTAssertTrue(md.contains("PORT_CONFLICT"))
    }

    func testJSONSchemasAreValidAndCoverCommandPayloads() throws {
        for target in ["config", "services", "output"] {
            let raw = try XCTUnwrap(EmbeddedSkill.jsonSchema(for: target))
            let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            XCTAssertEqual(obj?["type"] as? String, "object")
        }
        XCTAssertNil(EmbeddedSkill.jsonSchema(for: "unknown"))

        let outputRaw = try XCTUnwrap(EmbeddedSkill.jsonSchema(for: "output"))
        let outputSchema = try JSONSerialization.jsonObject(with: Data(outputRaw.utf8)) as? [String: Any]
        let defs = outputSchema?["$defs"] as? [String: Any]
        for key in ["ListData", "InspectData", "CleanData", "DoctorReport", "CaddyStatus", "ServiceDefinition"] {
            XCTAssertNotNil(defs?[key], "Missing $defs.\(key) in output schema")
        }
    }

    private struct SkillTestEnv {
        let tmp: URL
        let ctx: CLIRuntimeContext
        let defs: [String: Any]
    }

    func testRealCommandJSONOutputsMatchDeclaredSchemaContracts() async throws {
        let env = try makeSkillTestEnv()
        defer { cleanupPidAndTmp(id: "s1", ctx: env.ctx, tmp: env.tmp) }
        let (tmp, ctx, defs) = (env.tmp, env.ctx, env.defs)
        try await assertMatches(args: ["ls", "--no-caddy", "--json"], defName: "ListData", defs: defs, ctx: ctx)
        try await assertMatches(args: ["caddy", "status", "--json"], defName: "CaddyStatus", defs: defs, ctx: ctx)
        try await assertMatches(args: ["doctor", "--json"], defName: "DoctorReport", defs: defs, ctx: ctx)
        try await assertMatches(
            args: ["clean", "--agent-idle", "4h", "--by-uptime", "--dry-run", "--json"],
            defName: "CleanData",
            defs: defs,
            ctx: ctx
        )
        try await assertMatches(
            args: ["add", "--id", "s1", "--cwd", tmp.path, "--json", "--", "/bin/sleep", "10"],
            defName: "ServiceDefinition",
            defs: defs,
            ctx: ctx
        )
        try await assertMatches(args: ["logs", "s1", "--json"], defName: "LogTailResult", defs: defs, ctx: ctx)
        try await assertMatches(args: ["rm", "s1", "--yes", "--json"], defName: "RemoveResult", defs: defs, ctx: ctx)
    }

    func testServiceLifecycleCommandJSONSchemasMatchContracts() async throws {
        let env = try makeLifecycleSkillTestEnv()
        defer { try? FileManager.default.removeItem(at: env.tmp) }
        let (tmp, ctx, defs) = (env.tmp, env.ctx, env.defs)
        try await assertMatches(
            args: [
                "add", "--id", "s1", "--cwd", tmp.path, "--json",
                "--", "/opt/homebrew/bin/bun", "run", "dev"
            ],
            defName: "ServiceDefinition",
            defs: defs,
            ctx: ctx
        )
        try await assertMatches(
            args: ["start", "s1", "--json"],
            anyOfDefs: ["RuntimePidState", "StartStatusResult"],
            defs: defs,
            ctx: ctx
        )
        try await assertMatches(
            args: ["restart", "s1", "--json"],
            anyOfDefs: ["RuntimePidState", "RestartLaunchdResult"],
            defs: defs,
            ctx: ctx
        )
        try await assertMatches(
            args: ["stop", "id:s1", "--json"],
            anyOfDefs: ["StopPIDsResult", "StopLaunchdResult", "DryRunPlan"],
            defs: defs,
            ctx: ctx
        )
        try await assertMatches(
            args: ["promote", "s1", "--dry-run", "--json"],
            anyOfDefs: ["PromoteCommittedResult", "PromoteDryRunResult"],
            defs: defs,
            ctx: ctx
        )
    }

    private func makeSkillTestEnv() throws -> SkillTestEnv {
        let tmp = URL(fileURLWithPath: "/tmp/loft-sc-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let paths = ConfigPaths(
            configDir: tmp.appendingPathComponent("cfg"),
            logDir: tmp.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmp.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmp.appendingPathComponent("la"),
            isCustomProfile: true
        )
        let defs = try loadOutputSchemaDefs()
        return SkillTestEnv(tmp: tmp, ctx: CLIRuntimeContext.live(paths: paths), defs: defs)
    }

    private func makeLifecycleSkillTestEnv() throws -> SkillTestEnv {
        let tmp = URL(fileURLWithPath: "/tmp/loft-sc-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let paths = ConfigPaths(
            configDir: tmp.appendingPathComponent("cfg"),
            logDir: tmp.appendingPathComponent("logs"),
            globalLaunchdLockDir: tmp.appendingPathComponent("gl"),
            userLaunchAgentsDir: tmp.appendingPathComponent("la"),
            isCustomProfile: true
        )
        let defs = try loadOutputSchemaDefs()
        let harness = SkillLifecycleHarness(uid: getuid())
        let clock = SystemClock()
        let launchd = LaunchdInspector(executor: harness, launchAgentsDir: paths.userLaunchAgentsDir)
        let caddy = CaddyClient(transport: harness)
        let coordinator = ScanCoordinator(
            processScanner: harness,
            launchdInspector: launchd,
            caddyClient: caddy,
            clock: clock
        )
        let terminator = SafeTerminator(
            paths: paths,
            signaler: harness,
            identityChecker: harness,
            clock: clock,
            currentUID: getuid(),
            selfPID: 99999
        )
        let runner = ManagedProcessRunner(
            paths: paths,
            spawner: harness,
            identityChecker: harness,
            pathResolver: harness,
            clock: clock
        )
        let ctx = CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: coordinator,
            launchdInspector: launchd,
            terminator: terminator,
            runner: runner,
            launchAgentManager: LaunchAgentManager(
                paths: paths,
                launchctl: harness,
                pathResolver: harness,
                terminator: terminator,
                runner: runner
            ),
            caddyClient: caddy,
            socketClient: harness,
            pathResolver: harness,
            clock: clock
        )
        return SkillTestEnv(tmp: tmp, ctx: ctx, defs: defs)
    }

    private func loadOutputSchemaDefs() throws -> [String: Any] {
        let rawOutput = try XCTUnwrap(EmbeddedSkill.jsonSchema(for: "output"))
        let schemaObj = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(rawOutput.utf8)) as? [String: Any]
        )
        return try XCTUnwrap(schemaObj["$defs"] as? [String: Any])
    }

    private func cleanupPidAndTmp(id: String, ctx: CLIRuntimeContext, tmp: URL) {
        if let state = try? ctx.runner.readPidState(serviceId: id), let pid = state.pid, pid > 0 {
            _ = Darwin.kill(pid, SIGKILL)
        }
        try? FileManager.default.removeItem(at: tmp)
    }

    private func assertMatches(
        args: [String],
        defName: String? = nil,
        anyOfDefs: [String] = [],
        defs: [String: Any],
        ctx: CLIRuntimeContext
    ) async throws {
        let res = await CLIApplication.execute(arguments: args) { _ in ctx }
        XCTAssertEqual(res.exitCode, 0, "Command \(args) failed: stderr=\(res.stderr) stdout=\(res.stdout)")
        let env = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(res.stdout.utf8)) as? [String: Any]
        )
        XCTAssertEqual(env["ok"] as? Bool, true)
        XCTAssertNotNil(env["command"] as? String)
        XCTAssertNotNil(env["generatedAt"] as? String)
        let data = try XCTUnwrap(env["data"])
        if let defName {
            try validateObject(data, againstDef: defName, defs: defs)
        } else {
            let matched = anyOfDefs.contains { (try? validateObject(data, againstDef: $0, defs: defs)) != nil }
            XCTAssertTrue(matched, "Payload for \(args) did not match any of \(anyOfDefs)")
        }
    }

    private func validateObject(_ value: Any, againstDef name: String, defs: [String: Any]) throws {
        let schema = try XCTUnwrap(defs[name] as? [String: Any])
        let dict = try XCTUnwrap(value as? [String: Any])
        for req in schema["required"] as? [String] ?? [] where dict[req] == nil {
            throw NSError(domain: "Schema", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing \(name).\(req)"])
        }
        let props = schema["properties"] as? [String: Any] ?? [:]
        for (key, propRaw) in props {
            guard let prop = propRaw as? [String: Any], let val = dict[key], !(val is NSNull) else { continue }
            try validateProperty(val, schema: prop, keyPath: "\(name).\(key)", defs: defs)
        }
    }

    private func validateProperty(
        _ val: Any,
        schema prop: [String: Any],
        keyPath: String,
        defs: [String: Any]
    ) throws {
        if let ref = prop["$ref"] as? String, ref.hasPrefix("#/$defs/") {
            try validateObject(val, againstDef: String(ref.dropFirst("#/$defs/".count)), defs: defs)
            return
        }
        if let enumVals = prop["enum"] as? [String] {
            guard let strVal = val as? String, enumVals.contains(strVal) else {
                let info = [NSLocalizedDescriptionKey: "Enum mismatch \(keyPath)"]
                throw NSError(domain: "Schema", code: 2, userInfo: info)
            }
        }
        if let constVal = prop["const"] as? String, val as? String != constVal {
            throw NSError(domain: "Schema", code: 3, userInfo: [NSLocalizedDescriptionKey: "Const mismatch \(keyPath)"])
        }
        let typeOk = checkScalarType(val, declared: prop["type"] as? String)
        if !typeOk {
            throw NSError(domain: "Schema", code: 4, userInfo: [NSLocalizedDescriptionKey: "Type mismatch \(keyPath)"])
        }
    }

    private func checkScalarType(_ val: Any, declared: String?) -> Bool {
        switch declared {
        case "array": return val is [Any]
        case "object": return val is [String: Any]
        case "boolean": return val is Bool
        case "string": return val is String
        case "integer", "number": return val is NSNumber
        default: return true
        }
    }
}

private final class SkillLifecycleHarness:
    ProcessSnapshotProvider,
    LaunchctlExecuting,
    SocketRPCClient,
    ProcessSignaling,
    ProcessIdentityChecking,
    ProcessSpawning,
    ShellPathResolving,
    CaddyTransport,
    @unchecked Sendable {
    private let uid: UInt32
    private let lock = NSLock()
    private var nextPID: Int32 = 6200
    private var running: [Int32: RawProcessInfo] = [:]

    init(uid: UInt32) {
        self.uid = uid
    }

    func scan(includeDetailsForNonListeners: Set<Int32>, boundaryHints: ProcessBoundaryHints) -> ProcessScanResult {
        lock.lock()
        let procs = Array(running.values)
        lock.unlock()
        return ProcessScanResult(processes: procs, coverage: ScanCoverage(), capturedAtMonoNs: 500)
    }

    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError> {
        if arguments == ["list"] {
            return .success(CommandOutput(exitCode: 0, stdout: "PID\tStatus\tLabel\n", stderr: ""))
        }
        return .success(CommandOutput(exitCode: 0, stdout: "", stderr: ""))
    }

    func ping() async -> Bool { false }

    func send(request: ControlRequest, isMutation: Bool, gracefulTimeoutSec: Int) async throws -> ControlResponse {
        ControlResponse(requestId: request.requestId, ok: true, status: .completed)
    }

    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        lock.lock()
        let removed = running.removeValue(forKey: pid)
        lock.unlock()
        return removed == nil ? ESRCH : 0
    }

    func liveIdentity(pid: Int32) -> LiveProcessIdentity? {
        lock.lock()
        let proc = running[pid]
        lock.unlock()
        guard let proc else { return nil }
        return LiveProcessIdentity(
            pid: proc.pid,
            startTimeEpochUs: proc.startTimeEpochUs,
            uid: proc.uid,
            executablePath: proc.executablePath
        )
    }

    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] { [:] }

    func spawn(request: SpawnRequest) throws -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        let pid = nextPID
        nextPID += 1
        let startUs = Int64(pid) * 1000
        running[pid] = RawProcessInfo(
            pid: pid,
            ppid: 1,
            pgid: pid,
            uid: uid,
            comm: "bun",
            startTimeEpochUs: startUs,
            executablePath: request.executablePath,
            arguments: request.arguments,
            cwd: request.cwd
        )
        return pid
    }

    func effectivePath(override: String?) -> String { "/opt/homebrew/bin:/usr/bin" }

    func resolveExecutable(_ command: String, path: String, cwd: String?) -> String? { command }

    func get(url: URL, timeoutSec: TimeInterval) async throws -> Data {
        Data(#"{"s0":{"listen":[":443"],"tls_connection_policies":[{}],"routes":[]}}"#.utf8)
    }
}
