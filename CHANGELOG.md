# Changelog

All notable changes to Loft are documented in this file.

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
