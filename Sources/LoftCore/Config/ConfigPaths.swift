import Foundation

public struct ConfigPaths: Sendable, Codable, Equatable {
    public static let maxSunPathUTF8Bytes = 103

    public let configDir: URL
    public let logDir: URL
    public let globalLaunchdLockDir: URL
    public let userLaunchAgentsDir: URL
    public let isCustomProfile: Bool

    public var configFile: URL { configDir.appendingPathComponent("config.json") }
    public var servicesFile: URL { configDir.appendingPathComponent("services.json") }
    public var socketURL: URL { configDir.appendingPathComponent("loft.sock") }
    public var locksDir: URL { configDir.appendingPathComponent("locks") }
    public var runtimeDir: URL { configDir.appendingPathComponent("runtime") }
    public var tokensDir: URL { configDir.appendingPathComponent("tokens") }
    public var archiveDir: URL { configDir.appendingPathComponent("archive") }
    public var iconsDir: URL { configDir.appendingPathComponent("icons") }
    public var registryLockURL: URL { locksDir.appendingPathComponent("registry.lock") }
    public var appLockURL: URL { locksDir.appendingPathComponent("app.lock") }
    public var tokensLockURL: URL { locksDir.appendingPathComponent("tokens.lock") }

    public func serviceLockURL(for id: String) -> URL {
        locksDir.appendingPathComponent("service-\(Self.sanitizeFilename(id)).lock")
    }

    public func launchdLockURL(forLabel label: String) -> URL {
        globalLaunchdLockDir.appendingPathComponent("launchd-\(Self.sanitizeFilename(label)).lock")
    }

    public func launchdOwnerMarkerURL(forLabel label: String) -> URL {
        globalLaunchdLockDir.appendingPathComponent("owner-\(Self.sanitizeFilename(label)).json")
    }

    public func pidStateURL(for id: String) -> URL {
        runtimeDir.appendingPathComponent("\(Self.sanitizeFilename(id)).pid.json")
    }

    public func pidGenerationURL(for id: String) -> URL {
        runtimeDir.appendingPathComponent("\(Self.sanitizeFilename(id)).gen")
    }

    public func transitionURL(for id: String) -> URL {
        runtimeDir.appendingPathComponent("transition-\(Self.sanitizeFilename(id)).json")
    }

    public func modeALogURL(for id: String) -> URL {
        logDir.appendingPathComponent("\(Self.sanitizeFilename(id)).log")
    }

    public func launchdLogURL(for id: String) -> URL {
        logDir.appendingPathComponent("\(Self.sanitizeFilename(id)).launchd.log")
    }

    public func iconFileURL(for slug: String, ext: String) -> URL {
        iconsDir.appendingPathComponent("\(Self.sanitizeFilename(slug)).\(Self.sanitizeFilename(ext))")
    }

    public func validatedSocketPath() throws -> String {
        let path = socketURL.path
        let byteCount = path.utf8.count
        guard byteCount <= Self.maxSunPathUTF8Bytes else {
            throw LoftError(
                code: .socketPathTooLong,
                message: "Socket path '\(path)' is \(byteCount) UTF-8 bytes (max \(Self.maxSunPathUTF8Bytes)). "
                    + "Use a shorter --config-dir."
            )
        }
        return path
    }

    public func pathReport() -> [String: String] {
        [
            "configDir": configDir.path,
            "configFile": configFile.path,
            "servicesFile": servicesFile.path,
            "logDir": logDir.path,
            "socketPath": socketURL.path,
            "socketPathUTF8Bytes": "\(socketURL.path.utf8.count)",
            "runtimeDir": runtimeDir.path,
            "locksDir": locksDir.path,
            "globalLaunchdLockDir": globalLaunchdLockDir.path,
            "tokensDir": tokensDir.path,
            "archiveDir": archiveDir.path
        ]
    }

    public static func resolve(
        cliConfigDir: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) throws -> ConfigPaths {
        let homeURL = URL(fileURLWithPath: homeDirectory, isDirectory: true)
        let defaultRoot = homeURL
            .appendingPathComponent("Library/Application Support/Loft", isDirectory: true)
        let defaultLogs = homeURL.appendingPathComponent("Library/Logs/Loft", isDirectory: true)
        let globalLocks = defaultRoot.appendingPathComponent("global-locks", isDirectory: true)
        let launchAgents = homeURL.appendingPathComponent("Library/LaunchAgents", isDirectory: true)

        let rawOverride = cliConfigDir?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? environment["LOFT_CONFIG_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rawOverride, !rawOverride.isEmpty {
            let expanded = expandTilde(rawOverride, homeDirectory: homeDirectory)
            let customURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
            return ConfigPaths(
                configDir: customURL,
                logDir: customURL.appendingPathComponent("logs", isDirectory: true),
                globalLaunchdLockDir: globalLocks,
                userLaunchAgentsDir: launchAgents,
                isCustomProfile: true
            )
        }

        return ConfigPaths(
            configDir: defaultRoot,
            logDir: defaultLogs,
            globalLaunchdLockDir: globalLocks,
            userLaunchAgentsDir: launchAgents,
            isCustomProfile: false
        )
    }

    public static func expandTilde(_ path: String, homeDirectory: String) -> String {
        if path == "~" { return homeDirectory }
        if path.hasPrefix("~/") {
            return homeDirectory + String(path.dropFirst())
        }
        return path
    }

    public static func sanitizeFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        return String(raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
    }
}
