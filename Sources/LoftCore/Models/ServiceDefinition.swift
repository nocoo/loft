import Foundation

public enum ServiceMode: String, Sendable, Codable, Equatable {
    case loft
    case launchd
}

public enum ServiceRuntimeState: String, Sendable, Codable, Equatable {
    case runningManaged
    case runningExternal
    case stopped
    case portConflict
    case ambiguous
}

public struct LaunchdConfig: Sendable, Codable, Equatable {
    public var label: String
    public var plistPath: String?
    public var ownedByLoft: Bool
    public var keepAlive: Bool
    public var runAtLoad: Bool

    public init(
        label: String,
        plistPath: String? = nil,
        ownedByLoft: Bool = true,
        keepAlive: Bool = true,
        runAtLoad: Bool = true
    ) {
        self.label = label
        self.plistPath = plistPath
        self.ownedByLoft = ownedByLoft
        self.keepAlive = keepAlive
        self.runAtLoad = runAtLoad
    }
}

public struct ServiceDefinition: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var mode: ServiceMode
    public var cwd: String
    public var command: [String]
    public var env: [String: String]
    public var expectedPorts: [Int]
    public var url: String?
    public var logoPath: String?
    public var autoStartWithLoft: Bool
    public var launchd: LaunchdConfig

    public init(
        id: String,
        name: String,
        mode: ServiceMode,
        cwd: String,
        command: [String],
        env: [String: String] = [:],
        expectedPorts: [Int] = [],
        url: String? = nil,
        logoPath: String? = nil,
        autoStartWithLoft: Bool = false,
        launchd: LaunchdConfig? = nil
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.cwd = cwd
        self.command = command
        self.env = env
        self.expectedPorts = expectedPorts
        self.url = url
        self.logoPath = logoPath
        self.autoStartWithLoft = autoStartWithLoft
        self.launchd = launchd ?? LaunchdConfig(
            label: "com.loft.service.\(id)",
            keepAlive: mode == .launchd,
            runAtLoad: mode == .launchd
        )
    }
}

public struct ServiceRegistry: Sendable, Codable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var services: [ServiceDefinition]

    public init(
        schemaVersion: Int = ServiceRegistry.currentSchemaVersion,
        services: [ServiceDefinition] = []
    ) {
        self.schemaVersion = schemaVersion
        self.services = services
    }
}

public enum RuntimeLaunchState: String, Sendable, Codable, Equatable {
    case starting
    case running
    case stopping
}

public struct RuntimePidState: Sendable, Codable, Equatable {
    public var serviceId: String
    public var state: RuntimeLaunchState
    public var operationId: String
    public var pid: Int32?
    public var pgid: Int32?
    public var executablePath: String?
    public var startTimeEpochUs: Int64?
    public var owner: String
    public var logPath: String
    public var generation: Int
    public var startedAtEpochSec: TimeInterval

    public init(
        serviceId: String,
        state: RuntimeLaunchState,
        operationId: String,
        pid: Int32? = nil,
        pgid: Int32? = nil,
        executablePath: String? = nil,
        startTimeEpochUs: Int64? = nil,
        owner: String,
        logPath: String,
        generation: Int,
        startedAtEpochSec: TimeInterval
    ) {
        self.serviceId = serviceId
        self.state = state
        self.operationId = operationId
        self.pid = pid
        self.pgid = pgid
        self.executablePath = executablePath
        self.startTimeEpochUs = startTimeEpochUs
        self.owner = owner
        self.logPath = logPath
        self.generation = generation
        self.startedAtEpochSec = startedAtEpochSec
    }
}
