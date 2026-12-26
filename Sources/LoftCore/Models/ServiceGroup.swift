import Foundation

public enum ServiceSection: String, Sendable, Codable, Equatable, CaseIterable {
    case services
    case dev
    case background
    case otherPorts
}

public enum RuntimeKind: String, Sendable, Codable, Equatable {
    case bun
    case node
    case vite
    case nextjs
    case cloudflare
    case python
    case go
    case rust
    case caddy
    case generic
}

public enum LogoDescriptor: Sendable, Codable, Equatable {
    case customFile(path: String, mtimeEpochSec: TimeInterval)
    case projectAsset(path: String, mtimeEpochSec: TimeInterval)
    case appBundle(path: String)
    case runtimeBadge(RuntimeKind)
}

public struct ProjectInfo: Sendable, Codable, Equatable {
    public let rootPath: String
    public let displayName: String
    public let gitBranch: String?
    public let availableScripts: [String]
    public let isOwnProject: Bool

    public init(
        rootPath: String,
        displayName: String,
        gitBranch: String? = nil,
        availableScripts: [String] = [],
        isOwnProject: Bool = false
    ) {
        self.rootPath = rootPath
        self.displayName = displayName
        self.gitBranch = gitBranch
        self.availableScripts = availableScripts
        self.isOwnProject = isOwnProject
    }
}

public enum CaddyProtocol: String, Sendable, Codable, Equatable {
    case https
    case http
    case unverified
}

public enum CaddyRouteScope: String, Sendable, Codable, Equatable {
    case local
    case remote
}

public struct CaddyRoute: Sendable, Codable, Equatable, Hashable {
    public let host: String
    public let upstreamDial: String
    public let upstreamPort: Int?
    public let serverName: String
    public let routeProtocol: CaddyProtocol
    public let scope: CaddyRouteScope

    public var clickableURL: String? {
        guard scope == .local else { return nil }
        switch routeProtocol {
        case .https: return "https://\(host)"
        case .http: return "http://\(host)"
        case .unverified: return nil
        }
    }

    public init(
        host: String,
        upstreamDial: String,
        upstreamPort: Int?,
        serverName: String,
        routeProtocol: CaddyProtocol,
        scope: CaddyRouteScope
    ) {
        self.host = host
        self.upstreamDial = upstreamDial
        self.upstreamPort = upstreamPort
        self.serverName = serverName
        self.routeProtocol = routeProtocol
        self.scope = scope
    }
}

public struct CaddyStatus: Sendable, Codable, Equatable {
    public let enabled: Bool
    public let reachable: Bool
    public let adminURL: String
    public let listening443: Bool
    public let routeCount: Int
    public let routes: [CaddyRoute]
    public let lastSuccessAt: Date?
    public let errorMessage: String?

    public init(
        enabled: Bool = true,
        reachable: Bool = false,
        adminURL: String = "http://127.0.0.1:2019",
        listening443: Bool = false,
        routeCount: Int = 0,
        routes: [CaddyRoute] = [],
        lastSuccessAt: Date? = nil,
        errorMessage: String? = nil
    ) {
        self.enabled = enabled
        self.reachable = reachable
        self.adminURL = adminURL
        self.listening443 = listening443
        self.routeCount = routeCount
        self.routes = routes
        self.lastSuccessAt = lastSuccessAt
        self.errorMessage = errorMessage
    }
}

public struct ServiceGroup: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(section.rawValue)::\(projectKey)" }
    public let projectKey: String
    public let section: ServiceSection
    public let title: String
    public let isOwnProject: Bool
    public let project: ProjectInfo?
    public let logo: LogoDescriptor
    public let serviceDefinition: ServiceDefinition?
    public let serviceState: ServiceRuntimeState?
    public let trees: [ProcessTree]
    public let totalFootprintBytes: UInt64
    public let totalCPUPercent: Double?
    public let listeningSockets: [ListeningSocket]
    public let caddyRoutes: [CaddyRoute]

    public var isSystemProcess: Bool {
        if serviceDefinition != nil || isOwnProject || section == .services || section == .dev {
            return false
        }
        if caddyRoutes.contains(where: { $0.scope == .local }) {
            return false
        }
        guard !trees.isEmpty else { return false }
        return trees.allSatisfy(Self.isSystemTree)
    }

    private static let systemLabelPrefixes = ["com.apple.", "com.openssh."]
    private static let systemExecPrefixes = [
        "/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/", "/Library/Apple/"
    ]

    private static func isSystemTree(_ tree: ProcessTree) -> Bool {
        if tree.origin.kind == .terminal || tree.origin.kind == .codingAgent {
            return false
        }
        if let label = tree.launchdLabel?.lowercased(),
           systemLabelPrefixes.contains(where: { label.hasPrefix($0) }) {
            return true
        }
        let candidatePaths = [tree.root.executablePath, tree.root.executableVnode?.regionPath].compactMap { $0 }
        if candidatePaths.contains(where: {
            PathString.matchesAnyPrefixCaseInsensitive($0, prefixes: systemExecPrefixes)
        }) {
            return true
        }
        return false
    }

    public init(
        projectKey: String,
        section: ServiceSection,
        title: String,
        isOwnProject: Bool,
        project: ProjectInfo? = nil,
        logo: LogoDescriptor = .runtimeBadge(.generic),
        serviceDefinition: ServiceDefinition? = nil,
        serviceState: ServiceRuntimeState? = nil,
        trees: [ProcessTree] = [],
        totalFootprintBytes: UInt64 = 0,
        totalCPUPercent: Double? = nil,
        listeningSockets: [ListeningSocket] = [],
        caddyRoutes: [CaddyRoute] = []
    ) {
        self.projectKey = projectKey
        self.section = section
        self.title = title
        self.isOwnProject = isOwnProject
        self.project = project
        self.logo = logo
        self.serviceDefinition = serviceDefinition
        self.serviceState = serviceState
        self.trees = trees
        self.totalFootprintBytes = totalFootprintBytes
        self.totalCPUPercent = totalCPUPercent
        self.listeningSockets = listeningSockets
        self.caddyRoutes = caddyRoutes
    }
}
