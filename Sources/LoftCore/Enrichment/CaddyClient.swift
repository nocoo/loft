import Foundation

public protocol CaddyTransport: Sendable {
    func get(url: URL, timeoutSec: TimeInterval) async throws -> Data
}

public struct URLSessionCaddyTransport: CaddyTransport {
    private static let ephemeralSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return URLSession(configuration: config)
    }()

    public init() {}

    public func get(url: URL, timeoutSec: TimeInterval) async throws -> Data {
        var req = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
            timeoutInterval: timeoutSec
        )
        req.httpMethod = "GET"
        let (data, response) = try await Self.ephemeralSession.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw LoftError(code: .runtimeError, message: "Caddy Admin API HTTP \(http.statusCode)")
        }
        return data
    }
}

public final class CaddyClient: @unchecked Sendable {
    private let transport: any CaddyTransport

    public init(transport: any CaddyTransport = URLSessionCaddyTransport()) {
        self.transport = transport
    }

    public func fetchRawServersData(config: CaddyConfig) async -> Result<Data, Error>? {
        guard config.enabled else { return nil }
        guard let base = URL(string: config.adminURL) else {
            return .failure(LoftError(code: .runtimeError, message: "Invalid Caddy adminURL"))
        }
        let serversURL = base.appendingPathComponent("config/apps/http/servers")
        do {
            return .success(try await transport.get(url: serversURL, timeoutSec: 0.5))
        } catch {
            return .failure(error)
        }
    }

    public func buildStatus(
        config: CaddyConfig,
        rawResult: Result<Data, Error>?,
        caddyListeningPorts: Set<Int>
    ) -> CaddyStatus {
        guard config.enabled, let rawResult else {
            return CaddyStatus(enabled: false, reachable: false, adminURL: config.adminURL)
        }
        switch rawResult {
        case let .success(data):
            let routes = Self.parseServersJSON(data, caddyListeningPorts: caddyListeningPorts)
            return CaddyStatus(
                enabled: true,
                reachable: true,
                adminURL: config.adminURL,
                listening443: caddyListeningPorts.contains(443),
                routeCount: routes.count,
                routes: routes,
                lastSuccessAt: Date()
            )
        case let .failure(error):
            return CaddyStatus(
                enabled: true,
                reachable: false,
                adminURL: config.adminURL,
                listening443: caddyListeningPorts.contains(443),
                errorMessage: error.localizedDescription
            )
        }
    }

    public func fetchStatus(
        config: CaddyConfig,
        caddyListeningPorts: Set<Int>
    ) async -> CaddyStatus {
        let raw = await fetchRawServersData(config: config)
        return buildStatus(config: config, rawResult: raw, caddyListeningPorts: caddyListeningPorts)
    }

    public static func parseServersJSON(_ data: Data, caddyListeningPorts: Set<Int>) -> [CaddyRoute] {
        guard let servers = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var results: [CaddyRoute] = []
        for (serverName, rawServer) in servers {
            guard let server = rawServer as? [String: Any] else { continue }
            let proto = determineProtocol(server: server, caddyListeningPorts: caddyListeningPorts)
            let routes = server["routes"] as? [[String: Any]] ?? []
            for route in routes {
                extractRoutes(
                    node: route,
                    inheritedHosts: [],
                    serverName: serverName,
                    routeProtocol: proto,
                    into: &results
                )
            }
        }
        return Array(Set(results)).sorted { ($0.host, $0.upstreamDial) < ($1.host, $1.upstreamDial) }
    }

    private static func determineProtocol(server: [String: Any], caddyListeningPorts: Set<Int>) -> CaddyProtocol {
        let listenList = server["listen"] as? [String] ?? []
        let listenPorts = Set(listenList.compactMap { parsePort(fromAddress: $0) })
        let hasTLSConfig = server["tls_connection_policies"] != nil
        let autoHTTPS = server["automatic_https"] as? [String: Any]
        let autoDisabled = (autoHTTPS?["disable"] as? Bool) ?? false

        if listenPorts.contains(443) && caddyListeningPorts.contains(443) && (hasTLSConfig || !autoDisabled) {
            return .https
        }
        if !listenPorts.isEmpty && listenPorts.contains(80) && caddyListeningPorts.contains(80) && !hasTLSConfig {
            return .http
        }
        return .unverified
    }

    private static func extractRoutes(
        node: [String: Any],
        inheritedHosts: [String],
        serverName: String,
        routeProtocol: CaddyProtocol,
        into out: inout [CaddyRoute]
    ) {
        var hosts = inheritedHosts
        if let matches = node["match"] as? [[String: Any]] {
            let matchedHosts = matches.flatMap { $0["host"] as? [String] ?? [] }
            if !matchedHosts.isEmpty { hosts = matchedHosts }
        }

        if let handlers = node["handle"] as? [[String: Any]] {
            for handler in handlers {
                parseHandler(handler, hosts: hosts, serverName: serverName, routeProtocol: routeProtocol, into: &out)
            }
        }
        if let subRoutes = node["routes"] as? [[String: Any]] {
            for sub in subRoutes {
                extractRoutes(
                    node: sub,
                    inheritedHosts: hosts,
                    serverName: serverName,
                    routeProtocol: routeProtocol,
                    into: &out
                )
            }
        }
    }

    private static func parseHandler(
        _ handler: [String: Any],
        hosts: [String],
        serverName: String,
        routeProtocol: CaddyProtocol,
        into out: inout [CaddyRoute]
    ) {
        let kind = handler["handler"] as? String
        if kind == "reverse_proxy", let upstreams = handler["upstreams"] as? [[String: Any]] {
            for upstream in upstreams {
                guard let dial = upstream["dial"] as? String else { continue }
                let parsed = parseDial(dial)
                let effectiveHosts = hosts.isEmpty ? ["*"] : hosts
                for host in effectiveHosts {
                    out.append(CaddyRoute(
                        host: host,
                        upstreamDial: dial,
                        upstreamPort: parsed.port,
                        serverName: serverName,
                        routeProtocol: routeProtocol,
                        scope: parsed.scope
                    ))
                }
            }
        }
        if let subRoutes = handler["routes"] as? [[String: Any]] {
            for sub in subRoutes {
                extractRoutes(
                    node: sub,
                    inheritedHosts: hosts,
                    serverName: serverName,
                    routeProtocol: routeProtocol,
                    into: &out
                )
            }
        }
    }

    private static func parseDial(_ dial: String) -> (port: Int?, scope: CaddyRouteScope) {
        let trimmed = dial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = parsePort(fromAddress: trimmed) else { return (nil, .remote) }
        let hostPart: String
        if trimmed.hasPrefix("["), let close = trimmed.firstIndex(of: "]") {
            hostPart = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
        } else if let colon = trimmed.lastIndex(of: ":") {
            hostPart = String(trimmed[..<colon])
        } else {
            hostPart = ""
        }
        let localHosts: Set<String> = ["", "127.0.0.1", "localhost", "::1", "0.0.0.0"]
        return (port, localHosts.contains(hostPart.lowercased()) ? .local : .remote)
    }

    private static func parsePort(fromAddress address: String) -> Int? {
        guard let colon = address.lastIndex(of: ":") else { return nil }
        return Int(address[address.index(after: colon)...])
    }
}
