import Foundation
import XCTest
@testable import LoftCore

final class ControlSocketProtocolTests: XCTestCase {
    private var tmpDir = URL(fileURLWithPath: "/tmp")

    override func setUpWithError() throws {
        tmpDir = URL(fileURLWithPath: "/tmp/loft-cs-\(UUID().uuidString.prefix(6))")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tmpDir)
    }

    func testRequestTrackerStatusAndLRUEviction() {
        let tracker = ControlRequestTracker(maxCompletedCapacity: 2)
        XCTAssertEqual(tracker.status(for: "missing").status, .unknown)

        tracker.markPending(requestId: "r1")
        XCTAssertEqual(tracker.status(for: "r1").status, .pending)

        tracker.recordFinal(ControlResponse(requestId: "r1", ok: true, status: .completed, payload: "ok1"))
        tracker.recordFinal(ControlResponse(requestId: "r2", ok: true, status: .completed, payload: "ok2"))
        tracker.recordFinal(ControlResponse(requestId: "r3", ok: false, status: .failed, errorCode: "E"))

        XCTAssertEqual(tracker.status(for: "r1").status, .unknown)
        XCTAssertEqual(tracker.status(for: "r2").payload, "ok2")
        XCTAssertEqual(tracker.status(for: "r3").status, .failed)
    }

    func testControlTimeoutFloorAndLongSocketPathRejected() throws {
        XCTAssertEqual(ControlSocketClient.controlTimeoutSec(gracefulTimeoutSec: 3), 15)
        XCTAssertEqual(ControlSocketClient.controlTimeoutSec(gracefulTimeoutSec: 25), 35)

        let longDir = String(repeating: "a", count: 110)
        XCTAssertThrowsError(try UnixSocketWire.makeAddress(path: "/tmp/\(longDir)/loft.sock")) { err in
            XCTAssertEqual((err as? LoftError)?.code, .socketPathTooLong)
        }
    }

    func testControlSocketServerClientRoundTripAndDualInstanceRejection() async throws {
        let paths = try ConfigPaths.resolve(cliConfigDir: tmpDir.path, environment: [:], homeDirectory: "/Users/tester")
        let server = ControlSocketServer(paths: paths) { req in
            ControlResponse(requestId: req.requestId, ok: true, status: .completed, payload: "echo:\(req.method)")
        }
        try await server.start()
        defer { server.stop() }

        let client = ControlSocketClient(paths: paths)
        let alive = await client.ping()
        XCTAssertTrue(alive)

        let req = ControlRequest(requestId: "req-1", method: "status", params: [:])
        let resp = try await client.send(request: req, isMutation: false)
        XCTAssertEqual(resp.payload, "echo:status")

        let statusQuery = ControlRequest(method: "request.status", params: ["requestId": "req-1"])
        let statusResp = try await client.send(request: statusQuery, isMutation: false)
        XCTAssertEqual(statusResp.status, .completed)

        let secondServer = ControlSocketServer(paths: paths) { req in
            ControlResponse(requestId: req.requestId, ok: true, status: .completed)
        }
        do {
            try await secondServer.start()
            XCTFail("Expected dual-instance rejection")
        } catch let err as LoftError {
            XCTAssertEqual(err.code, .lockBusy)
        }
    }

    func testStaleSocketRecoveryAndMalformedRequest() async throws {
        let paths = try ConfigPaths.resolve(cliConfigDir: tmpDir.path, environment: [:], homeDirectory: "/Users/tester")
        FileManager.default.createFile(atPath: paths.socketURL.path, contents: Data())
        let server = ControlSocketServer(paths: paths) { req in
            ControlResponse(requestId: req.requestId, ok: true, status: .completed)
        }
        try await server.start()
        defer { server.stop() }
        let client = ControlSocketClient(paths: paths)
        let pong = await client.ping()
        XCTAssertTrue(pong)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        defer { if fd >= 0 { _ = close(fd) } }
        var (addr, len) = try UnixSocketWire.makeAddress(path: paths.socketURL.path)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, len) }
        }
        XCTAssertEqual(rc, 0)
        try UnixSocketWire.writeLine(Data("not-json".utf8), to: fd)
        let reply = try UnixSocketWire.readLine(from: fd)
        let decoded = try JSONDecoder().decode(ControlResponse.self, from: reply)
        XCTAssertFalse(decoded.ok)
        XCTAssertEqual(decoded.errorCode, LoftErrorCode.invalidArgs.rawValue)
    }
}
