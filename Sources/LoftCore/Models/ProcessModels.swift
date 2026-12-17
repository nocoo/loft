import Foundation

public struct ProcessIdentity: Sendable, Codable, Equatable, Hashable {
    public let pid: Int32
    public let startTimeEpochUs: Int64

    public init(pid: Int32, startTimeEpochUs: Int64) {
        self.pid = pid
        self.startTimeEpochUs = startTimeEpochUs
    }
}

public struct ListeningSocket: Sendable, Codable, Equatable, Hashable {
    public let port: Int
    public let addresses: [String]
    public let isLoopbackOnly: Bool
    public let isIPv4: Bool
    public let isIPv6: Bool

    public init(
        port: Int,
        addresses: [String],
        isLoopbackOnly: Bool? = nil,
        isIPv4: Bool = true,
        isIPv6: Bool = false
    ) {
        let sorted = Array(Set(addresses)).sorted()
        self.port = port
        self.addresses = sorted
        self.isLoopbackOnly = isLoopbackOnly ?? sorted.allSatisfy {
            $0 == "127.0.0.1" || $0 == "::1" || $0 == "localhost"
        }
        self.isIPv4 = isIPv4
        self.isIPv6 = isIPv6
    }
}

public struct RawProcessInfo: Sendable, Codable, Equatable {
    public let pid: Int32
    public let ppid: Int32
    public let pgid: Int32
    public let uid: UInt32
    public let comm: String
    public let startTimeEpochUs: Int64
    public var executablePath: String?
    public var arguments: [String]
    public var cwd: String?
    public var footprintBytes: UInt64?
    public var cpuTimeNs: UInt64?
    public var cpuPercent: Double?
    public var listeningSockets: [ListeningSocket]
    public var isUnverified: Bool

    public var identity: ProcessIdentity {
        ProcessIdentity(pid: pid, startTimeEpochUs: startTimeEpochUs)
    }

    public var commandLine: String {
        if !arguments.isEmpty {
            return arguments.joined(separator: " ")
        }
        return executablePath ?? comm
    }

    public init(
        pid: Int32,
        ppid: Int32,
        pgid: Int32,
        uid: UInt32,
        comm: String,
        startTimeEpochUs: Int64,
        executablePath: String? = nil,
        arguments: [String] = [],
        cwd: String? = nil,
        footprintBytes: UInt64? = nil,
        cpuTimeNs: UInt64? = nil,
        cpuPercent: Double? = nil,
        listeningSockets: [ListeningSocket] = [],
        isUnverified: Bool = false
    ) {
        self.pid = pid
        self.ppid = ppid
        self.pgid = pgid
        self.uid = uid
        self.comm = comm
        self.startTimeEpochUs = startTimeEpochUs
        self.executablePath = executablePath
        self.arguments = arguments
        self.cwd = cwd
        self.footprintBytes = footprintBytes
        self.cpuTimeNs = cpuTimeNs
        self.cpuPercent = cpuPercent
        self.listeningSockets = listeningSockets
        self.isUnverified = isUnverified
    }
}

public struct ScanCoverage: Sendable, Codable, Equatable {
    public let isComplete: Bool
    public let globalProcessListTruncated: Bool
    public let inaccessiblePIDCount: Int
    public let uninspectedSocketPIDCount: Int
    public let truncatedFDCount: Int
    public let uninspectedSocketPIDs: Set<Int32>

    public init(
        globalProcessListTruncated: Bool = false,
        inaccessiblePIDCount: Int = 0,
        uninspectedSocketPIDCount: Int = 0,
        truncatedFDCount: Int = 0,
        uninspectedSocketPIDs: Set<Int32> = []
    ) {
        self.globalProcessListTruncated = globalProcessListTruncated
        self.inaccessiblePIDCount = inaccessiblePIDCount
        self.uninspectedSocketPIDCount = uninspectedSocketPIDCount
        self.truncatedFDCount = truncatedFDCount
        self.uninspectedSocketPIDs = uninspectedSocketPIDs
        self.isComplete = !globalProcessListTruncated
            && inaccessiblePIDCount == 0
            && uninspectedSocketPIDCount == 0
            && truncatedFDCount == 0
    }

    private enum CodingKeys: String, CodingKey {
        case isComplete
        case globalProcessListTruncated
        case inaccessiblePIDCount
        case uninspectedSocketPIDCount
        case truncatedFDCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let truncated = try container.decodeIfPresent(Bool.self, forKey: .globalProcessListTruncated) ?? false
        let inaccessible = try container.decodeIfPresent(Int.self, forKey: .inaccessiblePIDCount) ?? 0
        let uninspected = try container.decodeIfPresent(Int.self, forKey: .uninspectedSocketPIDCount) ?? 0
        let truncatedFDs = try container.decodeIfPresent(Int.self, forKey: .truncatedFDCount) ?? 0
        self.init(
            globalProcessListTruncated: truncated,
            inaccessiblePIDCount: inaccessible,
            uninspectedSocketPIDCount: uninspected,
            truncatedFDCount: truncatedFDs
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isComplete, forKey: .isComplete)
        try container.encode(globalProcessListTruncated, forKey: .globalProcessListTruncated)
        try container.encode(inaccessiblePIDCount, forKey: .inaccessiblePIDCount)
        try container.encode(uninspectedSocketPIDCount, forKey: .uninspectedSocketPIDCount)
        try container.encode(truncatedFDCount, forKey: .truncatedFDCount)
    }
}

public enum NodeBoundaryRole: String, Sendable, Codable, Equatable {
    case selfSupervisor
    case managedServiceRoot
    case nonGuiLaunchdJobRoot
    case launcherHost
    case nonLauncherAppBundle
    case normal
}

public struct ProcessNode: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(pid):\(startTimeEpochUs)" }
    public let pid: Int32
    public let ppid: Int32
    public let pgid: Int32
    public let uid: UInt32
    public let startTimeEpochUs: Int64
    public let name: String
    public let executablePath: String?
    public let arguments: [String]
    public let commandLine: String
    public let cwd: String?
    public let footprintBytes: UInt64
    public let cpuPercent: Double?
    public let listeningSockets: [ListeningSocket]
    public let role: NodeBoundaryRole
    public let isLeaf: Bool
    public let children: [ProcessNode]

    public init(
        pid: Int32,
        ppid: Int32,
        pgid: Int32,
        uid: UInt32,
        startTimeEpochUs: Int64,
        name: String,
        executablePath: String?,
        arguments: [String] = [],
        commandLine: String,
        cwd: String?,
        footprintBytes: UInt64,
        cpuPercent: Double?,
        listeningSockets: [ListeningSocket],
        role: NodeBoundaryRole,
        isLeaf: Bool,
        children: [ProcessNode] = []
    ) {
        self.pid = pid
        self.ppid = ppid
        self.pgid = pgid
        self.uid = uid
        self.startTimeEpochUs = startTimeEpochUs
        self.name = name
        self.executablePath = executablePath
        self.arguments = arguments
        self.commandLine = commandLine
        self.cwd = cwd
        self.footprintBytes = footprintBytes
        self.cpuPercent = cpuPercent
        self.listeningSockets = listeningSockets
        self.role = role
        self.isLeaf = isLeaf
        self.children = children
    }
}

public enum OriginKind: String, Sendable, Codable, Equatable {
    case codingAgent
    case terminal
    case launchd
    case app
    case orphan
    case unknown
}

public struct OriginInfo: Sendable, Codable, Equatable {
    public let kind: OriginKind
    public let label: String
    public let ancestorChain: [String]

    public init(kind: OriginKind, label: String, ancestorChain: [String] = []) {
        self.kind = kind
        self.label = label
        self.ancestorChain = ancestorChain
    }
}

public struct ProcessTree: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(root.pid):\(root.startTimeEpochUs)" }
    public let root: ProcessNode
    public let allNodes: [ProcessNode]
    public let totalFootprintBytes: UInt64
    public let totalCPUPercent: Double?
    public let listeningSockets: [ListeningSocket]
    public let origin: OriginInfo
    public let launchdLabel: String?
    public let launchdStateUnknown: Bool
    public let unverifiedChain: Bool

    public init(
        root: ProcessNode,
        allNodes: [ProcessNode],
        totalFootprintBytes: UInt64,
        totalCPUPercent: Double?,
        listeningSockets: [ListeningSocket],
        origin: OriginInfo,
        launchdLabel: String? = nil,
        launchdStateUnknown: Bool = false,
        unverifiedChain: Bool = false
    ) {
        self.root = root
        self.allNodes = allNodes
        self.totalFootprintBytes = totalFootprintBytes
        self.totalCPUPercent = totalCPUPercent
        self.listeningSockets = listeningSockets
        self.origin = origin
        self.launchdLabel = launchdLabel
        self.launchdStateUnknown = launchdStateUnknown
        self.unverifiedChain = unverifiedChain
    }
}
