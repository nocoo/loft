import Foundation
import XCTest
@testable import LoftCore

private final class StubCaddyTransport: CaddyTransport, @unchecked Sendable {
    var payload: String = "{}"
    var errorToThrow: Error?

    func get(url: URL, timeoutSec: TimeInterval) async throws -> Data {
        if let errorToThrow { throw errorToThrow }
        return Data(payload.utf8)
    }
}

final class EnrichmentTests: XCTestCase {
    func testProjectAndLogoEnricher() throws {
        let root = URL(fileURLWithPath: "/tmp/loft-proj-\(UUID().uuidString.prefix(6))")
        let sub = root.appendingPathComponent("packages/web")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".git"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try Data("ref: refs/heads/feat/test\n".utf8).write(to: root.appendingPathComponent(".git/HEAD"))
        try Data(#"{"name":"demo","scripts":{"dev":"vite","start":"bun start"}}"#.utf8)
            .write(to: root.appendingPathComponent("package.json"))
        try Data([0x89, 0x50]).write(to: root.appendingPathComponent("logo.png"))
        defer { try? FileManager.default.removeItem(at: root) }

        let proj = ProjectEnricher.enrich(cwd: sub.path, projectRoots: ["/tmp"])
        XCTAssertEqual(proj?.rootPath, root.standardizedFileURL.path)
        XCTAssertEqual(proj?.gitBranch, "feat/test")
        XCTAssertEqual(proj?.availableScripts, ["dev", "start"])
        XCTAssertEqual(proj?.isOwnProject, true)

        let logo = LogoEnricher.resolve(
            customLogoPath: nil,
            projectRoot: proj?.rootPath,
            appBundlePath: nil,
            commandLine: "bun run dev"
        )
        if case let .projectAsset(path, _) = logo {
            XCTAssertTrue(path.hasSuffix("logo.png"))
        } else {
            XCTFail("Expected projectAsset, got \(logo)")
        }
        XCTAssertEqual(LogoEnricher.detectRuntime(from: "cf dev"), .cloudflare)
        XCTAssertEqual(LogoEnricher.detectRuntime(from: "next dev"), .nextjs)
    }

    func testCaddyClientNestedSubrouteLocalRemoteAndTLS() async {
        let transport = StubCaddyTransport()
        transport.payload = Self.sampleCaddyPayload
        let client = CaddyClient(transport: transport)
        let status = await client.fetchStatus(
            config: CaddyConfig.default,
            caddyListeningPorts: [443, 2019]
        )
        XCTAssertTrue(status.reachable)
        XCTAssertTrue(status.listening443)
        XCTAssertEqual(status.routes.count, 3)

        let local7023 = status.routes.first { $0.host == "raven.dev.hexly.ai" }
        XCTAssertEqual(local7023?.scope, .local)
        XCTAssertEqual(local7023?.routeProtocol, .https)
        XCTAssertEqual(local7023?.clickableURL, "https://raven.dev.hexly.ai")

        let remote7023 = status.routes.first { $0.host == "remote.dev.hexly.ai" }
        XCTAssertEqual(remote7023?.scope, .remote)
        XCTAssertNil(remote7023?.clickableURL)

        let plain = status.routes.first { $0.host == "plain.local" }
        XCTAssertEqual(plain?.routeProtocol, .unverified)
        XCTAssertNil(plain?.clickableURL)

        transport.errorToThrow = LoftError(code: .runtimeError, message: "connection refused")
        let offline = await client.fetchStatus(config: CaddyConfig.default, caddyListeningPorts: [])
        XCTAssertFalse(offline.reachable)
        XCTAssertNotNil(offline.errorMessage)
    }

    private static let sampleCaddyPayload = """
    {
      "srv0": {
        "listen": [":443"],
        "tls_connection_policies": [{}],
        "routes": [
          {
            "match": [{"host": ["raven.dev.hexly.ai"]}],
            "handle": [
              {
                "handler": "subroute",
                "routes": [
                  {
                    "handle": [
                      {
                        "handler": "reverse_proxy",
                        "upstreams": [{"dial": "127.0.0.1:7023"}]
                      }
                    ]
                  }
                ]
              }
            ]
          },
          {
            "match": [{"host": ["remote.dev.hexly.ai"]}],
            "handle": [
              {
                "handler": "reverse_proxy",
                "upstreams": [{"dial": "10.0.0.8:7023"}]
              }
            ]
          }
        ]
      },
      "srv1": {
        "listen": [":8080"],
        "routes": [
          {
            "match": [{"host": ["plain.local"]}],
            "handle": [
              {"handler": "reverse_proxy", "upstreams": [{"dial": "[::1]:7024"}]}
            ]
          }
        ]
      }
    }
    """
}
