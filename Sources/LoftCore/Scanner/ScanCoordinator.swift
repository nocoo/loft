import Foundation

public struct ScanSnapshot: Sendable, Codable, Equatable {
    public let generation: Int
    public let capturedAt: Date
    public let coverage: ScanCoverage
    public let groups: [ServiceGroup]
    public let alerts: [AlertItem]
    public let caddyStatus: CaddyStatus
    public let launchdAvailability: LaunchdAvailability

    public init(
        generation: Int,
        capturedAt: Date = Date(),
        coverage: ScanCoverage,
        groups: [ServiceGroup],
        alerts: [AlertItem],
        caddyStatus: CaddyStatus,
        launchdAvailability: LaunchdAvailability
    ) {
        self.generation = generation
        self.capturedAt = capturedAt
        self.coverage = coverage
        self.groups = groups
        self.alerts = alerts
        self.caddyStatus = caddyStatus
        self.launchdAvailability = launchdAvailability
    }
}

public protocol ClockProviding: Sendable {
    func nowUptimeNs() -> UInt64
    func nowDate() -> Date
    func sleep(nanoseconds: UInt64) async throws
}

public struct SystemClock: ClockProviding {
    public init() {}

    public func nowUptimeNs() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    public func nowDate() -> Date { Date() }
    public func sleep(nanoseconds: UInt64) async throws {
        try await Task.sleep(nanoseconds: nanoseconds)
    }
}

public actor ScanCoordinator {
    private let processScanner: any ProcessSnapshotProvider
    private let launchdInspector: LaunchdInspector
    private let caddyClient: CaddyClient
    private let alertEvaluator: AlertEvaluator
    private let clock: any ClockProviding

    private var generation = 0
    private var inFlight = false
    private var cachedLaunchd = LaunchdSnapshot(availability: .unavailable, jobsByPID: [:], jobsByLabel: [:])
    private var lastLaunchdRefreshNs: UInt64 = 0
    private var cachedCaddy = CaddyStatus()
    private var lastCaddyRefreshNs: UInt64 = 0

    public init(
        processScanner: any ProcessSnapshotProvider = DarwinProcessScanner(),
        launchdInspector: LaunchdInspector,
        caddyClient: CaddyClient = CaddyClient(),
        alertEvaluator: AlertEvaluator = AlertEvaluator(),
        clock: any ClockProviding = SystemClock()
    ) {
        self.processScanner = processScanner
        self.launchdInspector = launchdInspector
        self.caddyClient = caddyClient
        self.alertEvaluator = alertEvaluator
        self.clock = clock
    }

    public func runOnce(
        config: LoftConfig,
        services: [ServiceDefinition],
        pidStates: [String: RuntimePidState],
        forceRefreshLaunchd: Bool = false,
        forceRefreshCaddy: Bool = false,
        isOnlineDaemon: Bool = true
    ) async -> ScanSnapshot? {
        guard !inFlight else { return nil }
        inFlight = true
        defer { inFlight = false }

        generation += 1
        let nowNs = clock.nowUptimeNs()
        refreshLaunchdIfNeeded(force: forceRefreshLaunchd, nowNs: nowNs)

        let managedPIDs = Set(pidStates.values.compactMap { $0.state == .running ? $0.pid : nil })
        let launchdPIDs = Set(cachedLaunchd.jobsByPID.keys)
        let hints = ProcessBoundaryHints(
            managedRootPIDs: managedPIDs,
            launchdJobPIDs: launchdPIDs,
            launcherNames: Set(config.ownership.launchers.map { $0.lowercased() })
        )
        let rawScan = processScanner.scan(
            includeDetailsForNonListeners: managedPIDs.union(launchdPIDs),
            boundaryHints: hints
        )

        let caddyPorts = Self.caddyListeningPorts(in: rawScan.processes)
        await refreshCaddyIfNeeded(
            config: config.caddy,
            caddyPorts: caddyPorts,
            force: forceRefreshCaddy,
            nowNs: nowNs
        )

        let groups = ProcessTreeBuilder(config: config).build(
            processes: rawScan.processes,
            launchdSnapshot: cachedLaunchd,
            services: services,
            pidStates: pidStates,
            caddyRoutes: cachedCaddy.routes
        )
        let alerts = evaluateAlerts(groups: groups, config: config, nowNs: nowNs, isOnline: isOnlineDaemon)
        return ScanSnapshot(
            generation: generation,
            capturedAt: clock.nowDate(),
            coverage: rawScan.coverage,
            groups: groups,
            alerts: alerts,
            caddyStatus: cachedCaddy,
            launchdAvailability: cachedLaunchd.availability
        )
    }

    private func refreshLaunchdIfNeeded(force: Bool, nowNs: UInt64) {
        if force || lastLaunchdRefreshNs == 0 || (nowNs - lastLaunchdRefreshNs) > 10_000_000_000 {
            cachedLaunchd = launchdInspector.refresh(queryPrintForRunning: true)
            lastLaunchdRefreshNs = nowNs
        }
    }

    private func refreshCaddyIfNeeded(config: CaddyConfig, caddyPorts: Set<Int>, force: Bool, nowNs: UInt64) async {
        let refreshNs = UInt64(config.routeRefreshSec) * 1_000_000_000
        if force || lastCaddyRefreshNs == 0 || (nowNs - lastCaddyRefreshNs) > refreshNs {
            cachedCaddy = await caddyClient.fetchStatus(config: config, caddyListeningPorts: caddyPorts)
            lastCaddyRefreshNs = nowNs
        }
    }

    private func evaluateAlerts(
        groups: [ServiceGroup],
        config: LoftConfig,
        nowNs: UInt64,
        isOnline: Bool
    ) -> [AlertItem] {
        if isOnline {
            return alertEvaluator.evaluateOnline(
                groups: groups,
                caddyStatus: cachedCaddy,
                config: config.alerts,
                nowNs: nowNs,
                expectedIntervalSec: config.scan.foregroundIntervalSec
            )
        }
        return AlertEvaluator.evaluateColdSnapshot(
            groups: groups,
            caddyStatus: cachedCaddy,
            config: config.alerts
        )
    }

    private static func caddyListeningPorts(in processes: [RawProcessInfo]) -> Set<Int> {
        var ports = Set<Int>()
        for proc in processes {
            let name = proc.executablePath.map { URL(fileURLWithPath: $0).lastPathComponent.lowercased() }
                ?? proc.comm.lowercased()
            if name == "caddy" {
                ports.formUnion(proc.listeningSockets.map(\.port))
            }
        }
        return ports
    }
}
