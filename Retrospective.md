# Retrospective

Accident narratives for this repo.

## 2026-12-18: CI tree boundaries and B1 artifact staging (`82ea550`)

- **What:** `ProcessTreeBuilder` boundary handling and `quality-slots.yml` B1 artifact staging/upload needed fixes after initial CI rollout.
- **Why:** Process-tree boundary edge cases surfaced under CI execution and B1 binary staging had to align with downstream `L4`/`P1` expectations.
- **Follow-up:** Added `ProcessTreeBoundaryRegressionTests.swift` and aligned `quality-slots.yml` B1 artifact staging.

## 2026-12-17: Pre-push snapshot build script (`de6295f`) and embedded CLI signing (`7160c92`)

- **What:** `scripts/pre-push.sh` needed to execute the snapshot's own `scripts/build.sh`, and `scripts/build.sh` needed to sign the embedded `loft` CLI binary before bundling `Loft.app`.
- **Why:** Invoking a non-snapshot script or signing only the outer `.app` bundle left the embedded CLI unsigned or mismatched against the pushed revision.
- **Follow-up:** Updated `scripts/pre-push.sh` to invoke the snapshot `build.sh` and `scripts/build.sh` to sign embedded `loft` prior to bundle signing.

## 2026-12-17: Verify transition origin config directory (`a97da1f`)

- **What:** `LaunchAgentTransitions` required explicit verification of the transition origin config directory during `promote`/`demote`.
- **Why:** Unchecked origin paths risked operating on mismatched service state across isolated or custom config directories.
- **Follow-up:** Added origin config-dir verification in `LaunchAgentTransitions.swift` and regression coverage in `Round3RegressionTests.swift`.
