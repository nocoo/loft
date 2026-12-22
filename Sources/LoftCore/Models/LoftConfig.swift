import Foundation

public enum QuitManagedPolicy: String, Sendable, Codable, Equatable {
    case stop
    case detach
    case ask
}

public enum MenuBarFormat: String, Sendable, Codable, Equatable {
    case iconOnly
    case count
    case countAndMemory
}

public enum SortOption: String, Sendable, Codable, Equatable {
    case importance
    case memoryDesc
    case cpuDesc
    case uptimeDesc
    case nameAsc
    case portAsc
}

public struct ScanConfig: Sendable, Codable, Equatable {
    public var backgroundIntervalSec: Int
    public var foregroundIntervalSec: Int
    public var includeSystemPorts: Bool
    public var showNonListeningManaged: Bool

    public static let `default` = ScanConfig(
        backgroundIntervalSec: 8,
        foregroundIntervalSec: 2,
        includeSystemPorts: false,
        showNonListeningManaged: true
    )

    public init(
        backgroundIntervalSec: Int = 8,
        foregroundIntervalSec: Int = 2,
        includeSystemPorts: Bool = false,
        showNonListeningManaged: Bool = true
    ) {
        self.backgroundIntervalSec = backgroundIntervalSec
        self.foregroundIntervalSec = foregroundIntervalSec
        self.includeSystemPorts = includeSystemPorts
        self.showNonListeningManaged = showNonListeningManaged
    }
}

public struct OwnershipConfig: Sendable, Codable, Equatable {
    public var projectRoots: [String]
    public var ownLaunchdPrefixes: [String]
    public var defaultLaunchdPrefix: String
    public var launchers: [String]
    public var codingAgents: [String]
    public var loginPathOverride: String?

    public static let `default` = OwnershipConfig(
        projectRoots: ["~/workspace"],
        ownLaunchdPrefixes: [],
        defaultLaunchdPrefix: "com.loft.service.",
        launchers: [
            "Antigravity", "Cursor", "Code", "Claude", "Codex", "Orca",
            "Kaku", "Terminal", "iTerm2", "Ghostty", "Warp", "Alacritty",
            "WezTerm", "wezterm-gui", "kitty", "Herdr", "herdr-core", "hc",
            "tmux", "zellij", "screen", "zsh", "bash", "fish", "sh", "nu", "sshd"
        ],
        codingAgents: ["Antigravity", "Cursor", "Claude", "Codex"],
        loginPathOverride: nil
    )

    public init(
        projectRoots: [String] = OwnershipConfig.default.projectRoots,
        ownLaunchdPrefixes: [String] = [],
        defaultLaunchdPrefix: String = "com.loft.service.",
        launchers: [String] = OwnershipConfig.default.launchers,
        codingAgents: [String] = OwnershipConfig.default.codingAgents,
        loginPathOverride: String? = nil
    ) {
        self.projectRoots = projectRoots
        self.ownLaunchdPrefixes = ownLaunchdPrefixes
        self.defaultLaunchdPrefix = defaultLaunchdPrefix
        self.launchers = launchers
        self.codingAgents = codingAgents
        self.loginPathOverride = loginPathOverride
    }
}

public struct CaddyConfig: Sendable, Codable, Equatable {
    public var enabled: Bool
    public var adminURL: String
    public var routeRefreshSec: Int

    public static let `default` = CaddyConfig(
        enabled: true,
        adminURL: "http://127.0.0.1:2019",
        routeRefreshSec: 30
    )

    public init(
        enabled: Bool = true,
        adminURL: String = "http://127.0.0.1:2019",
        routeRefreshSec: Int = 30
    ) {
        self.enabled = enabled
        self.adminURL = adminURL
        self.routeRefreshSec = routeRefreshSec
    }
}

public struct AlertRuleConfig: Sendable, Codable, Equatable {
    public var memoryWarnMB: Int
    public var memoryCriticalMB: Int
    public var cpuWarnPercent: Double
    public var cpuSustainedSec: Int
    public var agentIdleWarnMinutes: Int
    public var desktopNotifications: Bool
    public var notifyCooldownMinutes: Int

    public static let `default` = AlertRuleConfig(
        memoryWarnMB: 4096,
        memoryCriticalMB: 12288,
        cpuWarnPercent: 80,
        cpuSustainedSec: 30,
        agentIdleWarnMinutes: 240,
        desktopNotifications: true,
        notifyCooldownMinutes: 30
    )

    public init(
        memoryWarnMB: Int = 4096,
        memoryCriticalMB: Int = 12288,
        cpuWarnPercent: Double = 80,
        cpuSustainedSec: Int = 30,
        agentIdleWarnMinutes: Int = 240,
        desktopNotifications: Bool = true,
        notifyCooldownMinutes: Int = 30
    ) {
        self.memoryWarnMB = memoryWarnMB
        self.memoryCriticalMB = memoryCriticalMB
        self.cpuWarnPercent = cpuWarnPercent
        self.cpuSustainedSec = cpuSustainedSec
        self.agentIdleWarnMinutes = agentIdleWarnMinutes
        self.desktopNotifications = desktopNotifications
        self.notifyCooldownMinutes = notifyCooldownMinutes
    }

    public static func memoryStepperBounds(
        warnMB: Int,
        criticalMB: Int
    ) -> (warn: ClosedRange<Int>, critical: ClosedRange<Int>) {
        let warnUpper = max(32768, warnMB)
        let critLower = max(warnMB, 256)
        let critUpper = max(32768, max(critLower, criticalMB))
        return (256...warnUpper, critLower...critUpper)
    }
}

public struct TerminationConfig: Sendable, Codable, Equatable {
    public var gracefulTimeoutSec: Int
    public var requireForceConfirm: Bool
    public var protectAppsAndSystem: Bool
    public var onQuitManagedPolicy: QuitManagedPolicy

    public static let `default` = TerminationConfig(
        gracefulTimeoutSec: 3,
        requireForceConfirm: true,
        protectAppsAndSystem: true,
        onQuitManagedPolicy: .stop
    )

    public init(
        gracefulTimeoutSec: Int = 3,
        requireForceConfirm: Bool = true,
        protectAppsAndSystem: Bool = true,
        onQuitManagedPolicy: QuitManagedPolicy = .stop
    ) {
        self.gracefulTimeoutSec = gracefulTimeoutSec
        self.requireForceConfirm = requireForceConfirm
        self.protectAppsAndSystem = protectAppsAndSystem
        self.onQuitManagedPolicy = onQuitManagedPolicy
    }
}

public struct UIConfig: Sendable, Codable, Equatable {
    public var menuBarFormat: MenuBarFormat
    public var launchAtLogin: Bool
    public var defaultSort: SortOption
    public var logBufferLines: Int
    public var logBufferMaxBytes: Int
    public var autoFetchHexlyIcons: Bool

    public static let `default` = UIConfig(
        menuBarFormat: .countAndMemory,
        launchAtLogin: false,
        defaultSort: .importance,
        logBufferLines: 2000,
        logBufferMaxBytes: 2_097_152,
        autoFetchHexlyIcons: false
    )

    public init(
        menuBarFormat: MenuBarFormat = .countAndMemory,
        launchAtLogin: Bool = false,
        defaultSort: SortOption = .importance,
        logBufferLines: Int = 2000,
        logBufferMaxBytes: Int = 2_097_152,
        autoFetchHexlyIcons: Bool = false
    ) {
        self.menuBarFormat = menuBarFormat
        self.launchAtLogin = launchAtLogin
        self.defaultSort = defaultSort
        self.logBufferLines = logBufferLines
        self.logBufferMaxBytes = logBufferMaxBytes
        self.autoFetchHexlyIcons = autoFetchHexlyIcons
    }

    private enum CodingKeys: String, CodingKey {
        case menuBarFormat
        case launchAtLogin
        case defaultSort
        case logBufferLines
        case logBufferMaxBytes
        case autoFetchHexlyIcons
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = UIConfig.default
        self.menuBarFormat = try container.decodeIfPresent(MenuBarFormat.self, forKey: .menuBarFormat)
            ?? defaults.menuBarFormat
        self.launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin)
            ?? defaults.launchAtLogin
        self.defaultSort = try container.decodeIfPresent(SortOption.self, forKey: .defaultSort)
            ?? defaults.defaultSort
        self.logBufferLines = try container.decodeIfPresent(Int.self, forKey: .logBufferLines)
            ?? defaults.logBufferLines
        self.logBufferMaxBytes = try container.decodeIfPresent(Int.self, forKey: .logBufferMaxBytes)
            ?? defaults.logBufferMaxBytes
        self.autoFetchHexlyIcons = try container.decodeIfPresent(Bool.self, forKey: .autoFetchHexlyIcons)
            ?? defaults.autoFetchHexlyIcons
    }
}

public struct DiscoveryConfig: Sendable, Codable, Equatable {
    public var enabled: Bool
    public var scanDirectories: [String]
    public var ignoredDirectories: [String]
    public var lastAutoScanEpochSec: Int64?

    public static let `default` = DiscoveryConfig(
        enabled: true,
        scanDirectories: ["~/workspace/personal"],
        ignoredDirectories: [],
        lastAutoScanEpochSec: nil
    )

    public init(
        enabled: Bool = true,
        scanDirectories: [String] = ["~/workspace/personal"],
        ignoredDirectories: [String] = [],
        lastAutoScanEpochSec: Int64? = nil
    ) {
        self.enabled = enabled
        self.scanDirectories = scanDirectories
        self.ignoredDirectories = ignoredDirectories
        self.lastAutoScanEpochSec = lastAutoScanEpochSec
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case scanDirectories
        case ignoredDirectories
        case lastAutoScanEpochSec
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DiscoveryConfig.default
        self.enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? defaults.enabled
        self.scanDirectories = try container.decodeIfPresent([String].self, forKey: .scanDirectories)
            ?? defaults.scanDirectories
        self.ignoredDirectories = try container.decodeIfPresent([String].self, forKey: .ignoredDirectories)
            ?? defaults.ignoredDirectories
        self.lastAutoScanEpochSec = try container.decodeIfPresent(Int64.self, forKey: .lastAutoScanEpochSec)
    }
}

public struct LoftConfig: Sendable, Codable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var scan: ScanConfig
    public var ownership: OwnershipConfig
    public var caddy: CaddyConfig
    public var alerts: AlertRuleConfig
    public var termination: TerminationConfig
    public var ui: UIConfig
    public var discovery: DiscoveryConfig

    public static let `default` = LoftConfig(
        schemaVersion: LoftConfig.currentSchemaVersion,
        scan: .default,
        ownership: .default,
        caddy: .default,
        alerts: .default,
        termination: .default,
        ui: .default,
        discovery: .default
    )

    public init(
        schemaVersion: Int = LoftConfig.currentSchemaVersion,
        scan: ScanConfig = .default,
        ownership: OwnershipConfig = .default,
        caddy: CaddyConfig = .default,
        alerts: AlertRuleConfig = .default,
        termination: TerminationConfig = .default,
        ui: UIConfig = .default,
        discovery: DiscoveryConfig = .default
    ) {
        self.schemaVersion = schemaVersion
        self.scan = scan
        self.ownership = ownership
        self.caddy = caddy
        self.alerts = alerts
        self.termination = termination
        self.ui = ui
        self.discovery = discovery
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case scan
        case ownership
        case caddy
        case alerts
        case termination
        case ui
        case discovery
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = LoftConfig.default
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? defaults.schemaVersion
        self.scan = try container.decodeIfPresent(ScanConfig.self, forKey: .scan) ?? defaults.scan
        self.ownership = try container.decodeIfPresent(OwnershipConfig.self, forKey: .ownership) ?? defaults.ownership
        self.caddy = try container.decodeIfPresent(CaddyConfig.self, forKey: .caddy) ?? defaults.caddy
        self.alerts = try container.decodeIfPresent(AlertRuleConfig.self, forKey: .alerts) ?? defaults.alerts
        self.termination = try container.decodeIfPresent(TerminationConfig.self, forKey: .termination)
            ?? defaults.termination
        self.ui = try container.decodeIfPresent(UIConfig.self, forKey: .ui) ?? defaults.ui
        self.discovery = try container.decodeIfPresent(DiscoveryConfig.self, forKey: .discovery) ?? defaults.discovery
    }
}
