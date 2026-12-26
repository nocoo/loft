import Foundation

private struct ServiceRegistryVersionProbe: Decodable {
    let schemaVersion: Int
}

public struct ServiceStore: Sendable {
    public let paths: ConfigPaths

    public init(paths: ConfigPaths) {
        self.paths = paths
    }

    public func load() throws -> ServiceRegistry {
        try FileLock.withLock(at: paths.registryLockURL) {
            try loadUnlocked()
        }
    }

    public func withLockedRead<T>(_ body: (ServiceRegistry) throws -> T) throws -> T {
        try FileLock.withLock(at: paths.registryLockURL) {
            let registry = try loadUnlocked()
            return try body(registry)
        }
    }

    public func save(_ registry: ServiceRegistry) throws {
        try validate(registry)
        try FileLock.withLock(at: paths.registryLockURL) {
            try ensureWritableVersion()
            try writeUnlocked(registry)
        }
    }

    public func create(_ service: ServiceDefinition) throws {
        try validateService(service)
        try FileLock.withLock(at: paths.registryLockURL) {
            var registry = try loadUnlocked()
            guard !registry.services.contains(where: { $0.id == service.id }) else {
                throw LoftError(
                    code: .invalidArgs,
                    message: "Service '\(service.id)' already exists."
                )
            }
            registry.services.append(service)
            registry.services.sort { $0.id < $1.id }
            try writeUnlocked(registry)
        }
    }

    public func upsert(_ service: ServiceDefinition) throws {
        try validateService(service)
        try FileLock.withLock(at: paths.registryLockURL) {
            var registry = try loadUnlocked()
            if let index = registry.services.firstIndex(where: { $0.id == service.id }) {
                registry.services[index] = service
            } else {
                registry.services.append(service)
                registry.services.sort { $0.id < $1.id }
            }
            try writeUnlocked(registry)
        }
    }

    public func remove(id: String) throws {
        try FileLock.withLock(at: paths.registryLockURL) {
            var registry = try loadUnlocked()
            let before = registry.services.count
            registry.services.removeAll { $0.id == id }
            guard registry.services.count != before else {
                throw LoftError(code: .notFound, message: "Service '\(id)' not found.")
            }
            try writeUnlocked(registry)
        }
    }

    public func mutate(_ transform: (inout ServiceRegistry) throws -> Void) throws -> ServiceRegistry {
        try FileLock.withLock(at: paths.registryLockURL) {
            var registry = try loadUnlocked()
            try transform(&registry)
            try validate(registry)
            try writeUnlocked(registry)
            return registry
        }
    }

    public func service(id: String) throws -> ServiceDefinition? {
        try load().services.first { $0.id == id }
    }

    public static func isValidServiceID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64 else { return false }
        let scalars = Array(id.unicodeScalars)
        guard let first = scalars.first,
              (first >= "a" && first <= "z") || (first >= "0" && first <= "9") else {
            return false
        }
        return scalars.allSatisfy {
            ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") || $0 == "-"
        }
    }

    private func ensureWritableVersion() throws {
        guard FileManager.default.fileExists(atPath: paths.servicesFile.path) else { return }
        let data = try Data(contentsOf: paths.servicesFile)
        if let probe = try? JSONDecoder().decode(ServiceRegistryVersionProbe.self, from: data),
           probe.schemaVersion > ServiceRegistry.currentSchemaVersion {
            throw LoftError(
                code: .unsupportedSchemaVersion,
                message: "Refusing to overwrite services.json with schemaVersion \(probe.schemaVersion)."
            )
        }
    }

    private func loadUnlocked() throws -> ServiceRegistry {
        guard FileManager.default.fileExists(atPath: paths.servicesFile.path) else {
            return ServiceRegistry()
        }
        let data = try Data(contentsOf: paths.servicesFile)
        do {
            let decoded = try JSONDecoder().decode(ServiceRegistry.self, from: data)
            if decoded.schemaVersion > ServiceRegistry.currentSchemaVersion {
                throw LoftError(
                    code: .unsupportedSchemaVersion,
                    message: "Unsupported services.json schemaVersion \(decoded.schemaVersion)."
                )
            }
            try validate(decoded)
            return decoded
        } catch let error as LoftError {
            throw error
        } catch {
            if let probe = try? JSONDecoder().decode(ServiceRegistryVersionProbe.self, from: data),
               probe.schemaVersion > ServiceRegistry.currentSchemaVersion {
                throw LoftError(
                    code: .unsupportedSchemaVersion,
                    message: "Unsupported services.json schemaVersion \(probe.schemaVersion)."
                )
            }
            let stamp = Int(Date().timeIntervalSince1970)
            let backup = paths.servicesFile.deletingLastPathComponent()
                .appendingPathComponent("services.json.corrupt-\(stamp)")
            if !FileManager.default.fileExists(atPath: backup.path) {
                try? FileManager.default.copyItem(at: paths.servicesFile, to: backup)
            }
            throw LoftError(
                code: .corruptRegistry,
                message: "Corrupt services.json backed up to '\(backup.lastPathComponent)'."
            )
        }
    }

    private func writeUnlocked(_ registry: ServiceRegistry) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(registry)
        try AtomicFileWriter.write(data, to: paths.servicesFile)
    }

    public func validate(_ registry: ServiceRegistry) throws {
        var seen = Set<String>()
        for svc in registry.services {
            guard seen.insert(svc.id).inserted else {
                throw LoftError(code: .invalidArgs, message: "Duplicate service id '\(svc.id)'.")
            }
            try validateService(svc)
        }
    }

    public func validateService(_ service: ServiceDefinition) throws {
        guard Self.isValidServiceID(service.id) else {
            throw LoftError(
                code: .invalidArgs,
                message: "Invalid service id '\(service.id)' (must match ^[a-z0-9][a-z0-9-]*$)."
            )
        }
        guard !service.command.isEmpty else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' command cannot be empty.")
        }
        guard !service.cwd.isEmpty else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' cwd cannot be empty.")
        }
        for port in service.expectedPorts where !(1...65535).contains(port) {
            throw LoftError(code: .invalidArgs, message: "Invalid port \(port) on service '\(service.id)'.")
        }
    }
}
