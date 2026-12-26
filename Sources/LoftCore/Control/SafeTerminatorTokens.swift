import Darwin
import Foundation

public struct LiveProcessIdentity: Sendable, Equatable {
    public let pid: Int32
    public let startTimeEpochUs: Int64
    public let uid: UInt32
    public let executablePath: String?
    public let executableVnode: ExecutableVnodeIdentity?
    public let listeningPorts: Set<Int>

    public init(
        pid: Int32,
        startTimeEpochUs: Int64,
        uid: UInt32,
        executablePath: String?,
        executableVnode: ExecutableVnodeIdentity? = nil,
        listeningPorts: Set<Int> = []
    ) {
        self.pid = pid
        self.startTimeEpochUs = startTimeEpochUs
        self.uid = uid
        self.executablePath = executablePath
        self.executableVnode = executableVnode
        self.listeningPorts = listeningPorts
    }
}

public protocol ProcessSignaling: Sendable {
    func sendSignal(_ signal: Int32, to pid: Int32) -> Int32
}

public protocol ProcessIdentityChecking: Sendable {
    func liveIdentity(pid: Int32) -> LiveProcessIdentity?
    func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>]
}

public struct SystemProcessSignalAdapter: ProcessSignaling, ProcessIdentityChecking {
    private let scanner: DarwinProcessScanner

    public init(scanner: DarwinProcessScanner = DarwinProcessScanner()) {
        self.scanner = scanner
    }

    public func sendSignal(_ signal: Int32, to pid: Int32) -> Int32 {
        Darwin.kill(pid, signal) == 0 ? 0 : errno
    }

    public func liveIdentity(pid: Int32) -> LiveProcessIdentity? {
        scanner.inspectLiveIdentity(pid: pid)
    }

    public func activePortOwners(ports: Set<Int>) -> [Int: Set<Int32>] {
        guard !ports.isEmpty else { return [:] }
        let result = scanner.scan(includeDetailsForNonListeners: [], boundaryHints: ProcessBoundaryHints())
        var map: [Int: Set<Int32>] = [:]
        for proc in result.processes {
            for sock in proc.listeningSockets where ports.contains(sock.port) {
                map[sock.port, default: []].insert(proc.pid)
            }
        }
        return map
    }
}

public enum CloseScope: Sendable, Codable, Equatable {
    case tree
    case singlePid(Int32)
}

public struct LockedTargetNode: Sendable, Codable, Equatable {
    public let pid: Int32
    public let startTimeEpochUs: Int64
    public let uid: UInt32
    public let executablePath: String?
    public let executableVnode: ExecutableVnodeIdentity?
    public let listeningPorts: [Int]
    public let name: String

    public init(
        pid: Int32,
        startTimeEpochUs: Int64,
        uid: UInt32,
        executablePath: String?,
        executableVnode: ExecutableVnodeIdentity? = nil,
        listeningPorts: [Int],
        name: String
    ) {
        self.pid = pid
        self.startTimeEpochUs = startTimeEpochUs
        self.uid = uid
        self.executablePath = executablePath
        self.executableVnode = executableVnode
        self.listeningPorts = listeningPorts
        self.name = name
    }
}

public struct ClosePlan: Sendable, Codable, Equatable {
    public let targetLabel: String
    public let scope: CloseScope
    public let orderedNodes: [LockedTargetNode]

    public var lockedPorts: Set<Int> {
        Set(orderedNodes.flatMap(\.listeningPorts))
    }

    public init(targetLabel: String, scope: CloseScope, orderedNodes: [LockedTargetNode]) {
        self.targetLabel = targetLabel
        self.scope = scope
        self.orderedNodes = orderedNodes
    }
}

public struct ForceCloseToken: Sendable, Codable, Equatable {
    public let tokenId: String
    public let savedTargetLabel: String
    public let scope: CloseScope
    public let survivingInstances: [LockedTargetNode]
    public let expiresAtEpochSec: TimeInterval
    public var consumed: Bool

    public init(
        tokenId: String = UUID().uuidString.lowercased(),
        savedTargetLabel: String,
        scope: CloseScope,
        survivingInstances: [LockedTargetNode],
        expiresAtEpochSec: TimeInterval,
        consumed: Bool = false
    ) {
        self.tokenId = tokenId
        self.savedTargetLabel = savedTargetLabel
        self.scope = scope
        self.survivingInstances = survivingInstances
        self.expiresAtEpochSec = expiresAtEpochSec
        self.consumed = consumed
    }
}

public enum CloseOutcome: Sendable, Equatable {
    case stopped(signaledPIDs: [Int32])
    case dryRun(plan: ClosePlan)
    case portReassigned(port: Int, ownerPIDs: [Int32])
    case gracefulTimeout(token: ForceCloseToken, survivingPIDs: [Int32])
}

public enum ForceRedeemOutcome: Sendable, Equatable {
    case killed(killedPIDs: [Int32], alreadyExitedPIDs: [Int32])
    case survivingAfterKill(survivingPIDs: [Int32])
}
