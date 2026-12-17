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
}

extension EmbeddedSkill {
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
          "required": ["code", "message"],
          "properties": {
            "code": { "type": "string" },
            "message": { "type": "string" }
          }
        }
      },
      "allOf": [
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "ls" } } },
          "then": { "properties": { "data": { "$ref": "#/$defs/ListData" } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "inspect" } } },
          "then": { "properties": { "data": { "$ref": "#/$defs/InspectData" } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "alerts" } } },
          "then": { "properties": { "data": { "type": "array", "items": { "$ref": "#/$defs/AlertItem" } } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "clean" } } },
          "then": { "properties": { "data": { "$ref": "#/$defs/CleanData" } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "caddy status" } } },
          "then": { "properties": { "data": { "$ref": "#/$defs/CaddyStatus" } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "caddy routes" } } },
          "then": { "properties": { "data": { "type": "array", "items": { "$ref": "#/$defs/CaddyRoute" } } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "doctor" } } },
          "then": { "properties": { "data": { "$ref": "#/$defs/DoctorReport" } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "logs" } } },
          "then": { "properties": { "data": { "$ref": "#/$defs/LogTailResult" } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "stop" } } },
          "then": {
            "properties": {
              "data": {
                "oneOf": [
                  { "$ref": "#/$defs/StopPIDsResult" },
                  { "$ref": "#/$defs/StopLaunchdResult" },
                  { "$ref": "#/$defs/DryRunPlan" }
                ]
              }
            }
          }
        },
        {
          "if": { "properties": { "ok": { "const": false }, "command": { "const": "stop" } } },
          "then": {
            "properties": {
              "data": { "$ref": "#/$defs/StopTimeoutData" }
            }
          }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "kill" } } },
          "then": { "properties": { "data": { "$ref": "#/$defs/KillResult" } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "save" } } },
          "then": { "properties": { "data": { "$ref": "#/$defs/ServiceDefinition" } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "add" } } },
          "then": { "properties": { "data": { "$ref": "#/$defs/ServiceDefinition" } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "demote" } } },
          "then": { "properties": { "data": { "$ref": "#/$defs/ServiceDefinition" } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "rm" } } },
          "then": { "properties": { "data": { "$ref": "#/$defs/RemoveResult" } } }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "start" } } },
          "then": {
            "properties": {
              "data": {
                "oneOf": [
                  { "$ref": "#/$defs/RuntimePidState" },
                  { "$ref": "#/$defs/StartStatusResult" }
                ]
              }
            }
          }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "restart" } } },
          "then": {
            "properties": {
              "data": {
                "oneOf": [
                  { "$ref": "#/$defs/RuntimePidState" },
                  { "$ref": "#/$defs/RestartLaunchdResult" }
                ]
              }
            }
          }
        },
        {
          "if": { "properties": { "ok": { "const": true }, "command": { "const": "promote" } } },
          "then": {
            "properties": {
              "data": {
                "oneOf": [
                  { "$ref": "#/$defs/PromoteCommittedResult" },
                  { "$ref": "#/$defs/PromoteDryRunResult" }
                ]
              }
            }
          }
        }
      ],
      "$defs": {
        "Coverage": {
          "type": "object",
          "required": [
            "isComplete", "globalProcessListTruncated",
            "inaccessiblePIDCount", "uninspectedSocketPIDCount", "truncatedFDCount"
          ],
          "properties": {
            "isComplete": { "type": "boolean" },
            "globalProcessListTruncated": { "type": "boolean" },
            "inaccessiblePIDCount": { "type": "integer" },
            "uninspectedSocketPIDCount": { "type": "integer" },
            "truncatedFDCount": { "type": "integer" }
          }
        },
        "ServiceDefinition": {
          "type": "object",
          "required": ["id", "name", "mode", "cwd", "command", "expectedPorts"],
          "properties": {
            "id": { "type": "string" },
            "name": { "type": "string" },
            "mode": { "type": "string", "enum": ["loft", "launchd"] },
            "cwd": { "type": "string" },
            "command": { "type": "array", "items": { "type": "string" } },
            "expectedPorts": { "type": "array", "items": { "type": "integer" } }
          }
        },
        "KillResult": {
          "type": "object",
          "required": ["killedPIDs", "alreadyExitedPIDs"],
          "properties": {
            "killedPIDs": { "type": "array", "items": { "type": "integer" } },
            "alreadyExitedPIDs": { "type": "array", "items": { "type": "integer" } }
          }
        },
        "RemoveResult": {
          "type": "object",
          "required": ["removed"],
          "properties": {
            "removed": { "type": "string" }
          }
        },
        "CaddyRoute": {
          "type": "object",
          "required": ["host", "upstreamDial", "routeProtocol"],
          "properties": {
            "host": { "type": "string" },
            "upstreamDial": { "type": "string" },
            "upstreamPort": { "type": ["integer", "null"] },
            "routeProtocol": { "type": "string" }
          }
        },
        "CaddyStatus": {
          "type": "object",
          "required": ["enabled", "reachable", "adminURL", "routeCount", "routes"],
          "properties": {
            "enabled": { "type": "boolean" },
            "reachable": { "type": "boolean" },
            "listening443": { "type": "boolean" },
            "adminURL": { "type": "string" },
            "routeCount": { "type": "integer" },
            "routes": { "type": "array", "items": { "$ref": "#/$defs/CaddyRoute" } }
          }
        },
        "ServiceGroup": {
          "type": "object",
          "required": [
            "projectKey", "section", "title", "isOwnProject", "trees", "totalFootprintBytes", "listeningSockets"
          ],
          "properties": {
            "projectKey": { "type": "string" },
            "section": { "type": "string", "enum": ["services", "dev", "background", "otherPorts"] },
            "title": { "type": "string" },
            "isOwnProject": { "type": "boolean" },
            "totalFootprintBytes": { "type": "integer" },
            "trees": { "type": "array" },
            "listeningSockets": { "type": "array" }
          }
        },
        "AlertItem": {
          "type": "object",
          "required": ["type", "severity", "status", "targetKey", "title", "message"],
          "properties": {
            "type": { "type": "string" },
            "severity": { "type": "string", "enum": ["info", "warning", "critical"] },
            "status": { "type": "string" },
            "targetKey": { "type": "string" },
            "title": { "type": "string" },
            "message": { "type": "string" }
          }
        },
        "ListData": {
          "type": "object",
          "required": ["coverage", "groups", "alerts", "caddy"],
          "properties": {
            "coverage": { "$ref": "#/$defs/Coverage" },
            "groups": { "type": "array", "items": { "$ref": "#/$defs/ServiceGroup" } },
            "alerts": { "type": "array", "items": { "$ref": "#/$defs/AlertItem" } },
            "caddy": { "$ref": "#/$defs/CaddyStatus" }
          }
        },
        "InspectData": {
          "type": "object",
          "required": ["coverage", "targets"],
          "properties": {
            "coverage": { "$ref": "#/$defs/Coverage" },
            "targets": { "type": "array" }
          }
        },
        "CleanData": {
          "type": "object",
          "required": [
            "dryRun", "byUptime", "totalCandidates", "stoppedCount",
            "timeoutCount", "reassignedCount", "skippedCount", "failedCount", "items"
          ],
          "properties": {
            "dryRun": { "type": "boolean" },
            "byUptime": { "type": "boolean" },
            "totalCandidates": { "type": "integer" },
            "stoppedCount": { "type": "integer" },
            "timeoutCount": { "type": "integer" },
            "reassignedCount": { "type": "integer" },
            "skippedCount": { "type": "integer" },
            "failedCount": { "type": "integer" },
            "items": { "type": "array" }
          }
        },
        "DoctorReport": {
          "type": "object",
          "required": [
            "healthy", "socketPath", "socketPathUTF8Bytes", "socketPathValid",
            "daemonOnline", "scanComplete", "caddyReachable", "pendingTransitions", "issues"
          ],
          "properties": {
            "healthy": { "type": "boolean" },
            "socketPath": { "type": "string" },
            "socketPathUTF8Bytes": { "type": "integer" },
            "socketPathValid": { "type": "boolean" },
            "daemonOnline": { "type": "boolean" },
            "scanComplete": { "type": "boolean" },
            "caddyReachable": { "type": "boolean" },
            "pendingTransitions": { "type": "array", "items": { "type": "string" } },
            "issues": { "type": "array", "items": { "type": "string" } }
          }
        },
        "LogTailResult": {
          "type": "object",
          "required": ["lines", "nextOffset", "truncatedByBytes"],
          "properties": {
            "lines": { "type": "array", "items": { "type": "string" } },
            "nextOffset": { "type": "integer" },
            "truncatedByBytes": { "type": "boolean" }
          }
        },
        "RuntimePidState": {
          "type": "object",
          "required": ["serviceId", "state", "operationId", "owner", "logPath", "generation", "startedAtEpochSec"],
          "properties": {
            "serviceId": { "type": "string" },
            "state": { "type": "string", "enum": ["starting", "running", "stopping"] },
            "operationId": { "type": "string" },
            "pid": { "type": ["integer", "null"] },
            "pgid": { "type": ["integer", "null"] },
            "executablePath": { "type": ["string", "null"] },
            "startTimeEpochUs": { "type": ["integer", "null"] },
            "owner": { "type": "string" },
            "logPath": { "type": "string" },
            "generation": { "type": "integer" },
            "startedAtEpochSec": { "type": "number" }
          }
        },
        "StopPIDsResult": {
          "type": "object",
          "required": ["stoppedPIDs"],
          "properties": { "stoppedPIDs": { "type": "array", "items": { "type": "integer" } } }
        },
        "StopLaunchdResult": {
          "type": "object",
          "required": ["status", "target"],
          "properties": {
            "status": { "type": "string", "enum": ["stopped", "dryRun"] },
            "target": { "type": "string" }
          }
        },
        "DryRunPlan": {
          "type": "object",
          "required": ["targetLabel", "scope", "orderedNodes"],
          "properties": {
            "targetLabel": { "type": "string" },
            "scope": { "type": "object" },
            "orderedNodes": { "type": "array" }
          }
        },
        "StopTimeoutData": {
          "type": "object",
          "required": ["forceToken", "survivingPIDs", "expiresAtEpochSec"],
          "properties": {
            "forceToken": { "type": "string" },
            "survivingPIDs": { "type": "array", "items": { "type": "integer" } },
            "expiresAtEpochSec": { "type": "number" }
          }
        },
        "StartStatusResult": {
          "type": "object",
          "required": ["id", "status"],
          "properties": {
            "id": { "type": "string" },
            "mode": { "type": "string" },
            "status": { "type": "string", "enum": ["alreadyRunning", "runningExternal", "started"] }
          }
        },
        "RestartLaunchdResult": {
          "type": "object",
          "required": ["id", "mode"],
          "properties": {
            "id": { "type": "string" },
            "mode": { "type": "string", "const": "launchd" }
          }
        },
        "PromoteCommittedResult": {
          "type": "object",
          "required": ["id", "label", "plistPath", "started"],
          "properties": {
            "id": { "type": "string" },
            "label": { "type": "string" },
            "plistPath": { "type": "string" },
            "started": { "type": "string" }
          }
        },
        "PromoteDryRunResult": {
          "type": "object",
          "required": ["label", "plistPath", "plistXML"],
          "properties": {
            "label": { "type": "string" },
            "plistPath": { "type": "string" },
            "plistXML": { "type": "string" }
          }
        }
      }
    }
    """
}
