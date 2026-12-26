import Foundation

public enum TelemetryReadiness: String, Sendable, Equatable {
    case loading
    case failed
    case stale
    case ready
}

public enum CPUCoverageState: Sendable, Equatable {
    case unavailable
    case partial(sampled: Int, total: Int)
    case complete
}

public enum PopoverFilter: String, Sendable, CaseIterable, Equatable {
    case all
    case services
    case dev
    case background
    case otherPorts

    public var label: String {
        switch self {
        case .all: return "All"
        case .services: return "Services"
        case .dev: return "Dev"
        case .background: return "Launchd"
        case .otherPorts: return "Other"
        }
    }

    var section: ServiceSection? {
        switch self {
        case .all: return nil
        case .services: return .services
        case .dev: return .dev
        case .background: return .background
        case .otherPorts: return .otherPorts
        }
    }
}

struct PopoverDisplayCacheKey: Equatable {
    let generation: Int
    let searchText: String
    let sortOrder: SortOption
    let sortAscending: Bool
    let showSystemProcesses: Bool
    let selectedFilter: PopoverFilter
}

public struct PopoverDisplayData: Sendable {
    public let groups: [ServiceGroup]
    public let counts: [PopoverFilter: Int]
    public let hiddenSystemCount: Int

    public init(groups: [ServiceGroup], counts: [PopoverFilter: Int], hiddenSystemCount: Int = 0) {
        self.groups = groups
        self.counts = counts
        self.hiddenSystemCount = hiddenSystemCount
    }
}

extension LoftViewModel {
    public var telemetryReadiness: TelemetryReadiness {
        if snapshot == nil {
            return scanError == nil ? .loading : .failed
        }
        return scanError == nil ? .ready : .stale
    }

    public var telemetryGroups: [ServiceGroup] {
        guard let snapshot else { return [] }
        return snapshot.groups.filter { $0.section == .services || $0.section == .dev }
    }

    public var telemetryTreeCount: Int {
        telemetryGroups.reduce(0) { $0 + $1.trees.count }
    }

    public var telemetryCPUCoverage: CPUCoverageState {
        let liveGroups = telemetryGroups.filter { $0.serviceState != .stopped }
        let activeGroups = liveGroups.filter {
            !$0.trees.isEmpty || $0.totalFootprintBytes > 0 || $0.totalCPUPercent != nil
        }
        guard !activeGroups.isEmpty else { return .unavailable }
        let sampledCount = activeGroups.filter { $0.totalCPUPercent != nil }.count
        if sampledCount == 0 { return .unavailable }
        if sampledCount < activeGroups.count {
            return .partial(sampled: sampledCount, total: activeGroups.count)
        }
        return .complete
    }

    public var telemetryCPUPercent: Double? {
        guard telemetryCPUCoverage != .unavailable else { return nil }
        let samples = telemetryGroups.filter { $0.serviceState != .stopped }.compactMap(\.totalCPUPercent)
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0, +)
    }

    public var totalActiveCPUPercent: Double {
        telemetryCPUPercent ?? 0
    }

    public var totalListeningPortCount: Int {
        guard let snapshot else { return 0 }
        return Set(snapshot.groups.flatMap { $0.listeningSockets.map(\.port) }).count
    }

    public var managedRunningCount: Int {
        guard let snapshot else { return 0 }
        return snapshot.groups.filter {
            $0.serviceDefinition != nil && ($0.serviceState == .runningManaged || $0.serviceState == .runningExternal)
        }.count
    }

    public var managedTotalCount: Int {
        services.count
    }

    public var peakFootprintBytes: UInt64 {
        max(memoryHistoryBytes.max() ?? 0, activeTotalFootprintBytes)
    }

    public var hasActiveMemoryAlert: Bool {
        matchingActiveMemoryAlerts.isEmpty == false
    }

    public var hasActiveCriticalMemoryAlert: Bool {
        matchingActiveMemoryAlerts.contains { $0.severity == .critical }
    }

    private var matchingActiveMemoryAlerts: [AlertItem] {
        guard let alerts = snapshot?.alerts else { return [] }
        let scopedIDs = Set(telemetryGroups.map(\.id))
        let scopedKeys = Set(telemetryGroups.map(\.projectKey))
        return alerts.filter { alert in
            guard alert.status == .active && alert.type == .highMemory else { return false }
            if let groupID = alert.groupID {
                return scopedIDs.contains(groupID)
            }
            return scopedKeys.contains(alert.targetKey)
        }
    }

    public var topCPUGroup: ServiceGroup? {
        telemetryGroups
            .filter { ($0.totalCPUPercent ?? 0) > 0 }
            .max { ($0.totalCPUPercent ?? 0) < ($1.totalCPUPercent ?? 0) }
    }

    public var healthScore: Int? {
        guard snapshot != nil else { return nil }
        let alerts = snapshot?.alerts.filter { $0.status == .active } ?? []
        let criticalCount = alerts.filter { $0.severity == .critical }.count
        let warningCount = alerts.filter { $0.severity == .warning }.count
        let scanPenalty = scanError != nil ? 15 : 0
        var score = 100 - (criticalCount * 25) - (warningCount * 10) - scanPenalty
        if (criticalCount > 0 || warningCount > 0 || scanError != nil) && score >= 90 {
            score = 89
        }
        return max(0, min(100, score))
    }

    public var healthLabel: String {
        switch telemetryReadiness {
        case .loading: return "Scanning…"
        case .failed: return "Scan Failed"
        case .stale, .ready:
            guard let score = healthScore else { return "Unknown" }
            if score >= 90 && telemetryReadiness == .ready { return "Optimal" }
            if score >= 65 { return "Attention" }
            return "Critical"
        }
    }

    public var filteredAllGroups: [ServiceGroup] {
        popoverDisplayData().groups
    }

    public func groupCount(for filter: PopoverFilter) -> Int {
        popoverDisplayData().counts[filter] ?? 0
    }

    public func popoverDisplayData() -> PopoverDisplayData {
        guard let snapshot else {
            let emptyCounts = Dictionary(uniqueKeysWithValues: PopoverFilter.allCases.map { ($0, 0) })
            return PopoverDisplayData(groups: [], counts: emptyCounts, hiddenSystemCount: 0)
        }
        let cacheKey = PopoverDisplayCacheKey(
            generation: snapshot.generation,
            searchText: searchText,
            sortOrder: sortOrder,
            sortAscending: sortAscending,
            showSystemProcesses: showSystemProcesses,
            selectedFilter: selectedPopoverFilter
        )
        if let cached = cachedPopoverDisplay, cached.key == cacheKey {
            return cached.value
        }
        let alertMap = activeAlertSeverityByGroupKey(in: snapshot)
        var hiddenSystem = 0
        var visible: [ServiceGroup] = []
        visible.reserveCapacity(snapshot.groups.count)
        for group in snapshot.groups {
            if !shouldIncludeGroup(group, alertMap: alertMap) {
                hiddenSystem += 1
                continue
            }
            visible.append(group)
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var bySection: [ServiceSection: [ServiceGroup]] = [:]
        var allMatched: [ServiceGroup] = []
        allMatched.reserveCapacity(visible.count)
        for group in visible where query.isEmpty || groupMatchesQuery(group, query: query) {
            bySection[group.section, default: []].append(group)
            allMatched.append(group)
        }
        var counts: [PopoverFilter: Int] = [.all: allMatched.count]
        for filter in PopoverFilter.allCases where filter != .all {
            if let sec = filter.section { counts[filter] = bySection[sec]?.count ?? 0 }
        }
        let target: [ServiceGroup] = if let sec = selectedPopoverFilter.section {
            bySection[sec] ?? []
        } else {
            allMatched
        }
        let result = PopoverDisplayData(
            groups: sortGroups(target),
            counts: counts,
            hiddenSystemCount: hiddenSystem
        )
        cachedPopoverDisplay = (cacheKey, result)
        return result
    }

    public var hiddenSystemProcessCount: Int {
        popoverDisplayData().hiddenSystemCount
    }

    public var visibleGroupCount: Int {
        popoverDisplayData().counts[.all] ?? 0
    }

    public static func defaultAscending(for option: SortOption) -> Bool {
        option == .portAsc || option == .nameAsc
    }

    public func toggleSort(by option: SortOption) {
        if sortOrder == option {
            sortAscending.toggle()
        } else {
            sortOrder = option
            sortAscending = Self.defaultAscending(for: option)
        }
    }

    public func applySortOption(_ option: SortOption) {
        sortOrder = option
        sortAscending = Self.defaultAscending(for: option)
    }

    public func sortGroups(_ groups: [ServiceGroup]) -> [ServiceGroup] {
        let alertMap = snapshot.map { activeAlertSeverityByGroupKey(in: $0) } ?? [:]
        let asc = sortAscending
        return groups.sorted { lhs, rhs in
            compareGroups(lhs, rhs, by: sortOrder, ascending: asc, alertMap: alertMap)
        }
    }

    private func compareGroups(
        _ lhs: ServiceGroup,
        _ rhs: ServiceGroup,
        by option: SortOption,
        ascending: Bool,
        alertMap: [String: AlertSeverity]
    ) -> Bool {
        switch option {
        case .importance:
            return compareImportance(lhs, rhs, ascending: ascending, alertMap: alertMap)
        case .memoryDesc:
            return compareUInt64(lhs.totalFootprintBytes, rhs.totalFootprintBytes, ascending: ascending)
                ?? (lhs.projectKey < rhs.projectKey)
        case .cpuDesc:
            return compareDouble(lhs.totalCPUPercent ?? -1, rhs.totalCPUPercent ?? -1, ascending: ascending)
                ?? (lhs.projectKey < rhs.projectKey)
        case .portAsc:
            let lPort = lhs.listeningSockets.first?.port
            let rPort = rhs.listeningSockets.first?.port
            return compareOptionalInt(lPort, rPort, ascending: ascending) ?? (lhs.projectKey < rhs.projectKey)
        case .nameAsc:
            let cmp = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if cmp != .orderedSame {
                return ascending ? cmp == .orderedAscending : cmp == .orderedDescending
            }
            return lhs.projectKey < rhs.projectKey
        case .uptimeDesc:
            let lStart = oldestStartTimeUs(for: lhs)
            let rStart = oldestStartTimeUs(for: rhs)
            return compareOptionalStartUs(lStart, rStart, ascending: ascending) ?? (lhs.projectKey < rhs.projectKey)
        }
    }

    public static func resourcePressureScore(for group: ServiceGroup?) -> Double {
        guard let group else { return 0 }
        let memMB = Double(group.totalFootprintBytes) / (1024 * 1024)
        let cpu = max(0, group.totalCPUPercent ?? 0)
        return memMB + cpu * 20.0
    }

    private func compareImportance(
        _ lhs: ServiceGroup,
        _ rhs: ServiceGroup,
        ascending: Bool,
        alertMap: [String: AlertSeverity]
    ) -> Bool {
        let lRank = importanceRank(lhs, alertMap: alertMap)
        let rRank = importanceRank(rhs, alertMap: alertMap)
        if lRank != rRank { return ascending ? lRank > rRank : lRank < rRank }
        let lScore = Self.resourcePressureScore(for: lhs)
        let rScore = Self.resourcePressureScore(for: rhs)
        if let loadCmp = compareDouble(lScore, rScore, ascending: ascending) {
            return loadCmp
        }
        if lhs.listeningSockets.count != rhs.listeningSockets.count {
            return lhs.listeningSockets.count > rhs.listeningSockets.count
        }
        return lhs.projectKey < rhs.projectKey
    }

    private func compareUInt64(_ lhs: UInt64, _ rhs: UInt64, ascending: Bool) -> Bool? {
        guard lhs != rhs else { return nil }
        return ascending ? lhs < rhs : lhs > rhs
    }

    private func compareDouble(_ lhs: Double, _ rhs: Double, ascending: Bool) -> Bool? {
        guard lhs != rhs else { return nil }
        return ascending ? lhs < rhs : lhs > rhs
    }

    private func compareOptionalInt(_ lhs: Int?, _ rhs: Int?, ascending: Bool) -> Bool? {
        guard lhs != rhs else { return nil }
        guard let lVal = lhs else { return false }
        guard let rVal = rhs else { return true }
        return ascending ? lVal < rVal : lVal > rVal
    }

    private func compareOptionalStartUs(_ lhs: Int64?, _ rhs: Int64?, ascending: Bool) -> Bool? {
        guard lhs != rhs else { return nil }
        guard let lVal = lhs else { return false }
        guard let rVal = rhs else { return true }
        return ascending ? lVal > rVal : lVal < rVal
    }

    private func importanceRank(_ group: ServiceGroup, alertMap: [String: AlertSeverity]) -> Int {
        if let severity = alertMap[group.projectKey] ?? alertMap[group.id] {
            if severity == .critical { return 0 }
            if severity == .warning { return 1 }
        }
        switch group.section {
        case .services:
            return serviceImportanceRank(group.serviceState)
        case .dev:
            let isHot = group.isOwnProject && (!group.listeningSockets.isEmpty || !group.caddyRoutes.isEmpty)
            return isHot ? 6 : 7
        case .background:
            return group.isOwnProject ? 8 : 9
        case .otherPorts:
            return group.listeningSockets.isEmpty ? 11 : 10
        }
    }

    private func serviceImportanceRank(_ state: ServiceRuntimeState?) -> Int {
        switch state {
        case .portConflict, .ambiguous: return 2
        case .runningManaged: return 3
        case .runningExternal: return 4
        case .stopped, .none: return 5
        }
    }

    func shouldIncludeGroup(_ group: ServiceGroup, alertMap: [String: AlertSeverity]) -> Bool {
        if showSystemProcesses || !group.isSystemProcess {
            return true
        }
        return alertMap[group.projectKey] != nil || alertMap[group.id] != nil
    }

    public func activeAlertSeverity(for group: ServiceGroup?) -> AlertSeverity? {
        guard let group, let snapshot else { return nil }
        let alertMap = activeAlertSeverityByGroupKey(in: snapshot)
        return alertMap[group.projectKey] ?? alertMap[group.id]
    }

    func activeAlertSeverityByGroupKey(in snap: ScanSnapshot) -> [String: AlertSeverity] {
        var result: [String: AlertSeverity] = [:]
        for alert in snap.alerts where alert.status == .active {
            for key in [alert.targetKey, alert.groupID].compactMap({ $0 }) {
                if let existing = result[key] {
                    if Self.severityOrder(alert.severity) < Self.severityOrder(existing) {
                        result[key] = alert.severity
                    }
                } else {
                    result[key] = alert.severity
                }
            }
        }
        return result
    }

    private static func severityOrder(_ severity: AlertSeverity) -> Int {
        switch severity {
        case .critical: 0
        case .warning: 1
        case .info: 2
        }
    }

    public func oldestStartTimeUs(for group: ServiceGroup) -> Int64? {
        group.trees.map(\.root.startTimeEpochUs).min()
    }

    public func formattedUptime(for group: ServiceGroup) -> String {
        guard let startUs = oldestStartTimeUs(for: group), startUs > 0 else { return "—" }
        let nowSec = context.clock.nowDate().timeIntervalSince1970
        let elapsed = max(0, Int(nowSec - Double(startUs) / 1_000_000.0))
        if elapsed < 60 { return "\(elapsed)s" }
        let mins = elapsed / 60
        if mins < 60 { return "\(mins)m" }
        let hours = mins / 60
        if hours < 24 { return "\(hours)h \(mins % 60)m" }
        return "\(hours / 24)d \(hours % 24)h"
    }

    public func remainingSeconds(for token: ForceCloseToken) -> Int? {
        let nowEpoch = context.clock.nowDate().timeIntervalSince1970
        let remaining = Int(ceil(token.expiresAtEpochSec - nowEpoch))
        return remaining > 0 ? remaining : nil
    }

    public var featuredAlert: AlertItem? {
        let active = allAlerts.filter { $0.status == .active }
        let pool = active.isEmpty ? allAlerts : active
        return pool.first { $0.severity == .critical }
            ?? pool.first { $0.severity == .warning }
            ?? pool.first
    }

    @discardableResult
    public func focusAlert(_ alert: AlertItem) -> Bool {
        guard alert.type != .caddyUnreachable, let groups = snapshot?.groups else { return false }
        let matched = groups.first { group in
            if let gid = alert.groupID, group.id == gid { return true }
            return group.projectKey == alert.targetKey
        }
        guard let matched else { return false }
        selectedPopoverFilter = .all
        searchText = matched.title
        expandedGroupKeys.insert(matched.projectKey)
        return true
    }
}
