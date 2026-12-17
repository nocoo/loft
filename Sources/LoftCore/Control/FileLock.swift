import Darwin
import Foundation

public final class FileLock: @unchecked Sendable {
    public let fileDescriptor: Int32
    private var released = false

    private init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
    }

    deinit {
        release()
    }

    public static func acquire(at url: URL, blocking: Bool = true) throws -> FileLock {
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        if fd < 0 {
            throw LoftError(
                code: .runtimeError,
                message: "Unable to open lock file '\(url.path)': \(String(cString: strerror(errno)))"
            )
        }

        let op = blocking ? LOCK_EX : (LOCK_EX | LOCK_NB)
        if flock(fd, op) != 0 {
            let err = errno
            close(fd)
            if err == EWOULDBLOCK {
                throw LoftError(code: .lockBusy, message: "Lock '\(url.lastPathComponent)' is busy.")
            }
            throw LoftError(
                code: .runtimeError,
                message: "flock failed on '\(url.path)': \(String(cString: strerror(err)))"
            )
        }

        return FileLock(fileDescriptor: fd)
    }

    public func release() {
        guard !released else { return }
        released = true
        _ = flock(fileDescriptor, LOCK_UN)
        _ = close(fileDescriptor)
    }

    public static func withLock<T>(at url: URL, blocking: Bool = true, body: () throws -> T) throws -> T {
        let lock = try acquire(at: url, blocking: blocking)
        defer { lock.release() }
        return try body()
    }
}

public enum AtomicFileWriter {
    public static func write(_ data: Data, to destination: URL, permissions: mode_t? = nil) throws {
        let dir = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(destination.lastPathComponent).tmp.\(UUID().uuidString)")
        let mode: mode_t = permissions ?? 0o644
        let fd = open(tmp.path, O_CREAT | O_WRONLY | O_TRUNC | O_CLOEXEC, mode)
        guard fd >= 0 else {
            throw LoftError(
                code: .runtimeError,
                message: "Failed to open temp file '\(tmp.path)': \(String(cString: strerror(errno)))"
            )
        }
        var closed = false
        defer {
            if !closed { _ = close(fd) }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if written < 0 {
                    throw LoftError(
                        code: .runtimeError,
                        message: "Write failed for '\(tmp.path)': \(String(cString: strerror(errno)))"
                    )
                }
                offset += written
            }
        }

        if fsync(fd) != 0 {
            throw LoftError(
                code: .runtimeError,
                message: "fsync failed for '\(tmp.path)': \(String(cString: strerror(errno)))"
            )
        }
        _ = close(fd)
        closed = true

        if rename(tmp.path, destination.path) != 0 {
            _ = unlink(tmp.path)
            throw LoftError(
                code: .runtimeError,
                message: "Atomic rename failed for '\(destination.path)': \(String(cString: strerror(errno)))"
            )
        }
    }
}
