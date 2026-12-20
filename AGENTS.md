# Loft

macOS 14+ port, heterogeneous process-tree & dual-mode service manager (`Swift 6`, zero third-party SwiftPM deps, `LoftApp` + `loft` CLI).
Docs: [Index](docs/README.md) · [Architecture](docs/01-overview-and-architecture.md) · [CLI](docs/04-cli-and-skill-protocol.md) · [Roadmap](docs/06-engineering-and-roadmap.md) · [Retrospective](Retrospective.md)

## Commands & Pitfalls

- When `xcode-select -p` points to CLT, prefix `swift` commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- Install hooks via `bash scripts/setup-hooks.sh` (`core.hooksPath=.githooks`); requires `swiftlint`, `gitleaks`, `actionlint`, and `jq`.
- Pre-commit runs `G1` staged + `S1/S2/S3` + `L1` (`LoftCoreTests` + `scripts/check-coverage.sh 90 90 85`).
- Pre-push runs `B1` (`arm64` `-Osize` + `strip`, `< 10 MB`) + `L3` (`LoftIntegrationTests`) + `L4` (`LoftE2ETests`) + `P1` (`scripts/build.sh --prebuilt-dir` + `arm64`/plist/size checks) + `G1`.
- On case-insensitive APFS, keep App and CLI names distinct in one folder: App executable is `LoftApp` (`Loft.app/Contents/MacOS/LoftApp`), CLI is `loft`.
- Isolate tests under short `/tmp/loft-*` paths via `--config-dir` / `LOFT_CONFIG_DIR` (`sun_path <= 103` bytes) and mock `LaunchctlExecuting`.

## Quality Exceptions

Follows `system1-quality` ([quality-slots.yml](.github/workflows/quality-slots.yml); `quality / Z1: Gate` required on `main`, no CD).

- `G2 Dependencies`: `N/A` (zero third-party SwiftPM dependencies); `L2 Runtime`: `N/A` (not a Worker project).
- `L1 Unit`: 90/90/85 coverage gate (`scripts/check-coverage.sh 90 90 85`: lines >= 90%, functions >= 90%, regions >= 85%) excludes `Sources/LoftApp/`, `Tests/`, `EmbeddedSkill.swift`, and `LoftCLI/main.swift`.
