import Darwin
import Foundation

public enum LaunchdAvailability: String, Sendable, Codable, Equatable {
    case available
    case unavailable
}

public struct LaunchdJobInfo: Sendable, Codable, Equatable {
    public let label: String
    public let pid: Int32?
    public let isLoaded: Bool
    public let plistPath: String?
    public let workingDirectory: String?
    public let programArguments: [String]
    public let hasKeepAlive: Bool
    public let hasRunAtLoad: Bool
    public let isApplicationGUI: Bool
    public let standardOutPath: String?
    public let standardErrorPath: String?

    public init(
        label: String,
        pid: Int32? = nil,
        isLoaded: Bool = false,
        plistPath: String? = nil,
        workingDirectory: String? = nil,
        programArguments: [String] = [],
        hasKeepAlive: Bool = false,
        hasRunAtLoad: Bool = false,
        isApplicationGUI: Bool = false,
        standardOutPath: String? = nil,
        standardErrorPath: String? = nil
    ) {
        self.label = label
        self.pid = pid
        self.isLoaded = isLoaded
        self.plistPath = plistPath
        self.workingDirectory = workingDirectory
        self.programArguments = programArguments
        self.hasKeepAlive = hasKeepAlive
        self.hasRunAtLoad = hasRunAtLoad
        self.isApplicationGUI = isApplicationGUI
        self.standardOutPath = standardOutPath
        self.standardErrorPath = standardErrorPath
    }
}

public struct LaunchdSnapshot: Sendable, Equatable {
    public let availability: LaunchdAvailability
    public let jobsByPID: [Int32: LaunchdJobInfo]
    public let jobsByLabel: [String: LaunchdJobInfo]
    public let updatedAt: Date

    public init(
        availability: LaunchdAvailability,
        jobsByPID: [Int32: LaunchdJobInfo],
        jobsByLabel: [String: LaunchdJobInfo],
        updatedAt: Date = Date()
    ) {
        self.availability = availability
        self.jobsByPID = jobsByPID
        self.jobsByLabel = jobsByLabel
        self.updatedAt = updatedAt
    }

    public func isLoaded(label: String) -> Bool {
        jobsByLabel[label]?.isLoaded == true
    }
}

public struct CommandOutput: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public protocol LaunchctlExecuting: Sendable {
    func run(arguments: [String], timeoutSec: TimeInterval) -> Result<CommandOutput, LoftError>
}

public struct SystemLaunchctlExecutor: LaunchctlExecuting {
    private static let launchctlURL = URL(fileURLWithPath: "/bin/launchctl")

    public init() {}

    public func run(arguments: [String], timeoutSec: TimeInterval = 2.0) -> Result<CommandOutput, LoftError> {
        let proc = Process()
        proc.executableURL = Self.launchctlURL
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let exited = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in exited.signal() }

        do {
            try proc.run()
        } catch {
            return .failure(LoftError(code: .runtimeError, message: "launchctl failed: \(error.localizedDescription)"))
        }

        let outBox = DrainBox()
        let errBox = DrainBox()
        let drained = DispatchGroup()
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            outBox.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            errBox.data = errPipe.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }

        if exited.wait(timeout: .now() + timeoutSec) == .timedOut {
            proc.terminate()
            _ = exited.wait(timeout: .now() + 0.5)
            return .failure(LoftError(code: .runtimeError, message: "launchctl timed out"))
        }
        guard drained.wait(timeout: .now() + 1.0) == .success else {
            return .failure(LoftError(code: .runtimeError, message: "launchctl output drain timed out"))
        }
        return .success(CommandOutput(
            exitCode: proc.terminationStatus,
            stdout: String(data: outBox.data, encoding: .utf8) ?? "",
            stderr: String(data: errBox.data, encoding: .utf8) ?? ""
        ))
    }
}

private final class DrainBox: @unchecked Sendable {
    var data = Data()
}

public final class LaunchdInspector: @unchecked Sendable {
    public struct ListRow: Sendable, Equatable {
        public let label: String
        public let pid: Int32?
        public let isApplicationGUI: Bool
    }

    public struct PrintProperties: Sendable, Equatable {
        public let hasKeepAlive: Bool
        public let hasRunAtLoad: Bool
    }

    private let executor: any LaunchctlExecuting
    private let launchAgentsDir: URL
    private let uid: UInt32
    private let cacheLock = NSLock()
    private var cachedDirMtimeSec: Int64?
    private var cachedDirMtimeNsec: Int64?
    private var cachedPlistJobs: [String: LaunchdJobInfo] = [:]
    private var printPropsCache: [PrintCacheKey: PrintProperties] = [:]

    private struct PrintCacheKey: Hashable {
        let label: String
        let pid: Int32
    }

    public init(
        executor: any LaunchctlExecuting = SystemLaunchctlExecutor(),
        launchAgentsDir: URL,
        uid: UInt32 = getuid()
    ) {
        self.executor = executor
        self.launchAgentsDir = launchAgentsDir
        self.uid = uid
    }

    public func refresh(queryPrintForRunning: Bool = true) -> LaunchdSnapshot {
        autoreleasepool {
            refreshSnapshot(queryPrintForRunning: queryPrintForRunning)
        }
    }

    public static let systemLabelPrefixes = ["com.apple.", "com.openssh."]

    public static func isSystemLabel(_ label: String) -> Bool {
        systemLabelPrefixes.contains { label.hasPrefix($0) }
    }

    private static func shouldQueryPrint(row: ListRow, existing: LaunchdJobInfo?) -> Bool {
        guard row.pid != nil, !row.isApplicationGUI else { return false }
        if isSystemLabel(row.label) { return false }
        guard let existing else { return true }
        return !existing.hasKeepAlive && !existing.hasRunAtLoad
    }

    private func refreshSnapshot(queryPrintForRunning: Bool) -> LaunchdSnapshot {
        let plistJobs = scanPlistFilesCached()
        guard case let .success(listResult) = executor.run(arguments: ["list"], timeoutSec: 2.0),
              listResult.exitCode == 0 else {
            return LaunchdSnapshot(availability: .unavailable, jobsByPID: [:], jobsByLabel: plistJobs)
        }

        let rows = Self.parseLaunchctlListAll(listResult.stdout)
        let fetchedProps = queryPrintForRunning
            ? fetchMissingPrintProperties(rows: rows, plistJobs: plistJobs)
            : [:]
        var byPID: [Int32: LaunchdJobInfo] = [:]
        byPID.reserveCapacity(rows.count)
        var byLabel = plistJobs
        byLabel.reserveCapacity(rows.count + plistJobs.count)

        for row in rows {
            let existing = byLabel[row.label]
            if row.pid == nil && existing == nil && Self.isSystemLabel(row.label) {
                continue
            }
            let fetched = row.pid.flatMap { fetchedProps[PrintCacheKey(label: row.label, pid: $0)] }
            let keepAlive = (existing?.hasKeepAlive ?? false) || (fetched?.hasKeepAlive ?? false)
            let runAtLoad = (existing?.hasRunAtLoad ?? false) || (fetched?.hasRunAtLoad ?? false)
            let merged = LaunchdJobInfo(
                label: row.label,
                pid: row.pid,
                isLoaded: true,
                plistPath: existing?.plistPath,
                workingDirectory: existing?.workingDirectory,
                programArguments: existing?.programArguments ?? [],
                hasKeepAlive: keepAlive,
                hasRunAtLoad: runAtLoad,
                isApplicationGUI: row.isApplicationGUI,
                standardOutPath: existing?.standardOutPath,
                standardErrorPath: existing?.standardErrorPath
            )
            byLabel[row.label] = merged
            if let pid = row.pid {
                byPID[pid] = merged
            }
        }
        return LaunchdSnapshot(availability: .available, jobsByPID: byPID, jobsByLabel: byLabel)
    }

    private final class PrintResultsBox: @unchecked Sendable {
        private let lock = NSLock()
        var entries: [PrintCacheKey: PrintProperties] = [:]

        func set(_ key: PrintCacheKey, value: PrintProperties) {
            lock.lock()
            entries[key] = value
            lock.unlock()
        }
    }

    private func fetchMissingPrintProperties(
        rows: [ListRow],
        plistJobs: [String: LaunchdJobInfo]
    ) -> [PrintCacheKey: PrintProperties] {
        var needed: [PrintCacheKey] = []
        var activeKeys = Set<PrintCacheKey>()
        var result: [PrintCacheKey: PrintProperties] = [:]

        cacheLock.lock()
        for row in rows {
            guard let pid = row.pid, Self.shouldQueryPrint(row: row, existing: plistJobs[row.label]) else { continue }
            let key = PrintCacheKey(label: row.label, pid: pid)
            activeKeys.insert(key)
            if let cached = printPropsCache[key] {
                result[key] = cached
            } else {
                needed.append(key)
            }
        }
        printPropsCache = printPropsCache.filter { activeKeys.contains($0.key) }
        cacheLock.unlock()

        guard !needed.isEmpty else { return result }
        let pending = needed
        let box = PrintResultsBox()
        DispatchQueue.concurrentPerform(iterations: pending.count) { idx in
            let key = pending[idx]
            guard case let .success(printOut) = executor.run(
                arguments: ["print", "gui/\(uid)/\(key.label)"],
                timeoutSec: 1.0
            ), printOut.exitCode == 0 else { return }
            box.set(key, value: Self.parseLaunchctlPrintProperties(printOut.stdout))
        }
        cacheLock.lock()
        for (key, props) in box.entries {
            printPropsCache[key] = props
            result[key] = props
        }
        cacheLock.unlock()
        return result
    }

    public static func parseLaunchctlList(_ output: String) -> [Int32: ListRow] {
        var result: [Int32: ListRow] = [:]
        for row in parseLaunchctlListAll(output) {
            if let pid = row.pid {
                result[pid] = row
            }
        }
        return result
    }

    public static func parseLaunchctlListAll(_ output: String) -> [ListRow] {
        var rows: [ListRow] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", maxSplits: 2)
            guard fields.count == 3 else { continue }
            let label = String(fields[2])
            if label == "Label" { continue }
            let pid = Int32(fields[0]).flatMap { $0 > 0 ? $0 : nil }
            let isApp = label.hasPrefix("application.")
            rows.append(ListRow(label: label, pid: pid, isApplicationGUI: isApp))
        }
        return rows
    }

    public static func parseLaunchctlPrintProperties(_ output: String) -> PrintProperties {
        for line in output.split(whereSeparator: \.isNewline) {
            guard line.hasPrefix("\tproperties = ") else { continue }
            let tokens = line.dropFirst("\tproperties = ".count)
                .split(separator: "|")
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            return PrintProperties(
                hasKeepAlive: tokens.contains("keepalive"),
                hasRunAtLoad: tokens.contains("runatload")
            )
        }
        return PrintProperties(hasKeepAlive: false, hasRunAtLoad: false)
    }

    public static func parsePlistData(_ data: Data, path: String) -> LaunchdJobInfo? {
        guard let plist = try? PropertyListSerialization.propertyList(
            from: data, options: [], format: nil
        ) as? [String: Any],
              let label = plist["Label"] as? String, !label.isEmpty else {
            return nil
        }
        let args = plist["ProgramArguments"] as? [String]
            ?? (plist["Program"] as? String).map { [$0] }
            ?? []
        let keepAlive: Bool = {
            if let flag = plist["KeepAlive"] as? Bool { return flag }
            if let dict = plist["KeepAlive"] as? [String: Any] { return !dict.isEmpty }
            return false
        }()
        let runAtLoad = plist["RunAtLoad"] as? Bool ?? false
        return LaunchdJobInfo(
            label: label,
            pid: nil,
            plistPath: path,
            workingDirectory: plist["WorkingDirectory"] as? String,
            programArguments: args,
            hasKeepAlive: keepAlive,
            hasRunAtLoad: runAtLoad,
            isApplicationGUI: false,
            standardOutPath: plist["StandardOutPath"] as? String,
            standardErrorPath: plist["StandardErrorPath"] as? String
        )
    }

    private func scanPlistFilesCached() -> [String: LaunchdJobInfo] {
        var st = stat()
        guard stat(launchAgentsDir.path, &st) == 0 else {
            cacheLock.lock()
            cachedDirMtimeSec = nil
            cachedDirMtimeNsec = nil
            cachedPlistJobs = [:]
            cacheLock.unlock()
            return [:]
        }
        let sec = Int64(st.st_mtimespec.tv_sec)
        let nsec = Int64(st.st_mtimespec.tv_nsec)
        cacheLock.lock()
        if cachedDirMtimeSec == sec && cachedDirMtimeNsec == nsec {
            let hit = cachedPlistJobs
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()

        let scanned = scanPlistFiles()
        cacheLock.lock()
        cachedDirMtimeSec = sec
        cachedDirMtimeNsec = nsec
        cachedPlistJobs = scanned
        cacheLock.unlock()
        return scanned
    }

    private func scanPlistFiles() -> [String: LaunchdJobInfo] {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: launchAgentsDir, includingPropertiesForKeys: nil
        ) else {
            return [:]
        }
        var map: [String: LaunchdJobInfo] = [:]
        for file in files where file.pathExtension == "plist" {
            if let data = try? Data(contentsOf: file),
               let info = Self.parsePlistData(data, path: file.path) {
                map[info.label] = info
            }
        }
        return map
    }
}
