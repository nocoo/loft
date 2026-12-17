import Foundation
import XCTest
@testable import LoftCore

final class ConfigStoreTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var paths = ConfigPaths(
        configDir: URL(fileURLWithPath: "/tmp"),
        logDir: URL(fileURLWithPath: "/tmp/logs"),
        globalLaunchdLockDir: URL(fileURLWithPath: "/tmp/gl"),
        userLaunchAgentsDir: URL(fileURLWithPath: "/tmp/la"),
        isCustomProfile: true
    )

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-cfg-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        paths = try ConfigPaths.resolve(
            cliConfigDir: tmpDir.path,
            environment: [:],
            homeDirectory: "/Users/tester"
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testLoadDefaultsWhenMissing() throws {
        let store = ConfigStore(paths: paths)
        let config = try store.load()
        XCTAssertEqual(config.schemaVersion, LoftConfig.currentSchemaVersion)
        XCTAssertEqual(config.scan.backgroundIntervalSec, 8)
        XCTAssertEqual(config.alerts.memoryWarnMB, 4096)
        XCTAssertEqual(config.ui.menuBarFormat, .countAndMemory)
    }

    func testSaveAndGetSetDotKeysAndValidation() throws {
        let store = ConfigStore(paths: paths)
        _ = try store.setValue(key: "alerts.memoryWarnMB", rawValue: "2048")
        _ = try store.setValue(
            key: "ownership.projectRoots",
            rawValue: #"["~/workspace","~/projects"]"#
        )
        _ = try store.setValue(key: "ownership.loginPathOverride", rawValue: "null")
        _ = try store.setValue(key: "caddy.enabled", rawValue: "false")

        let loaded = try store.load()
        XCTAssertEqual(loaded.alerts.memoryWarnMB, 2048)
        XCTAssertEqual(loaded.ownership.projectRoots, ["~/workspace", "~/projects"])
        XCTAssertNil(loaded.ownership.loginPathOverride)
        XCTAssertFalse(loaded.caddy.enabled)

        XCTAssertThrowsError(
            try store.setValue(key: "alerts.memoryCriticalMB", rawValue: "1024")
        ) { err in
            XCTAssertEqual((err as? LoftError)?.exitCode, 2)
        }
        XCTAssertThrowsError(
            try store.setValue(key: "unknown.key", rawValue: "1")
        ) { err in
            XCTAssertEqual((err as? LoftError)?.exitCode, 2)
        }
    }

    func testRejectsFutureSchemaVersionWithoutOverwriting() throws {
        let futureJSON = """
        { "schemaVersion": 99 }
        """
        try Data(futureJSON.utf8).write(to: paths.configFile)
        let store = ConfigStore(paths: paths)
        XCTAssertThrowsError(try store.load()) { err in
            XCTAssertEqual((err as? LoftError)?.code, .unsupportedSchemaVersion)
            XCTAssertEqual((err as? LoftError)?.exitCode, 2)
        }
        XCTAssertThrowsError(try store.save(LoftConfig.default)) { err in
            XCTAssertEqual((err as? LoftError)?.code, .unsupportedSchemaVersion)
        }
        let raw = try String(contentsOf: paths.configFile, encoding: .utf8)
        XCTAssertTrue(raw.contains("99"))
    }

    func testCorruptConfigCreatesBackupAndSurfacesError() throws {
        try Data("{ invalid json".utf8).write(to: paths.configFile)
        let store = ConfigStore(paths: paths)
        XCTAssertThrowsError(try store.load()) { err in
            XCTAssertEqual((err as? LoftError)?.code, .corruptRegistry)
        }
        let items = try FileManager.default.contentsOfDirectory(atPath: tmpDir.path)
        XCTAssertTrue(items.contains { $0.hasPrefix("config.json.corrupt-") })
    }

    func testAllConfigKeysGetSet() throws {
        let store = ConfigStore(paths: paths)
        let updates: [(String, String)] = [
            ("scan.backgroundIntervalSec", "12"),
            ("scan.foregroundIntervalSec", "4"),
            ("scan.includeSystemPorts", "false"),
            ("scan.showNonListeningManaged", "false"),
            ("ownership.ownLaunchdPrefixes", #"["com.hexly."]"#),
            ("ownership.defaultLaunchdPrefix", "me.test."),
            ("ownership.launchers", #"["zsh","Kaku"]"#),
            ("ownership.codingAgents", #"["Codex"]"#),
            ("caddy.adminURL", "http://127.0.0.1:2020"),
            ("caddy.routeRefreshSec", "45"),
            ("alerts.memoryCriticalMB", "8192"),
            ("alerts.cpuWarnPercent", "90.5"),
            ("alerts.cpuSustainedSec", "40"),
            ("alerts.agentIdleWarnMinutes", "120"),
            ("alerts.desktopNotifications", "false"),
            ("alerts.notifyCooldownMinutes", "15"),
            ("termination.gracefulTimeoutSec", "5"),
            ("termination.requireForceConfirm", "false"),
            ("termination.protectAppsAndSystem", "false"),
            ("termination.onQuitManagedPolicy", "detach"),
            ("ui.menuBarFormat", "count"),
            ("ui.launchAtLogin", "true"),
            ("ui.defaultSort", "portAsc"),
            ("ui.logBufferLines", "500"),
            ("ui.logBufferMaxBytes", "131072")
        ]
        for (key, value) in updates {
            _ = try store.setValue(key: key, rawValue: value)
            XCTAssertFalse(try store.getValue(key: key).isEmpty)
        }
        let reset = try store.reset()
        XCTAssertEqual(reset, LoftConfig.default)
        try store.save(LoftConfig.default)
    }

    func testConfigValidationBounds() throws {
        let store = ConfigStore(paths: paths)
        let invalidUpdates: [(String, String)] = [
            ("scan.backgroundIntervalSec", "1"),
            ("scan.foregroundIntervalSec", "0"),
            ("caddy.routeRefreshSec", "1"),
            ("termination.gracefulTimeoutSec", "99"),
            ("alerts.memoryWarnMB", "64"),
            ("alerts.cpuWarnPercent", "5"),
            ("alerts.cpuSustainedSec", "1"),
            ("alerts.agentIdleWarnMinutes", "1"),
            ("alerts.notifyCooldownMinutes", "0"),
            ("ui.logBufferLines", "10"),
            ("ui.logBufferMaxBytes", "100"),
            ("ownership.defaultLaunchdPrefix", " "),
            ("caddy.adminURL", "not a url"),
            ("termination.onQuitManagedPolicy", "bad"),
            ("ui.menuBarFormat", "bad"),
            ("ui.defaultSort", "bad"),
            ("scan.backgroundIntervalSec", "abc"),
            ("alerts.cpuWarnPercent", "abc"),
            ("scan.includeSystemPorts", "yes"),
            ("ownership.projectRoots", "not-json")
        ]
        for (key, value) in invalidUpdates {
            XCTAssertThrowsError(try store.setValue(key: key, rawValue: value), "\(key)=\(value)")
        }
        XCTAssertThrowsError(try store.getValue(key: "nope"))
    }
}
