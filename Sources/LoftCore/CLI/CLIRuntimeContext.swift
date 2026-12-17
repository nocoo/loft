import Foundation

public struct CLIRuntimeContext: Sendable {
    public let paths: ConfigPaths
    public let configStore: ConfigStore
    public let serviceStore: ServiceStore
    public let scanCoordinator: ScanCoordinator
    public let launchdInspector: LaunchdInspector
    public let terminator: SafeTerminator
    public let runner: ManagedProcessRunner
    public let launchAgentManager: LaunchAgentManager
    public let caddyClient: CaddyClient
    public let socketClient: any SocketRPCClient
    public let pathResolver: any ShellPathResolving
    public let clock: any ClockProviding
    public let stdoutHandler: @Sendable (String) -> Void

    public init(
        paths: ConfigPaths,
        configStore: ConfigStore,
        serviceStore: ServiceStore,
        scanCoordinator: ScanCoordinator,
        launchdInspector: LaunchdInspector,
        terminator: SafeTerminator,
        runner: ManagedProcessRunner,
        launchAgentManager: LaunchAgentManager,
        caddyClient: CaddyClient,
        socketClient: any SocketRPCClient,
        pathResolver: any ShellPathResolving,
        clock: any ClockProviding,
        stdoutHandler: @escaping @Sendable (String) -> Void = { Swift.print($0, terminator: "") }
    ) {
        self.paths = paths
        self.configStore = configStore
        self.serviceStore = serviceStore
        self.scanCoordinator = scanCoordinator
        self.launchdInspector = launchdInspector
        self.terminator = terminator
        self.runner = runner
        self.launchAgentManager = launchAgentManager
        self.caddyClient = caddyClient
        self.socketClient = socketClient
        self.pathResolver = pathResolver
        self.clock = clock
        self.stdoutHandler = stdoutHandler
    }

    public static func live(paths: ConfigPaths) -> CLIRuntimeContext {
        let clock = SystemClock()
        let launchdInspector = LaunchdInspector(launchAgentsDir: paths.userLaunchAgentsDir)
        let caddyClient = CaddyClient()
        let scanCoordinator = ScanCoordinator(
            processScanner: DarwinProcessScanner(),
            launchdInspector: launchdInspector,
            caddyClient: caddyClient,
            clock: clock
        )
        let pathResolver = ShellPathResolver()
        let terminator = SafeTerminator(paths: paths, clock: clock)
        return CLIRuntimeContext(
            paths: paths,
            configStore: ConfigStore(paths: paths),
            serviceStore: ServiceStore(paths: paths),
            scanCoordinator: scanCoordinator,
            launchdInspector: launchdInspector,
            terminator: terminator,
            runner: ManagedProcessRunner(paths: paths, pathResolver: pathResolver, clock: clock),
            launchAgentManager: LaunchAgentManager(paths: paths, pathResolver: pathResolver, terminator: terminator),
            caddyClient: caddyClient,
            socketClient: ControlSocketClient(paths: paths, clock: clock),
            pathResolver: pathResolver,
            clock: clock
        )
    }
}
