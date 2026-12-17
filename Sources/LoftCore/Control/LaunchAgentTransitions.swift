import CryptoKit
import Darwin
import Foundation

public enum TransitionDirection: String, Sendable, Codable, Equatable {
    case promote
    case demote
}

public struct TransitionSnapshot: Sendable, Codable, Equatable {
    public let operationId: String
    public let direction: TransitionDirection
    public let serviceId: String
    public let targetLabel: String
    public let targetPlistPath: String
    public let originConfigDir: String
    public let previousService: ServiceDefinition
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
        self.wasLoaded = wasLoaded
        self.wasRunning = wasRunning
        self.previousPlistBase64 = previousPlistBase64
        self.plistWritten = plistWritten
        self.bootstrapAttempted = bootstrapAttempted
        self.survivingPIDs = survivingPIDs
        self.forceTokenId = forceTokenId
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

public enum PromoteOutcome: Sendable, Equatable {
    case dryRun(label: String, plistPath: String, plistXML: String)
    case promoted(service: ServiceDefinition, label: String, plistPath: String, started: Bool)
}

public struct DemoteOutcome: Sendable, Equatable {
    public let service: ServiceDefinition
    public let archivedPlistPath: String?
    public let deletedPlist: Bool
}

public enum TransitionReconcileResult: Sendable, Equatable {
    case clean
    case recovered(serviceId: String, message: String)
    case partialRecovery(serviceId: String, message: String)
}

struct PromoteCommitSpec {
    let service: ServiceDefinition
    let label: String
    let plistURL: URL
    let plistData: Data
    let keepAlive: Bool
    let runAtLoad: Bool
    let noStart: Bool
}

extension LaunchAgentManager {
    func validatePromoteCollisions(label: String, plistURL: URL, snapshot: LaunchdSnapshot) throws {
        if snapshot.jobsByLabel[label] != nil || FileManager.default.fileExists(atPath: plistURL.path) {
            throw LoftError(
                code: .labelConflict,
                message: "LaunchAgent label or plist already exists: '\(label)' (\(plistURL.path))."
            )
        }
    }

    func validateStateForPromote(stateReport: ServiceStateReport, takeover: Bool, serviceId: String) throws {
        switch stateReport.state {
        case .stopped, .runningManaged:
            return
        case .runningExternal:
            if !takeover {
                throw LoftError(
                    code: .invalidArgs,
                    message: "Service '\(serviceId)' is running externally; pass --takeover to promote it."
                )
            }
        case .portConflict:
            throw LoftError(code: .portConflict, message: stateReport.detail ?? "Expected port conflict.")
        case .ambiguous:
            throw LoftError(code: .ambiguousTarget, message: stateReport.detail ?? "Ambiguous service state.")
        }
    }

    func writeTransitionAndOwnerMarker(transition: TransitionSnapshot, plistData: Data) throws {
        let digest = SHA256.hash(data: plistData).map { String(format: "%02x", $0) }.joined()
        let marker = LaunchdOwnerMarker(
            operationId: transition.operationId,
            serviceId: transition.serviceId,
            targetLabel: transition.targetLabel,
            originConfigDir: transition.originConfigDir,
            targetPlistPath: transition.targetPlistPath,
            plistSHA256: digest
        )
        try AtomicFileWriter.write(
            try JSONEncoder().encode(transition),
            to: paths.transitionURL(for: transition.serviceId),
            permissions: 0o600
        )
        try AtomicFileWriter.write(
            try JSONEncoder().encode(marker),
            to: paths.launchdOwnerMarkerURL(forLabel: transition.targetLabel),
            permissions: 0o600
        )
    }

    func stopExistingForPromote(
        service: ServiceDefinition,
        stateReport: ServiceStateReport,
        transition: TransitionSnapshot,
        config: TerminationConfig
    ) async throws {
        let dummy = ServiceGroup(projectKey: service.id, section: .services, title: service.name, isOwnProject: true)
        let outcome = try await terminator.stop(
            group: dummy,
            trees: stateReport.matchedTrees,
            scope: .tree,
            targetLabel: "id:\(service.id)",
            config: config
        )
        switch outcome {
        case .stopped, .dryRun:
            try? FileManager.default.removeItem(at: paths.pidStateURL(for: service.id))
        case let .portReassigned(port, ownerPIDs):
            throw LoftError(
                code: .portReassigned,
                message: "Port \(port) reassigned to pid(s) \(ownerPIDs) during promote stop."
            )
        case let .gracefulTimeout(token, survivingPIDs):
            let updated = TransitionSnapshot(
                operationId: transition.operationId,
                direction: .promote,
                serviceId: transition.serviceId,
                targetLabel: transition.targetLabel,
                targetPlistPath: transition.targetPlistPath,
                originConfigDir: transition.originConfigDir,
                previousService: transition.previousService,
                wasLoaded: false,
                wasRunning: true,
                survivingPIDs: survivingPIDs,
                forceTokenId: token.tokenId
            )
            try AtomicFileWriter.write(
                try JSONEncoder().encode(updated),
                to: paths.transitionURL(for: service.id),
                permissions: 0o600
            )
            throw LoftError(
                code: .gracefulTimeout,
                message: "Graceful stop timed out (forceToken=\(token.tokenId), surviving=\(survivingPIDs))."
            )
        }
    }

    func commitPromoteTransaction(spec: PromoteCommitSpec, serviceStore: ServiceStore) throws -> PromoteOutcome {
        var updated = spec.service
        updated.mode = .launchd
        updated.launchd = LaunchdConfig(
            label: spec.label,
            plistPath: spec.plistURL.path,
            ownedByLoft: true,
            keepAlive: spec.keepAlive,
            runAtLoad: spec.runAtLoad
        )
        try withServiceAndLaunchdLock(serviceId: spec.service.id, label: spec.label) {
            try writeExclusivePlist(spec.plistData, to: spec.plistURL)
            if !spec.noStart {
                try runLaunchctl(["bootstrap", "gui/\(uid)", spec.plistURL.path], failurePrefix: "launchctl bootstrap")
                let listOut = executor.run(arguments: ["list"], timeoutSec: 2.0)
                if case let .success(res) = listOut, res.exitCode == 0 {
                    let parsed = LaunchdInspector.parseLaunchctlListAll(res.stdout)
                    if parsed.first(where: { $0.label == spec.label })?.pid == nil {
                        try runLaunchctl(
                            ["kickstart", "gui/\(uid)/\(spec.label)"],
                            failurePrefix: "launchctl kickstart"
                        )
                    }
                }
            }
            try serviceStore.upsert(updated)
        }
        try? FileManager.default.removeItem(at: paths.transitionURL(for: spec.service.id))
        try? FileManager.default.removeItem(at: paths.launchdOwnerMarkerURL(forLabel: spec.label))
        return .promoted(service: updated, label: spec.label, plistPath: spec.plistURL.path, started: !spec.noStart)
    }

    func archiveOrDeleteOwnedPlist(
        service: ServiceDefinition,
        plistPath: String?,
        deletePlist: Bool
    ) throws -> (archivedPath: String?, deleted: Bool) {
        guard service.launchd.ownedByLoft, let plistPath, !plistPath.isEmpty else {
            return (nil, false)
        }
        let srcURL = URL(fileURLWithPath: plistPath)
        guard FileManager.default.fileExists(atPath: srcURL.path) else {
            return (nil, false)
        }
        if deletePlist {
            try FileManager.default.removeItem(at: srcURL)
            return (nil, true)
        }
        try FileManager.default.createDirectory(at: paths.archiveDir, withIntermediateDirectories: true)
        let archiveURL = paths.archiveDir.appendingPathComponent(srcURL.lastPathComponent)
        if FileManager.default.fileExists(atPath: archiveURL.path) {
            try FileManager.default.removeItem(at: archiveURL)
        }
        try FileManager.default.moveItem(at: srcURL, to: archiveURL)
        return (archiveURL.path, false)
    }

    func writeExclusivePlist(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            let code: LoftErrorCode = errno == EEXIST ? .labelConflict : .runtimeError
            throw LoftError(
                code: code,
                message: "Cannot create plist '\(url.path)': \(String(cString: strerror(errno)))"
            )
        }
        defer { _ = close(fd) }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let wrote = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if wrote < 0 {
                    let msg = "Plist write error: \(String(cString: strerror(errno)))"
                    throw LoftError(code: .runtimeError, message: msg)
                }
                offset += wrote
            }
        }
        _ = fsync(fd)
    }

    func withServiceAndLaunchdLock<T>(serviceId: String, label: String, body: () throws -> T) throws -> T {
        try FileLock.withLock(at: paths.serviceLockURL(for: serviceId)) {
            try FileLock.withLock(at: paths.launchdLockURL(forLabel: label)) {
                try body()
            }
        }
    }

    func runLaunchctl(_ args: [String], failurePrefix: String) throws {
        switch executor.run(arguments: args, timeoutSec: 5.0) {
        case let .success(output):
            if output.exitCode != 0 {
                let msg = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw LoftError(code: .runtimeError, message: "\(failurePrefix) failed: \(msg)")
            }
        case let .failure(err):
            throw err
        }
    }
}
