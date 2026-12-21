import Foundation

public enum CLIOutputFormatter {
    public static let helpText = """
    loft — macOS local port, process-tree & dual-mode service manager

    Usage:
      loft <command> [options] [--json] [--config-dir <path>] [-q|--quiet]

    Inspection & Monitoring:
      ls | ps [--mine|--dev|--managed|--background|--all|--alerts] [--sort mem|cpu|port|age] [--flat]
      inspect <target> [--sample <sec>]
      alerts [--sample <sec>]
      discover [dir...]
      caddy status | routes [--port <p>]

    Process Safety & Cleanup:
      stop <target> [--timeout <sec>] [--single-pid <pid>] [--dry-run]
      kill --force-token <token> [<target>] [--yes]
      clean --agent-idle [duration] [--by-uptime] [--dry-run] [--yes]

    Dual-Mode Services (loft / launchd):
      start <id> [--takeover]       restart <id> [--takeover]
      save <target> --id <id>       add --id <id> --cwd <dir> [flags] -- <cmd...>
      rm <id> [--unload]            promote <id> [--label <l>] [--no-start] [--dry-run]
      demote <id> [--delete-plist]  logs <id> [-n <lines>] [-f]

    Config & Introspection:
      config show | get <key> | set <key> <val> | reset [--yes] | path
      doctor | schema [--target config|services|output] | --skill | --version

    Agent? Run: loft --skill
    """

    public static func formatList(groups: [ServiceGroup], caddy: CaddyStatus, flat: Bool) -> String {
        if groups.isEmpty {
            return "No matching listening processes or managed services.\n"
        }
        var lines: [String] = []
        for group in groups {
            let ports = group.listeningSockets.map { ":\($0.port)" }.joined(separator: " ")
            let mem = CLIJSON.formatBytes(group.totalFootprintBytes)
            let stateTag = group.serviceState.map { " [\($0.rawValue)]" } ?? ""
            lines.append("[\(group.section.rawValue)] \(group.title)\(stateTag) \(mem) \(ports)")
            if flat {
                for tree in group.trees {
                    for node in tree.allNodes where !node.listeningSockets.isEmpty {
                        let nPorts = node.listeningSockets.map { ":\($0.port)" }.joined(separator: ",")
                        let memStr = CLIJSON.formatBytes(node.footprintBytes)
                        lines.append("  pid \(node.pid) \(node.name) \(memStr) \(nPorts)")
                    }
                }
            }
        }
        let caddyText = caddy.reachable ? "Caddy reachable (\(caddy.routeCount) routes)" : "Caddy offline"
        lines.append("-- \(caddyText)")
        return lines.joined(separator: "\n") + "\n"
    }

    public static func formatDiscovery(_ report: WorkspaceDiscoveryReport) -> String {
        if report.candidates.isEmpty {
            let dirs = report.scannedDirectories.joined(separator: ", ")
            return "No unregistered service candidates found in \(dirs.isEmpty ? "target directories" : dirs).\n"
        }
        var lines: [String] = []
        for item in report.candidates {
            let cmd = item.suggestedCommand.joined(separator: " ")
            let ports = item.suggestedPorts.map { ":\($0)" }.joined(separator: ",")
            let urlPart = item.matchedCaddyURL.map { " [\($0)]" } ?? ""
            let portPart = ports.isEmpty ? "" : " \(ports)"
            let summary = "\(item.suggestedName) (id:\(item.suggestedID))\(portPart)\(urlPart)"
            lines.append("\(summary) — \(cmd) (\(item.rootPath))")
        }
        lines.append("-- \(report.candidates.count) candidate(s) from \(report.inspectedProjectCount) inspected dir(s)")
        return lines.joined(separator: "\n") + "\n"
    }

    public static func formatAlerts(_ alerts: [AlertItem]) -> String {
        if alerts.isEmpty { return "No active alerts.\n" }
        return alerts.map { "[\($0.severity.rawValue.uppercased())] \($0.type.rawValue): \($0.message)" }
            .joined(separator: "\n") + "\n"
    }

    public static func formatInspect(_ targets: [ResolvedTarget], coverage: ScanCoverage) -> String {
        var lines: [String] = ["Scan complete: \(coverage.isComplete)"]
        for target in targets {
            lines.append("Target \(target.targetLabel) -> \(target.group.title) [\(target.group.section.rawValue)]")
            for tree in target.trees {
                let originText = "\(tree.origin.kind.rawValue) (\(tree.origin.label))"
                lines.append("  Tree root pid=\(tree.root.pid) origin=\(originText)")
                for node in tree.allNodes {
                    let ports = node.listeningSockets.map { ":\($0.port)" }.joined(separator: ",")
                    let memStr = CLIJSON.formatBytes(node.footprintBytes)
                    lines.append("    pid=\(node.pid) name=\(node.name) mem=\(memStr) \(ports)")
                }
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func formatCaddyStatus(_ status: CaddyStatus) -> String {
        let state = status.reachable ? "reachable" : "offline"
        return "Caddy \(state) (\(status.adminURL)) routes=\(status.routeCount) tls443=\(status.listening443)\n"
    }

    public static func formatCaddyRoutes(_ routes: [CaddyRoute]) -> String {
        if routes.isEmpty { return "No Caddy routes.\n" }
        return routes.map { "\($0.host) -> \($0.upstreamDial) [\($0.routeProtocol.rawValue)/\($0.scope.rawValue)]" }
            .joined(separator: "\n") + "\n"
    }
}
