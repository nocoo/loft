import Foundation

private struct SchemaVersionProbe: Decodable {
    let schemaVersion: Int
}

public struct ConfigStore: Sendable {
    public let paths: ConfigPaths

    public init(paths: ConfigPaths) {
        self.paths = paths
    }

    public func load() throws -> LoftConfig {
        try FileLock.withLock(at: paths.registryLockURL) {
            try loadUnlocked()
        }
    }

    public func save(_ config: LoftConfig) throws {
        try validate(config)
        try FileLock.withLock(at: paths.registryLockURL) {
            try ensureWritableSchemaVersion()
            try writeUnlocked(config)
        }
    }

    public func reset() throws -> LoftConfig {
        try FileLock.withLock(at: paths.registryLockURL) {
            try ensureWritableSchemaVersion()
            let fresh = LoftConfig.default
            try writeUnlocked(fresh)
            return fresh
        }
    }

    public func getValue(key: String) throws -> String {
        let config = try load()
        return try ConfigKeyCodec.get(key: key, from: config)
    }

    public func setValue(key: String, rawValue: String) throws -> LoftConfig {
        try FileLock.withLock(at: paths.registryLockURL) {
            var config = try loadUnlocked()
            try ConfigKeyCodec.set(key: key, rawValue: rawValue, into: &config)
            try validate(config)
            try writeUnlocked(config)
            return config
        }
    }

    private func ensureWritableSchemaVersion() throws {
        guard FileManager.default.fileExists(atPath: paths.configFile.path) else { return }
        let data = try Data(contentsOf: paths.configFile)
        if let probe = try? JSONDecoder().decode(SchemaVersionProbe.self, from: data),
           probe.schemaVersion > LoftConfig.currentSchemaVersion {
            throw LoftError(
                code: .unsupportedSchemaVersion,
                message: "Refusing to overwrite config.json with newer schemaVersion \(probe.schemaVersion)."
            )
        }
    }

    private func loadUnlocked() throws -> LoftConfig {
        guard FileManager.default.fileExists(atPath: paths.configFile.path) else {
            return LoftConfig.default
        }
        let data = try Data(contentsOf: paths.configFile)
        if let probe = try? JSONDecoder().decode(SchemaVersionProbe.self, from: data) {
            if probe.schemaVersion > LoftConfig.currentSchemaVersion {
                throw LoftError(
                    code: .unsupportedSchemaVersion,
                    message: "Unsupported config.json schemaVersion \(probe.schemaVersion); upgrade loft."
                )
            }
            if probe.schemaVersion < 1 {
                throw LoftError(
                    code: .corruptRegistry,
                    message: "Invalid config.json schemaVersion \(probe.schemaVersion)."
                )
            }
        }
        do {
            let decoded = try JSONDecoder().decode(LoftConfig.self, from: data)
            try validate(decoded)
            return decoded
        } catch let error as LoftError {
            throw error
        } catch {
            let backup = try backupCorruptFile(at: paths.configFile)
            throw LoftError(
                code: .corruptRegistry,
                message: "Corrupt config.json backed up to '\(backup.lastPathComponent)': \(error.localizedDescription)"
            )
        }
    }

    private func writeUnlocked(_ config: LoftConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try AtomicFileWriter.write(data, to: paths.configFile)
    }

    private func backupCorruptFile(at url: URL) throws -> URL {
        let stamp = Int(Date().timeIntervalSince1970)
        let backup = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).corrupt-\(stamp)")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try FileManager.default.copyItem(at: url, to: backup)
        }
        return backup
    }

    public func validate(_ config: LoftConfig) throws {
        try validateIntervals(config)
        try validateAlerts(config)
        try validateUI(config)
        guard !config.ownership.defaultLaunchdPrefix.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw LoftError(code: .invalidArgs, message: "ownership.defaultLaunchdPrefix cannot be empty.")
        }
        if config.caddy.enabled, URL(string: config.caddy.adminURL)?.scheme == nil {
            throw LoftError(code: .invalidArgs, message: "caddy.adminURL must be a valid URL.")
        }
    }

    private func validateIntervals(_ config: LoftConfig) throws {
        guard (2...300).contains(config.scan.backgroundIntervalSec) else {
            throw LoftError(code: .invalidArgs, message: "scan.backgroundIntervalSec must be 2..300.")
        }
        guard (1...60).contains(config.scan.foregroundIntervalSec) else {
            throw LoftError(code: .invalidArgs, message: "scan.foregroundIntervalSec must be 1..60.")
        }
        guard (5...600).contains(config.caddy.routeRefreshSec) else {
            throw LoftError(code: .invalidArgs, message: "caddy.routeRefreshSec must be 5..600.")
        }
        guard (1...30).contains(config.termination.gracefulTimeoutSec) else {
            throw LoftError(code: .invalidArgs, message: "termination.gracefulTimeoutSec must be 1..30.")
        }
    }

    private func validateAlerts(_ config: LoftConfig) throws {
        guard config.alerts.memoryWarnMB >= 256 else {
            throw LoftError(code: .invalidArgs, message: "alerts.memoryWarnMB must be >= 256.")
        }
        guard config.alerts.memoryCriticalMB >= config.alerts.memoryWarnMB else {
            throw LoftError(
                code: .invalidArgs,
                message: "alerts.memoryCriticalMB must be >= alerts.memoryWarnMB."
            )
        }
        guard (10.0...1000.0).contains(config.alerts.cpuWarnPercent) else {
            throw LoftError(code: .invalidArgs, message: "alerts.cpuWarnPercent must be 10..1000.")
        }
        guard (5...600).contains(config.alerts.cpuSustainedSec) else {
            throw LoftError(code: .invalidArgs, message: "alerts.cpuSustainedSec must be 5..600.")
        }
        guard config.alerts.agentIdleWarnMinutes >= 5 else {
            throw LoftError(code: .invalidArgs, message: "alerts.agentIdleWarnMinutes must be >= 5.")
        }
        guard (1...1440).contains(config.alerts.notifyCooldownMinutes) else {
            throw LoftError(code: .invalidArgs, message: "alerts.notifyCooldownMinutes must be 1..1440.")
        }
    }

    private func validateUI(_ config: LoftConfig) throws {
        guard (100...20_000).contains(config.ui.logBufferLines) else {
            throw LoftError(code: .invalidArgs, message: "ui.logBufferLines must be 100..20000.")
        }
        guard (65_536...20_971_520).contains(config.ui.logBufferMaxBytes) else {
            throw LoftError(code: .invalidArgs, message: "ui.logBufferMaxBytes must be 65536..20971520.")
        }
    }
}

private enum ConfigKeyCodec {
    static func get(key: String, from config: LoftConfig) throws -> String {
        let getters: [String: (LoftConfig) -> String] = [
            "scan.backgroundIntervalSec": { "\($0.scan.backgroundIntervalSec)" },
            "scan.foregroundIntervalSec": { "\($0.scan.foregroundIntervalSec)" },
            "scan.includeSystemPorts": { "\($0.scan.includeSystemPorts)" },
            "scan.showNonListeningManaged": { "\($0.scan.showNonListeningManaged)" },
            "ownership.projectRoots": { encodeJSON($0.ownership.projectRoots) },
            "ownership.ownLaunchdPrefixes": { encodeJSON($0.ownership.ownLaunchdPrefixes) },
            "ownership.defaultLaunchdPrefix": { $0.ownership.defaultLaunchdPrefix },
            "ownership.launchers": { encodeJSON($0.ownership.launchers) },
            "ownership.codingAgents": { encodeJSON($0.ownership.codingAgents) },
            "ownership.loginPathOverride": { $0.ownership.loginPathOverride ?? "null" },
            "caddy.enabled": { "\($0.caddy.enabled)" },
            "caddy.adminURL": { $0.caddy.adminURL },
            "caddy.routeRefreshSec": { "\($0.caddy.routeRefreshSec)" },
            "alerts.memoryWarnMB": { "\($0.alerts.memoryWarnMB)" },
            "alerts.memoryCriticalMB": { "\($0.alerts.memoryCriticalMB)" },
            "alerts.cpuWarnPercent": { "\($0.alerts.cpuWarnPercent)" },
            "alerts.cpuSustainedSec": { "\($0.alerts.cpuSustainedSec)" },
            "alerts.agentIdleWarnMinutes": { "\($0.alerts.agentIdleWarnMinutes)" },
            "alerts.desktopNotifications": { "\($0.alerts.desktopNotifications)" },
            "alerts.notifyCooldownMinutes": { "\($0.alerts.notifyCooldownMinutes)" },
            "termination.gracefulTimeoutSec": { "\($0.termination.gracefulTimeoutSec)" },
            "termination.requireForceConfirm": { "\($0.termination.requireForceConfirm)" },
            "termination.protectAppsAndSystem": { "\($0.termination.protectAppsAndSystem)" },
            "termination.onQuitManagedPolicy": { $0.termination.onQuitManagedPolicy.rawValue },
            "ui.menuBarFormat": { $0.ui.menuBarFormat.rawValue },
            "ui.launchAtLogin": { "\($0.ui.launchAtLogin)" },
            "ui.defaultSort": { $0.ui.defaultSort.rawValue },
            "ui.logBufferLines": { "\($0.ui.logBufferLines)" },
            "ui.logBufferMaxBytes": { "\($0.ui.logBufferMaxBytes)" },
            "ui.autoFetchHexlyIcons": { "\($0.ui.autoFetchHexlyIcons)" },
            "discovery.enabled": { "\($0.discovery.enabled)" },
            "discovery.scanDirectories": { encodeJSON($0.discovery.scanDirectories) },
            "discovery.ignoredDirectories": { encodeJSON($0.discovery.ignoredDirectories) }
        ]
        guard let getter = getters[key] else {
            throw LoftError(code: .invalidArgs, message: "Unknown config key '\(key)'.")
        }
        return getter(config)
    }

    static func set(key: String, rawValue: String, into config: inout LoftConfig) throws {
        if let handler = setters[key] {
            try handler(rawValue, &config)
            return
        }
        throw LoftError(code: .invalidArgs, message: "Unknown config key '\(key)'.")
    }

    private typealias Setter = @Sendable (String, inout LoftConfig) throws -> Void

    private static let setters: [String: Setter] = [
        "scan.backgroundIntervalSec": { val, cfg in
            cfg.scan.backgroundIntervalSec = try parseInt(val, key: "scan.backgroundIntervalSec")
        },
        "scan.foregroundIntervalSec": { val, cfg in
            cfg.scan.foregroundIntervalSec = try parseInt(val, key: "scan.foregroundIntervalSec")
        },
        "scan.includeSystemPorts": { val, cfg in
            cfg.scan.includeSystemPorts = try parseBool(val, key: "scan.includeSystemPorts")
        },
        "scan.showNonListeningManaged": { val, cfg in
            cfg.scan.showNonListeningManaged = try parseBool(val, key: "scan.showNonListeningManaged")
        },
        "ownership.projectRoots": { val, cfg in
            cfg.ownership.projectRoots = try parseStringArray(val, key: "ownership.projectRoots")
        },
        "ownership.ownLaunchdPrefixes": { val, cfg in
            cfg.ownership.ownLaunchdPrefixes = try parseStringArray(val, key: "ownership.ownLaunchdPrefixes")
        },
        "ownership.defaultLaunchdPrefix": { val, cfg in cfg.ownership.defaultLaunchdPrefix = val },
        "ownership.launchers": { val, cfg in
            cfg.ownership.launchers = try parseStringArray(val, key: "ownership.launchers")
        },
        "ownership.codingAgents": { val, cfg in
            cfg.ownership.codingAgents = try parseStringArray(val, key: "ownership.codingAgents")
        },
        "ownership.loginPathOverride": { val, cfg in
            cfg.ownership.loginPathOverride = val == "null" ? nil : val
        },
        "caddy.enabled": { val, cfg in
            cfg.caddy.enabled = try parseBool(val, key: "caddy.enabled")
        },
        "caddy.adminURL": { val, cfg in cfg.caddy.adminURL = val },
        "caddy.routeRefreshSec": { val, cfg in
            cfg.caddy.routeRefreshSec = try parseInt(val, key: "caddy.routeRefreshSec")
        },
        "alerts.memoryWarnMB": { val, cfg in
            cfg.alerts.memoryWarnMB = try parseInt(val, key: "alerts.memoryWarnMB")
        },
        "alerts.memoryCriticalMB": { val, cfg in
            cfg.alerts.memoryCriticalMB = try parseInt(val, key: "alerts.memoryCriticalMB")
        },
        "alerts.cpuWarnPercent": { val, cfg in
            cfg.alerts.cpuWarnPercent = try parseDouble(val, key: "alerts.cpuWarnPercent")
        },
        "alerts.cpuSustainedSec": { val, cfg in
            cfg.alerts.cpuSustainedSec = try parseInt(val, key: "alerts.cpuSustainedSec")
        },
        "alerts.agentIdleWarnMinutes": { val, cfg in
            cfg.alerts.agentIdleWarnMinutes = try parseInt(val, key: "alerts.agentIdleWarnMinutes")
        },
        "alerts.desktopNotifications": { val, cfg in
            cfg.alerts.desktopNotifications = try parseBool(val, key: "alerts.desktopNotifications")
        },
        "alerts.notifyCooldownMinutes": { val, cfg in
            cfg.alerts.notifyCooldownMinutes = try parseInt(val, key: "alerts.notifyCooldownMinutes")
        },
        "termination.gracefulTimeoutSec": { val, cfg in
            cfg.termination.gracefulTimeoutSec = try parseInt(val, key: "termination.gracefulTimeoutSec")
        },
        "termination.requireForceConfirm": { val, cfg in
            cfg.termination.requireForceConfirm = try parseBool(val, key: "termination.requireForceConfirm")
        },
        "termination.protectAppsAndSystem": { val, cfg in
            cfg.termination.protectAppsAndSystem = try parseBool(val, key: "termination.protectAppsAndSystem")
        },
        "termination.onQuitManagedPolicy": { val, cfg in
            guard let policy = QuitManagedPolicy(rawValue: val) else {
                throw LoftError(code: .invalidArgs, message: "Invalid QuitManagedPolicy '\(val)'.")
            }
            cfg.termination.onQuitManagedPolicy = policy
        },
        "ui.menuBarFormat": { val, cfg in
            guard let format = MenuBarFormat(rawValue: val) else {
                throw LoftError(code: .invalidArgs, message: "Invalid MenuBarFormat '\(val)'.")
            }
            cfg.ui.menuBarFormat = format
        },
        "ui.launchAtLogin": { val, cfg in
            cfg.ui.launchAtLogin = try parseBool(val, key: "ui.launchAtLogin")
        },
        "ui.defaultSort": { val, cfg in
            guard let sort = SortOption(rawValue: val) else {
                throw LoftError(code: .invalidArgs, message: "Invalid SortOption '\(val)'.")
            }
            cfg.ui.defaultSort = sort
        },
        "ui.logBufferLines": { val, cfg in
            cfg.ui.logBufferLines = try parseInt(val, key: "ui.logBufferLines")
        },
        "ui.logBufferMaxBytes": { val, cfg in
            cfg.ui.logBufferMaxBytes = try parseInt(val, key: "ui.logBufferMaxBytes")
        },
        "ui.autoFetchHexlyIcons": { val, cfg in
            cfg.ui.autoFetchHexlyIcons = try parseBool(val, key: "ui.autoFetchHexlyIcons")
        },
        "discovery.enabled": { val, cfg in
            cfg.discovery.enabled = try parseBool(val, key: "discovery.enabled")
        },
        "discovery.scanDirectories": { val, cfg in
            cfg.discovery.scanDirectories = try parseStringArray(val, key: "discovery.scanDirectories")
        },
        "discovery.ignoredDirectories": { val, cfg in
            cfg.discovery.ignoredDirectories = try parseStringArray(val, key: "discovery.ignoredDirectories")
        }
    ]

    private static func parseInt(_ raw: String, key: String) throws -> Int {
        guard let value = Int(raw) else {
            throw LoftError(code: .invalidArgs, message: "Expected integer for '\(key)', got '\(raw)'.")
        }
        return value
    }

    private static func parseDouble(_ raw: String, key: String) throws -> Double {
        guard let value = Double(raw) else {
            throw LoftError(code: .invalidArgs, message: "Expected number for '\(key)', got '\(raw)'.")
        }
        return value
    }

    private static func parseBool(_ raw: String, key: String) throws -> Bool {
        switch raw.lowercased() {
        case "true": return true
        case "false": return false
        default:
            throw LoftError(code: .invalidArgs, message: "Expected true/false for '\(key)', got '\(raw)'.")
        }
    }

    private static func parseStringArray(_ raw: String, key: String) throws -> [String] {
        guard let data = raw.data(using: .utf8),
              let array = try? JSONDecoder().decode([String].self, from: data) else {
            throw LoftError(code: .invalidArgs, message: "Expected JSON string array for '\(key)'.")
        }
        return array
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let text = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return text
    }
}
