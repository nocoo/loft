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

public struct PairedScanResult: Sendable {
    public let snapshot: ScanSnapshot
    public let launchdSnapshot: LaunchdSnapshot

    public init(snapshot: ScanSnapshot, launchdSnapshot: LaunchdSnapshot) {
        self.snapshot = snapshot
        self.launchdSnapshot = launchdSnapshot
    }
}

public struct ScanRunOptions: Sendable, Equatable {
    public var forceRefreshLaunchd: Bool
    public var forceRefreshCaddy: Bool
    public var isOnlineDaemon: Bool
    public var expectedIntervalSec: Int?
    public var waitIfInFlight: Bool
    public var awaitExternalRefresh: Bool
    public var includeSystemLaunchd: Bool

    public init(
        forceRefreshLaunchd: Bool = false,
        forceRefreshCaddy: Bool = false,
        isOnlineDaemon: Bool = true,
        expectedIntervalSec: Int? = nil,
        waitIfInFlight: Bool = false,
        awaitExternalRefresh: Bool = true,
        includeSystemLaunchd: Bool = false
    ) {
        self.forceRefreshLaunchd = forceRefreshLaunchd
        self.forceRefreshCaddy = forceRefreshCaddy
        self.isOnlineDaemon = isOnlineDaemon
        self.expectedIntervalSec = expectedIntervalSec
        self.waitIfInFlight = waitIfInFlight
        self.awaitExternalRefresh = awaitExternalRefresh
        self.includeSystemLaunchd = includeSystemLaunchd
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
    private var launchdRequestSeq: UInt64 = 0
    private var launchdBgTask: Task<Void, Never>?
    private var cachedCaddy = CaddyStatus()
    private var lastCaddyRefreshNs: UInt64 = 0
    private var caddyRefreshInFlight = false
    private var caddyRequestSeq: UInt64 = 0
    private var caddyBgTask: Task<Void, Never>?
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

    public func quickCaddyListeningPorts() -> Set<Int> {
        processScanner.scanCaddyListeningPorts()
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
        await runOncePaired(config: config, services: services, pidStates: pidStates, options: options)?.snapshot
    }

    public func runOncePaired(
        config: LoftConfig,
        services: [ServiceDefinition],
        pidStates: [String: RuntimePidState],
        options: ScanRunOptions = ScanRunOptions()
    ) async -> PairedScanResult? {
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
    ) async -> PairedScanResult {
        generation += 1
        let nowNs = clock.nowUptimeNs()
        let caddyPrefetch = startCaddyPrefetchIfNeeded(config: config.caddy, options: options, nowNs: nowNs)
        refreshLaunchdIfNeeded(
            force: options.forceRefreshLaunchd,
            awaitRefresh: options.awaitExternalRefresh || options.forceRefreshLaunchd,
            nowNs: nowNs
        )

        let rawScan = runRawProcessScan(
            config: config,
            services: services,
            pidStates: pidStates,
            includeSystemLaunchd: options.includeSystemLaunchd
        )
        let caddyPorts = Self.caddyListeningPorts(in: rawScan.processes)
        await finishCaddyRefresh(
            config: config.caddy,
            caddyPorts: caddyPorts,
            prefetch: caddyPrefetch,
            nowNs: nowNs
        )

        let launchdSnap = cachedLaunchd
        let groups = ProcessTreeBuilder(config: config).build(
            processes: rawScan.processes,
            launchdSnapshot: launchdSnap,
            services: services,
            pidStates: pidStates,
            caddyRoutes: cachedCaddy.routes,
            includeUnregisteredSystemLaunchd: options.includeSystemLaunchd
        )
        let alerts = evaluateAlerts(
            groups: groups,
            config: config,
            nowNs: nowNs,
            isOnline: options.isOnlineDaemon,
            expectedIntervalSec: options.expectedIntervalSec ?? config.scan.foregroundIntervalSec
        )
        lastAlerts = alerts
        let snapshot = ScanSnapshot(
            generation: generation,
            capturedAt: clock.nowDate(),
            coverage: rawScan.coverage,
            groups: groups,
            alerts: alerts,
            caddyStatus: cachedCaddy,
            launchdAvailability: launchdSnap.availability
        )
        return PairedScanResult(snapshot: snapshot, launchdSnapshot: launchdSnap)
    }

    private struct CaddyPrefetch {
        let needsRefresh: Bool
        let requestSeq: UInt64
        let task: Task<Result<Data, Error>?, Never>?
    }

    private func startCaddyPrefetchIfNeeded(
        config: CaddyConfig,
        options: ScanRunOptions,
        nowNs: UInt64
    ) -> CaddyPrefetch {
        let needsRefresh = shouldRefreshCaddy(config: config, force: options.forceRefreshCaddy, nowNs: nowNs)
        let awaitCaddy = options.awaitExternalRefresh || options.forceRefreshCaddy
        guard needsRefresh, awaitCaddy else {
            return CaddyPrefetch(needsRefresh: needsRefresh, requestSeq: 0, task: nil)
        }
        caddyRequestSeq &+= 1
        let seq = caddyRequestSeq
        caddyBgTask?.cancel()
        caddyBgTask = nil
        caddyRefreshInFlight = false
        let client = caddyClient
        let task = Task.detached(priority: .userInitiated) {
            await client.fetchRawServersData(config: config)
        }
        return CaddyPrefetch(needsRefresh: true, requestSeq: seq, task: task)
    }

    private func finishCaddyRefresh(
        config: CaddyConfig,
        caddyPorts: Set<Int>,
        prefetch: CaddyPrefetch,
        nowNs: UInt64
    ) async {
        if let task = prefetch.task {
            let rawResult = await task.value
            if prefetch.requestSeq == caddyRequestSeq {
                cachedCaddy = caddyClient.buildStatus(
                    config: config,
                    rawResult: rawResult,
                    caddyListeningPorts: caddyPorts
                )
                lastCaddyRefreshNs = nowNs
            }
        } else if prefetch.needsRefresh {
            scheduleBackgroundCaddyRefresh(config: config, caddyPorts: caddyPorts, nowNs: nowNs)
        }
    }

    private func runRawProcessScan(
        config: LoftConfig,
        services: [ServiceDefinition],
        pidStates: [String: RuntimePidState],
        includeSystemLaunchd: Bool
    ) -> ProcessScanResult {
        let managedPIDs = Self.activeManagedPIDs(pidStates)
        let registeredLabels = Set(services.filter { $0.mode == .launchd }.map(\.launchd.label))
        let launchdPIDs = Self.relevantLaunchdPIDs(
            in: cachedLaunchd,
            registeredLabels: registeredLabels,
            includeSystemLaunchd: includeSystemLaunchd
        )
        let effectiveLaunchers = Set(config.ownership.launchers.map { $0.lowercased() })
            .union(OwnershipConfig.default.launchers.map { $0.lowercased() })
        let hints = ProcessBoundaryHints(
            managedRootPIDs: managedPIDs,
            launchdJobPIDs: launchdPIDs,
            launcherNames: effectiveLaunchers
        )
        return processScanner.scan(
            includeDetailsForNonListeners: managedPIDs.union(launchdPIDs),
            boundaryHints: hints
        )
    }

    private static func relevantLaunchdPIDs(
        in snap: LaunchdSnapshot,
        registeredLabels: Set<String>,
        includeSystemLaunchd: Bool
    ) -> Set<Int32> {
        var pids = Set<Int32>()
        for (pid, job) in snap.jobsByPID where !job.isApplicationGUI {
            if includeSystemLaunchd
                || !LaunchdInspector.isSystemLabel(job.label)
                || registeredLabels.contains(job.label) {
                pids.insert(pid)
            }
        }
        return pids
    }

    private func refreshLaunchdIfNeeded(force: Bool, awaitRefresh: Bool, nowNs: UInt64) {
        let initialLoad = lastLaunchdRefreshNs == 0
        let stale = initialLoad || (nowNs - lastLaunchdRefreshNs) > 10_000_000_000
        guard force || stale else { return }
        if awaitRefresh || initialLoad {
            launchdRequestSeq &+= 1
            launchdBgTask?.cancel()
            launchdBgTask = nil
            launchdRefreshInFlight = false
            cachedLaunchd = launchdInspector.refresh(queryPrintForRunning: false, bypassPlistCache: force)
            lastLaunchdRefreshNs = nowNs
            return
        }
        guard !launchdRefreshInFlight else { return }
        launchdRefreshInFlight = true
        launchdRequestSeq &+= 1
        let seq = launchdRequestSeq
        let inspector = launchdInspector
        launchdBgTask = Task.detached(priority: .utility) { [weak self] in
            let snap = inspector.refresh(queryPrintForRunning: false)
            await self?.finishBackgroundLaunchdRefresh(snap, refreshedAtNs: nowNs, seq: seq)
        }
    }

    private func finishBackgroundLaunchdRefresh(_ snap: LaunchdSnapshot, refreshedAtNs: UInt64, seq: UInt64) {
        guard seq == launchdRequestSeq else { return }
        cachedLaunchd = snap
        lastLaunchdRefreshNs = refreshedAtNs
        launchdRefreshInFlight = false
        launchdBgTask = nil
    }

    private func shouldRefreshCaddy(config: CaddyConfig, force: Bool, nowNs: UInt64) -> Bool {
        let refreshNs = UInt64(config.routeRefreshSec) * 1_000_000_000
        return force || lastCaddyRefreshNs == 0 || (nowNs - lastCaddyRefreshNs) > refreshNs
    }

    private func scheduleBackgroundCaddyRefresh(config: CaddyConfig, caddyPorts: Set<Int>, nowNs: UInt64) {
        guard !caddyRefreshInFlight else { return }
        caddyRefreshInFlight = true
        caddyRequestSeq &+= 1
        let seq = caddyRequestSeq
        let client = caddyClient
        caddyBgTask = Task.detached(priority: .utility) { [weak self] in
            let status = await client.fetchStatus(config: config, caddyListeningPorts: caddyPorts)
            await self?.finishBackgroundCaddyRefresh(status, refreshedAtNs: nowNs, seq: seq)
        }
    }

    private func finishBackgroundCaddyRefresh(_ status: CaddyStatus, refreshedAtNs: UInt64, seq: UInt64) {
        guard seq == caddyRequestSeq else { return }
        cachedCaddy = status
        lastCaddyRefreshNs = refreshedAtNs
        caddyRefreshInFlight = false
        caddyBgTask = nil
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
        for proc in processes where CaddyProcessMatcher.isCaddy(
            executablePath: proc.executablePath,
            comm: proc.comm
        ) {
            ports.formUnion(proc.listeningSockets.map(\.port))
        }
        return ports
    }
}
