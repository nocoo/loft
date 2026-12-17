import Foundation

extension LaunchAgentManager {
    public func reconcilePendingTransition(
        serviceId: String,
        serviceStore: ServiceStore
    ) throws -> TransitionReconcileResult {
        let url = paths.transitionURL(for: serviceId)
        guard FileManager.default.fileExists(atPath: url.path) else { return .clean }
        let snapshot = try JSONDecoder().decode(TransitionSnapshot.self, from: Data(contentsOf: url))

        return try withServiceAndLaunchdLock(serviceId: serviceId, label: snapshot.targetLabel) {
            if let conflict = checkOwnershipConflict(snapshot: snapshot) {
                return conflict
            }
            guard case let .success(listOut) = executor.run(arguments: ["list"], timeoutSec: 2.0),
                  listOut.exitCode == 0 else {
                return .partialRecovery(
                    serviceId: serviceId,
                    message: "launchctl unavailable while reconciling pending transition for '\(serviceId)'."
                )
            }
            let isLoadedNow = LaunchdInspector.parseLaunchctlListAll(listOut.stdout)
                .contains { $0.label == snapshot.targetLabel }
            let registry = try serviceStore.load()
            let current = registry.services.first { $0.id == serviceId }

            switch snapshot.direction {
            case .promote:
                return try reconcilePromote(
                    snapshot: snapshot,
                    current: current,
                    isLoadedNow: isLoadedNow,
                    store: serviceStore
                )
            case .demote:
                return try reconcileDemote(
                    snapshot: snapshot,
                    current: current,
                    isLoadedNow: isLoadedNow,
                    store: serviceStore
                )
            }
        }
    }

    public func reconcileOrThrow(serviceId: String, serviceStore: ServiceStore) throws {
        if case let .partialRecovery(_, message) = try reconcilePendingTransition(
            serviceId: serviceId,
            serviceStore: serviceStore
        ) {
            throw LoftError(code: .indeterminate, message: message)
        }
    }

    private func checkOwnershipConflict(snapshot: TransitionSnapshot) -> TransitionReconcileResult? {
        let markerURL = paths.launchdOwnerMarkerURL(forLabel: snapshot.targetLabel)
        guard FileManager.default.fileExists(atPath: markerURL.path) else { return nil }
        guard let data = try? Data(contentsOf: markerURL),
              let marker = try? JSONDecoder().decode(LaunchdOwnerMarker.self, from: data) else {
            return .partialRecovery(
                serviceId: snapshot.serviceId,
                message: "Ownership marker for '\(snapshot.targetLabel)' is corrupt or unreadable."
            )
        }
        if marker.operationId != snapshot.operationId || marker.originConfigDir != paths.configDir.path {
            return .partialRecovery(
                serviceId: snapshot.serviceId,
                message: "Ownership marker conflict for '\(snapshot.targetLabel)'; manual inspection required."
            )
        }
        return nil
    }

    private func plistMatchesMarker(snapshot: TransitionSnapshot) -> Bool {
        let plistPath = snapshot.targetPlistPath
        guard !plistPath.isEmpty,
              let diskData = try? Data(contentsOf: URL(fileURLWithPath: plistPath)) else {
            return false
        }
        let markerURL = paths.launchdOwnerMarkerURL(forLabel: snapshot.targetLabel)
        guard let markerData = try? Data(contentsOf: markerURL),
              let marker = try? JSONDecoder().decode(LaunchdOwnerMarker.self, from: markerData),
              let expectedDigest = marker.plistSHA256 else {
            return false
        }
        return sha256Hex(diskData) == expectedDigest
    }

    private func reconcilePromote(
        snapshot: TransitionSnapshot,
        current: ServiceDefinition?,
        isLoadedNow: Bool,
        store: ServiceStore
    ) throws -> TransitionReconcileResult {
        if let current, current.mode == .launchd, current.launchd.label == snapshot.targetLabel {
            clearTransitionArtifacts(
                serviceId: snapshot.serviceId,
                label: snapshot.targetLabel,
                operationId: snapshot.operationId
            )
            return .recovered(serviceId: snapshot.serviceId, message: "Cleared completed promote transition.")
        }
        let plistExists = !snapshot.targetPlistPath.isEmpty
            && FileManager.default.fileExists(atPath: snapshot.targetPlistPath)
        let ownsPlist = plistExists && plistMatchesMarker(snapshot: snapshot)

        if isLoadedNow {
            if ownsPlist, let target = snapshot.targetService {
                try store.upsert(target)
                clearTransitionArtifacts(
                    serviceId: snapshot.serviceId,
                    label: snapshot.targetLabel,
                    operationId: snapshot.operationId
                )
                return .recovered(
                    serviceId: snapshot.serviceId,
                    message: "Committed interrupted promote after launchd bootstrap."
                )
            }
            return .partialRecovery(
                serviceId: snapshot.serviceId,
                message: "Promote interrupted while '\(snapshot.targetLabel)' is loaded in launchd."
            )
        }

        if plistExists {
            if ownsPlist {
                try FileManager.default.removeItem(atPath: snapshot.targetPlistPath)
            } else {
                return .partialRecovery(
                    serviceId: snapshot.serviceId,
                    message: "Unmanaged plist exists at '\(snapshot.targetPlistPath)'; refusing overwrite."
                )
            }
        }
        clearTransitionArtifacts(
            serviceId: snapshot.serviceId,
            label: snapshot.targetLabel,
            operationId: snapshot.operationId
        )
        return .recovered(serviceId: snapshot.serviceId, message: "Rolled back uncommitted promote transition.")
    }

    private func reconcileDemote(
        snapshot: TransitionSnapshot,
        current: ServiceDefinition?,
        isLoadedNow: Bool,
        store: ServiceStore
    ) throws -> TransitionReconcileResult {
        if let current, current.mode == .loft {
            return try reconcileAlreadyLoftDemote(snapshot: snapshot, isLoadedNow: isLoadedNow)
        }
        if snapshot.phase == .bootedOut && !isLoadedNow, let target = snapshot.targetService {
            let plistExists = !snapshot.targetPlistPath.isEmpty
                && FileManager.default.fileExists(atPath: snapshot.targetPlistPath)
            if plistExists && !plistMatchesMarker(snapshot: snapshot) {
                return .partialRecovery(
                    serviceId: snapshot.serviceId,
                    message: "Plist changed on disk during interrupted demote for '\(snapshot.targetLabel)'."
                )
            }
            try store.upsert(target)
            _ = try archiveOrDeleteOwnedPlist(
                service: snapshot.previousService,
                plistPath: snapshot.targetPlistPath,
                deletePlist: false
            )
            clearTransitionArtifacts(
                serviceId: snapshot.serviceId,
                label: snapshot.targetLabel,
                operationId: snapshot.operationId
            )
            return .recovered(
                serviceId: snapshot.serviceId,
                message: "Completed interrupted demote after launchd bootout."
            )
        }
        if snapshot.phase == .prepared && isLoadedNow {
            clearTransitionArtifacts(
                serviceId: snapshot.serviceId,
                label: snapshot.targetLabel,
                operationId: snapshot.operationId
            )
            return .recovered(serviceId: snapshot.serviceId, message: "Cleared unstarted demote transition.")
        }
        return .partialRecovery(
            serviceId: snapshot.serviceId,
            message: "Unable to automatically reconcile demote for '\(snapshot.serviceId)'."
        )
    }

    private func reconcileAlreadyLoftDemote(
        snapshot: TransitionSnapshot,
        isLoadedNow: Bool
    ) throws -> TransitionReconcileResult {
        let plistExists = !snapshot.targetPlistPath.isEmpty
            && FileManager.default.fileExists(atPath: snapshot.targetPlistPath)
        if plistExists {
            guard plistMatchesMarker(snapshot: snapshot) else {
                return .partialRecovery(
                    serviceId: snapshot.serviceId,
                    message: "Unmanaged plist modified during interrupted demote for '\(snapshot.targetLabel)'."
                )
            }
        } else if isLoadedNow {
            return .partialRecovery(
                serviceId: snapshot.serviceId,
                message: "Expected plist missing while '\(snapshot.targetLabel)' is loaded during demote recovery."
            )
        }
        if isLoadedNow {
            try runLaunchctl(["bootout", "gui/\(uid)/\(snapshot.targetLabel)"], failurePrefix: "bootout")
        }
        if snapshot.previousService.launchd.ownedByLoft, plistExists {
            _ = try archiveOrDeleteOwnedPlist(
                service: snapshot.previousService,
                plistPath: snapshot.targetPlistPath,
                deletePlist: false
            )
        }
        clearTransitionArtifacts(
            serviceId: snapshot.serviceId,
            label: snapshot.targetLabel,
            operationId: snapshot.operationId
        )
        return .recovered(
            serviceId: snapshot.serviceId,
            message: "Completed plist archival after interrupted demote."
        )
    }
}
