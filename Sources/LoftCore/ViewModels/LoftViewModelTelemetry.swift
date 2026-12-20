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

public struct PopoverDisplayData: Sendable {
    public let groups: [ServiceGroup]
    public let counts: [PopoverFilter: Int]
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
            return PopoverDisplayData(groups: [], counts: emptyCounts)
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var bySection: [ServiceSection: [ServiceGroup]] = [:]
        var allMatched: [ServiceGroup] = []
        for group in snapshot.groups where query.isEmpty || groupMatchesQuery(group, query: query) {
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
        return PopoverDisplayData(groups: sortGroups(target), counts: counts)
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
