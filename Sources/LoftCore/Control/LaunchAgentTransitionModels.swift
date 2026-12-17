import Foundation

public enum TransitionDirection: String, Sendable, Codable, Equatable {
    case promote
    case demote
}

public enum TransitionPhase: String, Sendable, Codable, Equatable {
    case prepared
    case stoppingOld
    case plistWritten
    case bootstrapped
    case bootedOut
    case registryUpdated
}

public struct TransitionSnapshot: Sendable, Codable, Equatable {
    public let operationId: String
    public let direction: TransitionDirection
    public let serviceId: String
    public let targetLabel: String
    public let targetPlistPath: String
    public let originConfigDir: String
    public let previousService: ServiceDefinition
    public let targetService: ServiceDefinition?
    public let phase: TransitionPhase
    public let wasLoaded: Bool
    public let wasRunning: Bool
    public let previousPlistBase64: String?
    public let plistWritten: Bool
    public let bootstrapAttempted: Bool
    public let survivingPIDs: [Int32]
    public let forceTokenId: String?

    public init(
        operationId: String,
        direction: TransitionDirection,
        serviceId: String,
        targetLabel: String,
        targetPlistPath: String,
        originConfigDir: String,
        previousService: ServiceDefinition,
        targetService: ServiceDefinition? = nil,
        phase: TransitionPhase = .prepared,
        wasLoaded: Bool,
        wasRunning: Bool,
        previousPlistBase64: String? = nil,
        plistWritten: Bool = false,
        bootstrapAttempted: Bool = false,
        survivingPIDs: [Int32] = [],
        forceTokenId: String? = nil
    ) {
        self.operationId = operationId
        self.direction = direction
        self.serviceId = serviceId
        self.targetLabel = targetLabel
        self.targetPlistPath = targetPlistPath
        self.originConfigDir = originConfigDir
        self.previousService = previousService
        self.targetService = targetService
        self.phase = phase
        self.wasLoaded = wasLoaded
        self.wasRunning = wasRunning
        self.previousPlistBase64 = previousPlistBase64
        self.plistWritten = plistWritten
        self.bootstrapAttempted = bootstrapAttempted
        self.survivingPIDs = survivingPIDs
        self.forceTokenId = forceTokenId
    }

    func advancing(
        phase: TransitionPhase,
        targetService: ServiceDefinition? = nil,
        plistWritten: Bool? = nil,
        bootstrapAttempted: Bool? = nil,
        survivingPIDs: [Int32]? = nil,
        forceTokenId: String? = nil
    ) -> TransitionSnapshot {
        TransitionSnapshot(
            operationId: operationId,
            direction: direction,
            serviceId: serviceId,
            targetLabel: targetLabel,
            targetPlistPath: targetPlistPath,
            originConfigDir: originConfigDir,
            previousService: previousService,
            targetService: targetService ?? self.targetService,
            phase: phase,
            wasLoaded: wasLoaded,
            wasRunning: wasRunning,
            previousPlistBase64: previousPlistBase64,
            plistWritten: plistWritten ?? self.plistWritten,
            bootstrapAttempted: bootstrapAttempted ?? self.bootstrapAttempted,
            survivingPIDs: survivingPIDs ?? self.survivingPIDs,
            forceTokenId: forceTokenId ?? self.forceTokenId
        )
    }
}

public struct LaunchdOwnerMarker: Sendable, Codable, Equatable {
    public let operationId: String
    public let serviceId: String
    public let targetLabel: String
    public let originConfigDir: String
    public let targetPlistPath: String
    public let plistSHA256: String?

    public init(
        operationId: String,
        serviceId: String,
        targetLabel: String,
        originConfigDir: String,
        targetPlistPath: String,
        plistSHA256: String? = nil
    ) {
        self.operationId = operationId
        self.serviceId = serviceId
        self.targetLabel = targetLabel
        self.originConfigDir = originConfigDir
        self.targetPlistPath = targetPlistPath
        self.plistSHA256 = plistSHA256
    }
}

public struct PromoteOptions: Sendable, Equatable {
    public let explicitLabel: String?
    public let takeover: Bool
    public let noStart: Bool
    public let dryRun: Bool

    public init(
        explicitLabel: String? = nil,
        takeover: Bool = false,
        noStart: Bool = false,
        dryRun: Bool = false
    ) {
        self.explicitLabel = explicitLabel
        self.takeover = takeover
        self.noStart = noStart
        self.dryRun = dryRun
    }
}
