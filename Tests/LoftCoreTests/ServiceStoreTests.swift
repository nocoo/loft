import Foundation
import XCTest
@testable import LoftCore

final class ServiceStoreTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")
    private var paths = ConfigPaths(
        configDir: URL(fileURLWithPath: "/tmp"),
        logDir: URL(fileURLWithPath: "/tmp/logs"),
        globalLaunchdLockDir: URL(fileURLWithPath: "/tmp/gl"),
        userLaunchAgentsDir: URL(fileURLWithPath: "/tmp/la"),
        isCustomProfile: true
    )

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-svc-\(UUID().uuidString.prefix(8))")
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

    func testUpsertAndRemoveService() throws {
        let store = ServiceStore(paths: paths)
        let raven = ServiceDefinition(
            id: "raven",
            name: "Raven",
            mode: .loft,
            cwd: "/tmp/raven",
            command: ["bun", "run", "start"],
            expectedPorts: [7023, 7024]
        )
        try store.upsert(raven)
        let registry = try store.load()
        XCTAssertEqual(registry.services.count, 1)
        XCTAssertEqual(registry.services.first?.expectedPorts, [7023, 7024])

        try store.remove(id: "raven")
        XCTAssertTrue(try store.load().services.isEmpty)
    }

    func testInvalidServiceIDRejected() throws {
        let store = ServiceStore(paths: paths)
        let bad = ServiceDefinition(
            id: "Bad_ID",
            name: "Bad",
            mode: .loft,
            cwd: "/tmp",
            command: ["echo"]
        )
        XCTAssertThrowsError(try store.upsert(bad)) { err in
            XCTAssertEqual((err as? LoftError)?.exitCode, 2)
        }
    }

    func testCorruptServicesFileDoesNotSilentReset() throws {
        try Data("not-json".utf8).write(to: paths.servicesFile)
        let store = ServiceStore(paths: paths)
        XCTAssertThrowsError(try store.load()) { err in
            XCTAssertEqual((err as? LoftError)?.code, .corruptRegistry)
        }
        let items = try FileManager.default.contentsOfDirectory(atPath: tmpDir.path)
        XCTAssertTrue(items.contains { $0.hasPrefix("services.json.corrupt-") })
    }

    func testMutateValidationAndFutureSchemaProtection() throws {
        let store = ServiceStore(paths: paths)
        let first = ServiceDefinition(
            id: "svc-one",
            name: "One",
            mode: .loft,
            cwd: "/tmp/one",
            command: ["echo", "1"],
            expectedPorts: [7001]
        )
        let updated = try store.mutate { reg in
            reg.services.append(first)
        }
        XCTAssertEqual(updated.services.count, 1)
        XCTAssertEqual(try store.service(id: "svc-one")?.name, "One")

        XCTAssertThrowsError(try store.remove(id: "missing")) { err in
            XCTAssertEqual((err as? LoftError)?.code, .notFound)
        }
        XCTAssertThrowsError(try store.save(ServiceRegistry(services: [first, first])))
        XCTAssertThrowsError(try store.save(ServiceRegistry(services: [
            ServiceDefinition(id: "a", name: "A", mode: .loft, cwd: "", command: ["x"])
        ])))
        XCTAssertThrowsError(try store.save(ServiceRegistry(services: [
            ServiceDefinition(id: "a", name: "A", mode: .loft, cwd: "/tmp", command: [])
        ])))
        XCTAssertThrowsError(try store.save(ServiceRegistry(services: [
            ServiceDefinition(id: "a", name: "A", mode: .loft, cwd: "/tmp", command: ["x"], expectedPorts: [70_000])
        ])))

        try Data(#"{ "schemaVersion": 99, "services": [] }"#.utf8).write(to: paths.servicesFile)
        XCTAssertThrowsError(try store.load()) { err in
            XCTAssertEqual((err as? LoftError)?.code, .unsupportedSchemaVersion)
        }
        XCTAssertThrowsError(try store.save(ServiceRegistry())) { err in
            XCTAssertEqual((err as? LoftError)?.code, .unsupportedSchemaVersion)
        }
    }
}
