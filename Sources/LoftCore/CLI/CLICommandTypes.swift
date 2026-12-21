import Foundation

public struct CLIGlobalFlags: Sendable, Equatable {
    public var json: Bool
    public var configDir: String?
    public var quiet: Bool
    public var help: Bool
    public var version: Bool
    public var skill: Bool

    public init(
        json: Bool = false,
        configDir: String? = nil,
        quiet: Bool = false,
        help: Bool = false,
        version: Bool = false,
        skill: Bool = false
    ) {
        self.json = json
        self.configDir = configDir
        self.quiet = quiet
        self.help = help
        self.version = version
        self.skill = skill
    }
}

public enum CLISortOption: String, Sendable, Codable, Equatable {
    case mem
    case cpu
    case port
    case age
}

public struct ListCommandOptions: Sendable, Equatable {
    public var mineOnly: Bool = false
    public var devOnly: Bool = false
    public var managedOnly: Bool = false
    public var backgroundOnly: Bool = false
    public var includeAll: Bool = false
    public var alertsOnly: Bool = false
    public var sort: CLISortOption = .mem
    public var flat: Bool = false
    public var noCaddy: Bool = false
    public var sampleSec: Int?

    public init() {}
}

public struct StopCommandOptions: Sendable, Equatable {
    public var target: String
    public var timeoutSec: Int?
    public var singlePid: Int32?
    public var dryRun: Bool = false

    public init(target: String, timeoutSec: Int? = nil, singlePid: Int32? = nil, dryRun: Bool = false) {
        self.target = target
        self.timeoutSec = timeoutSec
        self.singlePid = singlePid
        self.dryRun = dryRun
    }
}

public struct CleanTargetIdentity: Hashable, Sendable {
    public let projectKey: String
    public let rootPID: Int32
    public let rootStartTimeEpochUs: Int64

    public init(projectKey: String, rootPID: Int32, rootStartTimeEpochUs: Int64) {
        self.projectKey = projectKey
        self.rootPID = rootPID
        self.rootStartTimeEpochUs = rootStartTimeEpochUs
    }
}

public struct CleanCommandOptions: Sendable, Equatable {
    public var agentIdleSec: TimeInterval?
    public var byUptime: Bool = false
    public var dryRun: Bool = false
    public var yes: Bool = false
    public var allowedTargets: Set<CleanTargetIdentity>?

    public init() {}
}

public struct AddServiceOptions: Sendable, Equatable {
    public var id: String = ""
    public var cwd: String = ""
    public var name: String?
    public var mode: ServiceMode = .loft
    public var label: String?
    public var ports: [Int] = []
    public var url: String?
    public var env: [String: String] = [:]
    public var command: [String] = []

    public init() {}
}

public struct SaveServiceOptions: Sendable, Equatable {
    public var target: String
    public var id: String
    public var name: String?
    public var mode: ServiceMode = .loft
    public var takeover: Bool = false

    public init(target: String, id: String) {
        self.target = target
        self.id = id
    }
}

public struct RemoveServiceOptions: Sendable, Equatable {
    public var id: String
    public var unload: Bool = false
    public var deletePlist: Bool = false
    public var yes: Bool = false

    public init(id: String) {
        self.id = id
    }
}

public struct PromoteCommandOptions: Sendable, Equatable {
    public var id: String
    public var explicitLabel: String?
    public var takeover: Bool = false
    public var noStart: Bool = false
    public var dryRun: Bool = false

    public init(id: String) {
        self.id = id
    }
}

public enum CLICommand: Sendable, Equatable {
    case ls(ListCommandOptions)
    case inspect(target: String, sampleSec: Int?)
    case alerts(sampleSec: Int?)
    case stop(StopCommandOptions)
    case kill(forceToken: String, target: String?, yes: Bool)
    case clean(CleanCommandOptions)
    case start(id: String, takeover: Bool)
    case restart(id: String, takeover: Bool)
    case save(SaveServiceOptions)
    case add(AddServiceOptions)
    case rm(RemoveServiceOptions)
    case promote(PromoteCommandOptions)
    case demote(id: String, deletePlist: Bool)
    case logs(id: String, lines: Int, follow: Bool)
    case caddyStatus
    case caddyRoutes(portFilter: Int?)
    case configShow
    case configGet(key: String)
    case configSet(key: String, value: String)
    case configReset(yes: Bool)
    case configPath
    case doctor
    case discover(directories: [String])
    case schema(target: String)
    case skill
    case help
    case version
}

public struct ParsedCLIInvocation: Sendable, Equatable {
    public let flags: CLIGlobalFlags
    public let command: CLICommand
    public let commandLabel: String

    public init(flags: CLIGlobalFlags, command: CLICommand, commandLabel: String = "") {
        self.flags = flags
        self.command = command
        self.commandLabel = commandLabel
    }
}
