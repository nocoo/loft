import Foundation

public enum AlertType: String, Sendable, Codable, Equatable {
    case highMemory
    case sustainedHighCPU
    case agentIdle
    case portConflict
    case caddyUnreachable
    case serviceExited
}

public enum AlertSeverity: String, Sendable, Codable, Equatable {
    case info
    case warning
    case critical
}

public enum AlertEvaluationStatus: String, Sendable, Codable, Equatable {
    case active
    case insufficientHistory
    case snapshotOnly
    case instantUnreachable
}

public struct AlertItem: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(type.rawValue)::\(targetKey)" }
    public let type: AlertType
    public let severity: AlertSeverity
    public let status: AlertEvaluationStatus
    public let targetKey: String
    public let title: String
    public let message: String
    public let groupID: String?
    public let treeID: String?
    public let footprintBytes: UInt64?
    public let cpuPercent: Double?
    public let idleMinutes: Int?

    public init(
        type: AlertType,
        severity: AlertSeverity,
        status: AlertEvaluationStatus,
        targetKey: String,
        title: String,
        message: String,
        groupID: String? = nil,
        treeID: String? = nil,
        footprintBytes: UInt64? = nil,
        cpuPercent: Double? = nil,
        idleMinutes: Int? = nil
    ) {
        self.type = type
        self.severity = severity
        self.status = status
        self.targetKey = targetKey
        self.title = title
        self.message = message
        self.groupID = groupID
        self.treeID = treeID
        self.footprintBytes = footprintBytes
        self.cpuPercent = cpuPercent
        self.idleMinutes = idleMinutes
    }
}
