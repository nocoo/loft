import Foundation

public enum EmbeddedSkill {
    public static let markdown: String = #"""
# loft — Local Port, Process Tree & Service Manager (macOS)

You are operating `loft`, a native macOS port scanner, heterogeneous process-tree manager,
and dual-mode service runner (`loft` lightweight process groups + `launchd` LaunchAgents).

Always pass `--json` for programmatic parsing. Never guess PIDs or blindly `kill -9`.

## Decision Tree

1. **Inspect running ports, memory, Caddy routes, and alerts**
   - Focused view (services + your project dev trees): `loft ls --json`
   - Include third-party apps & system ports: `loft ls --all --json`
   - Only alerts (note: cold CLI marks long-window CPU/idle rules `insufficientHistory` when Loft.app is offline):
     `loft alerts --json`
   - Deep-dive one target: `loft inspect port:7070 --json`

2. **Stop or clean up dev processes safely**
   - Always try graceful tree shutdown first:
     `loft stop port:7070 --json`
   - Only if `stop` exits with code `4` and returns a `forceToken` for surviving PIDs:
     `loft kill --force-token <token> --yes --json`
   - Stop a single verified leaf child worker inside a dev tree without killing its parent:
     `loft stop port:7070 --single-pid <leaf-pid> --json`
   - Clean idle Coding Agent dev trees (requires Loft.app online or explicit `--by-uptime`; always `--dry-run` first):
     `loft clean --agent-idle 4h --dry-run --json`
     `loft clean --agent-idle 4h --yes --json`

3. **Manage saved services (Mode A: `loft` / Mode B: `launchd`)**
   - Start / stop / restart: `loft start <id> --json`, `loft stop id:<id> --json`, `loft restart <id> --json`
   - Save a running terminal server into Loft: `loft save port:7023 --id <id> --json`
   - Register manually (all `loft` flags MUST come BEFORE `--`):
     `loft add --id <id> --cwd <dir> --json -- bun run start`
   - Read logs (`-f --json` emits NDJSON event lines): `loft logs <id> -n 100`
   - Promote Mode A -> LaunchAgent: `loft promote <id> --dry-run --json`, then without `--dry-run`
   - Demote LaunchAgent -> Mode A: `loft demote <id> --json`

4. **Caddy (Read-only) & Configuration**
   - Check Caddy health & discovered routes: `loft caddy status --json`, `loft caddy routes --json`
   - Show paths & modify config: `loft config path --json`, `loft config set alerts.memoryWarnMB 4096 --json`
   - Verify environment & socket health: `loft doctor --json`

## Exit Codes & Safety Rules

- `0`: Success.
- `1`: Runtime error, target not found, `INDETERMINATE`, or `PORT_REASSIGNED` (original exited, port taken).
- `2`: Invalid usage, ambiguous target (`id:<name>`, `port:<num>`, `pid:<num>`), label collision,
     or insufficient cold-CLI history.
- `3` (`TARGET_PROTECTED`): Target is a system binary, `.app` bundle, launcher host,
     `LaunchAgent`, or non-leaf `--single-pid`. Do NOT bypass with raw `kill -9`.
- `4` (`GRACEFUL_TIMEOUT`): Original node(s) survived `SIGTERM`; escalate ONLY via `forceToken`.
- `5` (`PORT_CONFLICT`): Another process holds an expected port; inspect with `loft inspect port:<p> --json`.
"""#

    public static func jsonSchema(for target: String) -> String? {
        switch target.lowercased() {
        case "config":
            return configSchema
        case "services":
            return servicesSchema
        case "output":
            return outputEnvelopeSchema
        default:
            return nil
        }
    }

    private static let configSchema = """
    {
      "$schema": "https://json-schema.org/draft/2020-12/schema",
      "title": "LoftConfig",
      "type": "object",
      "required": ["schemaVersion", "scan", "ownership", "caddy", "alerts", "termination", "ui"],
      "properties": {
        "schemaVersion": { "type": "integer", "const": 1 },
        "scan": { "type": "object" },
        "ownership": { "type": "object" },
        "caddy": { "type": "object" },
        "alerts": { "type": "object" },
        "termination": { "type": "object" },
        "ui": { "type": "object" }
      }
    }
    """

    private static let servicesSchema = """
    {
      "$schema": "https://json-schema.org/draft/2020-12/schema",
      "title": "ServiceRegistry",
      "type": "object",
      "required": ["schemaVersion", "services"],
      "properties": {
        "schemaVersion": { "type": "integer", "const": 1 },
        "services": {
          "type": "array",
          "items": {
            "type": "object",
            "required": ["id", "name", "mode", "cwd", "command"],
            "properties": {
              "id": { "type": "string", "pattern": "^[a-z0-9][a-z0-9-]*$" },
              "name": { "type": "string" },
              "mode": { "type": "string", "enum": ["loft", "launchd"] },
              "cwd": { "type": "string" },
              "command": { "type": "array", "items": { "type": "string" }, "minItems": 1 }
            }
          }
        }
      }
    }
    """

    private static let outputEnvelopeSchema = """
    {
      "$schema": "https://json-schema.org/draft/2020-12/schema",
      "title": "CLIEnvelope",
      "type": "object",
      "required": ["ok", "command", "generatedAt"],
      "properties": {
        "ok": { "type": "boolean" },
        "command": { "type": "string" },
        "generatedAt": { "type": "string", "format": "date-time" },
        "data": {},
        "error": {
          "type": ["object", "null"],
          "properties": {
            "code": { "type": "string" },
            "message": { "type": "string" }
          }
        }
      }
    }
    """
}
