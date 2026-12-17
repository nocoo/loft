import Foundation
import XCTest
@testable import LoftCore

final class ConfigPathsTests: XCTestCase {
    func testPrecedenceFlagOverEnvOverDefault() throws {
        let envDir = "/tmp/loft-env-\(UUID().uuidString.prefix(8))"
        let flagDir = "/tmp/loft-flag-\(UUID().uuidString.prefix(8))"

        let resolvedFlag = try ConfigPaths.resolve(
            cliConfigDir: flagDir,
            environment: ["LOFT_CONFIG_DIR": envDir],
            homeDirectory: "/Users/tester"
        )
        XCTAssertEqual(resolvedFlag.configDir.path, flagDir)
        XCTAssertEqual(resolvedFlag.logDir.path, "\(flagDir)/logs")
        XCTAssertTrue(resolvedFlag.isCustomProfile)

        let resolvedEnv = try ConfigPaths.resolve(
            cliConfigDir: nil,
            environment: ["LOFT_CONFIG_DIR": envDir],
            homeDirectory: "/Users/tester"
        )
        XCTAssertEqual(resolvedEnv.configDir.path, envDir)
        XCTAssertEqual(resolvedEnv.logDir.path, "\(envDir)/logs")

        let resolvedDefault = try ConfigPaths.resolve(
            cliConfigDir: nil,
            environment: [:],
            homeDirectory: "/Users/tester"
        )
        XCTAssertEqual(
            resolvedDefault.configDir.path,
            "/Users/tester/Library/Application Support/Loft"
        )
        XCTAssertEqual(resolvedDefault.logDir.path, "/Users/tester/Library/Logs/Loft")
        XCTAssertFalse(resolvedDefault.isCustomProfile)
    }

    func testGlobalLaunchdLockDirIndependentOfProfile() throws {
        let custom = try ConfigPaths.resolve(
            cliConfigDir: "/tmp/loft-custom",
            environment: [:],
            homeDirectory: "/Users/tester"
        )
        XCTAssertEqual(
            custom.globalLaunchdLockDir.path,
            "/Users/tester/Library/Application Support/Loft/global-locks"
        )
        XCTAssertEqual(
            custom.launchdLockURL(forLabel: "com.hexly/test:job").lastPathComponent,
            "launchd-com.hexly_test_job.lock"
        )
    }

    func testPathHelpersAndReport() throws {
        let paths = try ConfigPaths.resolve(
            cliConfigDir: "/tmp/loft-p1",
            environment: [:],
            homeDirectory: "/Users/tester"
        )
        XCTAssertEqual(paths.registryLockURL.lastPathComponent, "registry.lock")
        XCTAssertEqual(paths.appLockURL.lastPathComponent, "app.lock")
        XCTAssertEqual(paths.tokensLockURL.lastPathComponent, "tokens.lock")
        XCTAssertEqual(paths.serviceLockURL(for: "my/svc").lastPathComponent, "service-my_svc.lock")
        XCTAssertEqual(paths.launchdOwnerMarkerURL(forLabel: "a:b").lastPathComponent, "owner-a_b.json")
        XCTAssertEqual(paths.pidStateURL(for: "raven").lastPathComponent, "raven.pid.json")
        XCTAssertEqual(paths.transitionURL(for: "raven").lastPathComponent, "transition-raven.json")
        XCTAssertEqual(paths.modeALogURL(for: "raven").lastPathComponent, "raven.log")
        XCTAssertEqual(paths.launchdLogURL(for: "raven").lastPathComponent, "raven.launchd.log")
        XCTAssertEqual(paths.archiveDir.lastPathComponent, "archive")
        XCTAssertEqual(paths.tokensDir.lastPathComponent, "tokens")
        XCTAssertEqual(ConfigPaths.expandTilde("~", homeDirectory: "/Users/tester"), "/Users/tester")
        XCTAssertEqual(ConfigPaths.expandTilde("~/ws", homeDirectory: "/Users/tester"), "/Users/tester/ws")
        XCTAssertEqual(try paths.validatedSocketPath(), "/tmp/loft-p1/loft.sock")
        let report = paths.pathReport()
        XCTAssertEqual(report["configDir"], "/tmp/loft-p1")
        XCTAssertEqual(report["logDir"], "/tmp/loft-p1/logs")
    }

    func testSocketPathOver103BytesRejected() throws {
        let longDir = "/tmp/" + String(repeating: "a", count: 100)
        let paths = try ConfigPaths.resolve(
            cliConfigDir: longDir,
            environment: [:],
            homeDirectory: "/Users/tester"
        )
        XCTAssertThrowsError(try paths.validatedSocketPath()) { error in
            guard let loftError = error as? LoftError else {
                return XCTFail("Expected LoftError, got \(error)")
            }
            XCTAssertEqual(loftError.code, .socketPathTooLong)
            XCTAssertEqual(loftError.exitCode, 2)
        }
    }
}
