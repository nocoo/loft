import Foundation

extension CLIRouter {
    private static let listBoolFlags: [String: @Sendable (inout ListCommandOptions) -> Void] = [
        "--mine": { $0.mineOnly = true },
        "--dev": { $0.devOnly = true },
        "--managed": { $0.managedOnly = true },
        "--background": { $0.backgroundOnly = true },
        "--all": { $0.includeAll = true },
        "--alerts": { $0.alertsOnly = true },
        "--flat": { $0.flat = true },
        "--no-caddy": { $0.noCaddy = true }
    ]

    static func parseList(_ args: [String]) throws -> ListCommandOptions {
        var opts = ListCommandOptions()
        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            if let setter = listBoolFlags[arg] {
                setter(&opts)
                idx += 1
            } else if arg == "--sort" {
                let raw = try parseStringFlag(args, at: idx, flag: "--sort")
                guard let sort = CLISortOption(rawValue: raw) else {
                    throw LoftError(code: .invalidArgs, message: "Invalid --sort '\(raw)'.")
                }
                opts.sort = sort
                idx += 2
            } else if arg == "--sample" {
                opts.sampleSec = max(1, try parseIntFlag(args, at: idx, flag: "--sample"))
                idx += 2
            } else {
                throw LoftError(code: .invalidArgs, message: "Unknown ls flag '\(arg)'.")
            }
        }
        return opts
    }

    static func parseOptionalSample(_ args: [String]) throws -> Int? {
        var idx = 0
        var sample: Int?
        while idx < args.count {
            guard args[idx] == "--sample" else {
                throw LoftError(code: .invalidArgs, message: "Unknown option '\(args[idx])'.")
            }
            sample = max(1, try parseIntFlag(args, at: idx, flag: "--sample"))
            idx += 2
        }
        return sample
    }

    static func parseInspect(_ args: [String]) throws -> CLICommand {
        var target: String?
        var sample: Int?
        var idx = 0
        while idx < args.count {
            if args[idx] == "--sample" {
                sample = max(1, try parseIntFlag(args, at: idx, flag: "--sample"))
                idx += 2
            } else if !args[idx].hasPrefix("-") && target == nil {
                target = args[idx]
                idx += 1
            } else {
                throw LoftError(code: .invalidArgs, message: "Unexpected inspect argument '\(args[idx])'.")
            }
        }
        guard let target else {
            throw LoftError(code: .invalidArgs, message: "Usage: loft inspect <target> [--sample <sec>]")
        }
        return .inspect(target: target, sampleSec: sample)
    }

    static func parseStop(_ args: [String]) throws -> StopCommandOptions {
        var target: String?
        var timeout: Int?
        var singlePid: Int32?
        var dryRun = false
        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "--dry-run": dryRun = true; idx += 1
            case "--timeout": timeout = try parseIntFlag(args, at: idx, flag: "--timeout"); idx += 2
            case "--single-pid":
                singlePid = Int32(try parseIntFlag(args, at: idx, flag: "--single-pid"))
                idx += 2
            default:
                if !args[idx].hasPrefix("-") && target == nil {
                    target = args[idx]; idx += 1
                } else {
                    throw LoftError(code: .invalidArgs, message: "Unexpected stop argument '\(args[idx])'.")
                }
            }
        }
        guard let target else {
            let usage = "Usage: loft stop <target> [--timeout <sec>] [--single-pid <pid>]"
            throw LoftError(code: .invalidArgs, message: usage)
        }
        return StopCommandOptions(target: target, timeoutSec: timeout, singlePid: singlePid, dryRun: dryRun)
    }

    static func parseKill(_ args: [String]) throws -> CLICommand {
        var token: String?
        var target: String?
        var yes = false
        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "--force-token": token = try parseStringFlag(args, at: idx, flag: "--force-token"); idx += 2
            case "--yes", "-y": yes = true; idx += 1
            default:
                if !args[idx].hasPrefix("-") && target == nil {
                    target = args[idx]; idx += 1
                } else {
                    throw LoftError(code: .invalidArgs, message: "Unexpected kill argument '\(args[idx])'.")
                }
            }
        }
        guard let token, !token.isEmpty else {
            throw LoftError(code: .invalidArgs, message: "loft kill requires --force-token <token>.")
        }
        return .kill(forceToken: token, target: target, yes: yes)
    }

    static func parseClean(_ args: [String]) throws -> CleanCommandOptions {
        var opts = CleanCommandOptions()
        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "--by-uptime": opts.byUptime = true; idx += 1
            case "--dry-run": opts.dryRun = true; idx += 1
            case "--yes", "-y": opts.yes = true; idx += 1
            case "--agent-idle":
                if idx + 1 < args.count && !args[idx + 1].hasPrefix("-") {
                    opts.agentIdleSec = try parseDurationSeconds(args[idx + 1])
                    idx += 2
                } else {
                    opts.agentIdleSec = 4 * 3600
                    idx += 1
                }
            default:
                throw LoftError(code: .invalidArgs, message: "Unknown clean flag '\(args[idx])'.")
            }
        }
        guard opts.agentIdleSec != nil else {
            throw LoftError(code: .invalidArgs, message: "loft clean requires --agent-idle [duration].")
        }
        return opts
    }

    static func parseStartOrRestart(_ args: [String], isRestart: Bool) throws -> CLICommand {
        var id: String?
        var takeover = false
        for arg in args {
            if arg == "--takeover" { takeover = true } else if !arg.hasPrefix("-") && id == nil { id = arg } else {
                throw LoftError(code: .invalidArgs, message: "Unexpected argument '\(arg)'.")
            }
        }
        guard let id else {
            throw LoftError(code: .invalidArgs, message: "Service id required.")
        }
        return isRestart ? .restart(id: id, takeover: takeover) : .start(id: id, takeover: takeover)
    }

    static func parseSave(_ args: [String]) throws -> SaveServiceOptions {
        var target: String?
        var id: String?
        var name: String?
        var mode: ServiceMode = .loft
        var takeover = false
        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "--id": id = try parseStringFlag(args, at: idx, flag: "--id"); idx += 2
            case "--name": name = try parseStringFlag(args, at: idx, flag: "--name"); idx += 2
            case "--takeover": takeover = true; idx += 1
            case "--mode":
                let raw = try parseStringFlag(args, at: idx, flag: "--mode")
                guard let parsed = ServiceMode(rawValue: raw) else {
                    throw LoftError(code: .invalidArgs, message: "Invalid --mode '\(raw)'.")
                }
                mode = parsed; idx += 2
            default:
                if !args[idx].hasPrefix("-") && target == nil { target = args[idx]; idx += 1 } else {
                    throw LoftError(code: .invalidArgs, message: "Unexpected save arg '\(args[idx])'.")
                }
            }
        }
        guard let target, let id else {
            throw LoftError(code: .invalidArgs, message: "Usage: loft save <target> --id <id>")
        }
        var opts = SaveServiceOptions(target: target, id: id)
        opts.name = name
        opts.mode = mode
        opts.takeover = takeover
        return opts
    }

    static func parseAdd(_ args: [String], passthrough: [String]) throws -> AddServiceOptions {
        var opts = AddServiceOptions()
        var idx = 0
        while idx < args.count {
            idx = try consumeAddOption(args: args, idx: idx, opts: &opts)
        }
        guard !opts.id.isEmpty, !opts.cwd.isEmpty, !passthrough.isEmpty else {
            throw LoftError(
                code: .invalidArgs,
                message: "Usage: loft add --id <id> --cwd <dir> [flags] -- <cmd...>"
            )
        }
        opts.command = passthrough
        return opts
    }

    private static let addOptStringFlags: [String: @Sendable (inout AddServiceOptions, String) -> Void] = [
        "--id": { $0.id = $1 },
        "--cwd": { $0.cwd = $1 },
        "--name": { $0.name = $1 },
        "--label": { $0.label = $1 },
        "--url": { $0.url = $1 }
    ]

    private static func consumeAddOption(args: [String], idx: Int, opts: inout AddServiceOptions) throws -> Int {
        let flag = args[idx]
        if let setter = addOptStringFlags[flag] {
            setter(&opts, try parseStringFlag(args, at: idx, flag: flag))
            return idx + 2
        }
        switch flag {
        case "--mode":
            let raw = try parseStringFlag(args, at: idx, flag: "--mode")
            guard let mode = ServiceMode(rawValue: raw) else {
                throw LoftError(code: .invalidArgs, message: "Invalid --mode '\(raw)'.")
            }
            opts.mode = mode
            return idx + 2
        case "--port":
            opts.ports.append(try parseIntFlag(args, at: idx, flag: "--port"))
            return idx + 2
        case "--env":
            let raw = try parseStringFlag(args, at: idx, flag: "--env")
            let parts = raw.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { throw LoftError(code: .invalidArgs, message: "--env expects K=V.") }
            opts.env[String(parts[0])] = String(parts[1])
            return idx + 2
        default:
            throw LoftError(code: .invalidArgs, message: "Unknown add flag '\(flag)' (place command after --).")
        }
    }

    static func parseRemove(_ args: [String]) throws -> RemoveServiceOptions {
        var id: String?
        var unload = false
        var deletePlist = false
        var yes = false
        for arg in args {
            switch arg {
            case "--unload": unload = true
            case "--delete-plist": deletePlist = true
            case "--yes", "-y": yes = true
            default:
                if !arg.hasPrefix("-") && id == nil { id = arg } else {
                    throw LoftError(code: .invalidArgs, message: "Unexpected rm arg '\(arg)'.")
                }
            }
        }
        guard let id else { throw LoftError(code: .invalidArgs, message: "Usage: loft rm <id>") }
        var opts = RemoveServiceOptions(id: id)
        opts.unload = unload
        opts.deletePlist = deletePlist
        opts.yes = yes
        return opts
    }

    static func parsePromote(_ args: [String]) throws -> PromoteCommandOptions {
        var id: String?
        var label: String?
        var takeover = false
        var noStart = false
        var dryRun = false
        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "--label": label = try parseStringFlag(args, at: idx, flag: "--label"); idx += 2
            case "--takeover": takeover = true; idx += 1
            case "--no-start": noStart = true; idx += 1
            case "--dry-run": dryRun = true; idx += 1
            default:
                if !args[idx].hasPrefix("-") && id == nil { id = args[idx]; idx += 1 } else {
                    throw LoftError(code: .invalidArgs, message: "Unexpected promote arg '\(args[idx])'.")
                }
            }
        }
        guard let id else { throw LoftError(code: .invalidArgs, message: "Usage: loft promote <id>") }
        var opts = PromoteCommandOptions(id: id)
        opts.explicitLabel = label
        opts.takeover = takeover
        opts.noStart = noStart
        opts.dryRun = dryRun
        return opts
    }

    static func parseDemote(_ args: [String]) throws -> CLICommand {
        var id: String?
        var deletePlist = false
        for arg in args {
            if arg == "--delete-plist" {
                deletePlist = true
            } else if !arg.hasPrefix("-") && id == nil {
                id = arg
            } else {
                throw LoftError(code: .invalidArgs, message: "Unexpected demote arg '\(arg)'.")
            }
        }
        guard let id else { throw LoftError(code: .invalidArgs, message: "Usage: loft demote <id>") }
        return .demote(id: id, deletePlist: deletePlist)
    }

    static func parseLogs(_ args: [String]) throws -> CLICommand {
        var id: String?
        var lines = 100
        var follow = false
        var idx = 0
        while idx < args.count {
            switch args[idx] {
            case "-n", "--lines": lines = max(1, try parseIntFlag(args, at: idx, flag: args[idx])); idx += 2
            case "-f", "--follow": follow = true; idx += 1
            default:
                if !args[idx].hasPrefix("-") && id == nil { id = args[idx]; idx += 1 } else {
                    throw LoftError(code: .invalidArgs, message: "Unexpected logs arg '\(args[idx])'.")
                }
            }
        }
        guard let id else {
            throw LoftError(code: .invalidArgs, message: "Usage: loft logs <id> [-n lines] [-f]")
        }
        return .logs(id: id, lines: lines, follow: follow)
    }

    static func parseCaddy(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            throw LoftError(code: .invalidArgs, message: "Usage: loft caddy <status|routes>")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "status":
            try rejectExtraArgs(rest, cmd: "caddy status")
            return .caddyStatus
        case "routes":
            if rest.isEmpty { return .caddyRoutes(portFilter: nil) }
            if rest.count == 2 && rest[0] == "--port", let port = Int(rest[1]) {
                return .caddyRoutes(portFilter: port)
            }
            throw LoftError(code: .invalidArgs, message: "Usage: loft caddy routes [--port <p>]")
        default:
            throw LoftError(code: .invalidArgs, message: "Unknown caddy subcommand '\(sub)'.")
        }
    }

    static func parseConfig(_ args: [String]) throws -> CLICommand {
        guard let sub = args.first else {
            throw LoftError(code: .invalidArgs, message: "Usage: loft config <show|get|set|reset|path>")
        }
        let rest = Array(args.dropFirst())
        switch sub {
        case "show": try rejectExtraArgs(rest, cmd: "config show"); return .configShow
        case "path": try rejectExtraArgs(rest, cmd: "config path"); return .configPath
        case "get":
            guard rest.count == 1 else { throw LoftError(code: .invalidArgs, message: "Usage: loft config get <key>") }
            return .configGet(key: rest[0])
        case "set":
            guard rest.count == 2 else {
                throw LoftError(code: .invalidArgs, message: "Usage: loft config set <key> <value>")
            }
            return .configSet(key: rest[0], value: rest[1])
        case "reset":
            return .configReset(yes: rest.contains("--yes") || rest.contains("-y"))
        default:
            throw LoftError(code: .invalidArgs, message: "Unknown config subcommand '\(sub)'.")
        }
    }

    static func parseSchema(_ args: [String]) throws -> String {
        if args.isEmpty { return "output" }
        if args.count == 2 && args[0] == "--target" { return args[1] }
        throw LoftError(code: .invalidArgs, message: "Usage: loft schema [--target config|services|output]")
    }
}
