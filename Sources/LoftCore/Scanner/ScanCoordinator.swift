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

public struct ScanRunOptions: Sendable, Equatable {
    public var forceRefreshLaunchd: Bool
    public var forceRefreshCaddy: Bool
    public var isOnlineDaemon: Bool
    public var expectedIntervalSec: Int?
    public var waitIfInFlight: Bool
    public var awaitExternalRefresh: Bool

    public init(
        forceRefreshLaunchd: Bool = false,
        forceRefreshCaddy: Bool = false,
        isOnlineDaemon: Bool = true,
        expectedIntervalSec: Int? = nil,
        waitIfInFlight: Bool = false,
        awaitExternalRefresh: Bool = true
    ) {
        self.forceRefreshLaunchd = forceRefreshLaunchd
        self.forceRefreshCaddy = forceRefreshCaddy
        self.isOnlineDaemon = isOnlineDaemon
        self.expectedIntervalSec = expectedIntervalSec
        self.waitIfInFlight = waitIfInFlight
        self.awaitExternalRefresh = awaitExternalRefresh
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
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var cachedLaunchd = LaunchdSnapshot(availability: .unavailable, jobsByPID: [:], jobsByLabel: [:])
    private var lastLaunchdRefreshNs: UInt64 = 0
    private var launchdRefreshInFlight = false
    private var cachedCaddy = CaddyStatus()
    private var lastCaddyRefreshNs: UInt64 = 0
    private var caddyRefreshInFlight = false
    private var lastAlerts: [AlertItem] = []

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

    public func currentHistorySnapshot() -> DaemonHistorySnapshot {
        alertEvaluator.historySnapshot(nowNs: clock.nowUptimeNs(), nowDate: clock.nowDate(), lastAlerts: lastAlerts)
    }

    public func runOnce(
        config: LoftConfig,
        services: [ServiceDefinition],
        pidStates: [String: RuntimePidState],
        options: ScanRunOptions = ScanRunOptions()
    ) async -> ScanSnapshot? {
        guard await acquireSlot(waitIfInFlight: options.waitIfInFlight) else { return nil }
        defer { releaseSlot() }
        return await executeScan(config: config, services: services, pidStates: pidStates, options: options)
    }

    private func acquireSlot(waitIfInFlight: Bool) async -> Bool {
        if inFlight {
            guard waitIfInFlight else { return false }
            while inFlight {
                await withCheckedContinuation { continuation in waiters.append(continuation) }
            }
        }
        inFlight = true
        return true
    }

    private func releaseSlot() {
        inFlight = false
        if !waiters.isEmpty {
            waiters.removeFirst().resume()
        }
    }

    private static func activeManagedPIDs(_ pidStates: [String: RuntimePidState]) -> Set<Int32> {
        Set(pidStates.values.compactMap { ($0.state == .running || $0.state == .stopping) ? $0.pid : nil })
    }

    private func executeScan(
        config: LoftConfig,
        services: [ServiceDefinition],
        pidStates: [String: RuntimePidState],
        options: ScanRunOptions
    ) async -> ScanSnapshot {
        generation += 1
        let nowNs = clock.nowUptimeNs()
        refreshLaunchdIfNeeded(
            force: options.forceRefreshLaunchd,
            awaitRefresh: options.awaitExternalRefresh || options.forceRefreshLaunchd,
            nowNs: nowNs
        )

        let managedPIDs = Self.activeManagedPIDs(pidStates)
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

        await refreshCaddyIfNeeded(
            config: config.caddy,
            caddyPorts: Self.caddyListeningPorts(in: rawScan.processes),
            force: options.forceRefreshCaddy,
            awaitRefresh: options.awaitExternalRefresh || options.forceRefreshCaddy,
            nowNs: nowNs
        )

        let groups = ProcessTreeBuilder(config: config).build(
            processes: rawScan.processes,
            launchdSnapshot: cachedLaunchd,
            services: services,
            pidStates: pidStates,
            caddyRoutes: cachedCaddy.routes
        )
        let alerts = evaluateAlerts(
            groups: groups,
            config: config,
            nowNs: nowNs,
            isOnline: options.isOnlineDaemon,
            expectedIntervalSec: options.expectedIntervalSec ?? config.scan.foregroundIntervalSec
        )
        lastAlerts = alerts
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

    private func refreshLaunchdIfNeeded(force: Bool, awaitRefresh: Bool, nowNs: UInt64) {
        let initialLoad = lastLaunchdRefreshNs == 0
        let stale = initialLoad || (nowNs - lastLaunchdRefreshNs) > 10_000_000_000
        guard force || stale else { return }
        if awaitRefresh || initialLoad {
            cachedLaunchd = launchdInspector.refresh(queryPrintForRunning: force)
            lastLaunchdRefreshNs = nowNs
            return
        }
        guard !launchdRefreshInFlight else { return }
        launchdRefreshInFlight = true
        let inspector = launchdInspector
        Task.detached(priority: .utility) { [weak self] in
            let snap = inspector.refresh(queryPrintForRunning: false)
            await self?.finishBackgroundLaunchdRefresh(snap, refreshedAtNs: nowNs)
        }
    }

    private func finishBackgroundLaunchdRefresh(_ snap: LaunchdSnapshot, refreshedAtNs: UInt64) {
        cachedLaunchd = snap
        lastLaunchdRefreshNs = refreshedAtNs
        launchdRefreshInFlight = false
    }

    private func refreshCaddyIfNeeded(
        config: CaddyConfig,
        caddyPorts: Set<Int>,
        force: Bool,
        awaitRefresh: Bool,
        nowNs: UInt64
    ) async {
        let refreshNs = UInt64(config.routeRefreshSec) * 1_000_000_000
        let stale = lastCaddyRefreshNs == 0 || (nowNs - lastCaddyRefreshNs) > refreshNs
        guard force || stale else { return }
        if awaitRefresh {
            cachedCaddy = await caddyClient.fetchStatus(config: config, caddyListeningPorts: caddyPorts)
            lastCaddyRefreshNs = nowNs
            return
        }
        guard !caddyRefreshInFlight else { return }
        caddyRefreshInFlight = true
        let client = caddyClient
        Task.detached(priority: .utility) { [weak self] in
            let status = await client.fetchStatus(config: config, caddyListeningPorts: caddyPorts)
            await self?.finishBackgroundCaddyRefresh(status, refreshedAtNs: nowNs)
        }
    }

    private func finishBackgroundCaddyRefresh(_ status: CaddyStatus, refreshedAtNs: UInt64) {
        cachedCaddy = status
        lastCaddyRefreshNs = refreshedAtNs
        caddyRefreshInFlight = false
    }

    private func evaluateAlerts(
        groups: [ServiceGroup],
        config: LoftConfig,
        nowNs: UInt64,
        isOnline: Bool,
        expectedIntervalSec: Int
    ) -> [AlertItem] {
        if isOnline {
            return alertEvaluator.evaluateOnline(
                groups: groups,
                caddyStatus: cachedCaddy,
                config: config.alerts,
                nowNs: nowNs,
                expectedIntervalSec: expectedIntervalSec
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
