<div align="center">

# Loft

**Native macOS Port, Heterogeneous Process-Tree & Dual-Mode Service Manager**

[![Swift 6](https://img.shields.io/badge/Swift-6.0-orange.svg)](#requirements--build)
[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue.svg)](#requirements--build)
[![Zero Deps](https://img.shields.io/badge/SwiftPM%20Deps-0-brightgreen.svg)](#requirements--build)

[中文文档](../README.md) · [Architecture Docs (zh-CN)](README.md)

</div>

---

## Features

- **System-Wide TCP Port Visibility & Process-Tree Grouping**: Uses Darwin `libproc` / `sysctl` with zero child-process polling to aggregate physical memory (`footprintBytes`), CPU usage, and nested workers into `Services`, `My Projects & Dev`, `Background · Launchd`, and `Other Ports`.
- **Dual-Mode Service Management (`loft` + `launchd`)**:
  - **Mode A (`loft`)**: Lightweight `posix_spawn` process-group runner with direct log file redirection (`~/Library/Logs/Loft/<id>.log`) and atomic `starting -> running` state tracking.
  - **Mode B (`launchd`)**: Managed `LaunchAgent` plist lifecycle (`bootstrap` / `bootout` / `kickstart`) with transactional `promote` / `demote` recovery logs.
- **Read-Only Caddy Route Discovery & Project Enrichment**: Reads Caddy Admin API (`http://127.0.0.1:2019`) to pair local hostnames with listening ports, plus detects workspace roots, git branches, logos, and parent Coding Agent / terminal origins.
- **Safe Termination (`SafeTerminator`)**: Strictly protects system binaries, `.app` bundles, launcher hosts, and foreign UIDs; enforces TOCTOU identity checks, `--single-pid` leaf-only dev termination, and 120s single-use `ForceCloseToken` escalation.
- **Self-Contained `loft` CLI & `--skill`**: Zero external runtime dependencies with JSON envelope output and embedded `--skill` manual (`loft --skill`).

## Requirements & Build

Requires macOS 14+ and Xcode / Swift 6 toolchain (`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` if `xcode-select -p` points to CommandLineTools).

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift build
bash scripts/build.sh --no-sign
bash scripts/install.sh --sign "<Apple Development / Developer ID>"
bash scripts/package-release.sh --sign "<Apple Development / Developer ID>"
bash scripts/setup-hooks.sh
```

## Quick CLI Reference

```bash
loft ls --json
loft inspect port:7070 --json
loft stop port:7070 --json
loft kill --force-token <token> --yes --json
loft add --id raven --cwd ~/workspace/personal/raven --port 7024 --json -- bun run start
loft start raven --json
loft promote raven --dry-run --json
loft --skill
```
