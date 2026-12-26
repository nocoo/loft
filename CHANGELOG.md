# Changelog

All notable changes to Loft are documented in this file.

## [0.3.0] - 2026-12-26

### Added
- **Brand Logo & Refined App Icon**: Adopted the new layered Loft app icon (`AppIcon.icns`, JPEG 2000 + PNG across all 7 RGBA sizes 16–1024 with build-time ImageIO decode verification) and matching menu bar status icon.
- **URL & Catalog Enrichment via hexly.ai**: Automatically resolves project logos, descriptions, and metadata from local URLs/domains even for externally launched processes, with a compact `i` info popover on project icons and cleaner rows (omitting redundant emoji prefixes when a logo is present).
- **Apple Silicon (`arm64`-Only) Packaging**: Enforced compile-time `arm64` guard and `LSArchitecturePriority`, replacing the duplicated bundled Swift CLI with a 34 KB C launcher shim (`loft`) that dispatches directly into `LoftApp` while keeping `swift run loft` standalone for development.

### Performance
- **2.3×–4.6× Faster Scanning & CLI**: Reused Darwin FD/argv scratch buffers (with unbounded temporary fallback for high-FD processes), overlapped Caddy Admin API fetches with process scanning, unified 32-level boundary-aware ancestor traversal, indexed external service matching by canonical cwd (`O(S + T)`), and eliminated redundant `launchctl` and `package.json` reads (`loft ps --json` 98.1 ms → 24.8 ms, `caddy status` 96.7 ms → 20.8 ms, `discover` 59.9 ms → 26.0 ms).
- **37% Smaller Bundle & 81% Lower Idle Footprint**: Reduced signed `Loft.app` from 5.59 MB to 3.50 MB (`AppIcon.icns` -70%, bundled `loft` -97%), removed offscreen Metal `.drawingGroup()` churn (`IOAccelerator` 5.8 MB → 64 KB), added `stat`-cached `services.json` and per-file `LaunchAgents/*.plist` caching, and cut steady physical footprint to ~19 MB.

### Fixed
- **LaunchAgent & Safe Terminator Concurrency Hardening**: Atomically paired `ScanSnapshot` and `LaunchdSnapshot` in `ScanCoordinator.runOncePaired`, added locked live launchd re-verification across `start`/`stop`/`restart`/`promote`/`demote`, fixed promote bootstrap rollback ordering, enforced 3-state live executable verification across `SIGTERM`/`SIGKILL` polling, and preserved unloaded system launchd labels for accurate conflict detection.
- **Atomic Icon Publishing & Safe Cleanup**: Published managed icons with `Darwin.link` exclusive creation semantics and locked registry + in-flight reference checks so failed form submissions never delete external or concurrently referenced icons.
- **UI Polish & Alert Noise Reduction**: Suppressed noisy alerts for `Port Conflict` state, unified badge typography and row alignment, constrained info popover height, followed symlinked directories in workspace discovery with canonical deduplication, and kept the `Show System` toggle always accessible with queued refresh.

## [0.2.1] - 2026-12-22

### Added
- **Clickable Process Inspector Card**: Clicking any process row in Ports & Activity or Menu Bar opens a live-updating detail sheet with real-time Memory/CPU/Uptime tiles, lifecycle controls (Start/Restart/Stop/Edit/Logs/1-Click Register), copyable network & command metadata, and full process tree breakdown.
- **ANSI Log Tail Rendering & Console Controls**: Full ANSI SGR color/style rendering (bold, dim, 16/256/truecolor, stripping non-SGR escapes), in-place log file truncation (`Clear`), `Scroll to Bottom` (`chevron.down.2`), and icon-based `Copy` button.
- **High-Contrast Running Service Indicators**: Managed Services rows now clearly distinguish running vs stopped services with a leading status accent bar, tinted surface, live glowing `Running` pill, and dimmed inactive rows.

### Fixed
- **Terminal & Multiplexer Launcher Isolation**: Launchd-hosted multi-session terminal/multiplexer hosts (such as `sh.brew.herdr`, `tmux`, `zellij`, `screen`, `Orca`, `WezTerm`, `kitty`) are now isolated as launcher hosts instead of inheriting an idle child shell's project directory; outer terminal hosts are preferred over inner bare shells (`zsh`/`bash`) in origin badges.
- **CI Coverage Stability**: Added deterministic decoder fallback and empty-telemetry unit tests so `L1: Unit` function coverage stays cleanly above 90% in CI without a local Caddy daemon.

## [0.2.0] - 2026-12-21

### Added
- **Daily Workspace Auto-Discovery**: Automatically scans configured workspace directories (default `~/workspace/personal`) at most once every 24 hours for unregistered runnable projects, plus manual `Discover…` sheet with explicit confirmation, script selector, Caddy route matching, ignore list, and read-only `loft discover` CLI command.
- **1-Click Service Registration & hexly.ai Icons**: Added folder inspection (`package.json` scripts, ports, git remote) and optional `hexly.ai` icon fetching during registration and editing.
- **In-Place Edit & Remove from Menu Bar**: Edit and remove managed services directly from Menu Bar and Ports rows, with inline `Edit Managed Service` sheet and live start/stop/restart progress indicators.
- **Sortable Tables & System Process Filtering**: Multi-column sorting across Menu Bar, Ports, Services, and Caddy tables; macOS system processes hidden by default with a quick toggle; priority sorting ranks running services by combined Memory + CPU pressure and keeps stopped managed services above unmanaged dev items for 1-click start.
- **Telemetry Chart Scanlines & Grid Alignment**: Added subtle oscilloscope scanline/reticle backdrop and hover crosshair to real-time Memory & CPU charts, aligned dual telemetry cards and filter controls across all views.

### Fixed
- **Menu Bar to Workspace Foregrounding**: Reliably bring the main workspace and Save Service windows to the front when triggered from the non-activating menu bar panel.
- **Compact Titlebar & Sidebar Layout**: Removed empty unified toolbar void so content sits cleanly beneath compact traffic lights; widened sidebar to prevent label truncation; removed thousands separators from port numbers and PIDs.
- **Toggle Labels & Edit Sheet Clipping**: Rendered `LoftToggleStyle` labels across modal forms and prevented `Display Name` from clipping on sheet open.
- **Preserve Local Project Name Casing**: Avoid overwriting lowercase local project names with title-cased icon metadata.

## [0.1.0] - 2026-12-20

### Added
- Initial release of Loft (`LoftApp` + `loft` CLI) for macOS 14+ (Apple Silicon): libproc port & heterogeneous process-tree monitoring, dual-mode Mode A (`loft`) / Mode B (`LaunchAgent`) service lifecycle, Caddy route discovery, safe termination, and `loft --skill` agent protocol.
