import Foundation
import Observation

@Observable
@MainActor
public final class LoftViewModel {
    public private(set) var snapshot: ScanSnapshot?
    public var config: LoftConfig
    public internal(set) var services: [ServiceDefinition]
    public var searchText: String = ""
    public var sortOrder: SortOption
    public var selectedPopoverFilter: PopoverFilter = .all
    public var expandedGroupKeys: Set<String> = []
    public private(set) var stoppingTargets: Set<String> = []
    public private(set) var pendingForceTokens: [String: ForceCloseToken] = [:]
    public private(set) var memoryHistoryBytes: [UInt64] = []
    public private(set) var cpuHistoryPercent: [Double] = []
    public internal(set) var cleanPreviewState: CleanPreviewState?
    public var cleanPreviewResult: CleanResultData? { cleanPreviewState?.result }
    public var isCleaningIdle: Bool = false
    public var cleanStatusNotice: String?
    public var actionError: String?
    public var scanError: String?
    public private(set) var lastSuccessfulScanAt: Date?
    public var lastError: String? { actionError ?? scanError }
    public var isPopoverVisible: Bool = false
    public var isMainWindowVisible: Bool = false
    public private(set) var isRefreshing: Bool = false
    public private(set) var latestGeneration: Int = 0
    public private(set) var alertCooldowns: [String: Date] = [:]
    public var onAlertTriggered: (@MainActor (AlertItem) -> Void)?

    let context: CLIRuntimeContext

    public init(context: CLIRuntimeContext) {
        self.context = context
        let loadedCfg = (try? context.configStore.load()) ?? .default
        self.config = loadedCfg
        self.sortOrder = loadedCfg.ui.defaultSort
        self.services = (try? context.serviceStore.load().services) ?? []
    }

    public var activePollingIntervalSec: Int {
        (isPopoverVisible || isMainWindowVisible)
            ? config.scan.foregroundIntervalSec
            : config.scan.backgroundIntervalSec
    }

    public var activeDevAndServiceCount: Int {
        guard let snapshot else { return 0 }
        return snapshot.groups.filter { $0.section == .services || $0.section == .dev }.count
    }

    public var activeTotalFootprintBytes: UInt64 {
        guard let snapshot else { return 0 }
        return snapshot.groups
            .filter { $0.section == .services || $0.section == .dev }
            .reduce(0) { $0 + $1.totalFootprintBytes }
    }

    public var menuBarTitle: String {
        let count = activeDevAndServiceCount
        switch config.ui.menuBarFormat {
        case .iconOnly:
            return ""
        case .count:
            return count > 0 ? " \(count)" : ""
        case .countAndMemory:
            guard count > 0 else { return "" }
            return " \(count) · \(CLIJSON.formatBytes(activeTotalFootprintBytes))"
        }
    }

    public var hasCriticalAlert: Bool {
        snapshot?.alerts.contains { $0.severity == .critical && $0.status == .active } ?? false
    }

    public var hasWarningAlert: Bool {
        snapshot?.alerts.contains { $0.severity == .warning && $0.status == .active } ?? false
    }

    public var allAlerts: [AlertItem] {
        snapshot?.alerts ?? []
    }

    public func filteredGroups(in section: ServiceSection) -> [ServiceGroup] {
        guard let snapshot else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matches = snapshot.groups.filter { group in
            guard group.section == section else { return false }
            guard !query.isEmpty else { return true }
            return groupMatchesQuery(group, query: query)
        }
        return sortGroups(matches)
    }

    func groupMatchesQuery(_ group: ServiceGroup, query: String) -> Bool {
        if group.title.lowercased().contains(query) || group.projectKey.lowercased().contains(query) {
            return true
        }
        if group.listeningSockets.contains(where: { String($0.port).contains(query) }) {
            return true
        }
        if group.caddyRoutes.contains(where: { $0.host.lowercased().contains(query) }) {
            return true
        }
        return group.trees.flatMap(\.allNodes).contains { node in
            String(node.pid) == query
                || node.name.lowercased().contains(query)
                || node.commandLine.lowercased().contains(query)
        }
    }

    public func sortGroups(_ groups: [ServiceGroup]) -> [ServiceGroup] {
        switch sortOrder {
        case .memoryDesc:
            return groups.sorted {
                if $0.totalFootprintBytes != $1.totalFootprintBytes {
                    return $0.totalFootprintBytes > $1.totalFootprintBytes
                }
                return $0.projectKey < $1.projectKey
            }
        case .cpuDesc:
            return groups.sorted {
                let lhs = $0.totalCPUPercent ?? -1
                let rhs = $1.totalCPUPercent ?? -1
                if lhs != rhs { return lhs > rhs }
                return $0.projectKey < $1.projectKey
            }
        case .portAsc:
            return groups.sorted {
                let lhs = $0.listeningSockets.first?.port ?? Int.max
                let rhs = $1.listeningSockets.first?.port ?? Int.max
                if lhs != rhs { return lhs < rhs }
                return $0.projectKey < $1.projectKey
            }
        case .nameAsc:
            return groups.sorted {
                let cmp = $0.title.localizedCaseInsensitiveCompare($1.title)
                return cmp == .orderedSame ? $0.projectKey < $1.projectKey : cmp == .orderedAscending
            }
        case .uptimeDesc:
            return groups.sorted {
                let lhs = $0.trees.first?.root.startTimeEpochUs ?? Int64.max
                let rhs = $1.trees.first?.root.startTimeEpochUs ?? Int64.max
                if lhs != rhs { return lhs < rhs }
                return $0.projectKey < $1.projectKey
            }
        }
    }

    @discardableResult
    public func applySnapshot(_ newSnapshot: ScanSnapshot) -> Bool {
        guard newSnapshot.generation > latestGeneration else { return false }
        latestGeneration = newSnapshot.generation
        snapshot = newSnapshot
        lastSuccessfulScanAt = context.clock.nowDate()
        appendTelemetrySample()
        pruneStaleForceTokens(against: newSnapshot)
        pruneExpiredCleanPreview()
        let now = context.clock.nowDate()
        for alert in newSnapshot.alerts where alert.status == .active && shouldNotify(alert: alert, now: now) {
            onAlertTriggered?(alert)
        }
        return true
    }

    private func pruneExpiredCleanPreview() {
        if let preview = cleanPreviewState, context.clock.nowDate() > preview.expiresAt {
            cleanPreviewState = nil
        }
    }

    private func pruneStaleForceTokens(against snap: ScanSnapshot) {
        guard !pendingForceTokens.isEmpty else { return }
        let nowEpoch = context.clock.nowDate().timeIntervalSince1970
        let activeGroups = snap.groups.filter { $0.serviceState != .stopped && !$0.trees.isEmpty }
        var activeByKey: [String: Set<ProcessIdentity>] = [:]
        var allActiveInstances = Set<ProcessIdentity>()
        for group in activeGroups {
            let ids = Set(
                group.trees.flatMap(\.allNodes).map {
                    ProcessIdentity(pid: $0.pid, startTimeEpochUs: $0.startTimeEpochUs)
                }
            )
            activeByKey[group.projectKey, default: []].formUnion(ids)
            allActiveInstances.formUnion(ids)
        }
        pendingForceTokens = pendingForceTokens.filter { key, token in
            guard !token.consumed && token.expiresAtEpochSec > nowEpoch else { return false }
            let tokenIDs = token.survivingInstances.map {
                ProcessIdentity(pid: $0.pid, startTimeEpochUs: $0.startTimeEpochUs)
            }
            guard !tokenIDs.isEmpty else { return false }
            if let sameGroup = activeByKey[key] {
                return tokenIDs.contains { sameGroup.contains($0) }
            }
            return tokenIDs.contains { allActiveInstances.contains($0) }
        }
    }

    public func shouldNotify(alert: AlertItem, now: Date) -> Bool {
        guard config.alerts.desktopNotifications else { return false }
        guard alert.severity == .critical || alert.type == .sustainedHighCPU || alert.type == .portConflict else {
            return false
        }
        let key = "\(alert.targetKey)::\(alert.type.rawValue)"
        let cooldownSec = TimeInterval(config.alerts.notifyCooldownMinutes) * 60
        if let last = alertCooldowns[key], now.timeIntervalSince(last) < cooldownSec {
            return false
        }
        alertCooldowns[key] = now
        return true
    }

    public func toggleExpanded(groupKey: String) {
        if expandedGroupKeys.contains(groupKey) {
            expandedGroupKeys.remove(groupKey)
        } else {
            expandedGroupKeys.insert(groupKey)
        }
    }

    public func dismissActionError() {
        actionError = nil
    }

    public func reloadConfiguration() {
        do {
            config = try context.configStore.load()
            sortOrder = config.ui.defaultSort
            services = try context.serviceStore.load().services
            scanError = nil
        } catch {
            scanError = error.localizedDescription
        }
    }

    public func refreshNow(forceLaunchd: Bool = false, forceCaddy: Bool = false) async {
        if isRefreshing {
            guard forceLaunchd || forceCaddy else { return }
            while isRefreshing {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let loadedServices = try context.serviceStore.load().services
            services = loadedServices
            let pidStates = CLIApplication.loadPidStates(paths: context.paths, services: loadedServices)
            let opts = ScanRunOptions(
                forceRefreshLaunchd: forceLaunchd,
                forceRefreshCaddy: forceCaddy,
                isOnlineDaemon: true,
                expectedIntervalSec: activePollingIntervalSec,
                waitIfInFlight: forceLaunchd || forceCaddy,
                awaitExternalRefresh: forceLaunchd || forceCaddy
            )
            if let snap = await context.scanCoordinator.runOnce(
                config: config,
                services: loadedServices,
                pidStates: pidStates,
                options: opts
            ) {
                _ = applySnapshot(snap)
            }
            scanError = nil
        } catch {
            scanError = error.localizedDescription
        }
    }

    func setStopping(_ key: String, active: Bool) {
        if active { stoppingTargets.insert(key) } else { stoppingTargets.remove(key) }
    }

    func setForceToken(_ token: ForceCloseToken?, forKey key: String) {
        if let token { pendingForceTokens[key] = token } else { pendingForceTokens.removeValue(forKey: key) }
    }

    private func appendTelemetrySample() {
        memoryHistoryBytes.append(activeTotalFootprintBytes)
        if memoryHistoryBytes.count > 16 {
            memoryHistoryBytes.removeFirst(memoryHistoryBytes.count - 16)
        }
        if telemetryCPUCoverage == .complete, let cpu = telemetryCPUPercent {
            cpuHistoryPercent.append(cpu)
            if cpuHistoryPercent.count > 16 {
                cpuHistoryPercent.removeFirst(cpuHistoryPercent.count - 16)
            }
        }
    }
}
