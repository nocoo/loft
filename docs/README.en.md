<p align="center"><img src="../logo.png" width="128" alt="Loft logo" /></p>
<h1 align="center">Loft</h1>
<p align="center">Native macOS Port, Heterogeneous Process-Tree &amp; Dual-Mode Service Manager</p>
<p align="center"><a href="../README.md">简体中文</a> · <a href="README.md">Design Docs Index</a> · <a href="04-cli-and-skill-protocol.md">CLI &amp; Skill Protocol</a></p>
<p align="center"><a href="#stack"><img src="https://img.shields.io/badge/Swift-6-orange.svg" alt="Swift 6" /></a> <a href="#development"><img src="https://img.shields.io/badge/macOS-14%2B-blue.svg" alt="macOS 14+" /></a> <a href="#stack"><img src="https://img.shields.io/badge/SwiftPM%20Deps-0-brightgreen.svg" alt="Zero Deps" /></a></p>

## What It Does

Loft is a native port, heterogeneous process-tree, and dual-mode service manager for macOS 14+ developers and AI agents. It ships both the `LoftApp` desktop app and the standalone `loft` CLI with zero third-party SwiftPM runtime dependencies.

## Features

- **System-Wide TCP Port Visibility & Process-Tree Grouping**: Uses Darwin `libproc` / `sysctl` with zero child-process polling to aggregate physical memory (`footprintBytes`), CPU usage, and nested workers into `Services`, `My Projects & Dev`, `Background · Launchd`, and `Other Ports`.
- **Dual-Mode Service Management (`loft` + `launchd`)**:
  - **Mode A (`loft`)**: Lightweight `posix_spawn` process-group runner with direct log file redirection (`~/Library/Logs/Loft/<id>.log`) and atomic `starting -> running` state tracking.
  - **Mode B (`launchd`)**: Managed `LaunchAgent` plist lifecycle (`bootstrap` / `bootout` / `kickstart`) with transactional `promote` / `demote` recovery logs.
- **Read-Only Caddy Route Discovery & Project Enrichment**: Queries Caddy Admin API (`http://127.0.0.1:2019`) on demand to pair local hostnames with listening ports, plus detects workspace roots, git branches, logos, and parent Coding Agent / terminal origins.
- **Safe Termination (`SafeTerminator`)**: Strictly protects system binaries, `.app` bundles, launcher hosts, and foreign UIDs; enforces TOCTOU identity checks, `--single-pid` leaf-only dev termination, and 120s single-use `ForceCloseToken` escalation.
- **Self-Contained `loft` CLI & `--skill`**: Zero external runtime dependencies with JSON envelope output and an embedded `--skill` manual (`loft --skill`).

## Usage

```bash
# View managed services and personal dev projects (prefer --json for agents/scripts)
loft ls --json
loft ls --all --json

# Inspect the process tree behind a listening port or service
loft inspect port:7070 --json

# Gracefully stop an entire process tree; exit code 4 returns a forceToken for escalation
loft stop port:7070 --json
loft kill --force-token <token> --yes --json

# Register, start, and tail logs for a Mode A service
loft add --id raven --cwd ~/workspace/personal/raven --port 7024 --json -- bun run start
loft start raven --json
loft logs raven -n 100

# Transactionally convert between Mode A and LaunchAgent (Mode B)
loft promote raven --dry-run --json
loft promote raven --json
loft demote raven --json

# Print the embedded Agent operation manual
loft --skill
```

## Development

Requires macOS 14+ and Xcode / Swift 6 toolchain (prefix `swift` commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` if `xcode-select -p` points to CommandLineTools).

```bash
# Build Debug app and CLI products
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build

# Build Release (arm64 + -Osize + strip) and package Loft.app (embeds LoftApp and loft CLI)
bash scripts/build.sh --no-sign

# Sign and atomically install to /Applications/Loft.app (or package DMG + ZIP + SHA256SUMS)
bash scripts/install.sh --sign "<Apple Development / Developer ID>"
bash scripts/package-release.sh --sign "<Apple Development / Developer ID>"

# Install local Git Hooks (SwiftLint / gitleaks / actionlint / coverage)
bash scripts/setup-hooks.sh
```

## Tests

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swiftlint lint --strict
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --enable-code-coverage --filter LoftCoreTests
bash scripts/check-coverage.sh 90 90 85
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LoftIntegrationTests
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LoftE2ETests
```

## Stack

- **Language & Frameworks**: Swift 6, SwiftPM (zero third-party dependencies), SwiftUI / AppKit (`LoftApp`), Darwin `libproc` / `sysctl`.
- **Linting & Gates**: SwiftLint, Gitleaks, actionlint, System 1 quality slots (`.github/workflows/quality-slots.yml`).

## Documentation

- [Overview & Architecture (zh-CN)](01-overview-and-architecture.md)
- [Scanning, Process-Tree Aggregation, Caddy & Alerts (zh-CN)](02-scanning-enrichment-and-alerts.md)
- [Dual-Mode Management, Safe Termination & Config (zh-CN)](03-service-management-and-termination.md)
- [`loft` CLI Spec & `--skill` Protocol (zh-CN)](04-cli-and-skill-protocol.md)
- [macOS Native UI & Interaction Design (zh-CN)](05-ui-and-interaction-design.md)
- [Engineering Constraints & Test Gates (zh-CN)](06-engineering-and-roadmap.md)

## License

[MIT](../LICENSE)
