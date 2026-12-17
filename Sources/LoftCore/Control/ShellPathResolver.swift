import Foundation

public protocol ShellExecuting: Sendable {
    func runLoginShellPath(shell: String, timeoutSec: TimeInterval) -> String?
}

public struct SystemShellExecutor: ShellExecuting {
    public init() {}

    private final class ShellDrainBox: @unchecked Sendable {
        var data = Data()
    }

    public func runLoginShellPath(shell: String, timeoutSec: TimeInterval) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-lc", "printf \"%s\" \"$PATH\""]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }

        let box = ShellDrainBox()
        let drained = DispatchGroup()
        drained.enter()
        DispatchQueue.global(qos: .utility).async {
            box.data = outPipe.fileHandleForReading.readDataToEndOfFile()
            drained.leave()
        }
        if exited.wait(timeout: .now() + timeoutSec) == .timedOut {
            process.terminate()
            _ = exited.wait(timeout: .now() + 0.5)
            return nil
        }
        guard drained.wait(timeout: .now() + 1.0) == .success else { return nil }
        guard process.terminationStatus == 0 else { return nil }
        let raw = String(data: box.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }
}

public protocol ShellPathResolving: Sendable {
    func effectivePath(override: String?) -> String
    func resolveExecutable(_ command: String, path: String, cwd: String?) -> String?
}

public final class ShellPathResolver: ShellPathResolving, @unchecked Sendable {
    private let executor: any ShellExecuting
    private let environment: [String: String]
    private let homeDirectory: String
    private let fileExists: @Sendable (String) -> Bool
    private let isExecutable: @Sendable (String) -> Bool
    private let lock = NSLock()
    private var cachedShellPath: String?

    public init(
        executor: any ShellExecuting = SystemShellExecutor(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        fileExists: @escaping @Sendable (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) {
        self.executor = executor
        self.environment = environment
        self.homeDirectory = homeDirectory
        self.fileExists = fileExists
        self.isExecutable = isExecutable
    }

    public func effectivePath(override: String?) -> String {
        if let override, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return Self.deduplicatedPath(override)
        }
        lock.lock()
        let cached = cachedShellPath
        lock.unlock()
        if let cached { return cached }

        let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let shellOut = executor.runLoginShellPath(shell: shell, timeoutSec: 2.0)
        let fallbackSegments = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(homeDirectory)/.bun/bin",
            "\(homeDirectory)/.local/bin",
            environment["PATH"] ?? "",
            "/usr/bin:/bin:/usr/sbin:/sbin"
        ].filter { !$0.isEmpty }
        let combined = [shellOut, fallbackSegments.joined(separator: ":")]
            .compactMap { $0 }
            .joined(separator: ":")
        let normalized = Self.deduplicatedPath(combined)

        lock.lock()
        cachedShellPath = normalized
        lock.unlock()
        return normalized
    }

    public func resolveExecutable(_ command: String, path: String, cwd: String? = nil) -> String? {
        guard !command.isEmpty else { return nil }
        if command.contains("/") {
            let candidate: String
            if command.hasPrefix("/") {
                candidate = command
            } else if let cwd {
                candidate = URL(fileURLWithPath: cwd).appendingPathComponent(command).standardizedFileURL.path
            } else {
                candidate = URL(fileURLWithPath: command).standardizedFileURL.path
            }
            return (fileExists(candidate) && isExecutable(candidate)) ? candidate : nil
        }

        for dir in path.split(separator: ":").map(String.init) where !dir.isEmpty {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(command).path
            if fileExists(candidate) && isExecutable(candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func deduplicatedPath(_ raw: String) -> String {
        var seen = Set<String>()
        var result: [String] = []
        for entry in raw.split(separator: ":").map(String.init) where !entry.isEmpty {
            if seen.insert(entry).inserted {
                result.append(entry)
            }
        }
        return result.joined(separator: ":")
    }
}
