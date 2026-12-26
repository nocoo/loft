import CryptoKit
import Darwin
import Foundation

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
    let transition: TransitionSnapshot
    var refreshSnapshot: (@Sendable () -> LaunchdSnapshot)?
}

struct PlistDisposition {
    let archivedPath: String?
    let deleted: Bool
}

extension LaunchAgentManager {
    func validatePromoteCollisions(label: String, plistURL: URL, snapshot: LaunchdSnapshot) throws {
        try ensureLaunchdAvailable(snapshot)
        if snapshot.hasKnownLabel(label) || FileManager.default.fileExists(atPath: plistURL.path) {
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

    func persistTransitionSnapshot(_ snapshot: TransitionSnapshot) throws {
        try AtomicFileWriter.write(
            try JSONEncoder().encode(snapshot),
            to: paths.transitionURL(for: snapshot.serviceId),
            permissions: 0o600
        )
    }

    func writeTransitionAndOwnerMarker(transition: TransitionSnapshot, plistData: Data) throws {
        let digest = sha256Hex(plistData)
        let marker = LaunchdOwnerMarker(
            operationId: transition.operationId,
            serviceId: transition.serviceId,
            targetLabel: transition.targetLabel,
            originConfigDir: transition.originConfigDir,
            targetPlistPath: transition.targetPlistPath,
            plistSHA256: digest
        )
        try persistTransitionSnapshot(transition)
        try AtomicFileWriter.write(
            try JSONEncoder().encode(marker),
            to: paths.launchdOwnerMarkerURL(forLabel: transition.targetLabel),
            permissions: 0o600
        )
    }

    func ensureOwnsTransitionArtifacts(serviceId: String, label: String, operationId: String) throws {
        let txURL = paths.transitionURL(for: serviceId)
        let markerURL = paths.launchdOwnerMarkerURL(forLabel: label)
        guard let txData = try? Data(contentsOf: txURL),
              let tx = try? JSONDecoder().decode(TransitionSnapshot.self, from: txData),
              tx.operationId == operationId,
              tx.originConfigDir == paths.configDir.path,
              let markerData = try? Data(contentsOf: markerURL),
              let marker = try? JSONDecoder().decode(LaunchdOwnerMarker.self, from: markerData),
              marker.operationId == operationId,
              marker.originConfigDir == paths.configDir.path else {
            throw LoftError(
                code: .indeterminate,
                message: "Transition ownership for '\(label)' changed concurrently; aborting."
            )
        }
    }

    func stopExistingForPromote(
        service: ServiceDefinition,
        stateReport: ServiceStateReport,
        transition: TransitionSnapshot,
        config: TerminationConfig
    ) async throws {
        let stoppingTx = transition.advancing(phase: .stoppingOld)
        try withServiceAndLaunchdLock(serviceId: service.id, label: transition.targetLabel) {
            try ensureOwnsTransitionArtifacts(
                serviceId: service.id,
                label: transition.targetLabel,
                operationId: transition.operationId
            )
            try persistTransitionSnapshot(stoppingTx)
        }
        let dummy = ServiceGroup(projectKey: service.id, section: .services, title: service.name, isOwnProject: true)
        let stopLease: StopLease? = service.mode == .loft
            ? (try? runner.markStopping(serviceId: service.id, matchingTrees: stateReport.matchedTrees))
            : nil
        let outcome = try await runStopForPromote(
            dummy: dummy,
            service: service,
            trees: stateReport.matchedTrees,
            config: config,
            lease: stopLease
        )
        try handlePromoteStopOutcome(outcome, stoppingTx: stoppingTx, service: service, lease: stopLease)
    }

    private func runStopForPromote(
        dummy: ServiceGroup,
        service: ServiceDefinition,
        trees: [ProcessTree],
        config: TerminationConfig,
        lease: StopLease?
    ) async throws -> CloseOutcome {
        do {
            return try await terminator.stop(
                group: dummy,
                trees: trees,
                scope: .tree,
                targetLabel: "id:\(service.id)",
                config: config
            )
        } catch {
            runner.finalizeStopping(lease: lease, stopped: false)
            throw error
        }
    }

    private func handlePromoteStopOutcome(
        _ outcome: CloseOutcome,
        stoppingTx: TransitionSnapshot,
        service: ServiceDefinition,
        lease: StopLease?
    ) throws {
        switch outcome {
        case .stopped:
            runner.finalizeStopping(lease: lease, stopped: true)
        case .dryRun:
            runner.finalizeStopping(lease: lease, stopped: false)
        case let .portReassigned(port, ownerPIDs):
            runner.finalizeStopping(lease: lease, stopped: false)
            throw LoftError(
                code: .portReassigned,
                message: "Port \(port) reassigned to pid(s) \(ownerPIDs) during promote stop."
            )
        case let .gracefulTimeout(token, survivingPIDs):
            runner.finalizeStopping(lease: lease, stopped: false)
            let updated = stoppingTx.advancing(
                phase: .stoppingOld,
                survivingPIDs: survivingPIDs,
                forceTokenId: token.tokenId
            )
            try withServiceAndLaunchdLock(serviceId: service.id, label: stoppingTx.targetLabel) {
                try ensureOwnsTransitionArtifacts(
                    serviceId: service.id,
                    label: stoppingTx.targetLabel,
                    operationId: stoppingTx.operationId
                )
                try persistTransitionSnapshot(updated)
            }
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
        let plistDigest = sha256Hex(spec.plistData)
        try withServiceAndLaunchdLock(serviceId: spec.service.id, label: spec.label) {
            try ensureOwnsTransitionArtifacts(
                serviceId: spec.service.id,
                label: spec.label,
                operationId: spec.transition.operationId
            )
            if let refresh = spec.refreshSnapshot {
                try validatePromoteCollisions(label: spec.label, plistURL: spec.plistURL, snapshot: refresh())
            }
            try writeExclusivePlist(spec.plistData, to: spec.plistURL)
            var currentTx = spec.transition.advancing(
                phase: .plistWritten,
                targetService: updated,
                plistWritten: true
            )
            try persistTransitionSnapshot(currentTx)
            var didBootstrapThisOp = false
            do {
                if !spec.noStart {
                    try bootstrapAndKickstartPromote(spec: spec, tx: &currentTx, didBootstrap: &didBootstrapThisOp)
                }
                try serviceStore.upsert(updated)
                clearPromoteArtifacts(spec)
            } catch {
                let rolledBack = attemptPromoteRollback(
                    spec: spec,
                    bootstrappedByThisOp: didBootstrapThisOp,
                    expectedSHA256: plistDigest
                )
                if rolledBack { clearPromoteArtifacts(spec) }
                throw error
            }
        }
        return .promoted(service: updated, label: spec.label, plistPath: spec.plistURL.path, started: !spec.noStart)
    }

    private func bootstrapAndKickstartPromote(
        spec: PromoteCommitSpec,
        tx: inout TransitionSnapshot,
        didBootstrap: inout Bool
    ) throws {
        try runLaunchctl(["bootstrap", "gui/\(uid)", spec.plistURL.path], failurePrefix: "launchctl bootstrap")
        didBootstrap = true
        tx = tx.advancing(phase: .bootstrapped, bootstrapAttempted: true)
        try persistTransitionSnapshot(tx)
        kickstartIfStoppedAfterBootstrap(label: spec.label)
    }

    private func clearPromoteArtifacts(_ spec: PromoteCommitSpec) {
        clearTransitionArtifacts(
            serviceId: spec.service.id,
            label: spec.label,
            operationId: spec.transition.operationId
        )
    }

    private func kickstartIfStoppedAfterBootstrap(label: String) {
        let listOut = executor.run(arguments: ["list"], timeoutSec: 2.0)
        if case let .success(res) = listOut, res.exitCode == 0 {
            let parsed = LaunchdInspector.parseLaunchctlListAll(res.stdout)
            if parsed.first(where: { $0.label == label })?.pid == nil {
                try? runLaunchctl(["kickstart", "gui/\(uid)/\(label)"], failurePrefix: "launchctl kickstart")
            }
        }
    }

    private func attemptPromoteRollback(
        spec: PromoteCommitSpec,
        bootstrappedByThisOp: Bool,
        expectedSHA256: String
    ) -> Bool {
        let plistMatchesUs = FileManager.default.fileExists(atPath: spec.plistURL.path)
            && ((try? Data(contentsOf: spec.plistURL)).map { sha256Hex($0) == expectedSHA256 } ?? false)
        var clean = true
        if bootstrappedByThisOp && plistMatchesUs {
            let bootoutRes = executor.run(arguments: ["bootout", "gui/\(uid)/\(spec.label)"], timeoutSec: 5.0)
            if case let .success(out) = bootoutRes, out.exitCode != 0 {
                let listRes = executor.run(arguments: ["list"], timeoutSec: 2.0)
                if case let .success(list) = listRes,
                   LaunchdInspector.parseLaunchctlListAll(list.stdout).contains(where: { $0.label == spec.label }) {
                    clean = false
                }
            } else if case .failure = bootoutRes {
                clean = false
            }
        }
        if plistMatchesUs {
            do {
                try FileManager.default.removeItem(at: spec.plistURL)
            } catch {
                clean = false
            }
        }
        return clean
    }

    func clearTransitionArtifacts(serviceId: String, label: String, operationId: String) {
        let txURL = paths.transitionURL(for: serviceId)
        if let txData = try? Data(contentsOf: txURL),
           let tx = try? JSONDecoder().decode(TransitionSnapshot.self, from: txData),
           tx.operationId == operationId,
           tx.originConfigDir == paths.configDir.path {
            try? FileManager.default.removeItem(at: txURL)
        }
        let markerURL = paths.launchdOwnerMarkerURL(forLabel: label)
        if let markerData = try? Data(contentsOf: markerURL),
           let marker = try? JSONDecoder().decode(LaunchdOwnerMarker.self, from: markerData),
           marker.operationId == operationId,
           marker.originConfigDir == paths.configDir.path {
            try? FileManager.default.removeItem(at: markerURL)
        }
    }

    func archiveOrDeleteOwnedPlist(
        service: ServiceDefinition,
        plistPath: String?,
        deletePlist: Bool
    ) throws -> PlistDisposition {
        guard service.launchd.ownedByLoft, let plistPath, !plistPath.isEmpty else {
            return PlistDisposition(archivedPath: nil, deleted: false)
        }
        let srcURL = URL(fileURLWithPath: plistPath)
        guard FileManager.default.fileExists(atPath: srcURL.path) else {
            return PlistDisposition(archivedPath: nil, deleted: false)
        }
        if deletePlist {
            try FileManager.default.removeItem(at: srcURL)
            return PlistDisposition(archivedPath: nil, deleted: true)
        }
        try FileManager.default.createDirectory(at: paths.archiveDir, withIntermediateDirectories: true)
        let archiveURL = paths.archiveDir.appendingPathComponent(srcURL.lastPathComponent)
        if FileManager.default.fileExists(atPath: archiveURL.path) {
            try FileManager.default.removeItem(at: archiveURL)
        }
        try FileManager.default.moveItem(at: srcURL, to: archiveURL)
        return PlistDisposition(archivedPath: archiveURL.path, deleted: false)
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

    func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
