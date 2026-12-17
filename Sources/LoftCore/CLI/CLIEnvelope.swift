import Foundation

public struct CLIErrorBody: Sendable, Codable, Equatable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct CLIEmptyData: Sendable, Codable, Equatable {
    public init() {}
}

public struct CLIEnvelope<T: Encodable>: Encodable {
    public let ok: Bool
    public let command: String
    public let generatedAt: Date
    public let data: T?
    public let error: CLIErrorBody?

    public init(
        ok: Bool,
        command: String,
        generatedAt: Date = Date(),
        data: T?,
        error: CLIErrorBody? = nil
    ) {
        self.ok = ok
        self.command = command
        self.generatedAt = generatedAt
        self.data = data
        self.error = error
    }
}

public struct CLIExecutionResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum CLIJSON {
    public static func makeEncoder(pretty: Bool = true) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys]
        if pretty { formatting.insert(.prettyPrinted) }
        encoder.outputFormatting = formatting
        return encoder
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    public static func encodeEnvelope<T: Encodable>(
        command: String,
        data: T,
        date: Date = Date(),
        pretty: Bool = true
    ) -> String {
        let envelope = CLIEnvelope(ok: true, command: command, generatedAt: date, data: data, error: nil)
        guard let encoded = try? makeEncoder(pretty: pretty).encode(envelope),
              let text = String(data: encoded, encoding: .utf8) else {
            return "{}"
        }
        return text + "\n"
    }

    public static func encodeError(
        command: String,
        error: LoftError,
        date: Date = Date()
    ) -> String {
        let body = CLIErrorBody(code: error.code.rawValue, message: error.message)
        let envelope: CLIEnvelope<CLIEmptyData> = CLIEnvelope(
            ok: false,
            command: command,
            generatedAt: date,
            data: nil,
            error: body
        )
        guard let encoded = try? makeEncoder(pretty: true).encode(envelope),
              let text = String(data: encoded, encoding: .utf8) else {
            return "{}"
        }
        return text + "\n"
    }

    public static func formatBytes(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / (1024 * 1024)
        if mb >= 1024 {
            return String(format: "%.1f GB", mb / 1024)
        }
        return String(format: "%.0f MB", mb)
    }
}
