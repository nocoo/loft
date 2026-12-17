import Foundation

public enum LoftErrorCode: String, Sendable, Codable, Equatable {
    case notFound = "NOT_FOUND"
    case runtimeError = "RUNTIME_ERROR"
    case indeterminate = "INDETERMINATE"
    case portReassigned = "PORT_REASSIGNED"
    case invalidArgs = "INVALID_ARGS"
    case ambiguousTarget = "AMBIGUOUS_TARGET"
    case insufficientHistory = "INSUFFICIENT_HISTORY"
    case socketPathTooLong = "SOCKET_PATH_TOO_LONG"
    case labelConflict = "LABEL_CONFLICT"
    case unsupportedSchemaVersion = "UNSUPPORTED_SCHEMA_VERSION"
    case corruptRegistry = "CORRUPT_REGISTRY"
    case targetProtected = "TARGET_PROTECTED"
    case gracefulTimeout = "GRACEFUL_TIMEOUT"
    case portConflict = "PORT_CONFLICT"
    case lockBusy = "LOCK_BUSY"
}

public struct LoftError: Error, LocalizedError, Sendable, Equatable {
    public let code: LoftErrorCode
    public let message: String
    public let exitCode: Int32

    public init(code: LoftErrorCode, message: String, exitCode: Int32? = nil) {
        self.code = code
        self.message = message
        self.exitCode = exitCode ?? Self.defaultExitCode(for: code)
    }

    public var errorDescription: String? { message }

    public static func defaultExitCode(for code: LoftErrorCode) -> Int32 {
        switch code {
        case .notFound, .runtimeError, .indeterminate, .portReassigned, .lockBusy:
            return 1
        case .invalidArgs, .ambiguousTarget, .insufficientHistory,
             .socketPathTooLong, .labelConflict, .unsupportedSchemaVersion, .corruptRegistry:
            return 2
        case .targetProtected:
            return 3
        case .gracefulTimeout:
            return 4
        case .portConflict:
            return 5
        }
    }
}
