import Darwin
import Foundation
import Observation

public enum ServiceLifecycleAction: String, Sendable, Equatable {
    case starting
    case restarting
    case stopping

    public var progressLabel: String {
        switch self {
        case .starting: "Starting…"
        case .restarting: "Restarting…"
        case .stopping: "Stopping…"
        }
    }
}

@Observable
@MainActor
public final class LoftViewModel {
    public private(set) var snapshot: ScanSnapshot?
    public var config: LoftConfig
    public internal(set) var services: [ServiceDefinition]
    public var searchText: String = ""
    public var sortOrder: SortOption
    public var sortAscending: Bool
    public var showSystemProcesses: Bool
    public var selectedPopoverFilter: PopoverFilter = .all
    public var expandedGroupKeys: Set<String> = []
    public private(set) var stoppingTargets: Set<String> = []
    public private(set) var transitioningServices: [String: ServiceLifecycleAction] = [:]
    public private(set) var registeringGroups: Set<String> = []
    public private(set) var pendingForceTokens: [String: ForceCloseToken] = [:]
    public private(set) var memoryHistoryBytes: [UInt64] = []
    public private(set) var cpuHistoryPercent: [Double] = []
    public internal(set) var cleanPreviewState: CleanPreviewState?
    public var cleanPreviewResult: CleanResultData? { cleanPreviewState?.result }
    public var isCleaningIdle: Bool = false
    public var cleanStatusNotice: String?
    public var actionNotice: String?
    public var actionError: String?
    public var scanError: String?
    private var noticeAutoDismissTask: Task<Void, Never>?
    public private(set) var lastSuccessfulScanAt: Date?
    public var lastError: String? { actionError ?? scanError }
    public var isPopoverVisible: Bool = false
    public var isMainWindowVisible: Bool = false
    public private(set) var isRefreshing: Bool = false
    public private(set) var latestGeneration: Int = 0
    public internal(set) var discoveredCandidates: [DiscoveredServiceCandidate] = []
    public internal(set) var lastDiscoveryReport: WorkspaceDiscoveryReport?
    public internal(set) var isDiscoveringWorkspace: Bool = false
    public var discoveryPromptDismissed: Bool = false
    public internal(set) var hexlyMetadataByKey: [String: HexlyProjectMetadata] = [:]
    var hexlyLookupNegativeCache: [String: Date] = [:]
    private var hexlyEnrichmentTask: Task<Void, Never>?
    public private(set) var alertCooldowns: [String: Date] = [:]
    public var onAlertTriggered: (@MainActor (AlertItem) -> Void)?

    @ObservationIgnored var cachedPopoverDisplay: (key: PopoverDisplayCacheKey, value: PopoverDisplayData)?
    @ObservationIgnored var cachedServicesState: CachedServicesFileState = .uninitialized
    @ObservationIgnored var inFlightManagedIconClaims: [String: Int] = [:]

    let context: CLIRuntimeContext

    public init(context: CLIRuntimeContext) {
        self.context = context
        let loadedCfg = (try? context.configStore.load()) ?? .default
        self.config = loadedCfg
        self.sortOrder = loadedCfg.ui.defaultSort
        self.sortAscending = Self.defaultAscending(for: loadedCfg.ui.defaultSort)
        self.showSystemProcesses = loadedCfg.scan.includeSystemPorts
        self.services = []
        self.hexlyMetadataByKey = Self.loadHexlyMetadataCache(iconsDir: context.paths.iconsDir)
        do {
            _ = try loadServicesIfChanged(force: true)
        } catch {
            self.scanError = error.localizedDescription
        }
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
        let alertMap = activeAlertSeverityByGroupKey(in: snapshot)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matches = snapshot.groups.filter { group in
            guard group.section == section else { return false }
            guard shouldIncludeGroup(group, alertMap: alertMap) else { return false }
            guard !query.isEmpty else { return true }
            return groupMatchesQuery(group, query: query)
        }
        return sortGroups(matches)
    }

    public func setShowSystemProcesses(_ show: Bool) {
        let wasShowing = showSystemProcesses
        showSystemProcesses = show
        if config.scan.includeSystemPorts != show {
            var next = config
            next.scan.includeSystemPorts = show
            _ = saveConfig(next)
        }
        if show, !wasShowing, snapshot != nil {
            Task { @MainActor [weak self] in
                await self?.refreshNow(waitIfRefreshing: true)
            }
        }
    }

    public func showActionNotice(_ message: String, autoDismissAfterSec: Double = 5.0) {
        noticeAutoDismissTask?.cancel()
        actionNotice = message
        guard autoDismissAfterSec > 0 else { return }
        noticeAutoDismissTask = Task { @MainActor [weak self] in
            let nanos = UInt64(autoDismissAfterSec * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            if self?.actionNotice == message {
                self?.actionNotice = nil
            }
        }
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

    @discardableResult
    public func applySnapshot(_ newSnapshot: ScanSnapshot) -> Bool {
        guard newSnapshot.generation > latestGeneration else { return false }
        latestGeneration = newSnapshot.generation
        cachedPopoverDisplay = nil
        snapshot = newSnapshot
        lastSuccessfulScanAt = context.clock.nowDate()
        appendTelemetrySample()
        pruneStaleForceTokens(against: newSnapshot)
        pruneExpiredCleanPreview()
        let now = context.clock.nowDate()
        pruneAlertCooldowns(now: now)
        for alert in newSnapshot.alerts where alert.status == .active && shouldNotify(alert: alert, now: now) {
            onAlertTriggered?(alert)
        }
        if !context.paths.isCustomProfile {
            scheduleHexlyMetadataEnrichment(for: newSnapshot.groups)
        }
        return true
    }

    private func scheduleHexlyMetadataEnrichment(for groups: [ServiceGroup]) {
        guard hexlyEnrichmentTask == nil else { return }
        hexlyEnrichmentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.hexlyEnrichmentTask = nil }
            await self.enrichHexlyMetadata(for: groups)
        }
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
        guard alert.severity == .critical || alert.type == .sustainedHighCPU else {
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

    public func dismissActionNotice() {
        noticeAutoDismissTask?.cancel()
        noticeAutoDismissTask = nil
        actionNotice = nil
    }

    public func reloadConfiguration() {
        do {
            config = try context.configStore.load()
            sortOrder = config.ui.defaultSort
            sortAscending = Self.defaultAscending(for: config.ui.defaultSort)
            showSystemProcesses = config.scan.includeSystemPorts
            _ = try loadServicesIfChanged(force: true)
            cachedPopoverDisplay = nil
            scanError = nil
        } catch {
            scanError = error.localizedDescription
        }
    }

    public func refreshNow(
        forceLaunchd: Bool = false,
        forceCaddy: Bool = false,
        waitIfRefreshing: Bool = false
    ) async {
        let shouldWait = forceLaunchd || forceCaddy || waitIfRefreshing
        if isRefreshing {
            guard shouldWait else { return }
            while isRefreshing {
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        isRefreshing = true
        defer { isRefreshing = false }

        do {
            let loadedServices = try loadServicesIfChanged(force: forceLaunchd || forceCaddy)
            let pidStates = CLIApplication.loadPidStates(paths: context.paths, services: loadedServices)
            let opts = ScanRunOptions(
                forceRefreshLaunchd: forceLaunchd,
                forceRefreshCaddy: forceCaddy,
                isOnlineDaemon: true,
                expectedIntervalSec: activePollingIntervalSec,
                waitIfInFlight: shouldWait,
                awaitExternalRefresh: forceLaunchd || forceCaddy,
                includeSystemLaunchd: showSystemProcesses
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

    func setRegistering(_ key: String, active: Bool) {
        if active { registeringGroups.insert(key) } else { registeringGroups.remove(key) }
    }

    func setTransitioning(_ serviceID: String, action: ServiceLifecycleAction?) {
        if let action {
            transitioningServices[serviceID] = action
        } else {
            transitioningServices.removeValue(forKey: serviceID)
        }
    }

    public func lifecycleTransition(forServiceID id: String) -> ServiceLifecycleAction? {
        transitioningServices[id]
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

extension LoftViewModel {
    struct FileStamp: Equatable {
        let inode: UInt64
        let mtimeSec: Int64
        let mtimeNsec: Int64
        let ctimeSec: Int64
        let ctimeNsec: Int64
        let size: Int64
    }

    enum FileStatResult: Equatable {
        case missing
        case statFailed
        case present(FileStamp)
    }

    enum CachedServicesFileState: Equatable {
        case uninitialized
        case missing
        case loaded(FileStamp)
    }

    public func releaseIdleCaches() {
        cachedPopoverDisplay = nil
        if discoveryPromptDismissed {
            lastDiscoveryReport = nil
        }
        let now = context.clock.nowDate()
        pruneAlertCooldowns(now: now)
        hexlyLookupNegativeCache = hexlyLookupNegativeCache.filter {
            now.timeIntervalSince($0.value) < Self.hexlyNegativeCacheTTLSec
        }
    }

    func pruneAlertCooldowns(now: Date) {
        guard !alertCooldowns.isEmpty else { return }
        let cooldownSec = TimeInterval(config.alerts.notifyCooldownMinutes) * 60
        alertCooldowns = alertCooldowns.filter { now.timeIntervalSince($0.value) < cooldownSec }
    }

    static func statFile(atPath path: String) -> FileStatResult {
        var st = stat()
        if stat(path, &st) == 0 {
            return .present(FileStamp(
                inode: st.st_ino,
                mtimeSec: Int64(st.st_mtimespec.tv_sec),
                mtimeNsec: Int64(st.st_mtimespec.tv_nsec),
                ctimeSec: Int64(st.st_ctimespec.tv_sec),
                ctimeNsec: Int64(st.st_ctimespec.tv_nsec),
                size: Int64(st.st_size)
            ))
        }
        return errno == ENOENT ? .missing : .statFailed
    }

    func loadServicesIfChanged(force: Bool) throws -> [ServiceDefinition] {
        let path = context.paths.servicesFile.path
        let before = Self.statFile(atPath: path)
        if !force {
            switch (cachedServicesState, before) {
            case (.missing, .missing):
                return services
            case let (.loaded(cached), .present(current)) where cached == current:
                return services
            default:
                break
            }
        }
        let loaded = try context.serviceStore.load().services
        services = loaded
        let after = Self.statFile(atPath: path)
        switch (before, after) {
        case (.missing, .missing):
            cachedServicesState = .missing
        case let (.present(stampBefore), .present(stampAfter)) where stampBefore == stampAfter:
            cachedServicesState = .loaded(stampAfter)
        default:
            cachedServicesState = .uninitialized
        }
        return loaded
    }
}
