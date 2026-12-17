import Darwin
import Foundation

public struct StopLease: Sendable, Equatable {
    public let serviceId: String
    public let generation: Int
    public let pid: Int32
    public let startTimeEpochUs: Int64

    public init(serviceId: String, generation: Int, pid: Int32, startTimeEpochUs: Int64) {
        self.serviceId = serviceId
        self.generation = generation
        self.pid = pid
        self.startTimeEpochUs = startTimeEpochUs
    }
}

public struct SpawnRequest: Sendable, Equatable {
    public let executablePath: String
    public let arguments: [String]
    public let cwd: String
    public let environment: [String: String]
    public let logPath: String

    public init(
        executablePath: String,
        arguments: [String],
        cwd: String,
        environment: [String: String],
        logPath: String
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.cwd = cwd
        self.environment = environment
        self.logPath = logPath
    }
}

public protocol ProcessSpawning: Sendable {
    func spawn(request: SpawnRequest) throws -> Int32
}

public struct PosixProcessSpawner: ProcessSpawning {
    public init() {}

    public func spawn(request: SpawnRequest) throws -> Int32 {
        let logDir = URL(fileURLWithPath: request.logPath).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)

        var fileActions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }

        posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(
            &fileActions,
            STDOUT_FILENO,
            request.logPath,
            O_WRONLY | O_CREAT | O_APPEND,
            0o644
        )
        posix_spawn_file_actions_adddup2(&fileActions, STDOUT_FILENO, STDERR_FILENO)
        posix_spawn_file_actions_addchdir_np(&fileActions, request.cwd)

        var attrs: posix_spawnattr_t?
        posix_spawnattr_init(&attrs)
        defer { posix_spawnattr_destroy(&attrs) }
        var emptyMask = sigset_t()
        sigemptyset(&emptyMask)
        posix_spawnattr_setsigmask(&attrs, &emptyMask)
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        posix_spawnattr_setsigdefault(&attrs, &defaultSignals)
        let flags = Int16(
            POSIX_SPAWN_SETPGROUP
                | POSIX_SPAWN_CLOEXEC_DEFAULT
                | POSIX_SPAWN_SETSIGMASK
                | POSIX_SPAWN_SETSIGDEF
        )
        posix_spawnattr_setflags(&attrs, flags)
        posix_spawnattr_setpgroup(&attrs, 0)

        let argv = makeCStringArray(request.arguments)
        let envStrings = request.environment.map { "\($0.key)=\($0.value)" }.sorted()
        let envp = makeCStringArray(envStrings)
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var childPID: pid_t = 0
        let rc = posix_spawn(&childPID, request.executablePath, &fileActions, &attrs, argv, envp)
        guard rc == 0 else {
            throw LoftError(
                code: .runtimeError,
                message: "posix_spawn failed for '\(request.executablePath)': \(String(cString: strerror(rc)))"
            )
        }
        return childPID
    }

    private func makeCStringArray(_ items: [String]) -> [UnsafeMutablePointer<CChar>?] {
        items.map { strdup($0) } + [nil]
    }
}

public struct LogTailResult: Sendable, Codable, Equatable {
    public let lines: [String]
    public let nextOffset: UInt64
    public let truncatedByBytes: Bool

    public init(lines: [String], nextOffset: UInt64, truncatedByBytes: Bool) {
        self.lines = lines
        self.nextOffset = nextOffset
        self.truncatedByBytes = truncatedByBytes
    }
}

public struct PidClearOutcome: Sendable, Equatable {
    public let cleared: Bool
    public let wasStopping: Bool

    public init(cleared: Bool, wasStopping: Bool) {
        self.cleared = cleared
        self.wasStopping = wasStopping
    }
}

public struct ManagedProcessRunner: Sendable {
    public static let maxRotatedLogBytes: UInt64 = 10 * 1024 * 1024

    private let paths: ConfigPaths
    private let spawner: any ProcessSpawning
    private let pathResolver: any ShellPathResolving
    private let identityChecker: any ProcessIdentityChecking
    private let clock: any ClockProviding
    private let childWatcher: (any ChildProcessWatching)?

    public init(
        paths: ConfigPaths,
        spawner: any ProcessSpawning = PosixProcessSpawner(),
        pathResolver: any ShellPathResolving = ShellPathResolver(),
        identityChecker: any ProcessIdentityChecking = SystemProcessSignalAdapter(),
        clock: any ClockProviding = SystemClock(),
        childWatcher: (any ChildProcessWatching)? = nil
    ) {
        self.paths = paths
        self.spawner = spawner
        self.pathResolver = pathResolver
        self.identityChecker = identityChecker
        self.clock = clock
        self.childWatcher = childWatcher
    }

    public func readPidState(serviceId: String) throws -> RuntimePidState? {
        let url = paths.pidStateURL(for: serviceId)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(RuntimePidState.self, from: data)
    }

    @discardableResult
    public func markStopping(serviceId: String, matchingTrees: [ProcessTree]? = nil) throws -> StopLease? {
        try FileLock.withLock(at: paths.serviceLockURL(for: serviceId)) {
            guard var current = try readPidState(serviceId: serviceId),
                  current.state == .running || current.state == .stopping,
                  let pid = current.pid,
                  let startTime = current.startTimeEpochUs else {
                return nil
            }
            if let trees = matchingTrees,
               !trees.contains(where: { $0.root.pid == pid && $0.root.startTimeEpochUs == startTime }) {
                return nil
            }
            current.state = .stopping
            try writePidState(current, serviceId: serviceId)
            return StopLease(
                serviceId: serviceId,
                generation: current.generation,
                pid: pid,
                startTimeEpochUs: startTime
            )
        }
    }

    public func restoreRunningIfStopping(lease: StopLease) throws {
        try FileLock.withLock(at: paths.serviceLockURL(for: lease.serviceId)) {
            guard var current = try readPidState(serviceId: lease.serviceId),
                  current.state == .stopping,
                  current.generation == lease.generation,
                  current.pid == lease.pid,
                  current.startTimeEpochUs == lease.startTimeEpochUs else {
                return
            }
            if let live = identityChecker.liveIdentity(pid: lease.pid),
               live.startTimeEpochUs == lease.startTimeEpochUs {
                current.state = .running
                try writePidState(current, serviceId: lease.serviceId)
            } else {
                try? FileManager.default.removeItem(at: paths.pidStateURL(for: lease.serviceId))
            }
        }
    }

    public func finalizeStopping(lease: StopLease?, stopped: Bool) {
        guard let lease else { return }
        if stopped {
            try? FileLock.withLock(at: paths.serviceLockURL(for: lease.serviceId)) {
                guard let current = try? readPidState(serviceId: lease.serviceId),
                      current.state == .stopping,
                      current.generation == lease.generation,
                      current.pid == lease.pid,
                      current.startTimeEpochUs == lease.startTimeEpochUs,
                      identityChecker.liveIdentity(pid: lease.pid)?.startTimeEpochUs != lease.startTimeEpochUs else {
                    return
                }
                try? FileManager.default.removeItem(at: paths.pidStateURL(for: lease.serviceId))
            }
        } else {
            try? restoreRunningIfStopping(lease: lease)
        }
    }

    public func clearPidStateOutcomeIfGenerationMatches(serviceId: String, generation: Int) throws -> PidClearOutcome {
        try FileLock.withLock(at: paths.serviceLockURL(for: serviceId)) {
            guard let current = try readPidState(serviceId: serviceId), current.generation == generation else {
                return PidClearOutcome(cleared: false, wasStopping: false)
            }
            let wasStopping = current.state == .stopping
            try? FileManager.default.removeItem(at: paths.pidStateURL(for: serviceId))
            return PidClearOutcome(cleared: true, wasStopping: wasStopping)
        }
    }

    public func clearPidStateIfGenerationMatches(serviceId: String, generation: Int) throws -> Bool {
        try clearPidStateOutcomeIfGenerationMatches(serviceId: serviceId, generation: generation).cleared
    }

    public func start(
        service: ServiceDefinition,
        config: LoftConfig,
        owner: String = "cli"
    ) throws -> RuntimePidState {
        guard service.mode == .loft else {
            throw LoftError(code: .invalidArgs, message: "ManagedProcessRunner only starts Mode A (.loft) services.")
        }
        guard let cmd0 = service.command.first, !cmd0.isEmpty else {
            throw LoftError(code: .invalidArgs, message: "Service '\(service.id)' has empty command.")
        }
        let effPath = pathResolver.effectivePath(override: config.ownership.loginPathOverride)
        guard let exePath = pathResolver.resolveExecutable(cmd0, path: effPath, cwd: service.cwd) else {
            throw LoftError(code: .notFound, message: "Executable '\(cmd0)' not found in PATH.")
        }
        guard FileManager.default.fileExists(atPath: service.cwd) else {
            throw LoftError(code: .notFound, message: "Working directory '\(service.cwd)' does not exist.")
        }

        return try FileLock.withLock(at: paths.serviceLockURL(for: service.id)) {
            let previous = try readPidState(serviceId: service.id)
            if let previous, previous.state == .running || previous.state == .stopping,
               let oldPID = previous.pid, let live = identityChecker.liveIdentity(pid: oldPID),
               live.startTimeEpochUs == previous.startTimeEpochUs {
                let verb = previous.state == .stopping ? "still stopping" : "already running"
                throw LoftError(
                    code: .invalidArgs,
                    message: "Service '\(service.id)' is \(verb) (pid \(oldPID))."
                )
            }
            let logURL = paths.modeALogURL(for: service.id)
            try rotateStoppedLogIfNeeded(at: logURL)
            let generation = try nextGeneration(serviceId: service.id, previous: previous)
            return try launchAndRecordPidState(
                service: service,
                spec: LaunchSpec(
                    exePath: exePath,
                    effPath: effPath,
                    logURL: logURL,
                    generation: generation,
                    owner: owner
                )
            )
        }
    }

    private struct LaunchSpec {
        let exePath: String
        let effPath: String
        let logURL: URL
        let generation: Int
        let owner: String
    }

    private func launchAndRecordPidState(service: ServiceDefinition, spec: LaunchSpec) throws -> RuntimePidState {
        let operationId = UUID().uuidString.lowercased()
        let starting = RuntimePidState(
            serviceId: service.id,
            state: .starting,
            operationId: operationId,
            owner: spec.owner,
            logPath: spec.logURL.path,
            generation: spec.generation,
            startedAtEpochSec: clock.nowDate().timeIntervalSince1970
        )
        try writePidState(starting, serviceId: service.id)

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = spec.effPath
        for (key, value) in service.env {
            env[key] = value
        }
        let request = SpawnRequest(
            executablePath: spec.exePath,
            arguments: [spec.exePath] + Array(service.command.dropFirst()),
            cwd: service.cwd,
            environment: env,
            logPath: spec.logURL.path
        )
        let childPID: Int32
        do {
            childPID = try spawner.spawn(request: request)
        } catch {
            clearStartingPlaceholder(serviceId: service.id, operationId: operationId)
            throw error
        }
        let liveStart = identityChecker.liveIdentity(pid: childPID)?.startTimeEpochUs
            ?? Int64(clock.nowDate().timeIntervalSince1970 * 1_000_000)

        let running = RuntimePidState(
            serviceId: service.id,
            state: .running,
            operationId: operationId,
            pid: childPID,
            pgid: childPID,
            executablePath: spec.exePath,
            startTimeEpochUs: liveStart,
            owner: spec.owner,
            logPath: spec.logURL.path,
            generation: spec.generation,
            startedAtEpochSec: clock.nowDate().timeIntervalSince1970
        )
        try writePidState(running, serviceId: service.id)
        if spec.owner == "app" {
            childWatcher?.watch(service: service, pidState: running, runner: self)
        }
        return running
    }

    private func clearStartingPlaceholder(serviceId: String, operationId: String) {
        if let current = try? readPidState(serviceId: serviceId),
           current.state == .starting,
           current.operationId == operationId {
            try? FileManager.default.removeItem(at: paths.pidStateURL(for: serviceId))
        }
    }

    public func rotateStoppedLogIfNeeded(at logURL: URL) throws {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
              let size = attrs[.size] as? UInt64,
              size > Self.maxRotatedLogBytes else {
            return
        }
        let backup1 = logURL.appendingPathExtension("1")
        let backup2 = logURL.appendingPathExtension("2")
        if FileManager.default.fileExists(atPath: backup2.path) {
            try FileManager.default.removeItem(at: backup2)
        }
        if FileManager.default.fileExists(atPath: backup1.path) {
            try FileManager.default.moveItem(at: backup1, to: backup2)
        }
        try FileManager.default.moveItem(at: logURL, to: backup1)
    }

    public static func readLogTail(
        logURL: URL,
        maxLines: Int = 100,
        maxBytes: Int = 2_097_152
    ) throws -> LogTailResult {
        guard FileManager.default.fileExists(atPath: logURL.path) else {
            return LogTailResult(lines: [], nextOffset: 0, truncatedByBytes: false)
        }
        let handle = try FileHandle(forReadingFrom: logURL)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        let byteCap = UInt64(max(1, maxBytes))
        let startOffset = fileSize > byteCap ? (fileSize - byteCap) : 0
        try handle.seek(toOffset: startOffset)
        let data = handle.readDataToEndOfFile()
        let text = String(data: data, encoding: .utf8) ?? ""
        var rawLines = text.components(separatedBy: .newlines)
        if startOffset > 0, rawLines.count > 1 {
            rawLines.removeFirst()
        }
        if rawLines.last?.isEmpty == true {
            rawLines.removeLast()
        }
        let bounded = rawLines.count > maxLines ? Array(rawLines.suffix(maxLines)) : rawLines
        return LogTailResult(lines: bounded, nextOffset: fileSize, truncatedByBytes: fileSize > byteCap)
    }

    private func nextGeneration(serviceId: String, previous: RuntimePidState?) throws -> Int {
        let genURL = paths.pidGenerationURL(for: serviceId)
        let persisted = (try? String(contentsOf: genURL, encoding: .utf8))
            .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
        let next = max(persisted, previous?.generation ?? 0) + 1
        try AtomicFileWriter.write(Data("\(next)\n".utf8), to: genURL, permissions: 0o600)
        return next
    }

    private func writePidState(_ state: RuntimePidState, serviceId: String) throws {
        let data = try JSONEncoder().encode(state)
        try AtomicFileWriter.write(data, to: paths.pidStateURL(for: serviceId), permissions: 0o600)
    }
}
