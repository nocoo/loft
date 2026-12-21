import Foundation

public enum CLIRouter {
    private typealias SubcommandParser = @Sendable ([String], [String]) throws -> CLICommand

    private static let subcommandParsers: [String: SubcommandParser] = [
        "ls": { rest, _ in .ls(try parseList(rest)) },
        "ps": { rest, _ in .ls(try parseList(rest)) },
        "inspect": { rest, _ in try parseInspect(rest) },
        "alerts": { rest, _ in .alerts(sampleSec: try parseOptionalSample(rest)) },
        "stop": { rest, _ in .stop(try parseStop(rest)) },
        "kill": { rest, _ in try parseKill(rest) },
        "clean": { rest, _ in .clean(try parseClean(rest)) },
        "start": { rest, _ in try parseStartOrRestart(rest, isRestart: false) },
        "restart": { rest, _ in try parseStartOrRestart(rest, isRestart: true) },
        "save": { rest, _ in .save(try parseSave(rest)) },
        "add": { rest, passthrough in .add(try parseAdd(rest, passthrough: passthrough)) },
        "rm": { rest, _ in .rm(try parseRemove(rest)) },
        "promote": { rest, _ in .promote(try parsePromote(rest)) },
        "demote": { rest, _ in try parseDemote(rest) },
        "logs": { rest, _ in try parseLogs(rest) },
        "caddy": { rest, _ in try parseCaddy(rest) },
        "config": { rest, _ in try parseConfig(rest) },
        "doctor": { rest, _ in try rejectExtraArgs(rest, cmd: "doctor"); return .doctor },
        "discover": { rest, _ in .discover(directories: rest) },
        "schema": { rest, _ in .schema(target: try parseSchema(rest)) },
        "skill": { rest, _ in try rejectExtraArgs(rest, cmd: "skill"); return .skill },
        "help": { _, _ in .help }
    ]

    public static func parse(arguments: [String]) throws -> ParsedCLIInvocation {
        let splitIndex = arguments.firstIndex(of: "--")
        let headArgs = splitIndex.map { Array(arguments[..<$0]) } ?? arguments
        let passthrough = splitIndex.map { Array(arguments[($0 + 1)...]) } ?? []

        var flags = CLIGlobalFlags()
        var positionals: [String] = []
        var idx = 0
        while idx < headArgs.count {
            let arg = headArgs[idx]
            if let consumed = try consumeGlobalFlag(arg: arg, args: headArgs, idx: idx, flags: &flags) {
                idx += consumed
            } else {
                positionals.append(arg)
                idx += 1
            }
        }

        if flags.skill { return ParsedCLIInvocation(flags: flags, command: .skill, commandLabel: "skill") }
        if flags.version { return ParsedCLIInvocation(flags: flags, command: .version, commandLabel: "version") }
        if flags.help || positionals.isEmpty {
            return ParsedCLIInvocation(flags: flags, command: .help, commandLabel: "help")
        }

        let cmd = positionals[0]
        guard let parser = subcommandParsers[cmd] else {
            throw LoftError(code: .invalidArgs, message: "Unknown command '\(cmd)'. Run 'loft --help'.")
        }
        let rest = Array(positionals.dropFirst())
        let parsed = try parser(rest, passthrough)
        return ParsedCLIInvocation(flags: flags, command: parsed, commandLabel: cmd)
    }

    private static func consumeGlobalFlag(
        arg: String,
        args: [String],
        idx: Int,
        flags: inout CLIGlobalFlags
    ) throws -> Int? {
        switch arg {
        case "--json": flags.json = true; return 1
        case "--quiet", "-q": flags.quiet = true; return 1
        case "--help", "-h": flags.help = true; return 1
        case "--version": flags.version = true; return 1
        case "--skill": flags.skill = true; return 1
        case "--config-dir":
            guard idx + 1 < args.count else {
                throw LoftError(code: .invalidArgs, message: "--config-dir requires a path value.")
            }
            flags.configDir = args[idx + 1]
            return 2
        default: return nil
        }
    }

    public static func parseDurationSeconds(_ raw: String) throws -> TimeInterval {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { throw LoftError(code: .invalidArgs, message: "Empty duration.") }
        let suffix = trimmed.last
        let multiplier: Double
        let numStr: String
        switch suffix {
        case "s": multiplier = 1; numStr = String(trimmed.dropLast())
        case "m": multiplier = 60; numStr = String(trimmed.dropLast())
        case "h": multiplier = 3600; numStr = String(trimmed.dropLast())
        case "d": multiplier = 86400; numStr = String(trimmed.dropLast())
        default: multiplier = 60; numStr = trimmed
        }
        guard let value = Double(numStr), value > 0 else {
            throw LoftError(code: .invalidArgs, message: "Invalid duration '\(raw)'.")
        }
        return value * multiplier
    }

    static func parseIntFlag(_ args: [String], at idx: Int, flag: String) throws -> Int {
        guard idx + 1 < args.count, let val = Int(args[idx + 1]) else {
            throw LoftError(code: .invalidArgs, message: "\(flag) requires an integer value.")
        }
        return val
    }

    static func parseStringFlag(_ args: [String], at idx: Int, flag: String) throws -> String {
        guard idx + 1 < args.count else {
            throw LoftError(code: .invalidArgs, message: "\(flag) requires a value.")
        }
        return args[idx + 1]
    }

    static func rejectExtraArgs(_ args: [String], cmd: String) throws {
        if let first = args.first {
            throw LoftError(code: .invalidArgs, message: "Unexpected argument '\(first)' for '\(cmd)'.")
        }
    }
}
