import Darwin
import Foundation

public enum ControlRequestStatus: String, Sendable, Codable, Equatable {
    case pending
    case completed
    case failed
    case unknown
}

public struct ControlRequest: Sendable, Codable, Equatable {
    public let requestId: String
    public let method: String
    public let params: [String: String]

    public init(
        requestId: String = UUID().uuidString.lowercased(),
        method: String,
        params: [String: String] = [:]
    ) {
        self.requestId = requestId
        self.method = method
        self.params = params
    }
}

public struct ControlResponse: Sendable, Codable, Equatable {
    public let requestId: String
    public let ok: Bool
    public let status: ControlRequestStatus
    public let payload: String?
    public let errorCode: String?
    public let errorMessage: String?

    public init(
        requestId: String,
        ok: Bool,
        status: ControlRequestStatus,
        payload: String? = nil,
        errorCode: String? = nil,
        errorMessage: String? = nil
    ) {
        self.requestId = requestId
        self.ok = ok
        self.status = status
        self.payload = payload
        self.errorCode = errorCode
        self.errorMessage = errorMessage
    }
}

public final class ControlRequestTracker: @unchecked Sendable {
    public let maxCompletedCapacity: Int
    private let lock = NSLock()
    private var records: [String: ControlResponse] = [:]
    private var completedOrder: [String] = []

    public init(maxCompletedCapacity: Int = 100) {
        self.maxCompletedCapacity = max(1, maxCompletedCapacity)
    }

    public func markPending(requestId: String) {
        lock.lock()
        defer { lock.unlock() }
        records[requestId] = ControlResponse(requestId: requestId, ok: true, status: .pending)
    }

    public func recordFinal(_ response: ControlResponse) {
        lock.lock()
        defer { lock.unlock() }
        records[response.requestId] = response
        completedOrder.removeAll { $0 == response.requestId }
        completedOrder.append(response.requestId)
        while completedOrder.count > maxCompletedCapacity {
            let evicted = completedOrder.removeFirst()
            records.removeValue(forKey: evicted)
        }
    }

    public func status(for requestId: String) -> ControlResponse {
        lock.lock()
        defer { lock.unlock() }
        if let hit = records[requestId] {
            return hit
        }
        return ControlResponse(
            requestId: requestId,
            ok: false,
            status: .unknown,
            errorCode: LoftErrorCode.indeterminate.rawValue,
            errorMessage: "Request '\(requestId)' is unknown."
        )
    }
}

public enum UnixSocketWire {
    public static func makeAddress(path: String) throws -> (addr: sockaddr_un, length: socklen_t) {
        let utf8 = Array(path.utf8)
        guard utf8.count <= ConfigPaths.maxSunPathUTF8Bytes else {
            throw LoftError(
                code: .socketPathTooLong,
                message: "Socket path '\(path)' exceeds \(ConfigPaths.maxSunPathUTF8Bytes) UTF-8 bytes."
            )
        }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard utf8.count + 1 <= maxLen else {
            throw LoftError(code: .socketPathTooLong, message: "Socket path exceeds sun_path buffer.")
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: maxLen) { buf in
                buf.initialize(repeating: 0, count: maxLen)
                for (index, byte) in utf8.enumerated() {
                    buf[index] = byte
                }
            }
        }
        guard let sunPathOffset = MemoryLayout<sockaddr_un>.offset(of: \.sun_path) else {
            throw LoftError(code: .runtimeError, message: "Unable to resolve sun_path offset.")
        }
        let len = socklen_t(sunPathOffset + utf8.count + 1)
        return (addr, len)
    }

    public static func setNoSigPipe(fd: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    public static func setTimeout(fd: Int32, seconds: TimeInterval) {
        let whole = Int(seconds)
        let micros = Int32((seconds - Double(whole)) * 1_000_000)
        var tv = timeval(tv_sec: whole, tv_usec: micros)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    public static func writeLine(_ data: Data, to fd: Int32) throws {
        var framed = data
        framed.append(0x0A)
        try framed.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let wrote = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if wrote < 0 {
                    throw LoftError(
                        code: .runtimeError,
                        message: "Socket write failed: \(String(cString: strerror(errno)))"
                    )
                }
                offset += wrote
            }
        }
    }

    public static func readLine(from fd: Int32, maxBytes: Int = 4 * 1024 * 1024) throws -> Data {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while buffer.count < maxBytes {
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0 {
                throw LoftError(
                    code: .runtimeError,
                    message: "Socket read failed: \(String(cString: strerror(errno)))"
                )
            }
            if count == 0 {
                break
            }
            if let newlineIdx = chunk[0..<count].firstIndex(of: 0x0A) {
                buffer.append(contentsOf: chunk[0..<newlineIdx])
                return buffer
            }
            buffer.append(contentsOf: chunk[0..<count])
        }
        return buffer
    }
}

public protocol SocketRPCClient: Sendable {
    func send(
        request: ControlRequest,
        isMutation: Bool,
        gracefulTimeoutSec: Int
    ) async throws -> ControlResponse
    func ping() async -> Bool
}

public struct ControlSocketClient: SocketRPCClient {
    private let paths: ConfigPaths
    private let clock: any ClockProviding

    public init(paths: ConfigPaths, clock: any ClockProviding = SystemClock()) {
        self.paths = paths
        self.clock = clock
    }

    public static func controlTimeoutSec(gracefulTimeoutSec: Int) -> TimeInterval {
        TimeInterval(max(15, gracefulTimeoutSec + 10))
    }

    public func ping() async -> Bool {
        let req = ControlRequest(method: "ping")
        guard let res = try? sendOnce(request: req, timeoutSec: 3.0) else { return false }
        return res.ok
    }

    public func send(
        request: ControlRequest,
        isMutation: Bool,
        gracefulTimeoutSec: Int = 3
    ) async throws -> ControlResponse {
        let timeout = isMutation ? Self.controlTimeoutSec(gracefulTimeoutSec: gracefulTimeoutSec) : 3.0
        do {
            return try sendOnce(request: request, timeoutSec: timeout)
        } catch let err as LoftError {
            guard isMutation, err.code == .runtimeError else { throw err }
            return try await pollRequestStatusAfterDisconnect(requestId: request.requestId, timeoutSec: timeout)
        }
    }

    private func pollRequestStatusAfterDisconnect(
        requestId: String,
        timeoutSec: TimeInterval
    ) async throws -> ControlResponse {
        let deadlineNs = clock.nowUptimeNs() + UInt64(timeoutSec * 1_000_000_000)
        while clock.nowUptimeNs() < deadlineNs {
            let statusReq = ControlRequest(method: "request.status", params: ["requestId": requestId])
            guard let response = try? sendOnce(request: statusReq, timeoutSec: 3.0) else {
                throw LoftError(
                    code: .indeterminate,
                    message: "Lost connection to LoftApp; status of request '\(requestId)' is indeterminate."
                )
            }
            switch response.status {
            case .completed, .failed:
                return response
            case .pending:
                try await clock.sleep(nanoseconds: 250_000_000)
            case .unknown:
                throw LoftError(
                    code: .indeterminate,
                    message: "LoftApp reported request '\(requestId)' as unknown."
                )
            }
        }
        throw LoftError(code: .indeterminate, message: "Timed out waiting for request '\(requestId)'.")
    }

    private func sendOnce(request: ControlRequest, timeoutSec: TimeInterval) throws -> ControlResponse {
        let socketPath = try paths.validatedSocketPath()
        let (addr, len) = try UnixSocketWire.makeAddress(path: socketPath)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw LoftError(code: .runtimeError, message: "socket() failed: \(String(cString: strerror(errno)))")
        }
        defer { _ = close(fd) }
        UnixSocketWire.setNoSigPipe(fd: fd)
        UnixSocketWire.setTimeout(fd: fd, seconds: timeoutSec)

        var mutableAddr = addr
        let connectRC = withUnsafePointer(to: &mutableAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, len)
            }
        }
        guard connectRC == 0 else {
            throw LoftError(
                code: .runtimeError,
                message: "Cannot connect to '\(socketPath)': \(String(cString: strerror(errno)))"
            )
        }

        let payload = try JSONEncoder().encode(request)
        try UnixSocketWire.writeLine(payload, to: fd)
        let lineData = try UnixSocketWire.readLine(from: fd)
        guard !lineData.isEmpty else {
            throw LoftError(code: .runtimeError, message: "Empty response from Loft socket.")
        }
        return try JSONDecoder().decode(ControlResponse.self, from: lineData)
    }
}
