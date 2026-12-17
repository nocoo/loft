import Foundation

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
}

extension LoftViewModel {
    public var totalActiveCPUPercent: Double {
        guard let snapshot else { return 0 }
        return snapshot.groups
            .filter { $0.section == .services || $0.section == .dev }
            .reduce(0) { $0 + ($1.totalCPUPercent ?? 0) }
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

    public var topCPUGroup: ServiceGroup? {
        snapshot?.groups
            .filter { ($0.totalCPUPercent ?? 0) > 0 }
            .max { ($0.totalCPUPercent ?? 0) < ($1.totalCPUPercent ?? 0) }
    }

    public var healthScore: Int {
        let alerts = snapshot?.alerts.filter { $0.status == .active } ?? []
        let criticalCount = alerts.filter { $0.severity == .critical }.count
        let warningCount = alerts.filter { $0.severity == .warning }.count
        let scanPenalty = scanError != nil ? 15 : 0
        return max(0, min(100, 100 - (criticalCount * 25) - (warningCount * 10) - scanPenalty))
    }

    public var healthLabel: String {
        if healthScore >= 90 { return "Optimal" }
        if healthScore >= 65 { return "Attention" }
        return "Critical"
    }

    public var filteredAllGroups: [ServiceGroup] {
        switch selectedPopoverFilter {
        case .all:
            return ServiceSection.allCases.flatMap { filteredGroups(in: $0) }
        case .services:
            return filteredGroups(in: .services)
        case .dev:
            return filteredGroups(in: .dev)
        case .background:
            return filteredGroups(in: .background)
        case .otherPorts:
            return filteredGroups(in: .otherPorts)
        }
    }

    public func groupCount(for filter: PopoverFilter) -> Int {
        switch filter {
        case .all:
            return ServiceSection.allCases.reduce(0) { $0 + filteredGroups(in: $1).count }
        case .services:
            return filteredGroups(in: .services).count
        case .dev:
            return filteredGroups(in: .dev).count
        case .background:
            return filteredGroups(in: .background).count
        case .otherPorts:
            return filteredGroups(in: .otherPorts).count
        }
    }
}
