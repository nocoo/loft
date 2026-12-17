import Darwin
import Foundation

public typealias ControlRequestHandler = @Sendable (ControlRequest) async -> ControlResponse

public final class ControlSocketServer: @unchecked Sendable {
    private let paths: ConfigPaths
    private let tracker: ControlRequestTracker
    private let handler: ControlRequestHandler
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var appLock: FileLock?
    private var running = false
    private var acceptQueue: DispatchQueue?

    public init(
        paths: ConfigPaths,
        tracker: ControlRequestTracker = ControlRequestTracker(),
        handler: @escaping ControlRequestHandler
    ) {
        self.paths = paths
        self.tracker = tracker
        self.handler = handler
    }

    deinit {
        stop()
    }

    public func start() async throws {
        let socketPath = try paths.validatedSocketPath()
        let acquiredLock = try FileLock.acquire(at: paths.appLockURL, blocking: false)
        var lockKept = false
        defer {
            if !lockKept { acquiredLock.release() }
        }

        if FileManager.default.fileExists(atPath: socketPath) {
            if await ControlSocketClient(paths: paths).ping() {
                throw LoftError(
                    code: .lockBusy,
                    message: "Another LoftApp instance is already listening on '\(socketPath)'."
                )
            }
            _ = unlink(socketPath)
        }

        let (addr, len) = try UnixSocketWire.makeAddress(path: socketPath)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw LoftError(code: .runtimeError, message: "socket() failed: \(String(cString: strerror(errno)))")
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)

        var mutableAddr = addr
        let bindRC = withUnsafePointer(to: &mutableAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, len)
            }
        }
        guard bindRC == 0 else {
            _ = close(fd)
            throw LoftError(code: .runtimeError, message: "bind() failed: \(String(cString: strerror(errno)))")
        }
        _ = chmod(socketPath, 0o600)
        guard Darwin.listen(fd, 16) == 0 else {
            _ = close(fd)
            _ = unlink(socketPath)
            throw LoftError(code: .runtimeError, message: "listen() failed: \(String(cString: strerror(errno)))")
        }

        let queue = DispatchQueue(label: "com.nocoo.loft.socket.accept", qos: .userInitiated)
        activateServer(fd: fd, heldLock: acquiredLock, queue: queue)
        lockKept = true

        queue.async { [weak self] in
            self?.acceptLoop(listenFD: fd)
        }
    }

    private func activateServer(fd: Int32, heldLock: FileLock, queue: DispatchQueue) {
        lock.lock()
        self.listenFD = fd
        self.appLock = heldLock
        self.running = true
        self.acceptQueue = queue
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        let fd = listenFD
        let heldLock = appLock
        listenFD = -1
        appLock = nil
        running = false
        lock.unlock()

        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
            _ = close(fd)
            _ = unlink(paths.socketURL.path)
        }
        heldLock?.release()
    }

    private func acceptLoop(listenFD: Int32) {
        while isRunning {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            UnixSocketWire.setNoSigPipe(fd: clientFD)
            _ = fcntl(clientFD, F_SETFD, FD_CLOEXEC)
            Task.detached { [weak self] in
                await self?.handleConnection(clientFD: clientFD)
            }
        }
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func handleConnection(clientFD: Int32) async {
        defer { _ = close(clientFD) }
        guard let reqData = try? UnixSocketWire.readLine(from: clientFD), !reqData.isEmpty,
              let request = try? JSONDecoder().decode(ControlRequest.self, from: reqData) else {
            let errResp = ControlResponse(
                requestId: "unknown",
                ok: false,
                status: .failed,
                errorCode: LoftErrorCode.invalidArgs.rawValue,
                errorMessage: "Malformed control socket request."
            )
            if let encoded = try? JSONEncoder().encode(errResp) {
                try? UnixSocketWire.writeLine(encoded, to: clientFD)
            }
            return
        }

        let response = await dispatch(request: request)
        if let encoded = try? JSONEncoder().encode(response) {
            try? UnixSocketWire.writeLine(encoded, to: clientFD)
        }
    }

    private func dispatch(request: ControlRequest) async -> ControlResponse {
        if request.method == "ping" {
            return ControlResponse(requestId: request.requestId, ok: true, status: .completed, payload: "pong")
        }
        if request.method == "request.status" {
            let queryId = request.params["requestId"] ?? ""
            return tracker.status(for: queryId)
        }
        tracker.markPending(requestId: request.requestId)
        let response = await handler(request)
        tracker.recordFinal(response)
        return response
    }
}
