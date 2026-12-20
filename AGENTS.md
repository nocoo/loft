# Loft

macOS 14+ port, heterogeneous process-tree & dual-mode service manager (`Swift 6`, zero third-party SwiftPM deps, `LoftApp` + `loft` CLI).
Docs: [Index](docs/README.md) · [Architecture](docs/01-overview-and-architecture.md) · [Scanner](docs/02-scanning-enrichment-and-alerts.md) · [Services](docs/03-service-management-and-termination.md) · [CLI](docs/04-cli-and-skill-protocol.md) · [Roadmap](docs/06-engineering-and-roadmap.md)

## Commands & Pitfalls

- If `xcode-select -p` points to CLT and `swift test` cannot find `XCTest`, prefix commands with:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
```

- Hooks: run `bash scripts/setup-hooks.sh` (`core.hooksPath=.githooks`); requires `swiftlint`, `gitleaks`, `actionlint`, `jq`.
- Pre-commit runs `G1` staged + `S1/S2/S3` + `L1` (`LoftCoreTests` + `scripts/check-coverage.sh 90 90 85`).
- Pre-push runs `B1` (`arm64` `-Osize` + `strip`, `< 10 MB`) + `L3` (`LoftIntegrationTests`) + `L4` (`LoftE2ETests` using `LOFT_BIN`) + `P1` (`scripts/build.sh --prebuilt-dir ... --no-sign` + `arm64`/plist/size checks) + `G1`.
- Never name both App and CLI `Loft`/`loft` in one folder on case-insensitive APFS: App executable is `LoftApp` (`Loft.app/Contents/MacOS/LoftApp`), CLI is `loft`.
- Tests must isolate state under short `/tmp/loft-*` paths via `--config-dir` / `LOFT_CONFIG_DIR` (`sun_path <= 103` UTF-8 bytes) and mock `LaunchctlExecuting` instead of touching `~/Library/LaunchAgents`.

## Quality Slots (`system1-quality`)

Follows `system1-quality` ([quality-slots.yml](.github/workflows/quality-slots.yml), `quality / Z1: Gate` on `main`; no CD).

- `S1 Types`: `swift build --build-tests -Xswiftc -warnings-as-errors` · `S2 Lint`: `swiftlint lint --strict` · `S3 Workflow`: `base-ci/lint-workflows` · `G1 Secrets`: `base-ci/scan-secrets`.
- `G2 Dependencies`: `N/A` (zero third-party SwiftPM deps) · `L2 Runtime`: `N/A` (not a Worker).
- `B1 Build`: `swift build -c release --arch arm64 -Xswiftc -Osize -Xlinker -dead_strip` + `strip` (uploads `LoftApp` + `loft` + `SHA256SUMS` artifact, `< 10 MB`).
- `L1 Unit`: `LoftCoreTests` + `check-coverage.sh 90 90 85` (excl. `Sources/LoftApp/`, `Tests/`, `EmbeddedSkill.swift`, `LoftCLI/main.swift`).
- `L3 Integration`: `LoftIntegrationTests` · `L4 E2E`: `LoftE2ETests` (reuses B1 `loft` binary) · `P1 Package`: `scripts/build.sh --prebuilt-dir` + `--skill` smoke.
